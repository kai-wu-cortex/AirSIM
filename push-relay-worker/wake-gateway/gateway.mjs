// Operator-side service. Deliberately has no Relay command, media, lookup or proxy endpoints.
import { DatabaseSync } from "node:sqlite";
import { createHash, randomBytes, createCipheriv, createDecipheriv, hkdfSync, timingSafeEqual } from "node:crypto";

const DAY = 86_400_000;
const digest = value => createHash("sha256").update(value).digest("hex");
const same = (a, b) => timingSafeEqual(Buffer.from(a), Buffer.from(b));
const hex = (s, n) => typeof s === "string" && s.length === n && /^[0-9a-f]+$/.test(s);
const token = s => typeof s === "string" && s.length >= 32 && s.length <= 512 && s.length % 2 === 0 && hex(s, s.length);
const fields = (v, names) => v && typeof v === "object" && !Array.isArray(v) && Object.keys(v).every(k => names.includes(k));
const reply = (status, body = {}) => ({status, body});
const denied = () => reply(403, {error:"denied"});
const invalid = () => reply(400, {error:"invalid_request"});

// Store neither raw grants nor APNs tokens at rest. A presented delivery ticket
// can open only the corresponding route, never modify or enumerate its owner.
function tokenKey(route, ticket) {
  return hkdfSync("sha256", Buffer.from(ticket, "hex"), Buffer.from(route,"hex"), "AirSIM/wake-tokens/v1", 32);
}

function protect(route, ticket, data) {
  const iv = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", tokenKey(route, ticket), iv);
  const sealed = Buffer.concat([cipher.update(JSON.stringify(data)), cipher.final()]);
  return Buffer.concat([iv, sealed, cipher.getAuthTag()]);
}

function tokens(route, ticket, value) {
  const cipher = createDecipheriv("aes-256-gcm", tokenKey(route, ticket), value.subarray(0,12));
  cipher.setAuthTag(value.subarray(-16));
  return JSON.parse(Buffer.concat([cipher.update(value.subarray(12,-16)),cipher.final()]));
}

export function pushFor(envelope, now, bundle) {
  if (!fields(envelope, ["v","kind","exp","id","box"]) || envelope.v !== 1 || !hex(envelope.id,64) ||
      !Number.isSafeInteger(envelope.exp) || envelope.exp <= now) return null;
  const {kind, id, exp, box} = envelope;
  const sms = kind === "sms", call = kind === "call";
  if (!call && !sms && kind !== "owner") return null;
  const ttl = sms ? 7*DAY : 120_000;
  if (exp > now + ttl + 30_000 || (sms && exp - ttl < now - 15*60_000)) return null;
  if ((!sms || box !== undefined) && (typeof box !== "string" || !/^[a-zA-Z0-9_-]{40,3460}$/.test(box) ||
      Buffer.from(box,"base64url").toString("base64url") !== box)) return null;
  const aps = {"content-available":1};
  if (sms) Object.assign(aps, {alert:{title:"AirSIM",body:"新短信"}, sound:"default", "mutable-content":1});
  const payload = {aps, airsim_private:envelope};
  if (Buffer.byteLength(JSON.stringify(payload)) > 4096) return null;
  return {topic:call ? bundle + ".voip" : bundle, pushType:call ? "voip" : sms ? "alert" : "background",
    priority:call || sms ? "10" : "5", expiration:call ? 0 : Math.floor(Math.min(now + 120_000,exp)/1000),
    collapseID:id, payload};
}

export class WakeGateway {
  constructor({path, bundle, environment, verify, send, now = Date.now}) {
    if (!bundle || !["sandbox","production"].includes(environment) || !verify || !send)
      throw new Error("missing wake gateway configuration");
    this.bundle = bundle;
    this.environment = environment;
    this.verify = verify;
    this.send = send;
    this.now = now;
    // One gateway process owns each SQLite file. During the first DeviceCheck
    // request there is no durable grant for a concurrent revoke to delete.
    this.verifying = new Map();
    this.db = new DatabaseSync(path);
    this.db.exec("PRAGMA secure_delete=ON;" +
      "CREATE TABLE IF NOT EXISTS grants(route TEXT PRIMARY KEY, owner TEXT, ticket TEXT, tokens BLOB, expires INTEGER);" +
      "CREATE TABLE IF NOT EXISTS proofs(id TEXT PRIMARY KEY, expires INTEGER);" +
      "CREATE TABLE IF NOT EXISTS sent(id TEXT PRIMARY KEY, route TEXT, created INTEGER, expires INTEGER);" +
      "CREATE INDEX IF NOT EXISTS recent ON sent(route,created);" +
      "CREATE INDEX IF NOT EXISTS expire_delivery ON sent(expires);" +
      "CREATE INDEX IF NOT EXISTS expire_grant ON grants(expires);" +
      "CREATE INDEX IF NOT EXISTS expire_proof ON proofs(expires);");
    this.clean();
  }

  clean() {
    for (const table of ["grants","proofs","sent"])
      this.db.prepare("DELETE FROM "+table+" WHERE expires<=?").run(this.now());
  }

  async handle(path, input) {
    if (!input || !hex(input.route,32)) return invalid();
    const route = digest(input.route);
    const now = this.now();
    const grant = this.db.prepare("SELECT * FROM grants WHERE route=? AND expires>?").get(route, now);
    switch (path) {
    case "/v1/wake/enroll": {
      if (!fields(input,["route","owner","ticket","device_token","alert_token","voip_token","environment","bundle_id"]) ||
          !hex(input.owner,64) || !hex(input.ticket,64) || input.owner === input.ticket ||
          !token(input.alert_token) || !token(input.voip_token) || input.environment !== this.environment ||
          input.bundle_id !== this.bundle || typeof input.device_token !== "string" ||
          !/^[A-Za-z0-9+/]{32,12288}={0,2}$/.test(input.device_token) ||
          Buffer.from(input.device_token,"base64").toString("base64") !== input.device_token) return invalid();
      const owner = digest(input.owner);
      if (grant && !same(grant.owner, owner)) return denied();
      if (this.verifying.has(route)) return denied();
      const proof = digest(input.device_token);
      if (!this.db.prepare("INSERT OR IGNORE INTO proofs VALUES(?,?)").run(proof,now+DAY).changes) return denied();
      const pending = { owner, revoked:false };
      this.verifying.set(route,pending);
      try {
        if (!await this.verify(input.device_token) || pending.revoked) return denied();
      } finally {
        this.verifying.delete(route);
      }
      // Re-check after the asynchronous DeviceCheck call. A concurrent enrollment
      // may not replace another owner, or resurrect a revoked grant.
      if (!grant) this.db.prepare("DELETE FROM grants WHERE route=? AND expires<=?").run(route,now);
      const sealed = protect(input.route,input.ticket,{voip:input.voip_token, alert:input.alert_token});
      const outcome = this.db.prepare(grant ?
        "UPDATE grants SET ticket=?, tokens=?, expires=? WHERE route=? AND owner=?" :
        "INSERT OR IGNORE INTO grants(ticket,tokens,expires,route,owner) VALUES(?,?,?,?,?)")
        .run(digest(input.ticket),sealed,now+30*DAY,route,owner);
      return outcome.changes ? reply(200,{registered:true}) : denied();
    }
    case "/v1/wake/revoke": {
      if (!fields(input, ["route","owner"]) || !hex(input.owner,64)) return invalid();
      const owner = digest(input.owner);
      const pending = this.verifying.get(route);
      if ((grant && !same(grant.owner,owner)) || (pending && !same(pending.owner,owner))) return denied();
      if (pending) pending.revoked=true;
      this.db.prepare("DELETE FROM grants WHERE route=? AND owner=?").run(route,owner);
      return reply(200,{revoked:true});
    }
    case "/v1/wake/deliver": {
      if (!fields(input,["route","ticket","envelope"]) || !hex(input.ticket,64)) return invalid();
      if (!grant || !same(grant.ticket,digest(input.ticket))) return denied();
      const push = pushFor(input.envelope,now,this.bundle);
      if (!push) return invalid();
      const id = digest(route + ":" + input.envelope.id);
      if (this.db.prepare("SELECT 1 FROM sent WHERE id=?").get(id)) return reply(202,{duplicate:true});
      if (this.db.prepare("SELECT count(*) AS n FROM sent WHERE route=? AND created>?").get(route,now-60_000).n >= 60)
        return reply(429);
      const device = tokens(input.route,input.ticket,grant.tokens);
      // Reserve before network I/O. Do not ring twice on an ambiguous provider timeout.
      this.db.prepare("INSERT INTO sent VALUES(?,?,?,?)").run(id,route,now,input.envelope.exp);
      const status = await this.send(push.pushType === "voip" ? device.voip : device.alert, push);
      if (status === 200) return reply(202,{accepted:true});
      if (status === 429 || status >= 500) {
        this.db.prepare("DELETE FROM sent WHERE id=?").run(id);
        return reply(503);
      }
      if (status === 410) this.db.prepare("DELETE FROM grants WHERE route=? AND tokens=?").run(route,grant.tokens);
      return reply(422);
    }
    default:
      return reply(404);
    }
  }

  close() { this.db.close(); }
}

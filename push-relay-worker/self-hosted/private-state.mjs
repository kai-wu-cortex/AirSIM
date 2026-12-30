import { sha256Hex, constantTimeEqual } from "../src/auth-crypto.mjs";

// One object for invitations and a separate one per iPhone. All mutations before
// the first await use synchronous SQLite so two submissions cannot win a race.
const ok = (data, status = 200) => Response.json(data, {status, headers: {"cache-control": "no-store"}});
const DAY = 86400000;
const MAX_UNREAD_SMS = 512;

export class PrivateRelayState {
  constructor(ctx, env) {
    this.ctx = ctx;
    this.env = env;
    this.db = ctx.storage.sql;
    this.waiters = new Set();
    this.db.exec("CREATE TABLE IF NOT EXISTS invites (id TEXT PRIMARY KEY, expires INTEGER NOT NULL, owner TEXT)");
    this.db.exec("CREATE TABLE IF NOT EXISTS events (id TEXT PRIMARY KEY, grp TEXT, kind TEXT, payload TEXT, expires INTEGER, due INTEGER, attempts INTEGER DEFAULT 0, retry_at INTEGER DEFAULT 0)");
    if (!this.db.exec("PRAGMA table_info(events)").toArray().some(c => c.name === "retry_at")) {
      this.db.exec("ALTER TABLE events ADD COLUMN retry_at INTEGER DEFAULT 0");
    }
    this.db.exec("CREATE INDEX IF NOT EXISTS events_due ON events(due)");
    this.db.exec("CREATE TABLE IF NOT EXISTS closed (grp TEXT PRIMARY KEY, expires INTEGER)");
    this.db.exec("CREATE TABLE IF NOT EXISTS wake (slot INTEGER PRIMARY KEY CHECK(slot=1), route TEXT, ticket TEXT, gateway TEXT NOT NULL)");
    // Never forward an existing ticket if an operator changes the gateway URL.
    if (!this.db.exec("PRAGMA table_info(wake)").toArray().some(c => c.name === "gateway")) {
      this.db.exec("ALTER TABLE wake ADD COLUMN gateway TEXT");
    }
    this.db.exec("DELETE FROM wake WHERE gateway IS NULL OR gateway != ?", env.WAKE_GATEWAY_URL || "");
    if (!this.db.exec("SELECT 1 FROM wake").toArray().length) {
      this.db.exec("UPDATE events SET due=NULL WHERE due IS NOT NULL");
    }
  }

  cleanup(now) {
    this.db.exec("DELETE FROM invites WHERE expires<=?", now);
    this.db.exec("DELETE FROM events WHERE expires<=?", now);
    this.db.exec("DELETE FROM closed WHERE expires<=?", now);
  }

  async schedule() {
    const {next} = this.db.exec("SELECT min(t) AS next FROM (SELECT min(due) AS t FROM events UNION ALL SELECT min(expires) FROM events UNION ALL SELECT min(expires) FROM invites UNION ALL SELECT min(expires) FROM closed)").one();
    if (next != null) {
      const current = await this.ctx.storage.getAlarm();
      if (!current || next < current) await this.ctx.storage.setAlarm(next);
    }
  }

  closeRing(group, now) {
    this.db.exec("INSERT OR REPLACE INTO closed VALUES(?,?)",group,now + 5 * 60_000);
    this.db.exec("UPDATE events SET payload=NULL,due=NULL WHERE grp=? AND kind='call'",group);
  }

  async fetch(request) {
    const op = new URL(request.url).pathname;
    const value = await request.json();
    const now = Date.now();
    this.cleanup(now);
    if (op === "/issue") {
      const invite = Array.from(crypto.getRandomValues(new Uint8Array(32)), b=>b.toString(16).padStart(2,"0")).join("");
      const expires = now + 5 * 60_000;
      this.db.exec("INSERT INTO invites VALUES (?,?,NULL)",await sha256Hex(invite),expires);
      await this.schedule();
      return ok({invite, expires, origin:this.env.PRIVATE_ORIGIN});
    }
    if (op === "/redeem") {
      const row = this.db.exec("SELECT owner FROM invites WHERE id=? AND expires>?", value.invite, now).toArray()[0];
      if (!row || (row.owner && !constantTimeEqual(row.owner,value.identity))) return ok({error:"invalid invitation"},403);
      // Permit retry only by the exact same identity if the registration reply was lost.
      this.db.exec("UPDATE invites SET owner=? WHERE id=? AND owner IS NULL",value.identity,value.invite);
      return ok({redeemed:true});
    }
    if (op === "/wake") {
      if (value.enabled) {
        this.db.exec("INSERT OR REPLACE INTO wake VALUES (1,?,?,?)", value.route, value.ticket, this.env.WAKE_GATEWAY_URL);
      } else {
        this.db.exec("DELETE FROM wake");
        this.db.exec("UPDATE events SET due=NULL WHERE due IS NOT NULL");
      }
      return ok({enabled:value.enabled});
    }
    if (op === "/close") {
      this.closeRing(value.group,now);
      await this.schedule();
      return ok({closed:true});
    }
    if (op === "/publish") {
      const {event, group, history} = value;
      if (event.exp<=now || (event.kind==="call" && this.db.exec("SELECT 1 FROM closed WHERE grp=?",group).toArray().length)) {
        return ok({stale:true},202);
      }
      if (this.db.exec("SELECT 1 FROM events WHERE id=?",event.id).toArray().length) return ok({duplicate:true},202);
      if (event.kind==="sms" && this.db.exec("SELECT count(*) AS n FROM events WHERE kind='sms' AND payload IS NOT NULL").one().n >= MAX_UNREAD_SMS)
        return ok({error:"private inbox full"},503);
      if (event.kind === "owner") this.closeRing(group,now);
      const canWake = !history && !!this.env.WAKE_GATEWAY_URL && !!this.db.exec("SELECT 1 FROM wake").toArray().length;
      // Give a foreground consumer a head start; push failure never blocks a call or loses SMS.
      const due = canWake ? now + (this.waiters.size ? 1100 : 150) : null;
      this.db.exec("INSERT INTO events(id,grp,kind,payload,expires,due) VALUES(?,?,?,?,?,?)",
        event.id,group,event.kind,JSON.stringify(event),event.exp,due);
      for (const notify of this.waiters) notify();
      await this.schedule();
      return ok({accepted:true, queued:true},202);
    }
    if (op === "/events") {
      for (const id of value.ack) {
        // Keep a short tombstone to absorb command retries without presenting twice.
        this.db.exec("UPDATE events SET payload=NULL,due=NULL,expires=min(expires,?) WHERE id=? AND payload IS NOT NULL", now+DAY, id);
      }
      // A temporarily locked SMS key must not starve the next page of messages.
      // Defer only SMS. Never postpone or delete a pending call on a failed read.
      for (const id of value.retry_later) {
        this.db.exec("UPDATE events SET retry_at=? WHERE id=? AND kind='sms' AND payload IS NOT NULL", now+30_000, id);
      }
      if (value.wait_ms && !this.db.exec("SELECT 1 FROM events WHERE payload IS NOT NULL AND retry_at<=? LIMIT 1",now).toArray().length) {
        // The client can switch back to the foreground before workerd sees
        // cancellation of an old connection. Prefer the newest authenticated poll.
        if (this.waiters.size>=3) this.waiters.values().next().value();
        await new Promise(resolve=>{
          const finish=()=>{ this.waiters.delete(finish); clearTimeout(timer); resolve(); };
          const timer=setTimeout(finish,value.wait_ms);
          this.waiters.add(finish);
        });
      }
      const at = Date.now();
      const rows = this.db.exec("SELECT payload FROM events WHERE payload IS NOT NULL AND expires>? AND retry_at<=? ORDER BY CASE kind WHEN 'call' THEN 0 WHEN 'owner' THEN 1 ELSE 2 END, retry_at, rowid LIMIT 20",at,at);
      return ok({events:rows.toArray().map(row=>JSON.parse(row.payload)), wake_enabled:!!this.db.exec("SELECT 1 FROM wake").toArray().length});
    }
    return ok({error:"unknown command"},404);
  }

  async alarm() {
    const now = Date.now();
    this.cleanup(now);
    // Retry transient gateway failures independently. Never send an old alert
    // on recovery. The iPhone can always re-fetch an unacknowledged event.
    const pending = this.db.exec("SELECT id,kind,expires,attempts FROM events WHERE due<=? ORDER BY CASE kind WHEN 'call' THEN 0 ELSE 1 END, due LIMIT 8",now).toArray();
    await Promise.all(pending.map(row=>this.deliver(row)));
    await this.schedule();
  }

  async deliver({id,kind,expires,attempts}) {
    const target = this.db.exec("SELECT route,ticket FROM wake").toArray()[0];
    const row = this.db.exec("SELECT payload FROM events WHERE id=? AND due IS NOT NULL",id).toArray()[0];
    if (!target || !row?.payload || !this.env.WAKE_GATEWAY_URL) {
      this.db.exec("UPDATE events SET due=NULL WHERE id=?",id);
      return;
    }
    const envelope=JSON.parse(row.payload);
    // Large SMS stay encrypted in the private inbox. A generic alert can be
    // sent without truncating an authenticated ciphertext.
    if (kind==="sms" && expires - 7*DAY < Date.now() - 15*60_000) {
      this.db.exec("UPDATE events SET due=NULL WHERE id=?",id);
      return;
    }
    if (kind==="sms" && envelope.box.length>3300) delete envelope.box;
    let retry=false;
    try {
      const reply=await fetch(this.env.WAKE_GATEWAY_URL + "/v1/wake/deliver", {
        method:"POST", redirect:"manual", signal:AbortSignal.timeout(4000),
        headers:{"content-type":"application/json"},
        body:JSON.stringify({...target,envelope})
      });
      retry=reply.status===429 || reply.status>=500;
      await reply.body?.cancel();
    } catch { retry=true; }
    const next=Date.now()+1000*(attempts+1);
    const due=retry && attempts<2 && next<expires ? next:null;
    this.db.exec("UPDATE events SET attempts=attempts+1,due=? WHERE id=? AND due IS NOT NULL",due,id);
  }
}

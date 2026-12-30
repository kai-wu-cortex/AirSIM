import test from "node:test";
import assert from "node:assert/strict";
import { createDecipheriv, hkdfSync, randomBytes } from "node:crypto";
import { handleRequest, validateRegistration } from "../src/index.mjs";
import { privateEnvelope, privateOrigin, privateRegistrationError } from "../src/private-relay.mjs";

const origin = "https://test.example";
const bundle = "com.example.airsim";
const registration = () => ({
  relay_mode: "private_v1", device_id: randomBytes(16).toString("hex"),
  device_secret: randomBytes(32).toString("hex"), bundle_id: bundle, environment: "sandbox"
});

test("private registration is scoped, token free, and unavailable in legacy deployments", async () => {
  const input = registration();
  assert.match(validateRegistration(input, bundle), /at least one APNs token/);
  assert.equal(privateRegistrationError(input, bundle), "");
  for (const field of ["voip_token", "watch_voip_token", "alert_token", "live_activity_push_to_start_token",
    "notification_forwarding", "e2e_key", "vowlan_secret", "relay_url", "invite", "extra"]) {
    assert.ok(privateRegistrationError({ ...input, [field]: "a".repeat(64) }, bundle), field);
  }
  for (const changes of [{device_id: ""}, {device_secret: "x"}, {bundle_id: "other"}, {relay_mode: null},
    {environment: "invalid"}]) assert.ok(privateRegistrationError({...input,...changes},bundle));
  const reply = await handleRequest(new Request(origin + "/v1/private/events", {method:"POST",body:"{}"}), {});
  assert.equal(reply.status,404);
  const legacy = await (await handleRequest(new Request(origin+"/healthz"),{})).json();
  assert.equal(legacy.capabilities.private_relay,undefined);
});

test("only complete trusted HTTPS origins, including IPv4, are accepted", () => {
  for (const s of ["http://example.com","https://x.test?a","https://a@b.test","https://x.test/path",
      "https://a.test/#a","https://x.test\\foo","//a.test","https://.test","https://x.test:0",""]) {
    assert.equal(privateOrigin(s),null,s);
  }
  assert.equal(privateOrigin("https://EXAMPLE.com:443/"),"https://example.com");
  assert.equal(privateOrigin("https://192.0.2.1:8443"),"https://192.0.2.1:8443");
});

test("the wake envelope binds type, delivery id and expiration and contains no plaintext",async()=>{
  const profile=registration(), payload={call_id:"synthetic",call_secret:"test-call",agent_id:"android"};
  const id=randomBytes(32).toString("hex"), exp=Date.now()+60000;
  const boxed=await privateEnvelope(profile,"call",id,exp,payload);
  assert.deepEqual(Object.keys(boxed).sort(),["box","exp","id","kind","v"]);
  assert.ok(!JSON.stringify(boxed).includes("synthetic"));
  const key=hkdfSync("sha256", Buffer.from(profile.device_secret), Buffer.from(profile.device_id),
                     Buffer.from("AirSIM/private-events/v1"),32);
  const bytes=Buffer.from(boxed.box,"base64url");
  function open(kind) {
    const cipher=createDecipheriv("aes-256-gcm",key,bytes.subarray(0,12));
    cipher.setAAD(Buffer.from(["1",kind,id,exp].join("|")));
    cipher.setAuthTag(bytes.subarray(-16));
    return JSON.parse(Buffer.concat([cipher.update(bytes.subarray(12,-16)),cipher.final()]));
  }
  assert.deepEqual(open("call"),payload);
  assert.throws(()=>open("sms"));
});

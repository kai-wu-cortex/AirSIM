// For an isolated --external test project only. Never accepts remote targets.
// Creates one disposable device and sends synthetic data, with no real Apple requests.
import assert from "node:assert/strict";
import { createDecipheriv, hkdfSync, randomBytes, randomUUID } from "node:crypto";
import { execFileSync } from "node:child_process";
import { once } from "node:events";
import { setTimeout as delay } from "node:timers/promises";
import WebSocket from "ws";

const {AIRSIM_PRIVATE_PROJECT:project} = process.env;
const port = Number(process.argv[2]);
assert.ok(/^airsim-tether-check-[a-z0-9-]+$/.test(project) && Number.isInteger(port) && port>=1024 && port<=65535);
const url = "http://127.0.0.1:" + port;
const health = await (await fetch(url+"/healthz",{redirect:"error"})).json();
assert.equal(health.origin,"https://relay.example:8443");
assert.equal(health.wake_gateway,"");
assert.equal(health.capabilities.private_relay,1);
const post = (path,value)=>fetch(url+path,{method:"POST",redirect:"error",headers:{"content-type":"application/json"},
  body:JSON.stringify(value),signal:AbortSignal.timeout(5000)});
for (const path of ["/private/invite","/scheduled","/dashboard/api/summary","/dashboard"])
  assert.equal((await post(path,{})).status,404);

const qr = new URL(execFileSync("./start.sh",["pair","--uri"],{encoding:"utf8"}).trim());
assert.equal(qr.searchParams.get("origin"),health.origin);
const auth = {device_id:randomBytes(16).toString("hex"),device_secret:randomBytes(32).toString("hex")};
const claim = {...auth,relay_mode:"private_v1",invite:qr.searchParams.get("invite"),environment:"production",bundle_id:"com.eric3u.airsim"};
assert.equal((await post("/v1/private/claim",claim)).status,200);
assert.equal((await post("/v1/private/claim",{...claim,device_id:randomBytes(16).toString("hex")})).status,403);
const agent_id="test-android", now=new Date();
const incoming = {...auth,agent_id,event:"incoming_call",generation:1,call_id:"test-call",call_uuid:randomUUID(),
  call_secret:randomBytes(32).toString("hex"),issued_at:now.toISOString(),expires_at:new Date(now.getTime()+60000).toISOString()};
const waiting=post("/v1/private/events",{...auth,wait_ms:3000});
await delay(60);
assert.equal((await post("/v2/events/call",incoming)).status,202);
const {events} = await (await waiting).json();
assert.equal(events.length,1);
function open(event) {
  const key=hkdfSync("sha256",Buffer.from(auth.device_secret),Buffer.from(auth.device_id),"AirSIM/private-events/v1",32);
  const bytes=Buffer.from(event.box,"base64url");
  const box=createDecipheriv("aes-256-gcm",key,bytes.subarray(0,12));
  box.setAuthTag(bytes.subarray(-16));
  box.setAAD(Buffer.from([1,event.kind,event.id,event.exp].join("|")));
  return JSON.parse(Buffer.concat([box.update(bytes.subarray(12,-16)),box.final()]));
}
const call=open(events[0]);
const path="/v1/calls/"+incoming.call_uuid+"/connect";
assert.equal(call.media_url,"wss://relay.example:8443"+path);
async function socket(role) {
  const ws=new WebSocket(url.replace("http:","ws:")+path+"?role="+role+"&token="+call.call_secret);
  ws.on("error",()=>{});
  await once(ws,"open",{signal:AbortSignal.timeout(5000)});
  return ws;
}
const android=await socket("agent"), phone=await socket("iphone");
async function pcm(ws,expected) {
  const signal=AbortSignal.timeout(3500);
  for (;;) {
    const [data,binary]=await once(ws,"message",{signal});
    if (binary) {assert.deepEqual(data,expected);return;}
  }
}
try {
  const up=Buffer.alloc(320,2), down=Buffer.alloc(320,1);
  const a=pcm(android,up), b=pcm(phone,down);
  phone.send(JSON.stringify({action:"answer"}));
  await delay(100);
  android.send(down); phone.send(up);
  await Promise.all([a,b]);
} finally {android.terminate();phone.terminate();}
assert.equal((await post("/v2/events/call-state",{...incoming,event:"call_state",phase:"ended"})).status,202);
const sms={...auth,agent_id,event:"incoming_sms",delivery_id:"test",timestamp:now.toISOString(),
  e2e:{v:1,kid:"01234567",n:"A".repeat(16),ct:randomBytes(600).toString("base64url")}};
assert.equal((await post("/v1/events/sms",sms)).status,202);
const poll=async ack=>(await (await post("/v1/private/events",{...auth,ack})).json()).events;
const queued=await poll([]);
assert.equal(queued.length,1);
assert.deepEqual(open(queued[0]).e2e,sms.e2e);
assert.equal((await poll([queued[0].id])).length,0);
console.log("Docker isolated smoke passed: public route limits, QR claim, incoming WSS origin, duplex media, cancellation and encrypted backlog.");

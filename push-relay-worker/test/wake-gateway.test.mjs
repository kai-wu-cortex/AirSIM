import test from "node:test";
import assert from "node:assert/strict";
import { once } from "node:events";
import { PassThrough } from "node:stream";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { randomBytes, generateKeyPairSync } from "node:crypto";
import { WakeGateway, pushFor } from "../wake-gateway/gateway.mjs";
import { appleProvider } from "../wake-gateway/apple.mjs";
import { wakeServer } from "../wake-gateway/server.mjs";
import edge from "../wake-gateway/edge.mjs";
import { privateEnvelope } from "../src/private-relay.mjs";

const hex = (bytes=32) => randomBytes(bytes).toString("hex");
const bundle="com.example.airsim", environment="sandbox", now=Date.now(), day=86400000;
const newGrant = () => ({route:hex(16), owner:hex(), ticket:hex(), device_token:randomBytes(120).toString("base64"),
  alert_token:hex(), voip_token:hex(), bundle_id:bundle, environment});
const enroll="/v1/wake/enroll", deliver="/v1/wake/deliver", revoke="/v1/wake/revoke";
const call = () => ({v:1,id:hex(),kind:"call",exp:now+30000,box:randomBytes(1024).toString("base64url")});
const sms = () => ({v:1,id:hex(),kind:"sms",exp:now+7*day});
const service = (overrides={}) => new WakeGateway({path:":memory:",bundle,environment,
  now:()=>now,verify:async()=>true,send:async()=>200,...overrides});

test("old and shared wake addresses use one grant store, dedup and revocation", async t => {
  const sends = [];
  const gateway = service({send:async (_, push) => { sends.push(push.pushType); return 200; }});
  const server = wakeServer(gateway);
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  t.after(() => { server.closeAllConnections(); server.close(); gateway.close(); });
  const env = {OFFICIAL_WAKE_PUBLIC:"https://push.example", OFFICIAL_WAKE_ORIGIN:"https://origin.example"};
  const realFetch = globalThis.fetch;
  const direct = (path, options) => realFetch("http://127.0.0.1:" + server.address().port + path, options);
  t.mock.method(globalThis, "fetch", (url, init) => {
    assert.equal(new URL(url).origin, env.OFFICIAL_WAKE_ORIGIN);
    return direct(new URL(url).pathname, init);
  });
  const send = (shared, path, body) => {
    const options = {method:"POST", headers:{"content-type":"application/json"}, body:JSON.stringify(body)};
    return shared ? edge.fetch(new Request(env.OFFICIAL_WAKE_PUBLIC + path, options), env)
                  : direct(path, options);
  };
  for (const shared of [false, true]) {
    const grant = newGrant();
    const {route, owner, ticket} = grant;
    assert.equal((await send(shared, enroll, grant)).status, 200);
    for (const envelope of [call(), sms()]) {
      const event = {route,ticket,envelope};
      assert.deepEqual(await (await send(!shared, deliver, event)).json(), {accepted:true});
      assert.deepEqual(await (await send(shared, deliver, event)).json(), {duplicate:true});
    }
    assert.deepEqual(await (await send(!shared, revoke, {route,owner})).json(), {revoked:true});
    assert.equal((await send(shared, deliver, {route,ticket,envelope:sms()})).status, 403);
  }
  assert.deepEqual(sends, ["voip","alert","voip","alert"]);
});

test("a staged listener without its Apple provider is never ready or accepting registrations",async t=>{
  const server=wakeServer(null);
  server.listen(0,"127.0.0.1"); await once(server,"listening");
  t.after(()=>{server.closeAllConnections();server.close();});
  const url="http://127.0.0.1:"+server.address().port;
  for (const path of ["/v1/wake/healthz","/healthz"]) {
    const health=await fetch(url+path);
    assert.equal(health.status,503);
    assert.deepEqual(await health.json(),{ok:false,service:"airsim-wake"});
  }
  for (const path of [enroll, deliver, revoke]) {
    const response=await fetch(url+path,{method:"POST",headers:{"content-type":"application/json"},body:"{}"});
    assert.equal(response.status,503);
    assert.equal(response.headers.get("cache-control"),"no-store");
    assert.deepEqual(await response.json(),{error:"unavailable"});
  }
  assert.equal((await fetch(url+"/dashboard")).status,404);
});

test("gateway only accepts a single Apple-verified proof for the configured environment, mobile owner and bundle", async t=>{
  const g=newGrant(), checks=[];
  const gateway=service({verify:async proof=>{checks.push(proof);return proof===g.device_token;}});
  t.after(()=>gateway.close());
  for (const extra of [{environment:"production"},{bundle_id:"other"},{voip_token:""},{origin:"https://relay.example"},
    {device_secret:hex()},{ticket:g.owner}]) assert.equal((await gateway.handle(enroll,{...g,...extra})).status,400);
  assert.equal(checks.length,0);
  assert.equal((await gateway.handle(enroll,newGrant())).status,403);
  assert.equal((await gateway.handle(enroll,g)).status,200);
  assert.equal((await gateway.handle(enroll,g)).status,403);
  assert.equal((await gateway.handle(enroll,{...newGrant(),route:g.route})).status,403);
  assert.equal((await gateway.handle(revoke,{route:g.route,owner:g.ticket})).status,403);
  assert.equal((await gateway.handle(deliver,{route:g.route,ticket:g.owner,envelope:call()})).status,403);
  for (let i=0;i<2;i++) assert.equal((await gateway.handle(revoke,{route:g.route,owner:g.owner})).status,200);
  assert.equal((await gateway.handle(deliver,{route:g.route,ticket:g.ticket,envelope:call()})).status,403);
});

test("revocation wins over a slow first DeviceCheck proof or renewal, and expired owners can re-enroll", async t=>{
  let clock=now, finish;
  const gateway=service({now:()=>clock, verify:()=>new Promise(resolve=>{ finish=resolve; })});
  t.after(()=>gateway.close());
  const g=newGrant();
  const start=()=>gateway.handle(enroll,{...g,device_token:newGrant().device_token});
  const send=()=>gateway.handle(deliver,{route:g.route,ticket:g.ticket,envelope:call()});
  const stop=()=>gateway.handle(revoke,{route:g.route,owner:g.owner});
  const first=start();
  assert.equal((await stop()).status,200);
  finish(true);
  assert.equal((await first).status,403);
  assert.equal((await send()).status,403);
  let accepted=start();
  finish(true);
  assert.equal((await accepted).status,200);
  const renewal=start();
  assert.equal((await stop()).status,200);
  finish(true);
  assert.equal((await renewal).status,403);
  assert.equal((await send()).status,403);
  accepted=start();
  finish(true);
  assert.equal((await accepted).status,200);
  clock+=31*day;
  const afterExpiry=start();
  finish(true);
  assert.equal((await afterExpiry).status,200);
});

test("wake cannot forward arbitrary APNs fields or destinations; stale, malformed, or unbounded events fail closed",()=>{
  for (const extra of [{box:undefined},{exp:now},{exp:now+1300000},{id:"0"},{kind:"other"},{v:2},{box:"a".repeat(3500)},
        {aps:{alert:"spoofed"}},{call_secret:hex()},{phone:"sensitive"},{url:"https://example.invalid"}])
    assert.equal(pushFor({...call(),...extra},now,bundle),null);
  assert.equal(pushFor(sms(),now+16*60000,bundle),null);
  assert.equal(pushFor({...sms(),kind:"owner"},now,bundle),null);
  const push=pushFor(sms(),now,bundle);
  assert.equal(push.payload.aps["mutable-content"],1);
  assert.equal(push.payload.aps.alert.body,"新短信");
  assert.equal(pushFor({...call(),kind:"owner"},now,bundle).pushType,"background");
});

test("encrypted events to APNs are isolated from private credentials, telemetry and media, dedup survives gateway restart",async t=>{
  const directory=mkdtempSync(join(tmpdir(),"airsim-grant-"));
  const path=join(directory,"test.sqlite");
  const g=newGrant(), sent=[];
  let clock=now;
  const open=()=>service({path,now:()=>clock,send:async (token,push)=>{sent.push({token,push});return 200;}});
  let gateway=open();
  t.after(()=>{gateway.close();rmSync(directory,{recursive:true,force:true});});
  const profile={device_id:hex(16),device_secret:hex()};
  const envelope=await privateEnvelope(profile,"call",hex(),now+30000,
      {event:"incoming_call",call_secret:"sensitive",media_url:"wss://private.example",number:"private-number"});
  const input={route:g.route,ticket:g.ticket,envelope};
  await gateway.handle(enroll,g);
  for (const raw of [g.route,g.ticket,g.owner,g.alert_token,g.voip_token,g.device_token])
    assert.equal(readFileSync(path).includes(raw),false);
  assert.equal((await gateway.handle(deliver,{...input,origin:"untrusted"})).status,400);
  await Promise.all([gateway.handle(deliver,input),gateway.handle(deliver,input)]);
  assert.equal(sent.length,1);
  const {push,token}=sent[0];
  assert.equal(token,g.voip_token);
  assert.equal(push.topic,bundle+".voip");
  assert.equal(push.expiration,0);
  assert.equal(push.pushType,"voip");
  for (const sensitive of ["sensitive","private-number","private.example",profile.device_secret,profile.device_id,g.ticket])
    assert.ok(!JSON.stringify(push).includes(sensitive));
  gateway.close();
  gateway=open();
  assert.equal((await gateway.handle(deliver,input)).body.duplicate,true);
  assert.equal((await gateway.handle(deliver,{...input,envelope:sms()})).status,202);
  assert.equal(sent.at(-1).token,g.alert_token);
  assert.equal(sent.length,2);
  clock+=31*day;
  gateway.clean();
  assert.equal((await gateway.handle(deliver,input)).status,403);
});

test("delivery retry is limited to an explicit transient rejection; ambiguous outcomes cannot replay a ring",async t=>{
  const g=newGrant(), outcomes=[503,200,null];
  const gateway=service({send:async()=>{const n=outcomes.shift();if (!n) throw Error("ambiguous");return n;}});
  t.after(()=>gateway.close());
  await gateway.handle(enroll,g);
  const body={route:g.route,ticket:g.ticket,envelope:call()};
  assert.equal((await gateway.handle(deliver,body)).status,503);
  assert.equal((await gateway.handle(deliver,body)).status,202);
  body.envelope=call();
  await assert.rejects(gateway.handle(deliver,body));
  assert.equal((await gateway.handle(deliver,body)).body.duplicate,true);
});

for (const [mode, checkOrigin, pushOrigin] of [
  ["sandbox", "https://api.development.devicecheck.apple.com", "https://api.sandbox.push.apple.com"],
  ["production", "https://api.devicecheck.apple.com", "https://api.push.apple.com"],
]) {
  test(`loopback gateway enforces ${mode} Apple routing, JSON limits and revocation without real pushes`,
    t=>checkAppleRouting(t,mode,checkOrigin,pushOrigin));
}

async function checkAppleRouting(t,mode,checkOrigin,pushOrigin) {
  const {privateKey}=generateKeyPairSync("ec",{namedCurve:"prime256v1"});
  const key=privateKey.export({format:"pem",type:"pkcs8"});
  const verified=[], pushes=[];
  const apple=appleProvider({team:"example",apnsKeyID:"apns",apnsKey:key,checkKeyID:"dc",checkKey:key,environment:mode},{
    post:async (url,options)=>{verified.push({url,options});return new Response("");},
    open:host=>({on(){},destroy(){},request(headers){
      const req=new PassThrough();
      pushes.push({host,headers});
      req.once("finish",()=>req.emit("response",{":status":200}));
      req.setTimeout=()=>{};
      return req;
    }})
  });
  const gateway=service({...apple,environment:mode});
  const server=wakeServer(gateway);
  server.listen(0,"127.0.0.1"); await once(server,"listening");
  t.after(()=>{server.closeAllConnections();server.close();gateway.close();apple.close();});
  const send=async (path,value)=>fetch("http://127.0.0.1:"+server.address().port+path,
    {method:"POST",headers:{"content-type":"application/json"},body:JSON.stringify(value)});
  const g={...newGrant(),environment:mode};
  for (const path of ["/v1/wake/healthz","/healthz"]) {
    const health=await fetch("http://127.0.0.1:"+server.address().port+path);
    assert.equal(health.status,200);
    assert.equal(health.headers.get("cache-control"),"no-store");
    assert.deepEqual(await health.json(),{ok:true,service:"airsim-wake"});
    assert.equal((await send(path,{})).status,404);
  }
  assert.equal(verified.length,0);
  assert.equal(pushes.length,0);
  assert.equal((await send("/v1/events/call",g)).status,404);
  assert.equal((await send(enroll,{...g,device_token:"a".repeat(20000)})).status,413);
  assert.equal((await send(enroll,{...g,environment:mode==="production"?"sandbox":"production"})).status,400);
  assert.equal(verified.length,0);
  assert.equal((await send(enroll,g)).status,200);
  assert.equal(verified[0].url,checkOrigin+"/v1/validate_device_token");
  assert.equal(JSON.parse(verified[0].options.body).device_token,g.device_token);
  assert.equal(verified[0].options.redirect,"error");
  assert.equal((await send(deliver,{route:g.route,ticket:g.ticket,envelope:call()})).status,202);
  assert.equal(pushes[0].host,pushOrigin);
  assert.equal(pushes[0].headers["apns-push-type"],"voip");
  assert.equal(pushes[0].headers["apns-topic"],bundle+".voip");
  assert.equal(pushes[0].headers[":path"],"/3/device/"+g.voip_token);
  const deliverSMS=()=>send(deliver,{route:g.route,ticket:g.ticket,envelope:sms()});
  assert.equal((await deliverSMS()).status,202);
  assert.equal(pushes[1].host,pushOrigin);
  assert.equal(pushes[1].headers["apns-push-type"],"alert");
  assert.equal(pushes[1].headers["apns-topic"],bundle);
  assert.equal(pushes[1].headers[":path"],"/3/device/"+g.alert_token);
  assert.equal((await send(revoke,{route:g.route,owner:g.owner})).status,200);
  assert.equal((await deliverSMS()).status,403);
  assert.equal(pushes.length,2);
}

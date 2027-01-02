import test from "node:test";
import assert from "node:assert/strict";
import { once } from "node:events";
import edge, { createWakeEdge } from "../wake-gateway/edge.mjs";
import { requestIP } from "../wake-gateway/ip-https.mjs";
import { handleRequest } from "../src/index.mjs";
import { wakeServer } from "../wake-gateway/server.mjs";

const origin = "https://push.example";
const gateway = "https://wake-origin.example";
const env = {OFFICIAL_WAKE_PUBLIC: origin, OFFICIAL_WAKE_ORIGIN: gateway};
const health = "/v1/wake/healthz";
const post = (body = "{}", type = "application/json") => ({
  method:"POST", body, headers:{"content-type":type, authorization:"ignored", cookie:"ignored"}
});
const request = (path, options, config = env) =>
  edge.fetch(new Request(origin + path, options), config);

const ipEnv = {...env, OFFICIAL_WAKE_ORIGIN:"https://192.0.2.10"};
function simulatedTLS(reply, opened = Promise.resolve()) {
  const sockets = [];
  function connect(address, options) {
    const socket = {address, options, chunks:[], closes:0};
    sockets.push(socket);
    return {
      opened, closed:Promise.resolve(),
      writable:new WritableStream({write(data) { socket.chunks.push(data); }}),
      readable:new ReadableStream({start(ctrl) {
        const bytes = Buffer.from(reply);
        for (let i=0; i<bytes.length; i+=37) ctrl.enqueue(bytes.subarray(i,i+37));
        ctrl.close();
      }}),
      async close(){ socket.closes++; },
    };
  }
  return {connect, sockets};
}

test("an IP gateway uses verified TLS, fixed paths and byte lengths, never client headers", async t => {
  const spy = t.mock.method(globalThis,"fetch",()=>{ throw new Error("no fallback"); });
  for (const [op,status,data] of [
    ["healthz",200,{ok:true,service:"airsim-wake"}],
    ["enroll",200,{registered:true}],["revoke",200,{revoked:true}],
    ["deliver",202,{accepted:true}],["deliver",202,{duplicate:true}]
  ]) {
    const path = "/v1/wake/" + op;
    const raw = 'HTTP/1.1 ' + status + ' OK\r\nContent-Type: application/json; charset=utf-8\r\n' +
      'Set-Cookie: ignored\r\nConnection: close\r\n\r\n' + JSON.stringify(data);
    const {connect,sockets} = simulatedTLS(raw);
    const body = JSON.stringify({label:"测试 🌊",value:"\\r\\n"});
    const res = await createWakeEdge(connect).fetch(new Request(origin+path, op==="healthz" ? {} : post(body)),ipEnv);
    assert.equal(res.status,status);
    assert.equal(res.headers.get("set-cookie"),null);
    assert.deepEqual(await res.json(),data);
    assert.equal(sockets.length,1);
    const [socket] = sockets;
    assert.deepEqual(socket.address,{hostname:"192.0.2.10",port:443});
    assert.deepEqual(socket.options,{secureTransport:"on"});
    assert.equal(socket.closes,1);
    const [head,payload] = Buffer.concat(socket.chunks).toString().split("\r\n\r\n");
    assert.equal(head.split("\r\n")[0],(op==="healthz" ? "GET " : "POST ")+path+" HTTP/1.0");
    assert.match(head,/\r\nHost: 192\.0\.2\.10\r\n/);
    assert.doesNotMatch(head,/authorization|cookie|ignored|transfer-encoding/i);
    assert.equal(payload,op==="healthz" ? "" : body);
    if (op!=="healthz") assert.ok(head.endsWith("Content-Length: " + Buffer.byteLength(body)));
  }
  assert.equal(spy.mock.callCount(),0);
});

test("the IP listener fails closed on TLS errors, truncation, transfers, redirects and oversized replies",async t=>{
  const spy = t.mock.method(globalThis,"fetch",()=>{ throw new Error("no fallback"); });
  const data = '{"ok":true,"service":"airsim-wake"}';
  const good = 'HTTP/1.0 200 OK\r\nContent-Type: application/json\r\n';
  for (const [header,payload,status] of [
    [good+"Content-Length: "+data.length,data,200],
    [good+"Content-Length: 25",data,503],
    [good+"Transfer-Encoding: chunked",data,503],
    [good+"Content-Encoding: gzip",data,503],
    [good+"X-Test: "+"x".repeat(8192),data,503],
    [good+"X-Test: 1","x".repeat(16385),503],
    ["HTTP/1.1 307 Redirect\r\nLocation: https://example.invalid",data,502],
    ["HTTP/1.0 429 Busy","not public",429],
  ]) {
    const {connect,sockets}=simulatedTLS(header+"\r\n\r\n"+payload);
    const res=await createWakeEdge(connect).fetch(new Request(origin+health),ipEnv);
    assert.equal(res.status,status);
    assert.doesNotMatch(await res.text(), /not public|example.invalid/);
    assert.equal(sockets[0].closes,1);
  }
  const {connect,sockets} = simulatedTLS("",Promise.reject(new Error("certificate rejected")));
  const res = await createWakeEdge(connect).fetch(new Request(origin+health),ipEnv);
  assert.equal(res.status,503);
  assert.equal(sockets[0].closes,1);
  assert.equal(sockets[0].chunks.length,0);
  await assert.rejects(requestIP(connect,ipEnv.OFFICIAL_WAKE_ORIGIN,health,
    {method:"GET",signal:AbortSignal.abort()}));
  assert.equal(sockets.length,1);
  assert.equal(spy.mock.callCount(),0);
});

test("one public address routes only wake endpoints to the Apple gateway", async t => {
  const got = [];
  const incoming = [];
  const server = wakeServer({
    async handle(path, payload) {
      incoming.push([path, payload]);
      if (path === "/v1/wake/enroll") return {status:200, body:{registered:true}};
      if (path === "/v1/wake/deliver") return {status:202, body:{accepted:true}};
      return {status:200, body:{revoked:true}};
    }
  });
  server.listen(0,"127.0.0.1");
  await once(server,"listening");
  t.after(() => server.close());
  const realFetch = globalThis.fetch;
  t.mock.method(globalThis,"fetch",(url, init) => {
    got.push([url,init]);
    return realFetch("http://127.0.0.1:" + server.address().port + new URL(url).pathname, init);
  });
  const relay = await handleRequest(new Request(origin + "/healthz"), {});
  assert.equal((await relay.json()).service,"airsim-push-relay");
  assert.equal(got.length,0);
  const check = await request(health);
  assert.equal(check.status,200);
  assert.deepEqual(await check.json(),{ok:true,service:"airsim-wake"});
  for (const [i, [operation,status,flag]] of [
    ["enroll",200,"registered"],["deliver",202,"accepted"],["revoke",200,"revoked"]
  ].entries()) {
    const path = "/v1/wake/" + operation;
    const data = {route:"fixture",event:i};
    const reply = await request(path,post(JSON.stringify(data)));
    assert.equal(reply.status,status);
    assert.deepEqual(await reply.json(),{[flag]:true});
    assert.equal(reply.headers.get("cache-control"),"no-store");
    assert.deepEqual(incoming[i],[path,data]);
  }
  assert.deepEqual(got.map(([url])=>url),[health,...incoming.map(([path])=>path)].map(path=>gateway+path));
  for (const [, init] of got) {
    assert.equal(init.redirect,"manual");
    assert.equal(new Headers(init.headers).has("cookie"),false);
    assert.equal(new Headers(init.headers).has("authorization"),false);
  }
});

test("private, unconfigured, looping or invalid origins never relay wake payloads",async t=>{
  const spy=t.mock.method(globalThis,"fetch",()=>{ throw new Error("unexpected forwarding"); });
  for (const config of [{}, {WAKE_GATEWAY_URL:gateway}, {...env,PRIVATE_ORIGIN:"https://private.example",PRIVATE:{}},
    {OFFICIAL_WAKE_ORIGIN:origin+"/"}, {OFFICIAL_WAKE_ORIGIN:"http://insecure.example"},
    {OFFICIAL_WAKE_ORIGIN:gateway+"/wrong"}, {OFFICIAL_WAKE_ORIGIN:"https://user@wake.example"}]) {
    assert.ok((await request(health,undefined,{OFFICIAL_WAKE_PUBLIC:origin,...config})).status>=400);
  }
  assert.equal((await request(health,undefined,{...env,OFFICIAL_WAKE_ORIGIN:"https://192.0.2.2"})).status,503);
  assert.equal((await edge.fetch(new Request("https://other.example"+health),env)).status,404);
  assert.equal((await request(health,undefined,{OFFICIAL_WAKE_ORIGIN:gateway})).status,404);
  assert.equal((await handleRequest(new Request(origin+health),env)).status,405);
  for (const [path,options,status] of [
    ["/healthz",undefined,404],["/v1/events/call",post(),404],["/v1/feedback",post(),404],
    [health+"?target=other",undefined,404], [health,post(),405],["/v1/wake/other",post(),404],
    ["/v1/wake/enroll",undefined,405],["/v1/wake/enroll",post("{}","text/plain"),415],
    ["/v1/wake/deliver",post("[]"),400],["/v1/wake/revoke",post("{"),400],
    ["/v1/wake/enroll",post(JSON.stringify({x:"a".repeat(16384)})),413]
  ]) assert.equal((await request(path,options)).status,status,path);
  assert.equal(spy.mock.callCount(),0);
});

test("a failed or misrouted gateway cannot masquerade as ready, return credentials or break ordinary Relay",async t=>{
  const replies = [
    [() => Response.redirect("https://other.example",307),502],
    [() => Response.json({ok:true,service:"airsim-push-relay"}),502],
    [() => Response.json({leak:"do not forward"},{status:429,headers:{"set-cookie":"ignored"}}),429],
    [() => new Response("do not forward"),502],
    [() => {throw new Error("do not forward")},503]
  ];
  for (const [mock,status] of replies) {
    const spy=t.mock.method(globalThis,"fetch",mock);
    const check = await request(health);
    assert.equal(check.status,status);
    assert.equal(check.headers.get("location"),null);
    assert.equal(check.headers.get("set-cookie"),null);
    assert.doesNotMatch(await check.text(),/do not forward/);
    assert.equal((await handleRequest(new Request(origin + "/healthz"), {})).status,200);
    assert.equal(spy.mock.callCount(),1);
    spy.mock.restore();
  }
});

test("shared host acknowledges only the requested operation and returns no extra fields", async t => {
  for (const [op,status,body,expected] of [
    ["healthz",200,{ok:true,service:"airsim-wake"},{ok:true,service:"airsim-wake"}],
    ["enroll",200,{registered:true},{registered:true}],
    ["revoke",200,{revoked:true},{revoked:true}],
    ["deliver",202,{duplicate:true},{duplicate:true}],
    ["deliver",200,{accepted:true},null],
    ["enroll",200,{ok:true,service:"airsim-push-relay"},null],
    ["revoke",200,{registered:true},null],
    ["enroll",200,{registered:false},null],
  ]) {
    const spy = t.mock.method(globalThis,"fetch",() =>
      Response.json({...body,debug:"ignored"},{status}));
    const response = await request("/v1/wake/"+op, op === "healthz" ? undefined : post());
    assert.equal(response.status,expected ? status : 502,op);
    if (expected) assert.deepEqual(await response.json(),expected);
    else assert.doesNotMatch(await response.text(),/ignored/);
    spy.mock.restore();
  }
});

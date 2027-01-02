import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { readdirSync } from "node:fs";
import { join } from "node:path";

// Uses only an ephemeral local workerd instance; no credentials or production traffic.
const {Miniflare,convertV4MiniflareOptions} = await import(process.env.AIRSIM_MINIFLARE_MODULE || "miniflare");
const sourceRoot=fileURLToPath(new URL("../src/",import.meta.url));
const wakeOrigin = "https://wake-origin.example";
const forwarded = [];
const options = {
  modulesRoot:sourceRoot,
  modules:["index.mjs",...readdirSync(sourceRoot).filter(f=>f.endsWith(".mjs") && f!=="index.mjs")]
    .map(f=>({type:"ESModule",path:join(sourceRoot,f)})),
  compatibilityDate:"2026-08-01",
  durableObjects:{
    COMMANDS:{className:"DeviceCommandSession",useSQLite:true},
    MEDIA:{className:"CallMediaSession",useSQLite:true},
  },
};
const runtime = new Miniflare(convertV4MiniflareOptions ? convertV4MiniflareOptions(options) : options);
const edgeOptions = {
  modulesRoot:join(sourceRoot,".."),
  modules:["wake-gateway/edge-worker.mjs","wake-gateway/edge.mjs","wake-gateway/ip-https.mjs",
           "src/private-relay.mjs","src/auth-crypto.mjs"]
    .map(f=>({type:"ESModule",path:join(sourceRoot,"..",f)})),
  compatibilityDate:options.compatibilityDate,
  bindings:{OFFICIAL_WAKE_PUBLIC:"https://relay.example",OFFICIAL_WAKE_ORIGIN:wakeOrigin},
  async outboundService(request) {
    forwarded.push([request.method, request.url]);
    if (request.url === wakeOrigin + "/v1/wake/healthz")
      return Response.json({ok:true, service:"airsim-wake"});
    if (request.url === wakeOrigin + "/v1/wake/deliver" && (await request.json()).route === "fixture")
      return Response.json({accepted:true}, {status:202});
    return Response.json({error:"unexpected outbound request"}, {status:404});
  },
};
const edge = new Miniflare(convertV4MiniflareOptions ? convertV4MiniflareOptions(edgeOptions) : edgeOptions);
const sockets=[];
try {
  const host = "https://relay.example";
  const check = await runtime.dispatchFetch(host + "/healthz");
  assert.equal((await check.json()).service, "airsim-push-relay");
  assert.equal((await edge.dispatchFetch(host + "/healthz")).status,404);
  assert.equal((await runtime.dispatchFetch(host + "/v1/wake/healthz")).status,405);
  const wake = await edge.dispatchFetch(host + "/v1/wake/healthz");
  assert.equal(wake.status, 200);
  assert.deepEqual(await wake.json(), {ok:true, service:"airsim-wake"});
  const delivery = await edge.dispatchFetch(host + "/v1/wake/deliver", {
    method:"POST", headers:{"content-type":"application/json"}, body:JSON.stringify({route:"fixture"}),
  });
  assert.equal(delivery.status, 202);
  assert.deepEqual(await delivery.json(), {accepted:true});
  assert.deepEqual(forwarded, [["GET", wakeOrigin + "/v1/wake/healthz"], ["POST", wakeOrigin + "/v1/wake/deliver"]]);
  console.log("Local workerd shared host passed: ordinary Relay, wake health and delivery");
  const env=await runtime.getBindings();
  const stub=env.COMMANDS.get(env.COMMANDS.idFromName("synthetic-device"));
  async function connect(agent) {
    const response=await stub.fetch("https://internal/connect",{headers:{upgrade:"websocket","x-airsim-agent-id":encodeURIComponent(agent)}});
    assert.equal(response.status,101);
    const socket=response.webSocket;socket.accept();sockets.push(socket);
    const messages=[];socket.addEventListener("message",e=>messages.push(JSON.parse(e.data)));
    return {socket,messages};
  }
  const a=await connect("安卓-A/slot?%"),b=await connect("android-B");
  const command={command_id:"c87f982a-1750-4f03-9a96-6553e454f522",type:"send_sms",number:"synthetic",message:"fixture",target_agent_id:"安卓-A/slot?%",expires_at:new Date(Date.now()+60000).toISOString()};
  const enqueue=c=>stub.fetch("https://internal/enqueue",{method:"POST",body:JSON.stringify(c)});
  const responses=await Promise.all([enqueue(command),enqueue(command),enqueue({...command,target_agent_id:"android-B"})]);
  assert.deepEqual(responses.map(r=>r.status),[202,202,409]);
  const pull=await stub.fetch("https://internal/pending",{method:"POST",headers:{"x-airsim-agent-id":"android-B"}});
  assert.deepEqual((await pull.json()).commands,[]);
  const complete=await stub.fetch("https://internal/complete",{method:"POST",headers:{"x-airsim-agent-id":"android-B"},body:JSON.stringify({command_id:command.command_id,status:"completed"})});
  assert.equal(complete.status,403);
  assert.equal(b.messages.length,0);
  assert.equal(a.messages.length,1);
  const replacement=await connect("安卓-A/slot?%");
  assert.equal(replacement.messages.length<=1,true);
  assert.equal(b.socket.readyState,1);
  console.log("Local workerd routing integration passed: coexistence, concurrent dedup, wrong-agent pull/completion, replacement isolation");

  const callUUID = "94ee2ef9-a048-4397-8fbf-7072ca3222be";
  const media = env.MEDIA.get(env.MEDIA.idFromName(callUUID));
  async function connectMedia(role) {
    const response = await media.fetch("https://internal/session", {
      headers: { upgrade: "websocket", "x-airsim-role": role, "x-airsim-call-uuid": callUUID,
        "x-airsim-call-id": "synthetic", "x-airsim-generation": "7" },
    });
    assert.equal(response.status, 101);
    const socket = response.webSocket;
    const received = [];
    socket.addEventListener("message", ({ data }) => {
      received.push(typeof data === "string" ? JSON.parse(data) : data.byteLength);
    });
    socket.accept();
    sockets.push(socket);
    return { socket, received };
  }
  async function waitUntil(check) {
    for (let i = 0; i < 80; i++) {
      if (check()) return;
      await new Promise(resolve => setTimeout(resolve, 25));
    }
    assert.fail("Timed out waiting for local media relay");
  }
  const agent = await connectMedia("agent");
  const iphone = await connectMedia("iphone");
  iphone.socket.send(new ArrayBuffer(320));
  iphone.socket.send(JSON.stringify({ action: "answer" }));
  await waitUntil(() => agent.received.some(v => v.action === "answer"));
  assert.ok(!agent.received.includes(320));
  iphone.socket.send(new ArrayBuffer(320));
  agent.socket.send(new ArrayBuffer(320));
  await waitUntil(() => agent.received.includes(320) && iphone.received.includes(320));
  const next = await connectMedia("iphone");
  next.socket.send(new ArrayBuffer(640));
  await waitUntil(() => agent.received.includes(640));
  const active = { status: "active", call_id: "synthetic", call_uuid: callUUID, generation: 7,
    carrier_state: "active", uplink_bundle_frames: 4 };
  agent.socket.send(JSON.stringify(active));
  await waitUntil(() => next.received.some(v => v.status === "active"));
  assert.deepEqual(next.received.find(v => v.status === "active"), active);
  next.socket.send(new ArrayBuffer(1280));
  await waitUntil(() => agent.received.includes(1280));
  const agentReplacement = await connectMedia("agent");
  agentReplacement.socket.send(JSON.stringify({ ...active, carrier_state: "held" }));
  await waitUntil(() => next.received.some(v => v.carrier_state === "held"));
  agentReplacement.socket.send(JSON.stringify(active));
  await waitUntil(() => next.received.filter(v => v.status === "active").length === 3);
  next.socket.send(new ArrayBuffer(1280));
  await waitUntil(() => agentReplacement.received.includes(1280));
  assert.equal(agent.received.filter(v => v === 1280).length, 1);
  console.log("Local workerd media integration passed: owner, duplex, replacement, hold/resume, paced PCM bundles");
} finally {
  for(const socket of sockets) try {socket.close(1000,"test done");}catch{}
  await Promise.all([runtime.dispose(),edge.dispose()]);
}

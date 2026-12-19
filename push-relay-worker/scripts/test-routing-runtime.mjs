import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { readdirSync } from "node:fs";
import { join } from "node:path";

// Uses only an ephemeral local workerd instance; no credentials or production traffic.
const {Miniflare,convertV4MiniflareOptions} = await import(process.env.AIRSIM_MINIFLARE_MODULE || "miniflare");
const sourceRoot=fileURLToPath(new URL("../src/",import.meta.url));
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
const sockets=[];
try {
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
      headers: { upgrade: "websocket", "x-airsim-role": role, "x-airsim-call-uuid": callUUID },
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
  console.log("Local workerd media integration passed: owner required, duplex PCM, replacement inheritance");
} finally {
  for(const socket of sockets) try {socket.close(1000,"test done");}catch{}
  await runtime.dispose();
}

import { fixture } from "./fixture.mjs";
import { createRequire } from "node:module";
import { readdirSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { randomBytes } from "node:crypto";
import { setTimeout as delay } from "node:timers/promises";
import { createServer } from "node:https";
import { spawn } from "node:child_process";
import { once } from "node:events";
import assert from "node:assert/strict";

const require = createRequire(new URL("../../push-relay-worker/package.json", import.meta.url));
const { Miniflare, convertV4MiniflareOptions } = require("miniflare");
const source = resolve("push-relay-worker/src");
const options = {
  modulesRoot: source,
  modules: ["index.mjs", ...readdirSync(source).filter(f => f.endsWith(".mjs") && f !== "index.mjs")]
    .map(f => ({ type: "ESModule", path: join(source, f) })),
  compatibilityDate: "2026-08-01",
  bindings: { ALLOWED_BUNDLE_ID: "synthetic" },
  kvNamespaces: ["DEVICES"],
  durableObjects: {
    COMMANDS: { className: "DeviceCommandSession", useSQLite: true },
    STATUS: { className: "AgentStatusRegistry", useSQLite: true },
  },
  outboundService() { throw new Error("no outbound traffic allowed"); },
};
const runtime = new Miniflare(convertV4MiniflareOptions ? convertV4MiniflareOptions(options) : options);
const sockets = [];
const agent = "synthetic-agent";
const auth = { device_id: "synthetic-client", device_secret: "synthetic-credential" };
const host = { ...auth, agent_id: agent };
const f = fixture(auth.device_id, agent);
const base = "https://127.0.0.1";
const sample = { number: "000000550000", body: "SYNTHETIC-SECRET", slot: f.slots[1] };
const forbidden = [sample.number, sample.body, f.root, "SIMULATOR-ENGLISH", "模拟器长短信", "synthetic-account-"];
function inspect(data) {
  for (const value of forbidden) assert.ok(!JSON.stringify(data).includes(value), "unexpected plaintext");
}
async function post(path, body, expected = 200) {
  const result = await runtime.dispatchFetch(base + path, { method: "POST",
    headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  const data = await result.json();
  assert.equal(result.status, expected, path + " " + data.error);
  return data;
}
async function connect(id = agent) {
  const response = await runtime.dispatchFetch(base + "/v2/devices/" + auth.device_id + "/commands/connect?agent_id=" + id,
    { headers: { upgrade: "websocket", authorization: "Bearer " + auth.device_secret } });
  assert.equal(response.status, 101);
  const socket = response.webSocket;
  const messages = [];
  socket.accept();
  socket.addEventListener("message", event => messages.push(JSON.parse(event.data)));
  sockets.push(socket);
  return { socket, messages };
}
async function waitFor(check) {
  for (let i = 0; i < 100; i++) {
    const value = await check();
    if (value) return value;
    await delay(30);
  }
  assert.fail("local transport timeout");
}
async function heartbeat() {
  const { sms_out_v1 } = f.phone("roster").response;
  await post("/v1/events/heartbeat", { ...host, at_ok: true, cellular_state: "registered",
    event: "agent_heartbeat", command_routing_version: 1, sms_out_v1 }, 202);
  const status = await post("/v1/devices/status", auth);
  assert.equal(status.agents[0].sms_out_v1, sms_out_v1);
  assert.equal(f.swift("roster", { box: status.agents[0].sms_out_v1 }).length, 2);
}
async function testRelay() {
  const health = await (await runtime.dispatchFetch(base + "/healthz")).json();
  assert.equal(health.capabilities.e2e_sms_out, 1);
  await post("/v1/devices/register", { ...auth, environment: "sandbox", bundle_id: "synthetic",
    alert_token: randomBytes(32).toString("hex") });
  await heartbeat();
  const other = await connect("other");
  const first = await connect();
  const { request, command } = f.swift("send", sample);
  const enqueue = "/v2/commands/enqueue";
  const complete = "/v2/commands/complete";
  const body = { ...auth, ...command };
  inspect(body);
  await post("/v1/commands/enqueue", body, 400);
  await post(enqueue, { ...body, device_secret: "wrong-secret-credential" }, 401);
  for (const change of [{ number: "000" }, { message: "bad" }, { sim_account: "bad" },
      { box: "invalid" }, { box: "a".repeat(24577) }, { target_agent_id: "" }])
    await post(enqueue, { ...body, ...change }, 400);
  const accepted = await Promise.all([post(enqueue, body, 202), post(enqueue, body, 202)]);
  assert.equal(accepted.filter(a => a.duplicate).length, 1);
  await post(enqueue, { ...body, box: f.swift("send", sample).command.box }, 409);
  const delivered = await waitFor(() => first.messages[0]);
  inspect(delivered);
  assert.deepEqual(other.messages, []);
  const sent = f.phone("send", delivered);
  assert.equal(sent.calls.length, 1);
  assert.equal(sent.calls[0].sub, 42);
  assert.equal(sent.calls[0].body, sample.body);
  assert.equal(sent.calls[0].number, sample.number);
  assert.equal(sent.log, "");
  const query = { ...auth, command_id: command.command_id, target_agent_id: agent };
  const result = () => post("/v2/commands/result", query);
  await post(complete, { ...host, ...sent.response, agent_id: "other" }, 403);
  await post(complete, { ...host, ...sent.response, result: { sent: true } }, 400);
  await post(complete, { ...host, ...sent.response, error: "bad" }, 400);
  await post(complete, { ...host, ...sent.progress[0] }, 202);
  const progress = await result();
  assert.notEqual(progress.status, "completed");
  assert.equal(f.swift("receipt", { request, box: progress.result.box }).code, "submitted");
  // Lose the final receipt. Redeliver via socket replacement and HTTP pull to fresh JVMs.
  first.socket.close(1000, "disconnect");
  const next = await connect();
  const replay = await waitFor(() => next.messages[0]);
  assert.deepEqual(replay, delivered);
  const pull = await post("/v2/commands/pull", host);
  assert.deepEqual(pull.commands, [delivered]);
  const recovery = f.phone("restart", replay);
  assert.equal(recovery.calls.length, 0);
  assert.equal(f.phone("retry", pull.commands[0]).calls.length, 0);
  inspect(recovery.response);
  next.socket.send(JSON.stringify(recovery.response));
  const final = await waitFor(async () => {
    const value = await result();
    return value.status === "completed" ? value : null;
  });
  inspect(final);
  assert.equal(f.swift("receipt", { request, box: final.result.box }).code, "sent");
  assert.deepEqual((await post("/v2/commands/pull", host)).commands, []);
  assert.deepEqual(other.messages, []);
  // The relay can write arbitrary ciphertext. An HTTP success cannot authenticate it.
  const second = f.swift("send", sample);
  await post(enqueue, { ...auth, ...second.command }, 202);
  await post(complete, { ...host, ...sent.response, command_id: second.command.command_id }, 202);
  const forged = await post("/v2/commands/result", { ...query, command_id: second.command.command_id });
  assert.equal(f.swift("receipt", { request: second.request, box: forged.result.box }).rejected, true);
  console.log("PASS isolated workerd, HTTP, WebSocket replacement, replay, forged completion, no APNs");
}

async function simulator() {
  const dir = process.env.AIRSIM_SMS_TEST;
  const calls = [];
  const pending = new Map();
  let firstHealth = true;
  let lostReceipt = false;
  // Proxy only this disposable simulator's loopback HTTPS requests into workerd.
  const server = createServer({ key: readFileSync(join(dir, "leaf.key")), cert: readFileSync(join(dir, "leaf.crt")) },
    async (req, res) => {
      try {
        let body = "";
        for await (const chunk of req) body += chunk;
        inspect(body);
        let data;
        if (req.url === "/healthz") {
          data = await (await runtime.dispatchFetch(base + req.url)).json();
          if (firstHealth) {
            delete data.capabilities.e2e_sms_out;
            firstHealth = false;
          }
        } else if (req.url === "/v2/commands/enqueue") {
          data = await post(req.url, JSON.parse(body), 202);
          const {commands} = await post("/v2/commands/pull", host);
          assert.equal(commands.length, 1);
          const output = f.phone("send", commands[0]);
          assert.equal(output.calls.length, 1);
          calls.push(output.calls[0]);
          await post("/v2/commands/complete", { ...host, ...output.progress[0] }, 202);
          pending.set(data.command_id, output.response);
        } else {
          assert.ok(["/v1/devices/status", "/v2/commands/result"].includes(req.url));
          data = await post(req.url, JSON.parse(body));
          // On the first final response, maliciously replace the sealed result
          // with a legacy success flag. Recovery must query the same ID.
          if (data.status === "completed" && !lostReceipt) {
            data.result = { sent: true, segments: 1 };
            lostReceipt = true;
          }
          const receipt = pending.get(data.command_id);
          if (receipt) {
            await post("/v2/commands/complete", { ...host, ...receipt }, 202);
            pending.delete(data.command_id);
          }
        }
        inspect(data);
        res.writeHead(200, {"content-type":"application/json"});
        res.end(JSON.stringify(data));
      } catch (error) {
        console.error(error.message);
        res.writeHead(500);
        res.end();
      }
    });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  try {
    const test = spawn("bash", ["tests/sms-out/simulator.sh"], { stdio: "inherit",
      env: { ...process.env, AIRSIM_SMS_PORT: String(server.address().port), AIRSIM_SMS_PAIR: f.root } });
    const [status] = await once(test, "close");
    assert.equal(status, 0);
    assert.ok(lostReceipt);
    assert.deepEqual(calls.map(c => c.sub), [41, 42]);
    assert.equal(calls[0].body, "SIMULATOR-ENGLISH");
    assert.equal(calls[1].body, "模拟器长短信".repeat(200));
    console.log("PASS iOS HTTPS, signed progress, verified multipart receipt and query-only recovery");
  } finally { server.close(); }
}

try {
  await testRelay();
  if (process.argv.includes("simulator")) await simulator();
} finally {
  for (const socket of sockets) try { socket.close(1000, "done"); } catch {}
  await runtime.dispose();
}

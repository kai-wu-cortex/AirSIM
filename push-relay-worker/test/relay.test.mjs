import assert from "node:assert/strict";
import { createHash, generateKeyPairSync, webcrypto } from "node:crypto";
import test from "node:test";
import { validSIMAccountID, simSlots } from "../src/sim-slots.mjs";
const androidSIM = "com.android.phone/com.android.services.telephony.TelephonyConnectionService\nopaque-account-2\nUserHandle{0}";
import worker, {
  bindMediaOwner,
  applyCallLifecycle,
  callControlMetadata,
  CallMediaSession,
  createProviderToken,
  DeviceCommandSession,
  selectMediaTransport,
  validateRegistration,
} from "../src/index.mjs";
import { AgentStatusRegistry } from "../src/status-store.mjs";

globalThis.crypto ??= webcrypto;

class MemoryKV {
  constructor() { this.values = new Map(); }
  async get(key) { return this.values.get(key) ?? null; }
  async put(key, value) { this.values.set(key, value); }
  async delete(key) { this.values.delete(key); }
  async list({ prefix = "", limit = 1000 } = {}) {
    return {
      keys: [...this.values.keys()].filter((key) => key.startsWith(prefix)).sort().slice(0, limit).map((name) => ({ name })),
      list_complete: true,
    };
  }
}

class WriteLimitedKV extends MemoryKV {
  async put() { throw new Error("KV daily write limit reached"); }
}

class ListLimitedKV extends MemoryKV {
  async list() { throw new Error("KV daily list limit reached"); }
}

class CountingKV extends MemoryKV {
  constructor() {
    super();
    this.operations = { get: 0, put: 0, delete: 0, list: 0 };
  }
  async get(key) { this.operations.get += 1; return super.get(key); }
  async put(key, value) { this.operations.put += 1; return super.put(key, value); }
  async delete(key) { this.operations.delete += 1; return super.delete(key); }
  async list(options) { this.operations.list += 1; return super.list(options); }
  resetOperations() { this.operations = { get: 0, put: 0, delete: 0, list: 0 }; }
}

class MemoryDurableStorage {
  constructor() {
    this.values = new Map();
    this.alarmAt = null;
    this.transactions = Promise.resolve();
  }
  transaction(run) {
    const result = this.transactions.then(() => run(this));
    this.transactions = result.catch(() => {});
    return result;
  }
  async get(key) { return this.values.get(key); }
  async put(key, value) { this.values.set(key, value); }
  async delete(key) { this.values.delete(key); }
  async list({ prefix = "" } = {}) {
    return new Map([...this.values].filter(([key]) => key.startsWith(prefix)));
  }
  async setAlarm(value) { this.alarmAt = Number(value); }
  async getAlarm() { return this.alarmAt; }
  async deleteAlarm() { this.alarmAt = null; }
}

class MemoryStatusNamespace {
  constructor() {
    this.storage = new MemoryDurableStorage();
    this.registry = new AgentStatusRegistry({ storage: this.storage });
    this.fetchCount = 0;
  }
  idFromName(name) { return name; }
  get() { return { fetch: (request, options) => {
    this.fetchCount += 1;
    return this.registry.fetch(new Request(request, options));
  } }; }
}

class UnavailableStatusNamespace {
  idFromName(name) { return name; }
  get() { return { fetch: async () => new Response("unavailable", { status: 503 }) }; }
}

test("exhausted DO heartbeat returns retryable capacity error, never false success or KV heartbeat", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  env.STATUS = {
    idFromName: (name) => name,
    get: () => ({ fetch: async () => {
      throw new Error("Exceeded allowed volume of requests in Durable Objects free tier.");
    } }),
  };
  const response = await worker.fetch(post("/v1/events/heartbeat", {
    event: "agent_heartbeat", device_id: registration.device_id,
    device_secret: registration.device_secret, agent_id: "android-test",
    at_ok: true, cellular_state: "registered",
  }), env);
  assert.equal(response.status, 503);
  assert.equal(response.headers.get("Retry-After"), "300");
  assert.equal((await response.json()).error, "relay_capacity_exhausted");
  assert.equal([...env.DEVICES.values.keys()].some((key) => key.startsWith("heartbeat:")), false);
});

class MemoryMediaSocket {
  constructor(role) {
    this.attachment = { role, owner: false, pendingControl: "" };
    this.sent = [];
    this.closed = false;
  }
  deserializeAttachment() { return this.attachment; }
  serializeAttachment(value) { this.attachment = value; }
  send(value) { this.sent.push(value); }
  close() { this.closed = true; }
}

class MemoryMediaState {
  constructor(sockets = []) { this.sockets = sockets; }
  getWebSockets(role) {
    return this.sockets.filter((socket) => !socket.closed && (!role || socket.attachment.role === role));
  }
}

class MemoryCommandState extends MemoryMediaState {
  constructor(sockets = []) {
    super(sockets);
    this.storage = new MemoryDurableStorage();
  }
}

test("self-hosted standby probes require an identified, opted-in socket and preserve command alarms", async () => {
  const agent = new MemoryMediaSocket("agent");
  agent.attachment.agent_id = "a";
  const other = new MemoryMediaSocket("agent");
  other.attachment.agent_id = "b";
  const legacy = new MemoryMediaSocket("agent");
  const state = new MemoryCommandState([agent, other, legacy]);
  const subscribe = JSON.stringify({event:"standby_v1",enabled:true});
  const classic = new DeviceCommandSession(state, {});
  await classic.webSocketMessage(agent, subscribe);
  assert.equal(state.storage.alarmAt, null);
  const session = new DeviceCommandSession(state, {PRIVATE: {}, PRIVATE_ORIGIN:"https://test.example"});
  await session.webSocketMessage(legacy, subscribe);
  await session.webSocketMessage(agent, JSON.stringify({event:"standby_v1",enabled:"true"}));
  assert.equal(state.storage.alarmAt, null);
  const t = Date.now();
  await session.webSocketMessage(agent, subscribe);
  assert.ok(state.storage.alarmAt >= t + 60000 && state.storage.alarmAt <= Date.now() + 60000);
  const first = state.storage.alarmAt;
  await session.webSocketMessage(agent, subscribe);
  assert.equal(state.storage.alarmAt, first);
  await session.scheduleAlarm({status:"pending",expires_at_ms:t+20000});
  assert.ok(state.storage.alarmAt < first, "standby must not delay a command");
  await session.webSocketMessage(other, subscribe);
  assert.ok(state.storage.alarmAt < first);
  await session.alarm();
  assert.equal(agent.sent.length, 0);
  agent.attachment.probe_at_ms = t-1;
  await session.alarm();
  assert.deepEqual(agent.sent.map(JSON.parse), [{event:"heartbeat_probe_v1"}]);
  assert.equal(other.sent.length + legacy.sent.length, 0);
  assert.equal(state.storage.values.size, 0, "probe cannot fabricate a heartbeat or persist a command");
  await session.webSocketMessage(agent, JSON.stringify({event:"standby_v1",enabled:false}));
  other.close();
  await session.alarm();
  assert.equal(state.storage.alarmAt, null, "no recurring probes after resume/disconnect");
  assert.equal(agent.sent.length, 1);
});

test("a failed standby probe releases only the broken lease and never spins the alarm", async () => {
  const failed = new MemoryMediaSocket("agent");
  const healthy = new MemoryMediaSocket("agent");
  const now = Date.now();
  for (const [socket, id] of [[failed, "a"], [healthy, "b"]]) {
    Object.assign(socket.attachment, {agent_id: id, probe_at_ms: now - 1, probe_until_ms: now + 100_000});
  }
  failed.send = () => { throw new Error("socket closed during send"); };
  const state = new MemoryCommandState([failed, healthy]);
  const session = new DeviceCommandSession(state, {PRIVATE: {}, PRIVATE_ORIGIN:"https://test.example"});
  await session.alarm();
  assert.equal(failed.attachment.probe_at_ms, undefined);
  assert.equal(failed.attachment.probe_until_ms, undefined);
  assert.equal(healthy.sent.length, 1);
  assert.ok(state.storage.alarmAt >= now + 60_000);
  healthy.attachment.probe_at_ms = now - 1;
  healthy.attachment.probe_until_ms = now - 1;
  await session.alarm();
  assert.equal(state.storage.alarmAt, null);
  assert.equal(healthy.sent.length, 1, "expired subscriptions cannot be replayed");
});

test("ending a standby lease cannot postpone an imminent command retry", async () => {
  const agent = new MemoryMediaSocket("agent");
  agent.attachment.agent_id = "a";
  const state = new MemoryCommandState([agent]);
  const session = new DeviceCommandSession(state, {PRIVATE: {}, PRIVATE_ORIGIN:"https://test.example"});
  await session.webSocketMessage(agent, JSON.stringify({event:"standby_v1",enabled:true}));
  const due = Date.now() + 100;
  await state.storage.put("command:queued", {status:"pending",expires_at_ms:due+25_000});
  await state.storage.setAlarm(due);
  await session.webSocketMessage(agent, JSON.stringify({event:"standby_v1",enabled:false}));
  assert.equal(state.storage.alarmAt, due);
});

test("an earlier standby probe does not redeliver a fresh answer command", async () => {
  const agent = new MemoryMediaSocket("agent");
  agent.attachment.agent_id = "android-test";
  const state = new MemoryCommandState([agent]);
  const session = new DeviceCommandSession(state, {PRIVATE: {}, PRIVATE_ORIGIN:"https://test.example"});
  await session.webSocketMessage(agent, JSON.stringify({event:"standby_v1",enabled:true}));
  const command = {
    command_id: "ffe5411d-6253-4d0b-aeb8-32f008046d65",
    type: "call_control", action: "answer", target_agent_id: agent.attachment.agent_id,
    expires_at: new Date(Date.now() + 30_000).toISOString(),
    call: { call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9" },
  };
  assert.equal((await session.fetch(post("/enqueue", command))).status, 202);
  const due = state.storage.alarmAt;
  agent.attachment.probe_at_ms = Date.now() - 1;
  await session.alarm();
  assert.deepEqual(agent.sent.map(x => JSON.parse(x).action || JSON.parse(x).event),
    ["answer", "heartbeat_probe_v1"]);
  assert.equal(state.storage.alarmAt, due);
  const record = await state.storage.get("command:" + command.command_id);
  assert.equal(record.retry_count, 0);
  record.retry_due_at_ms = Date.now() - 1;
  await session.alarm();
  assert.equal(record.retry_count, 1);
  assert.equal(JSON.parse(agent.sent.at(-1)).action, "answer");
});

class MemoryCommandNamespace {
  constructor() { this.sessions = new Map(); }
  idFromName(name) { return name; }
  get(id) {
    if (!this.sessions.has(id)) {
      const state = new MemoryCommandState();
      this.sessions.set(id, { state, session: new DeviceCommandSession(state) });
    }
    const value = this.sessions.get(id);
    return { fetch: (request, options) => value.session.fetch(new Request(request, options)) };
  }
  addAgent(deviceID, socket = new MemoryMediaSocket("agent")) {
    this.get(deviceID);
    this.sessions.get(deviceID).state.sockets.push(socket);
    return socket;
  }
  session(deviceID) { this.get(deviceID); return this.sessions.get(deviceID).session; }
}

function testEnvironment() {
  const { privateKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
  return {
    DEVICES: new MemoryKV(),
    APNS_TEAM_ID: "TEAMTEST01",
    APNS_KEY_ID: "KEYTEST001",
    APNS_P8: privateKey.export({ type: "pkcs8", format: "pem" }).toString(),
    ALLOWED_BUNDLE_ID: "com.example.airsim",
    DASHBOARD_TOKEN: "dashboard-test-token-0123456789",
  };
}

function post(path, value) {
  return new Request(`https://push.airsim.example${path}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(value),
  });
}

test("v2 requires explicit command target and advertises routing capability", async () => {
  const env = testEnvironment(); env.COMMANDS = new MemoryCommandNamespace();
  await worker.fetch(post("/v1/devices/register",registration),env);
  const payload={device_id:registration.device_id,device_secret:registration.device_secret,
    command_id:"c87f982a-1750-4f03-9a96-6553e454f522",type:"send_sms",number:"10086",message:"synthetic"};
  assert.equal((await worker.fetch(post("/v2/commands/enqueue",payload),env)).status,400);
  const queued=await worker.fetch(post("/v2/commands/enqueue",{...payload,target_agent_id:"android-A"}),env);
  assert.equal(queued.status,202);
  const bPull=await worker.fetch(post("/v2/commands/pull",{...payload,agent_id:"android-B"}),env);
  assert.deepEqual((await bPull.json()).commands,[]);
  const aPull=await worker.fetch(post("/v2/commands/pull",{...payload,agent_id:"android-A"}),env);
  assert.equal((await aPull.json()).commands.length,1);
  const bad=await worker.fetch(post("/v2/commands/complete",{...payload,agent_id:"android-B",status:"completed"}),env);
  assert.equal(bad.status,403);
  const health=await worker.fetch(new Request("https://relay.example/healthz"),env);
  assert.equal((await health.json()).capabilities.agent_command_routing,1);
});
test("v2 rejects missing Agent identity and never accepts forged internal headers", async () => {
  const env=testEnvironment();env.COMMANDS=new MemoryCommandNamespace();
  await worker.fetch(post("/v1/devices/register",registration),env);
  const request=post("/v2/commands/pull",{device_id:registration.device_id,device_secret:registration.device_secret});
  request.headers.set("x-airsim-agent-id","android-A");
  assert.equal((await worker.fetch(request,env)).status,400);
});
test("v2 call controls stay on original Agent and duplicate dial keeps its media identity", async () => {
  const env=testEnvironment(); env.COMMANDS=new MemoryCommandNamespace();
  await worker.fetch(post("/v1/devices/register",registration),env);
  const auth={device_id:registration.device_id,device_secret:registration.device_secret};
  const dial={...auth,command_id:"c87f982a-1750-4f03-9a96-6553e454f522",type:"dial",number:"10086",target_agent_id:"android-A"};
  const first=await(await worker.fetch(post("/v2/commands/enqueue",dial),env)).json();
  const again=await(await worker.fetch(post("/v2/commands/enqueue",dial),env)).json();
  assert.equal(again.call.call_uuid,first.call.call_uuid);
  assert.equal(first.call.agent_id,"android-A");
  const call=first.call;
  const action={...auth,command_id:"d87f982a-1750-4f03-9a96-6553e454f522",action:"end",call_id:call.call_id,
    call_uuid:call.call_uuid,generation:1,owner:"iphone",trace_id:"synthetic-trace"};
  assert.equal((await worker.fetch(post(`/v2/calls/${call.call_uuid}/actions`,action),env)).status,202);
  const queued=await(await worker.fetch(post("/v2/commands/pull",{...auth,agent_id:"android-A"}),env)).json();
  assert.ok(queued.commands.some(c=>c.action==="end"&&c.target_agent_id==="android-A"));
  const wrongState=await worker.fetch(post("/v2/events/call-state",{...auth,event:"call_state",agent_id:"android-B",call_id:call.call_id,
    call_uuid:call.call_uuid,generation:1,phase:"ended",source:"agent",timestamp:new Date().toISOString()}),env);
  assert.equal(wrongState.status,403);
  assert.equal((await worker.fetch(post("/v2/commands/enqueue",{...dial,type:"dtmf",number:"1",target_agent_id:"android-B",
    call_uuid:call.call_uuid,generation:1,command_id:"e87f982a-1750-4f03-9a96-6553e454f522"}),env)).status,409);
  const toneID="f87f982a-1750-4f03-9a96-6553e454f522";
  assert.equal((await worker.fetch(post("/v2/commands/enqueue",{...dial,type:"dtmf",number:"1",
    call_uuid:call.call_uuid,generation:1,command_id:toneID}),env)).status,202);
  const tones=await(await worker.fetch(post("/v2/commands/pull",{...auth,agent_id:"android-A"}),env)).json();
  const tone=tones.commands.find(c=>c.command_id===toneID);
  assert.equal(tone.call?.call_uuid,call.call_uuid);
  assert.equal(tone.call?.generation,1);
});

const registration = {
  device_id: "iphone-air",
  device_secret: "s".repeat(32),
  voip_token: "a".repeat(64),
  alert_token: "b".repeat(64),
  watch_voip_token: "c".repeat(64),
  watch_bundle_id: "com.example.airsim.watchkitapp",
  live_activity_push_to_start_token: "d".repeat(64),
  bundle_id: "com.example.airsim",
  environment: "sandbox",
  relay_url: "https://push.airsim.example",
};

test("health and registration persist without returning credentials", async () => {
  const env = testEnvironment();
  const health = await worker.fetch(new Request("https://push.airsim.example/healthz"), env);
  assert.equal(health.status, 200);
  assert.equal((await health.json()).version, "0.2.1");
  const response = await worker.fetch(post("/v1/devices/register", registration), env);
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { registered: true });
  const stored = JSON.parse(await env.DEVICES.get("device:iphone-air"));
  assert.equal(stored.device_secret, undefined);
  assert.equal(stored.secret_hash.length, 64);
});

test("device registration remains available when KV daily writes are exhausted", async () => {
  const env = testEnvironment();
  env.DEVICES = new WriteLimitedKV();
  env.STATUS = new MemoryStatusNamespace();

  const response = await worker.fetch(post("/v1/devices/register", registration), env);

  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { registered: true });
  const stored = await env.STATUS.storage.get("device:iphone-air");
  assert.equal(stored.device_secret, undefined);
  assert.equal(stored.secret_hash.length, 64);
  const heartbeat = await worker.fetch(post("/v1/events/heartbeat", {
    event: "agent_heartbeat",
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    agent_version: "0.3.42",
    at_ok: true,
    cellular_state: "registered",
  }), env);
  assert.equal(heartbeat.status, 202);
});

test("incoming call delivery remains available when KV daily writes are exhausted", async () => {
  const env = testEnvironment();
  env.DEVICES = new WriteLimitedKV();
  env.STATUS = new MemoryStatusNamespace();
  assert.equal((await worker.fetch(post("/v1/devices/register", registration), env)).status, 200);
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async () => new Response("", { status: 200 });
  try {
    const now = Date.now();
    const response = await worker.fetch(post("/v1/events/call", {
      event: "incoming_call",
      device_id: registration.device_id,
      device_secret: registration.device_secret,
      call_id: "quota-call",
      call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
      call_secret: "quota-call-secret-0123456789abcdef",
      number: "10010",
      issued_at: new Date(now).toISOString(),
      expires_at: new Date(now + 45_000).toISOString(),
    }), env);
    assert.equal(response.status, 202);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("heartbeat and dashboard use KV without a Durable Object subrequest", async () => {
  const env = testEnvironment();
  env.DEVICES = new CountingKV();
  env.STATUS = new MemoryStatusNamespace();
  assert.equal((await worker.fetch(post("/v1/devices/register", registration), env)).status, 200);
  env.DEVICES.resetOperations();

  assert.equal((await worker.fetch(post("/v1/events/heartbeat", {
    event: "agent_heartbeat",
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    agent_version: "0.3.43",
    at_ok: true,
    cellular_state: "registered",
  }), env)).status, 202);
  const response = await worker.fetch(new Request(
    "https://push.airsim.example/dashboard/api/summary",
    { headers: { authorization: `Bearer ${env.DASHBOARD_TOKEN}` } },
  ), env);

  assert.equal(response.status, 200);
  assert.equal((await response.json()).metrics.online, 1);
});

test("heartbeat authenticates and writes with one durable request", async () => {
  const env = testEnvironment();
  env.STATUS = new MemoryStatusNamespace();
  assert.equal((await worker.fetch(post("/v1/devices/register", registration), env)).status, 200);
  env.STATUS.fetchCount = 0;

  const response = await worker.fetch(post("/v1/events/heartbeat", {
    event: "agent_heartbeat",
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    agent_id: "samsung-standalone",
    agent_kind: "standalone",
    agent_version: "standalone-0.1.0",
    at_ok: true,
    cellular_state: "registered",
  }), env);

  assert.equal(response.status, 202);
  assert.equal(env.STATUS.fetchCount, 1);
  const latest = await env.STATUS.storage.get("heartbeat:iphone-air");
  const agent = await env.STATUS.storage.get("heartbeat:iphone-air:agent:samsung-standalone");
  assert.equal(latest.agent_id, "samsung-standalone");
  assert.deepEqual(agent, latest);
  assert.equal(latest.device_secret, undefined);

  env.STATUS.fetchCount = 0;
  const denied = await worker.fetch(post("/v1/events/heartbeat", {
    event: "agent_heartbeat",
    device_id: registration.device_id,
    device_secret: "wrong-secret",
    agent_id: "attacker",
    at_ok: true,
    cellular_state: "registered",
  }), env);
  assert.equal(denied.status, 401);
  assert.equal(env.STATUS.fetchCount, 1);
  assert.equal(await env.STATUS.storage.get("heartbeat:iphone-air:agent:attacker"), undefined);
});

test("device status authenticates and reads agents with one durable request", async () => {
  const env = testEnvironment();
  env.STATUS = new MemoryStatusNamespace();
  assert.equal((await worker.fetch(post("/v1/devices/register", registration), env)).status, 200);
  assert.equal((await worker.fetch(post("/v1/events/heartbeat", {
    event: "agent_heartbeat", device_id: registration.device_id,
    device_secret: registration.device_secret, agent_id: "samsung-standalone",
    at_ok: true, cellular_state: "registered",
  }), env)).status, 202);
  env.STATUS.fetchCount = 0;

  const response = await worker.fetch(post("/v1/devices/status", {
    device_id: registration.device_id, device_secret: registration.device_secret,
  }), env);
  const status = await response.json();
  assert.equal(response.status, 200);
  assert.equal(env.STATUS.fetchCount, 1);
  assert.equal(status.cloud_online, true);
  assert.equal(status.active_agent_id, "samsung-standalone");
  assert.equal(status.agents.length, 1);

  env.STATUS.fetchCount = 0;
  const denied = await worker.fetch(post("/v1/devices/status", {
    device_id: registration.device_id, device_secret: "wrong-secret",
  }), env);
  assert.equal(denied.status, 401);
  assert.equal(env.STATUS.fetchCount, 0);
});

test("one-request status still reads a pre-roster legacy heartbeat", async () => {
  const env = testEnvironment();
  env.STATUS = new MemoryStatusNamespace();
  assert.equal((await worker.fetch(post("/v1/devices/register", registration), env)).status, 200);
  await env.STATUS.storage.put("heartbeat:iphone-air", {
    received_at_ms: Date.now(), agent_id: "legacy", agent_version: "0.3.42",
    at_ok: true, cellular_state: "registered",
  });
  env.STATUS.fetchCount = 0;

  const response = await worker.fetch(post("/v1/devices/status", {
    device_id: registration.device_id, device_secret: registration.device_secret,
  }), env);
  const status = await response.json();
  assert.equal(response.status, 200);
  assert.equal(env.STATUS.fetchCount, 1);
  assert.equal(status.cloud_online, true);
  assert.equal(status.active_agent_id, "legacy");
  assert.equal(status.agents.length, 1);
});

test("one-request status falls back to a KV heartbeat during registry migration", async () => {
  const env = testEnvironment();
  env.STATUS = new MemoryStatusNamespace();
  assert.equal((await worker.fetch(post("/v1/devices/register", registration), env)).status, 200);
  await env.DEVICES.put("heartbeat:iphone-air:agent:legacy", JSON.stringify({
    received_at_ms: Date.now(), agent_id: "legacy", agent_version: "0.3.41",
    at_ok: true, cellular_state: "registered",
  }));
  env.STATUS.fetchCount = 0;

  const response = await worker.fetch(post("/v1/devices/status", {
    device_id: registration.device_id, device_secret: registration.device_secret,
  }), env);
  const status = await response.json();
  assert.equal(response.status, 200);
  assert.equal(env.STATUS.fetchCount, 1);
  assert.equal(status.cloud_online, true);
  assert.equal(status.active_agent_id, "legacy");
});

test("different devices register and authenticate independently", async () => {
  const env = testEnvironment();
  const second = {
    ...registration,
    device_id: "iphone-second",
    device_secret: "t".repeat(32),
    voip_token: "e".repeat(64),
    alert_token: "f".repeat(64),
  };
  assert.equal((await worker.fetch(post("/v1/devices/register", registration), env)).status, 200);
  assert.equal((await worker.fetch(post("/v1/devices/register", second), env)).status, 200);

  for (const device of [registration, second]) {
    const response = await worker.fetch(post("/v1/events/heartbeat", {
      event: "agent_heartbeat",
      device_id: device.device_id,
      device_secret: device.device_secret,
      agent_version: "0.3.40",
      at_ok: true,
      cellular_state: "registered",
    }), env);
    assert.equal(response.status, 202);
  }
  assert.notEqual(
    (await env.DEVICES.get(`device:${registration.device_id}`)),
    (await env.DEVICES.get(`device:${second.device_id}`)),
  );
});

test("cloud dial and SMS commands are authenticated, device-scoped, and return Agent results", async () => {
  const env = testEnvironment();
  env.COMMANDS = new MemoryCommandNamespace();
  const second = {
    ...registration,
    device_id: "iphone-second",
    device_secret: "t".repeat(32),
    voip_token: "e".repeat(64),
    alert_token: "f".repeat(64),
  };
  await worker.fetch(post("/v1/devices/register", registration), env);
  await worker.fetch(post("/v1/devices/register", second), env);
  const agent = env.COMMANDS.addAgent(registration.device_id);
  const commandID = "2d33c399-1030-4e9a-90ea-bb429e16ac5a";
  const dial = await worker.fetch(post("/v1/commands/enqueue", {
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    command_id: commandID,
    type: "dial",
    number: "+86 186-8867-2253",
  }), env);
  assert.equal(dial.status, 202);
  const accepted = await dial.json();
  assert.equal(accepted.agent_connected, true);
  assert.equal(accepted.call.call_uuid.length, 36);
  assert.match(accepted.call.media_url, /^wss:\/\/push\.airsim\.example\/v1\/calls\//);
  assert.equal(agent.sent.length, 1);
  const delivered = JSON.parse(agent.sent[0]);
  assert.equal(delivered.number, "+8618688672253");
  assert.equal(delivered.call.direction, "outgoing");
  assert.equal(delivered.call.call_secret, accepted.call.call_secret);

  await env.COMMANDS.session(registration.device_id).webSocketMessage(agent, JSON.stringify({
    command_id: commandID,
    status: "completed",
    result: { dialing: true },
  }));
  const completed = await worker.fetch(post("/v1/commands/result", {
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    command_id: commandID,
  }), env);
  assert.equal(completed.status, 200);
  assert.equal((await completed.json()).result.dialing, true);

  const isolated = await worker.fetch(post("/v1/commands/result", {
    device_id: second.device_id,
    device_secret: second.device_secret,
    command_id: commandID,
  }), env);
  assert.equal(isolated.status, 404);
  const forged = await worker.fetch(post("/v1/commands/enqueue", {
    device_id: registration.device_id,
    device_secret: second.device_secret,
    command_id: crypto.randomUUID(),
    type: "send_sms",
    number: "10086",
    message: "测试",
  }), env);
  assert.equal(forged.status, 401);
});

test("Watch dial can request legacy PCM during a WebRTC rollout", async () => {
  const env = testEnvironment();
  env.COMMANDS = new MemoryCommandNamespace();
  env.WEBRTC_TRANSPORT_READY = "true";
  env.WEBRTC_ROLLOUT_PERCENT = "100";
  const capable = {
    ...registration,
    media_transport: "webrtc",
    app_media_capabilities: ["legacy_pcm", "webrtc"],
    agent_media_capabilities: ["legacy_pcm", "webrtc"],
  };
  assert.equal((await worker.fetch(post("/v1/devices/register", capable), env)).status, 200);
  env.COMMANDS.addAgent(registration.device_id);
  const dial = await worker.fetch(post("/v1/commands/enqueue", {
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    command_id: crypto.randomUUID(),
    type: "dial",
    number: "10086",
    media_transport: "legacy_pcm",
  }), env);
  assert.equal(dial.status, 202);
  assert.equal((await dial.json()).call.media_transport, "legacy_pcm");
  const invalid = await worker.fetch(post("/v1/commands/enqueue", {
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    command_id: crypto.randomUUID(),
    type: "dial",
    number: "10086",
    media_transport: "webrtc",
  }), env);
  assert.equal(invalid.status, 400);
});

test("call control is durable, idempotent, and delivered after the Agent reconnects", async () => {
  const env = testEnvironment();
  env.COMMANDS = new MemoryCommandNamespace();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const callUUID = "d9b59660-05bb-4ea8-9aeb-4505b35c93f9";
  const commandID = "9f9dc60b-3a36-4a0a-b87a-63a3ffb27145";
  await env.DEVICES.put(`call:${callUUID}`, JSON.stringify({
    device_id: registration.device_id,
    call_id: "call-9",
    call_uuid: callUUID,
    generation: 7,
    direction: "incoming",
    secret_hash: "unused-by-device-authenticated-control",
    expires_at: new Date(Date.now() + 45_000).toISOString(),
    media_expires_at: new Date(Date.now() + 60_000).toISOString(),
  }));
  const body = {
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    action: "end",
    call_id: "call-9",
    call_uuid: callUUID,
    generation: 7,
    command_id: commandID,
    trace_id: "9f9dc60b",
    owner: "iphone",
  };

  const first = await worker.fetch(post(`/v1/calls/${callUUID}/actions`, body), env);
  assert.equal(first.status, 202);
  assert.deepEqual(await first.json(), {
    accepted: true,
    command_id: commandID,
    status: "pending",
    agent_connected: false,
  });
  const second = await worker.fetch(post(`/v1/calls/${callUUID}/actions`, body), env);
  assert.equal(second.status, 202);
  assert.equal((await second.json()).duplicate, true);
  const collision = await worker.fetch(post(`/v1/calls/${callUUID}/actions`, {
    ...body,
    action: "reject",
  }), env);
  assert.equal(collision.status, 409);
  const state = env.COMMANDS.sessions.get(registration.device_id).state;
  assert.equal((await state.storage.list({ prefix: "command:" })).size, 1);
  assert.ok((await state.storage.getAlarm()) > Date.now());

  const agent = env.COMMANDS.addAgent(registration.device_id);
  await env.COMMANDS.session(registration.device_id).flushPending(agent);
  assert.equal(agent.sent.length, 1);
  const delivered = JSON.parse(agent.sent[0]);
  assert.equal(delivered.type, "call_control");
  assert.equal(delivered.action, "end");
  assert.equal(delivered.call.call_uuid, callUUID);
  assert.equal(delivered.call.generation, 7);

  await env.COMMANDS.session(registration.device_id).webSocketMessage(agent, JSON.stringify({
    command_id: commandID,
    status: "completed",
    result: { ended: true, modem_confirmed: true, clcc_attempts: 2 },
  }));
  const result = await worker.fetch(new Request(
    `https://push.airsim.example/v1/calls/${callUUID}/actions/${commandID}`,
    {
      headers: {
        authorization: `Bearer ${registration.device_secret}`,
        "x-airsim-device-id": registration.device_id,
      },
    },
  ), env);
  assert.equal(result.status, 200);
  const completed = await result.json();
  assert.equal(completed.status, "completed");
  assert.equal(completed.result.modem_confirmed, true);
  assert.equal(completed.result.clcc_attempts, 2);

  const completedDuplicate = await worker.fetch(post(`/v1/calls/${callUUID}/actions`, body), env);
  assert.equal(completedDuplicate.status, 202);
  assert.deepEqual(await completedDuplicate.json(), {
    accepted: true,
    command_id: commandID,
    status: "completed",
    agent_connected: true,
    duplicate: true,
    result: { ended: true, modem_confirmed: true, clcc_attempts: 2 },
  });
});

test("call control rejects stale generations and cross-device reads", async () => {
  const env = testEnvironment();
  env.COMMANDS = new MemoryCommandNamespace();
  const secondDevice = {
    ...registration,
    device_id: "iphone-second",
    device_secret: "t".repeat(32),
    voip_token: "e".repeat(64),
  };
  await worker.fetch(post("/v1/devices/register", registration), env);
  await worker.fetch(post("/v1/devices/register", secondDevice), env);
  const callUUID = "d9b59660-05bb-4ea8-9aeb-4505b35c93f9";
  const commandID = "9f9dc60b-3a36-4a0a-b87a-63a3ffb27145";
  await env.DEVICES.put(`call:${callUUID}`, JSON.stringify({
    device_id: registration.device_id,
    call_id: "call-9",
    call_uuid: callUUID,
    generation: 3,
    direction: "incoming",
    expires_at: new Date(Date.now() + 45_000).toISOString(),
    media_expires_at: new Date(Date.now() + 60_000).toISOString(),
  }));
  const stale = await worker.fetch(post(`/v1/calls/${callUUID}/actions`, {
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    action: "end",
    call_id: "call-9",
    call_uuid: callUUID,
    generation: 2,
    command_id: commandID,
    trace_id: "trace-stale",
    owner: "iphone",
  }), env);
  assert.equal(stale.status, 409);

  const crossDevice = await worker.fetch(new Request(
    `https://push.airsim.example/v1/calls/${callUUID}/actions/${commandID}`,
    {
      headers: {
        authorization: `Bearer ${secondDevice.device_secret}`,
        "x-airsim-device-id": secondDevice.device_id,
      },
    },
  ), env);
  assert.equal(crossDevice.status, 403);
});

test("call control alarm backs off and expires an unconfirmed command without an Agent", async () => {
  const state = new MemoryCommandState();
  const storage = state.storage;
  const session = new DeviceCommandSession(state, {});
  const commandID = "9f9dc60b-3a36-4a0a-b87a-63a3ffb27145";
  const command = {
    command_id: commandID,
    type: "call_control",
    action: "end",
    expires_at: new Date(Date.now() + 30_000).toISOString(),
    call: { call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9" },
  };
  const accepted = await session.fetch(post("/enqueue", command));
  assert.equal(accepted.status, 202);
  const key = `command:${commandID}`;
  let stored = await storage.get(key);
  const firstAlarm = await storage.getAlarm();
  assert.ok(firstAlarm >= Date.now());
  assert.ok(firstAlarm <= Date.now() + 1_100);

  await session.alarm();
  stored = await storage.get(key);
  assert.equal(stored.retry_count, 1);
  const secondAlarm = await storage.getAlarm();
  assert.ok(secondAlarm >= Date.now() + 1_900);
  assert.ok(secondAlarm <= Date.now() + 2_100);

  stored.expires_at_ms = Date.now() - 1;
  await storage.put(key, stored);

  await session.alarm();

  const expired = await storage.get(key);
  assert.equal(expired.status, "expired");
  assert.match(expired.error, /过期/);
  assert.equal(await storage.getAlarm(), null);
});

test("unconfirmed hangup creates exactly one rescue command after eight seconds", async () => {
  const state = new MemoryCommandState();
  const session = new DeviceCommandSession(state, {});
  const parentID = "9f9dc60b-3a36-4a0a-b87a-63a3ffb27145";
  const callUUID = "d9b59660-05bb-4ea8-9aeb-4505b35c93f9";
  await session.fetch(post("/enqueue", {
    command_id: parentID,
    type: "call_control",
    action: "end",
    owner: "iphone",
    trace_id: "trace-rescue",
    issued_at: new Date().toISOString(),
    expires_at: new Date(Date.now() + 30_000).toISOString(),
    call: { call_id: "call-9", call_uuid: callUUID, generation: 7, direction: "incoming" },
  }));
  const parentKey = `command:${parentID}`;
  const parent = await state.storage.get(parentKey);
  parent.rescue_due_at_ms = Date.now() - 1;
  await state.storage.put(parentKey, parent);

  await session.alarm();
  await session.alarm();

  const records = await state.storage.list({ prefix: "command:" });
  const rescues = [...records.values()].filter((record) =>
    record.command?.action === "rescue_hangup");
  assert.equal(rescues.length, 1);
  assert.equal(rescues[0].command.parent_command_id, parentID);
  assert.equal(rescues[0].command.call.call_uuid, callUUID);
  assert.equal(rescues[0].command.call.generation, 7);
  const updatedParent = await state.storage.get(parentKey);
  assert.equal(updatedParent.rescue_command_id, rescues[0].command.command_id);

  const duplicate = await session.fetch(post("/enqueue", parent.command));
  const duplicateReceipt = await duplicate.json();
  assert.equal(duplicateReceipt.rescue_command_id, rescues[0].command.command_id);
});

test("heartbeat pull completes a rescue and propagates its modem result to the parent", async () => {
  const env = testEnvironment();
  env.COMMANDS = new MemoryCommandNamespace();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const parentID = "9f9dc60b-3a36-4a0a-b87a-63a3ffb27145";
  const callUUID = "d9b59660-05bb-4ea8-9aeb-4505b35c93f9";
  const session = env.COMMANDS.session(registration.device_id);
  await session.fetch(post("/enqueue", {
    command_id: parentID,
    type: "call_control",
    action: "end",
    owner: "iphone",
    trace_id: "trace-rescue",
    issued_at: new Date().toISOString(),
    expires_at: new Date(Date.now() + 30_000).toISOString(),
    call: { call_id: "call-9", call_uuid: callUUID, generation: 7, direction: "incoming" },
  }));
  const parentKey = `command:${parentID}`;
  const parent = await env.COMMANDS.sessions.get(registration.device_id).state.storage.get(parentKey);
  parent.rescue_due_at_ms = Date.now() - 1;
  await env.COMMANDS.sessions.get(registration.device_id).state.storage.put(parentKey, parent);
  await session.alarm();

  const pulled = await worker.fetch(post("/v1/commands/pull", {
    device_id: registration.device_id,
    device_secret: registration.device_secret,
  }), env);
  assert.equal(pulled.status, 200);
  const batch = await pulled.json();
  const rescue = batch.commands.find((command) => command.action === "rescue_hangup");
  assert.ok(rescue);
  assert.equal(rescue.parent_command_id, parentID);

  const completed = await worker.fetch(post("/v1/commands/complete", {
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    command_id: rescue.command_id,
    status: "completed",
    result: { ended: true, modem_confirmed: true, clcc_attempts: 1 },
  }), env);
  assert.equal(completed.status, 202);

  const parentResult = await session.fetch(new Request(
    `https://commands.internal/result/${parentID}?call_uuid=${callUUID}`,
  ));
  const parentReceipt = await parentResult.json();
  assert.equal(parentReceipt.status, "completed");
  assert.equal(parentReceipt.result.modem_confirmed, true);
  assert.equal(parentReceipt.rescue_command_id, rescue.command_id);
});

test("dashboard is public as a shell but protects and sanitizes operational data", async () => {
  const env = testEnvironment();
  const page = await worker.fetch(new Request("https://push.airsim.example/dashboard"), env);
  assert.equal(page.status, 200);
  assert.match(page.headers.get("content-security-policy"), /frame-ancestors 'none'/);
  assert.match(await page.text(), /通信中继/);

  const denied = await worker.fetch(new Request("https://push.airsim.example/dashboard/api/summary"), env);
  assert.equal(denied.status, 401);

  await worker.fetch(post("/v1/devices/register", registration), env);
  await env.DEVICES.put(`heartbeat:${registration.device_id}`, JSON.stringify({
    received_at_ms: Date.now(), agent_version: "0.3.38", at_ok: true,
    cellular_state: "registered", ecm_carrier: "1", signal_dbm: -73,
  }));
  const response = await worker.fetch(new Request(
    "https://push.airsim.example/dashboard/api/summary",
    { headers: { authorization: `Bearer ${env.DASHBOARD_TOKEN}` } },
  ), env);
  assert.equal(response.status, 200);
  const summary = await response.json();
  assert.equal(summary.metrics.devices, 1);
  assert.equal(summary.metrics.online, 1);
  assert.equal(summary.devices[0].environment, "sandbox");
  assert.equal(summary.devices[0].push.iphone, true);
  assert.notEqual(summary.devices[0].id, registration.device_id);
  const serialized = JSON.stringify(summary);
  for (const secret of [registration.device_secret, registration.voip_token, registration.alert_token]) {
    assert.equal(serialized.includes(secret), false);
  }
});

test("dashboard API reports missing server-side authentication configuration", async () => {
  const env = { ...testEnvironment(), DASHBOARD_TOKEN: "" };
  const response = await worker.fetch(new Request(
    "https://push.airsim.example/dashboard/api/summary",
    { headers: { authorization: "Bearer anything" } },
  ), env);
  assert.equal(response.status, 503);
});

test("dashboard falls back to KV mirrors when status registry is unavailable", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  await env.DEVICES.put(`heartbeat:${registration.device_id}`, JSON.stringify({
    received_at_ms: Date.now(), agent_version: "0.3.43", at_ok: true,
    cellular_state: "registered", ecm_carrier: "1", signal_dbm: -71,
  }));
  env.STATUS = new UnavailableStatusNamespace();

  const response = await worker.fetch(new Request(
    "https://push.airsim.example/dashboard/api/summary",
    { headers: { authorization: `Bearer ${env.DASHBOARD_TOKEN}` } },
  ), env);

  assert.equal(response.status, 200);
  const summary = await response.json();
  assert.equal(summary.service.version, "0.2.1");
  assert.equal(summary.metrics.devices, 1);
  assert.equal(summary.metrics.online, 1);
  assert.equal(summary.devices[0].agent_version, "0.3.43");
});

test("dashboard remains available when KV list quota is exhausted", async () => {
  const env = testEnvironment();
  env.DEVICES = new ListLimitedKV();
  env.STATUS = new MemoryStatusNamespace();
  assert.equal((await worker.fetch(post("/v1/devices/register", registration), env)).status, 200);
  assert.equal((await worker.fetch(post("/v1/events/heartbeat", {
    event: "agent_heartbeat",
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    agent_version: "0.3.43",
    at_ok: true,
    cellular_state: "registered",
  }), env)).status, 202);

  const response = await worker.fetch(new Request(
    "https://push.airsim.example/dashboard/api/summary",
    { headers: { authorization: `Bearer ${env.DASHBOARD_TOKEN}` } },
  ), env);

  assert.equal(response.status, 200);
  const summary = await response.json();
  assert.equal(summary.metrics.devices, 1);
  assert.equal(summary.metrics.online, 1);
  assert.equal(summary.events[0].type, "registration");
});

test("dashboard virtual call selects an opaque device and never stores TTS content", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const summaryResponse = await worker.fetch(new Request(
    "https://push.airsim.example/dashboard/api/summary",
    { headers: { authorization: `Bearer ${env.DASHBOARD_TOKEN}` } },
  ), env);
  const summary = await summaryResponse.json();
  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    captured.push({ url, options, payload: JSON.parse(options.body) });
    return new Response("", { status: 200 });
  };
  try {
    const response = await worker.fetch(new Request(
      "https://push.airsim.example/dashboard/api/virtual-call",
      {
        method: "POST",
        headers: {
          authorization: `Bearer ${env.DASHBOARD_TOKEN}`,
          "content-type": "application/json",
        },
        body: JSON.stringify({
          device_id: summary.devices[0].control_id,
          title: "Vibe Coding",
          content: "内容已完成，请查看这条消息。",
        }),
      },
    ), env);
    assert.equal(response.status, 202);
    assert.equal((await response.json()).sent, true);
  } finally {
    globalThis.fetch = originalFetch;
  }
  assert.equal(captured.length, 1);
  assert.equal(captured[0].options.headers["apns-push-type"], "voip");
  assert.equal(captured[0].payload.virtual_call, true);
  assert.equal(captured[0].payload.caller_name, "Vibe Coding");
  assert.equal(captured[0].payload.tts_text, "内容已完成，请查看这条消息。");
  assert.equal(JSON.stringify([...env.DEVICES.values.values()]).includes("内容已完成"), false);
});

test("dashboard virtual call requires auth, validates fields, and rate limits a device", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const summary = await (await worker.fetch(new Request(
    "https://push.airsim.example/dashboard/api/summary",
    { headers: { authorization: `Bearer ${env.DASHBOARD_TOKEN}` } },
  ), env)).json();
  const request = (headers, content = "测试播报") => new Request(
    "https://push.airsim.example/dashboard/api/virtual-call",
    { method: "POST", headers, body: JSON.stringify({ device_id: summary.devices[0].control_id, title: "测试来电", content }) },
  );
  assert.equal((await worker.fetch(request({}), env)).status, 401);
  assert.equal((await worker.fetch(request({ authorization: `Bearer ${env.DASHBOARD_TOKEN}` }, ""), env)).status, 400);
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async () => new Response("", { status: 200 });
  try {
    assert.equal((await worker.fetch(request({ authorization: `Bearer ${env.DASHBOARD_TOKEN}` }), env)).status, 202);
    assert.equal((await worker.fetch(request({ authorization: `Bearer ${env.DASHBOARD_TOKEN}` }), env)).status, 429);
  } finally { globalThis.fetch = originalFetch; }
});

test("relay sends VoIP and SMS on distinct APNs topics without a second iPhone ringing alert", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    captured.push({ url, options, payload: JSON.parse(options.body) });
    return new Response("", { status: 200 });
  };
  try {
    const now = new Date();
    const call = await worker.fetch(post("/v1/events/call", {
      event: "incoming_call", device_id: registration.device_id,
      device_secret: registration.device_secret, call_id: "call-1",
      call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
      call_secret: "watch-call-secret-0123456789abcdef",
      number: "10010", issued_at: now.toISOString(),
      expires_at: new Date(now.getTime() + 45_000).toISOString(),
    }), env);
    assert.equal(call.status, 202);
    const sms = await worker.fetch(post("/v1/events/sms", {
      event: "incoming_sms", device_id: registration.device_id,
      device_secret: registration.device_secret, delivery_id: "sms-1", agent_id: "android-test",
      sender: "10010", content: "余额提醒", sim_slot: "SIM 2", timestamp: now.toISOString(),
    }), env);
    assert.equal(sms.status, 202);
  } finally {
    globalThis.fetch = originalFetch;
  }
  assert.equal(captured.length, 4);
  assert.equal(captured[0].options.headers["apns-push-type"], "voip");
  assert.equal(captured[0].options.headers["apns-topic"], "com.example.airsim.voip");
  assert.equal(captured[0].options.headers["apns-collapse-id"], "d9b59660-05bb-4ea8-9aeb-4505b35c93f9");
  assert.equal(captured[0].payload.call_secret, "watch-call-secret-0123456789abcdef");
  assert.equal(captured[0].payload.media_url, "wss://push.airsim.example/v1/calls/d9b59660-05bb-4ea8-9aeb-4505b35c93f9/connect");
  assert.equal(captured[1].options.headers["apns-push-type"], "voip");
  assert.equal(captured[1].options.headers["apns-topic"], "com.example.airsim.watchkitapp.voip");
  assert.equal(captured[1].options.headers["apns-collapse-id"], "d9b59660-05bb-4ea8-9aeb-4505b35c93f9");
  assert.equal(captured[1].payload.event, "incoming_call");
  assert.equal(captured[1].payload.call_secret, "watch-call-secret-0123456789abcdef");
  assert.equal(captured[2].options.headers["apns-push-type"], "liveactivity");
  assert.equal(captured[2].options.headers["apns-topic"], "com.example.airsim.push-type.liveactivity");
  assert.equal(captured[2].payload.aps.event, "start");
  assert.equal(captured[2].payload.aps["input-push-token"], 1);
  assert.equal(captured[2].payload.aps["attributes-type"], "AirSIMCallActivityAttributes");
  assert.equal(captured[2].payload.aps["content-state"].callID, "call-1");
  assert.equal(captured[3].options.headers["apns-push-type"], "alert");
  assert.equal(captured[3].options.headers["apns-topic"], "com.example.airsim");
  assert.equal(captured[3].payload.aps.alert.body, "余额提醒");
  assert.equal(captured[3].payload.aps["mutable-content"], 1, "plaintext SMS also runs duplicate reconciliation in the extension");
  assert.equal(captured[3].payload.aps.alert.subtitle, "接收于 SIM 2");
  assert.equal(captured[3].payload.sim_slot, "SIM 2");
  assert.equal(captured[3].payload.agent_id, "android-test");

  const storedCall = JSON.parse(await env.DEVICES.get("call:d9b59660-05bb-4ea8-9aeb-4505b35c93f9"));
  assert.equal(storedCall.device_id, registration.device_id);
  assert.equal(storedCall.call_id, "call-1");
  assert.equal(storedCall.secret_hash.length, 64);
  assert.equal(storedCall.call_secret, undefined);
});

test("new calls are not blocked by another Agent or an orphaned prior call", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const originalFetch = globalThis.fetch;
  const delivered = [];
  globalThis.fetch = async (_url, options) => {
    if (options.headers["apns-push-type"] === "voip") delivered.push(JSON.parse(options.body));
    return new Response("", { status: 200 });
  };
  const makeCall = (suffix, agent) => ({
    event: "incoming_call", device_id: registration.device_id, device_secret: registration.device_secret,
    agent_id: agent, call_id: `call-${suffix}`,
    call_uuid: `d9b59660-05bb-4ea8-9aeb-4505b35c93f${suffix}`,
    call_secret: "test-call-secret-0123456789abcdef", generation: 1,
    issued_at: new Date().toISOString(), expires_at: new Date(Date.now() + 45_000).toISOString(),
  });
  try {
    // Pre-deployment state must not poison all new UUIDs until its five-hour TTL.
    await env.DEVICES.put(`call-lifecycle:${registration.device_id}`, JSON.stringify({
      ...makeCall("0", "old-agent"), phase: "active", timestamp: new Date().toISOString(),
    }));
    const a = makeCall("1", "samsung"), b = makeCall("2", "mu300"), c = makeCall("3", "samsung");
    for (const call of [a, b, c]) {
      const result = await worker.fetch(post("/v2/events/call", call), env);
      assert.equal(result.status, 202, JSON.stringify(await result.json()));
    }
    const end = await worker.fetch(post("/v2/events/call-state", {
      ...a, event: "call_state", phase: "ended", source: "agent", timestamp: new Date().toISOString(),
    }), env);
    assert.equal(end.status, 202);
    // Ended-call replay remains forbidden; do not achieve recovery by disabling validation.
    assert.equal((await worker.fetch(post("/v2/events/call", a), env)).status, 409);
    assert.equal((await worker.fetch(post("/v2/events/call", b), env)).status, 202);
    assert.equal((await worker.fetch(post("/v2/events/call-state", {
      ...b, agent_id: "samsung", event: "call_state", phase: "ended", source: "agent",
      timestamp: new Date().toISOString(),
    }), env)).status, 403);
    assert.ok(delivered.length >= 3);
    const legacy = makeCall("4", "legacy-agent");
    await env.DEVICES.put(`call-lifecycle:${registration.device_id}`, JSON.stringify({
      call_id: legacy.call_id, call_uuid: legacy.call_uuid, generation: 1,
      phase: "ended", timestamp: new Date().toISOString(),
    }));
    assert.equal((await worker.fetch(post("/v1/events/call", legacy), env)).status, 409);
  } finally { globalThis.fetch = originalFetch; }
});

test("incoming call retries deduplicate VoIP and Watch alert by call UUID", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    captured.push({ url, options });
    return new Response("", { status: 200 });
  };
  try {
    const now = new Date();
    const payload = {
      event: "incoming_call", device_id: registration.device_id,
      device_secret: registration.device_secret, call_id: "call-dedupe",
      call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
      call_secret: "watch-call-secret-0123456789abcdef",
      number: "10086", issued_at: now.toISOString(),
      expires_at: new Date(now.getTime() + 45_000).toISOString(),
    };
    const first = await worker.fetch(post("/v1/events/call", payload), env);
    const second = await worker.fetch(post("/v1/events/call", payload), env);
    assert.equal(first.status, 202);
    assert.equal(second.status, 202);
    assert.deepEqual(await second.json(), { duplicate: true });
  } finally {
    globalThis.fetch = originalFetch;
  }
  assert.equal(captured.length, 3);
});

test("registered ActivityKit update token is preferred over push-to-start and owner updates it", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const registered = await worker.fetch(post("/v1/live-activities/register", {
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    activity_id: "activity-1",
    call_id: "",
    update_token: "e".repeat(64),
  }), env);
  assert.equal(registered.status, 200);

  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    captured.push({ url, options, payload: JSON.parse(options.body) });
    return new Response("", { status: 200 });
  };
  try {
    const now = new Date();
    await worker.fetch(post("/v1/events/call", {
      event: "incoming_call", device_id: registration.device_id,
      device_secret: registration.device_secret, call_id: "call-live",
      call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
      number: "10010", issued_at: now.toISOString(),
      expires_at: new Date(now.getTime() + 45_000).toISOString(),
    }), env);
    await worker.fetch(post("/v1/events/call-owner", {
      event: "call_owner", device_id: registration.device_id,
      device_secret: registration.device_secret, call_id: "call-live",
      call_uuid: "d9b59660-05bb-4ea8-9aEB-4505b35c93f9",
      owner: "iphone", phase: "active",
    }), env);
  } finally {
    globalThis.fetch = originalFetch;
  }
  const live = captured.filter(item => item.options.headers["apns-push-type"] === "liveactivity");
  assert.equal(live.length, 2);
  assert.match(live[0].url, /e{64}$/);
  assert.equal(live[0].payload.aps.event, "update");
  assert.equal(live[0].payload.aps["content-state"].phase, "incoming");
  assert.equal(live[1].payload.aps["content-state"].phase, "active");
});

test("watch token requires the signed companion bundle id", () => {
  assert.equal(
    validateRegistration({ ...registration, watch_bundle_id: "com.attacker.watch" }, "com.example.airsim"),
    "watch bundle id is not allowed",
  );
  assert.equal(
    validateRegistration({ ...registration, watch_bundle_id: "" }, "com.example.airsim"),
    "watch bundle id is not allowed",
  );
});

test("Watch-only VoIP registration can receive a native Watch call", async () => {
  const env = testEnvironment();
  const watchOnly = { ...registration, voip_token: "", alert_token: "", live_activity_push_to_start_token: "" };
  assert.equal((await worker.fetch(post("/v1/devices/register", watchOnly), env)).status, 200);
  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    captured.push({ url, options });
    return new Response("", { status: 200 });
  };
  try {
    const now = new Date();
    const response = await worker.fetch(post("/v1/events/call", {
      event: "incoming_call", device_id: registration.device_id,
      device_secret: registration.device_secret, call_id: "watch-only-call",
      call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
      call_secret: "watch-call-secret-0123456789abcdef",
      expires_at: new Date(now.getTime() + 45_000).toISOString(),
    }), env);
    assert.equal(response.status, 202);
  } finally {
    globalThis.fetch = originalFetch;
  }
  assert.equal(captured.length, 1);
  assert.equal(captured[0].options.headers["apns-topic"], "com.example.airsim.watchkitapp.voip");
});

test("Watch answer sends a background ownership event to iPhone CallKit", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    captured.push({ url, options, payload: JSON.parse(options.body) });
    return new Response("", { status: 200 });
  };
  try {
    const response = await worker.fetch(post("/v1/events/call-owner", {
      event: "call_owner", device_id: registration.device_id,
      device_secret: registration.device_secret, call_id: "watch-call",
      call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
      owner: "watch", phase: "active",
    }), env);
    assert.equal(response.status, 202);
  } finally {
    globalThis.fetch = originalFetch;
  }
  assert.equal(captured.length, 1);
  assert.equal(captured[0].options.headers["apns-push-type"], "background");
  assert.equal(captured[0].options.headers["apns-priority"], "5");
  assert.equal(captured[0].payload.event, "call_owner");
  assert.equal(captured[0].payload.owner, "watch");
});

test("Android local answer sends a background ownership event to iPhone CallKit", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    captured.push({ url, options, payload: JSON.parse(options.body) });
    return new Response("", { status: 200 });
  };
  try {
    const response = await worker.fetch(post("/v1/events/call-owner", {
      event: "call_owner", device_id: registration.device_id,
      device_secret: registration.device_secret, call_id: "android-call",
      call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
      owner: "android", phase: "active", generation: 3,
    }), env);
    assert.equal(response.status, 202);
  } finally {
    globalThis.fetch = originalFetch;
  }
  assert.equal(captured.length, 1);
  assert.equal(captured[0].options.headers["apns-push-type"], "background");
  assert.equal(captured[0].payload.owner, "android");
  assert.equal(captured[0].payload.phase, "active");
  assert.equal(captured[0].payload.generation, 3);
});

test("legacy Agent call remains available on iPhone while Watch media is skipped", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    captured.push({ url, options });
    return new Response("", { status: 200 });
  };
  try {
    const now = new Date();
    const response = await worker.fetch(post("/v1/events/call", {
      event: "incoming_call", device_id: registration.device_id,
      device_secret: registration.device_secret, call_id: "legacy-call",
      call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
      expires_at: new Date(now.getTime() + 45_000).toISOString(),
    }), env);
    assert.equal(response.status, 202);
  } finally {
    globalThis.fetch = originalFetch;
  }
  assert.equal(captured.length, 2);
  assert.equal(captured[0].options.headers["apns-topic"], "com.example.airsim.voip");
  assert.equal(captured[1].options.headers["apns-push-type"], "liveactivity");
});

test("call websocket authenticates the per-call secret before reaching its durable object", async () => {
  const env = testEnvironment();
  const callUUID = "d9b59660-05bb-4ea8-9aeb-4505b35c93f9";
  const secret = "watch-call-secret-0123456789abcdef";
  await env.DEVICES.put(`call:${callUUID}`, JSON.stringify({
    device_id: registration.device_id,
    call_id: "call-media",
    secret_hash: createHash("sha256").update(secret).digest("hex"),
    expires_at: new Date(Date.now() - 10_000).toISOString(),
    media_expires_at: new Date(Date.now() + 60_000).toISOString(),
  }));
  const forwarded = [];
  env.MEDIA = {
    idFromName(name) { return name; },
    get(id) {
      return {
        async fetch(request) {
          forwarded.push({ id, role: request.headers.get("x-airsim-role") });
          return new Response("forwarded", { status: 200 });
        },
      };
    },
  };

  const connect = (role, token) => worker.fetch(new Request(
    `https://push.airsim.example/v1/calls/${callUUID}/connect?role=${role}&token=${token}`,
    { headers: { upgrade: "websocket" } },
  ), env);

  assert.equal((await connect("watch", "wrong-secret-value-0123456789")).status, 401);
  assert.equal((await connect("attacker", secret)).status, 400);
  assert.equal((await connect("watch", secret)).status, 200);
  assert.equal((await connect("iphone", secret)).status, 200);
  assert.deepEqual(forwarded, [
    { id: callUUID, role: "watch" },
    { id: callUUID, role: "iphone" },
  ]);
});

test("relay binds the authenticated client role into call control", () => {
  assert.equal(
    bindMediaOwner('{"action":"answer","call_id":"call-9"}', "iphone"),
    '{"action":"answer","call_id":"call-9","owner":"iphone"}',
  );
  assert.equal(bindMediaOwner(new Uint8Array([1, 2]), "iphone") instanceof Uint8Array, true);
});

test("relay preserves call control trace identity in receipts", () => {
  const message = bindMediaOwner(JSON.stringify({
    action: "end",
    call_id: "call-9",
    call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
    generation: 7,
    command_id: "9f9dc60b-3a36-4a0a-b87a-63a3ffb27145",
    trace_id: "9f9dc60b",
  }), "iphone");
  assert.deepEqual(callControlMetadata(message), {
    action: "end",
    call_id: "call-9",
    call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
    generation: 7,
    command_id: "9f9dc60b-3a36-4a0a-b87a-63a3ffb27145",
    trace_id: "9f9dc60b",
  });
});

test("relay queues answer until the Agent media socket connects", () => {
  const iphone = new MemoryMediaSocket("iphone");
  const state = new MemoryMediaState([iphone]);
  const session = new CallMediaSession(state, {});

  session.webSocketMessage(iphone, JSON.stringify({
    action: "answer", call_id: "call-9",
    call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9", generation: 2,
    command_id: "9f9dc60b-3a36-4a0a-b87a-63a3ffb27145", trace_id: "9f9dc60b",
  }));

  assert.equal(iphone.attachment.owner, true);
  assert.match(iphone.attachment.pendingControl, /"action":"answer"/);
  assert.match(iphone.attachment.pendingControl, /"owner":"iphone"/);
  assert.ok(iphone.sent.some((message) => message.includes("action_queued")));
  assert.ok(iphone.sent.some((message) => message.includes("9f9dc60b-3a36-4a0a-b87a-63a3ffb27145")));

  const agent = new MemoryMediaSocket("agent");
  state.sockets.push(agent);
  session.flushPendingControls(agent);

  assert.equal(agent.sent.length, 1);
  assert.match(agent.sent[0], /"action":"answer"/);
  assert.equal(iphone.attachment.pendingControl, "");
  assert.ok(iphone.sent.some((message) => message.includes("action_forwarded")));
});

test("relay forwards binary PCM in both directions only to the claimed iPhone", () => {
  const agent = new MemoryMediaSocket("agent");
  const iphone = new MemoryMediaSocket("iphone");
  const watch = new MemoryMediaSocket("watch");
  const state = new MemoryMediaState([agent, iphone, watch]);
  const session = new CallMediaSession(state, {});

  session.webSocketMessage(iphone, JSON.stringify({ action: "answer", call_id: "call-9" }));
  agent.sent = [];
  iphone.sent = [];
  watch.sent = [];

  const uplink = new Uint8Array([1, 2, 3, 4]);
  const downlink = new Uint8Array([5, 6, 7, 8]);
  session.webSocketMessage(iphone, uplink);
  session.webSocketMessage(agent, downlink);

  assert.deepEqual(agent.sent, [uplink]);
  assert.deepEqual(iphone.sent, [downlink]);
  assert.deepEqual(watch.sent, []);
});

const replayCall = {
  call_id: "reconnect", call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9", generation: 3,
};
const replayAnswer = JSON.stringify({
  ...replayCall, action: "answer", command_id: "9f9dc60b-3a36-4a0a-b87a-63a3ffb27145",
  trace_id: "9f9dc60b", early_media_version: 1, audio_buffer_version: 1,
  audio_buffer_mode: "automatic", audio_buffer_ms: 80,
});

function mediaFixture(t, roles = ["agent", "iphone"]) {
  const sockets = {};
  for (const role of roles) {
    sockets[role] = new MemoryMediaSocket(role);
    sockets[role].attachment.callUUID = replayCall.call_uuid;
    sockets[role].attachment.callID = replayCall.call_id;
    sockets[role].attachment.generation = replayCall.generation;
  }
  const state = new MemoryMediaState(Object.values(sockets));
  const session = new CallMediaSession(state, {});
  const logs = [];
  t.mock.method(console, "log", value => logs.push(JSON.parse(value)));
  return { ...sockets, state, session, logs, stats: () => logs.filter(l => l.event === "call_media_stats") };
}

test("media stats identify missing uplink after ACTIVE, then count recovery without logging audio or IDs", t => {
  const { agent, iphone, session, logs, stats } = mediaFixture(t);
  let now = 1000;
  t.mock.method(Date, "now", () => now);
  const sensitive = "private-control-value";
  const answer = JSON.stringify({ ...JSON.parse(replayAnswer), call_id: sensitive, trace_id: sensitive });
  session.webSocketMessage(iphone, answer);
  session.webSocketMessage(agent, JSON.stringify({ status: "active", ...replayCall }));
  // One header and one 320-byte payload. Exercise nonzero Buffer offsets too.
  const packet = new Uint8Array(350).subarray(10);
  packet.set([65, 83, 80, 77, 1, 0, 0, 20]);
  packet.set(new TextEncoder().encode("audio-private"), 20);
  for (let i = 0; i < 249; ++i) {
    now += 20;
    session.webSocketMessage(agent, packet);
  }
  assert.equal(stats().length, 0);
  now += 20;
  session.webSocketMessage(agent, packet);
  const [report] = stats();
  assert.equal(report.elapsed_ms, 5000);
  assert.equal(report.carrier_phase, "active");
  assert.equal(report.uplink_observation, "no_ingress");
  assert.equal(report.owner, "iphone");
  assert.equal(report.call_tag, "d9b59660");
  assert.equal(report.claimed, 1);
  assert.equal(report.uplink.packets, 0);
  assert.equal(report.downlink.wire_bytes, 85000);
  assert.equal(report.downlink.rx_frames, 250);
  assert.equal(report.downlink.tx_frames, 250);
  assert.equal(report.downlink.tx_bytes, 80000);
  // A silent frame is still traffic. Bundle two raw PCM frames in one packet.
  session.webSocketMessage(iphone, new ArrayBuffer(640));
  session.webSocketClose(agent, 1000, sensitive);
  session.webSocketClose(iphone, 1000, sensitive);
  assert.equal(stats().length, 2);
  const last = stats()[1];
  assert.equal(last.stage, "close");
  assert.equal(last.disconnected_role, "agent");
  assert.equal(last.downlink.rx_frames, 0);
  assert.equal(last.uplink.packets, 1);
  assert.equal(last.uplink.rx_frames, 2);
  assert.equal(last.uplink.tx_bytes, 640);
  assert.equal(JSON.parse(agent.sent.find(v => typeof v === "string" && v.includes('"answer"'))).trace_id, sensitive);
  const text = JSON.stringify(logs);
  for (const value of [sensitive, replayCall.call_uuid, "audio-private", JSON.parse(replayAnswer).command_id]) {
    assert.ok(!text.includes(value), "private information in a media trace");
  }
});

test("media stats split early audio, active, hold and resumed audio without replaying control", t => {
  const { agent, iphone, session, stats } = mediaFixture(t);
  let now = 1_000;
  t.mock.method(Date, "now", () => now);
  const pcm = new ArrayBuffer(320);
  const status = (status, extra = {}) => {
    const json = JSON.stringify({ ...replayCall, status, ...extra });
    session.webSocketMessage(agent, json);
    assert.equal(iphone.sent.at(-1), json);
  };
  session.webSocketMessage(iphone, replayAnswer);
  status("early_media_ready_v1");
  session.webSocketMessage(agent, pcm);
  now += 4900;
  status("active");
  status("active"); // Replayed ACTIVE must not restart the observation interval.
  status("early_media_ready_v1"); // A late packet must not demote an active call.
  now += 100;
  session.webSocketMessage(agent, pcm);
  assert.equal(stats().length, 1);
  assert.equal(stats()[0].carrier_phase, "early");
  assert.equal(stats()[0].downlink.rx_frames, 1);
  assert.equal(stats()[0].uplink_observation, "unclassified");
  session.webSocketMessage(iphone, pcm);
  status("active", { carrier_state: "held" });
  session.webSocketMessage(agent, pcm);
  now += 5000;
  status("active", { carrier_state: "active" });
  session.webSocketMessage(agent, pcm);
  session.webSocketClose(iphone, 1000, "");
  assert.deepEqual(stats().map(s => s.carrier_phase), ["early", "active", "held", "active"]);
  assert.deepEqual(stats().map(s => s.uplink.rx_frames), [0, 1, 0, 0]);
  assert.ok(stats().every(s => s.uplink_observation === "unclassified"));
  assert.equal(stats()[1].elapsed_ms, 100);
  assert.equal(agent.sent.filter(s => s === pcm).length, 1);
});

test("media stats never infer carrier state from answer, client messages or an unrelated Agent call", t => {
  const { agent, iphone, session, stats } = mediaFixture(t);
  session.webSocketMessage(iphone, replayAnswer);
  session.webSocketMessage(iphone, JSON.stringify({ ...replayCall, status: "active" }));
  for (const values of [{ status: "answer_ok" }, { status: "active", generation: 4 },
    { status: "active", carrier_state: "dialing" }, { status: "active", action: "answer" },
    { status: "active", call_uuid: "wrong" }, { status: "active", call_id: "wrong" }]) {
    session.webSocketMessage(agent, JSON.stringify({ ...replayCall, ...values }));
  }
  session.webSocketMessage(agent, "{");
  session.webSocketMessage(agent, JSON.stringify({ status: "active" }));
  session.webSocketMessage(agent, new ArrayBuffer(320));
  session.webSocketClose(agent, 1000, "");
  assert.equal(stats().length, 1);
  assert.equal(stats()[0].carrier_phase, "unknown");
  assert.equal(stats()[0].uplink_observation, "unclassified");
});

test("media observations distinguish sparse input, failed forwarding, normal frames and a replaced agent", t => {
  const { agent, iphone, session, state, stats } = mediaFixture(t);
  let now = 0;
  t.mock.method(Date, "now", () => now);
  const active = JSON.stringify({ ...replayCall, status: "active" });
  session.webSocketMessage(iphone, replayAnswer);
  session.webSocketMessage(agent, active);
  const frame = new ArrayBuffer(320);
  const interval = (count) => {
    for (let i = 0; i < 250; i++) {
      if (i < count) session.webSocketMessage(iphone, frame);
      now += 20;
      session.webSocketMessage(agent, frame);
    }
  };
  interval(12);
  interval(250);
  agent.send = () => { throw new Error("failed"); };
  interval(250);
  assert.deepEqual(stats().map(s => s.uplink_observation), ["sparse", "enqueued", "send_failed"]);
  session.webSocketClose(agent, 1000, "");
  const replacement = new MemoryMediaSocket("agent");
  state.sockets.push(replacement);
  session.webSocketMessage(replacement, frame);
  session.webSocketClose(replacement, 1000, "");
  assert.equal(stats().at(-1).carrier_phase, "unknown");
});

test("media stats separate missing owner, different owner and missing peer, while retaining the same routing", t => {
  const { watch, iphone, session, state, stats } = mediaFixture(t, ["watch", "iphone"]);
  const packet = new Uint8Array(320);
  session.webSocketMessage(iphone, packet);
  session.webSocketMessage(watch, replayAnswer);
  assert.equal(stats()[0].stage, "owner_changed");
  assert.equal(stats()[0].owner, "none");
  assert.equal(stats()[0].uplink.no_owner, 1);
  assert.equal(stats()[0].uplink.no_peer, 0);
  const replacement = new MemoryMediaSocket("iphone");
  state.sockets.push(replacement);
  session.webSocketMessage(replacement, packet);
  session.webSocketMessage(watch, packet);
  session.webSocketError(watch);
  const last = stats()[1];
  assert.equal(last.stage, "error");
  assert.equal(last.owner, "watch");
  assert.equal(last.uplink.wrong_owner, 1);
  assert.equal(last.uplink.no_peer, 1);
  assert.equal(last.uplink.tx_frames, 0);
  assert.equal(last.uplink.rx_frames, 2);
  assert.equal(JSON.parse(replacement.sent[0]).status, "ownership_lost");
});

test("media stats count partial fanout and invalid frame shapes without changing compatibility", t => {
  const { agent, iphone, watch, session, logs, stats } = mediaFixture(t, ["agent", "iphone", "watch"]);
  watch.send = () => { throw new Error("private-socket-error"); };
  const partial = new ArrayBuffer(319);
  const valid = new ArrayBuffer(320);
  const badHeader = new ArrayBuffer(340);
  session.webSocketMessage(agent, partial);
  session.webSocketMessage(agent, valid);
  session.webSocketMessage(agent, badHeader);
  session.webSocketMessage(agent, new ArrayBuffer(65537));
  assert.equal(agent.closed, true);
  assert.deepEqual(iphone.sent, [partial, valid, badHeader]);
  assert.equal(stats()[0].stage, "invalid_size");
  session.webSocketClose(agent, 1009, "oversize");
  assert.equal(stats().length, 1);
  const { downlink } = stats()[0];
  assert.equal(downlink.packets, 4);
  assert.equal(downlink.invalid, 3);
  assert.equal(downlink.write_failed, 3);
  assert.equal(downlink.rx_frames, 1);
  assert.equal(downlink.tx_frames, 1);
  assert.equal(downlink.rx_bytes, 320);
  assert.ok(!JSON.stringify(logs).includes("private-socket-error"));
});

test("media reconnect without an owner allows downlink but needs the original answer to restore uplink", () => {
  const agent = new MemoryMediaSocket("agent");
  const original = new MemoryMediaSocket("iphone");
  const state = new MemoryMediaState([agent, original]);
  const session = new CallMediaSession(state, {});
  session.webSocketMessage(original, replayAnswer);
  const forwarded = agent.sent.at(-1);
  // The previous iPhone socket is gone before its replacement can inherit ownership.
  session.webSocketClose(original, 1001, "network changed");
  const iphone = new MemoryMediaSocket("iphone");
  state.sockets.push(iphone);
  agent.sent = [];
  const active = JSON.stringify({ ...replayCall, status: "active" });
  const down = new Uint8Array([1, 2]);
  const up = new Uint8Array([3, 4]);
  session.webSocketMessage(agent, active);
  session.webSocketMessage(agent, down);
  session.webSocketMessage(iphone, up);
  assert.equal(session.ownerRole(), "");
  assert.deepEqual(iphone.sent, [active, down]);
  assert.deepEqual(agent.sent, []);

  session.webSocketMessage(iphone, replayAnswer);
  session.webSocketMessage(iphone, up);
  assert.equal(session.ownerRole(), "iphone");
  assert.deepEqual(JSON.parse(agent.sent[0]), { event: "owner_claimed", role: "iphone" });
  assert.deepEqual(agent.sent.slice(1), [forwarded, up]);
  assert.deepEqual(JSON.parse(iphone.sent.at(-1)), {
    status: "action_forwarded", ...callControlMetadata(replayAnswer),
  });
});

test("media reconnect of Agent forwards an explicit same-ID answer even with an existing iPhone owner", () => {
  const oldAgent = new MemoryMediaSocket("agent");
  const iphone = new MemoryMediaSocket("iphone");
  const state = new MemoryMediaState([oldAgent, iphone]);
  const session = new CallMediaSession(state, {});
  session.webSocketMessage(iphone, replayAnswer);
  session.webSocketMessage(oldAgent, JSON.stringify({ ...replayCall, status: "answer_ok" }));
  session.webSocketClose(oldAgent, 1001, "network changed");
  const agent = new MemoryMediaSocket("agent");
  state.sockets.push(agent);
  session.flushPendingControls(agent);
  const ready = JSON.stringify({ ...replayCall, status: "agent_ready" });
  session.webSocketMessage(agent, ready);
  assert.equal(iphone.sent.at(-1), ready);
  assert.equal(session.ownerRole(), "iphone");
  assert.deepEqual(agent.sent, [], "already forwarded controls are not pending on reconnect");

  session.webSocketMessage(iphone, replayAnswer);
  assert.deepEqual(agent.sent.map(JSON.parse), [{ ...JSON.parse(replayAnswer), owner: "iphone" }]);
  const ack = JSON.stringify({ ...replayCall, status: "answer_ok" });
  const up = new Uint8Array([1, 2]);
  const down = new Uint8Array([3, 4]);
  session.webSocketMessage(agent, ack);
  session.webSocketMessage(iphone, up);
  session.webSocketMessage(agent, down);
  assert.deepEqual(agent.sent.slice(1), [up]);
  assert.deepEqual(iphone.sent.slice(-2), [ack, down]);
});

test("media reconnect cannot reclaim a call while Watch owns it, even with the original answer ID", () => {
  const agent = new MemoryMediaSocket("agent");
  const original = new MemoryMediaSocket("iphone");
  const state = new MemoryMediaState([agent, original]);
  const session = new CallMediaSession(state, {});
  session.webSocketMessage(original, replayAnswer);
  session.webSocketClose(original, 1001, "network changed");
  const watch = new MemoryMediaSocket("watch");
  state.sockets.push(watch);
  session.webSocketMessage(watch, JSON.stringify({
    ...replayCall, action: "answer", command_id: "77784492-15ad-4b1e-82ee-ea8955ab9fc4",
  }));
  const iphone = new MemoryMediaSocket("iphone");
  state.sockets.push(iphone);
  agent.sent = [];
  session.webSocketMessage(iphone, replayAnswer);
  assert.deepEqual(JSON.parse(iphone.sent.at(-1)), { status: "ownership_lost", owner: "watch" });
  const down = new Uint8Array([1, 2]);
  const watchUp = new Uint8Array([3, 4]);
  session.webSocketMessage(iphone, new Uint8Array([5, 6]));
  session.webSocketMessage(watch, watchUp);
  session.webSocketMessage(agent, down);
  assert.equal(session.ownerRole(), "watch");
  assert.deepEqual(agent.sent, [watchUp]);
  assert.deepEqual(watch.sent.at(-1), down);
  assert.ok(iphone.sent.every(message => typeof message === "string"));
});

test("carrier ACTIVE reaches the media owner before any PCM on the shared cloud/ECS relay", () => {
  const agent = new MemoryMediaSocket("agent");
  const iphone = new MemoryMediaSocket("iphone");
  const watch = new MemoryMediaSocket("watch");
  const state = new MemoryMediaState([agent, iphone, watch]);
  const session = new CallMediaSession(state, {});
  const identity = { call_id: "carrier-active", call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9", generation: 3 };
  session.webSocketMessage(iphone, JSON.stringify({ ...identity, action: "answer" }));
  iphone.sent = []; watch.sent = [];
  // No binary frames/PCM READY are required to deliver a carrier fact.
  for (const status of ["answer_ok", "early_media_unavailable", "active"]) {
    const message = JSON.stringify({ ...identity, status });
    session.webSocketMessage(agent, message);
    assert.equal(iphone.sent.at(-1), message);
  }
  assert.deepEqual(iphone.sent.map(JSON.parse).map(v => v.status), ["answer_ok", "early_media_unavailable", "active"]);
  assert.deepEqual(watch.sent, []);
});

test("media transport rollout is deterministic and always keeps legacy fallback", () => {
  const capable = {
    deviceID: "device-rollout-a",
    requested: "webrtc",
    appCapabilities: ["legacy_pcm", "webrtc"],
    agentCapabilities: ["legacy_pcm", "webrtc"],
  };
  assert.equal(selectMediaTransport({ ...capable, rolloutPercent: 0 }), "legacy_pcm");
  assert.equal(selectMediaTransport({ ...capable, rolloutPercent: 100 }), "webrtc");
  assert.equal(
    selectMediaTransport({ ...capable, rolloutPercent: 100 }),
    selectMediaTransport({ ...capable, rolloutPercent: 100 }),
  );
  assert.equal(selectMediaTransport({
    ...capable, agentCapabilities: ["legacy_pcm"], rolloutPercent: 100,
  }), "legacy_pcm");
  assert.equal(selectMediaTransport({
    ...capable, rolloutPercent: 100, forceLegacy: true,
  }), "legacy_pcm");
});

test("media relay survives 50 answer audio reconnect and hangup cycles without cross-device frames", () => {
  for (let round = 0; round < 50; round += 1) {
    const agent = new MemoryMediaSocket("agent");
    const iphone = new MemoryMediaSocket("iphone");
    const otherPhone = new MemoryMediaSocket("iphone");
    const state = new MemoryMediaState([agent, iphone, otherPhone]);
    const session = new CallMediaSession(state, {});
    const callID = `stress-${round}`;

    session.webSocketMessage(iphone, JSON.stringify({ action: "answer", call_id: callID }));
    agent.sent = [];
    iphone.sent = [];
    otherPhone.sent = [];
    const uplink = new Uint8Array([round, 1, 2, 3]);
    const downlink = new Uint8Array([round, 4, 5, 6]);
    session.webSocketMessage(iphone, uplink);
    session.webSocketMessage(agent, downlink);
    assert.deepEqual(agent.sent, [uplink], `round ${round} uplink`);
    assert.deepEqual(iphone.sent, [downlink], `round ${round} downlink`);
    assert.deepEqual(otherPhone.sent, [], `round ${round} isolation`);

    state.sockets.splice(state.sockets.indexOf(agent), 1);
    const reconnectedAgent = new MemoryMediaSocket("agent");
    state.sockets.push(reconnectedAgent);
    session.flushPendingControls(reconnectedAgent);
    session.webSocketMessage(iphone, JSON.stringify({ action: "end", call_id: callID }));
    assert.ok(
      reconnectedAgent.sent.some((message) => typeof message === "string" && message.includes('"action":"end"')),
      `round ${round} hangup`,
    );
    session.webSocketMessage(reconnectedAgent, JSON.stringify({
      status: "remote_ended", call_id: callID,
    }));
    session.webSocketClose(iphone, 1000, "call ended");
    assert.equal(session.ownerRole(), "", `round ${round} residual owner`);
  }
});

test("agent heartbeat lets iPhone distinguish cloud-only from fully offline", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const heartbeat = await worker.fetch(post("/v1/events/heartbeat", {
    event: "agent_heartbeat",
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    agent_version: "0.3.35",
    at_ok: true,
    cellular_state: "searching",
    cellular_registration: "搜索中",
    cellular_recovery: "正在自动选网",
    ecm_carrier: "1",
  }), env);
  assert.equal(heartbeat.status, 202);

  const status = await worker.fetch(post("/v1/devices/status", {
    device_id: registration.device_id,
    device_secret: registration.device_secret,
  }), env);
  assert.equal(status.status, 200);
  assert.deepEqual(await status.json(), {
    cloud_online: true,
    capabilities:{agent_command_routing:1},
    agent_id: "legacy",
    agent_version: "0.3.35",
    at_ok: true,
    cellular_state: "searching",
    cellular_registration: "搜索中",
    cellular_recovery: "正在自动选网",
    ecm_carrier: "1",
    active_agent_id: "legacy",
    agents: [{
      agent_id: "legacy",
      agent_version: "0.3.35",
      at_ok: true,
      cellular_state: "searching",
      cellular_registration: "搜索中",
      cellular_recovery: "正在自动选网",
      ecm_carrier: "1",
      cloud_online: true,
    }],
  });
});

test("device status keeps standalone and AVF agents as separate routes", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const heartbeat = (agentID, kind, name, number) => post("/v1/events/heartbeat", {
    event: "agent_heartbeat",
    device_id: registration.device_id,
    device_secret: registration.device_secret,
    agent_id: agentID,
    agent_kind: kind,
    device_name: name,
    phone_number: number,
    agent_version: kind === "standalone" ? "standalone-0.1.0" : "0.4.4",
    at_ok: true,
    cellular_state: "registered",
  });

  assert.equal((await worker.fetch(heartbeat("xiaomi-standalone", "standalone", "Xiaomi 15", "+8613800000001"), env)).status, 202);
  await new Promise((resolve) => setTimeout(resolve, 2));
  assert.equal((await worker.fetch(heartbeat("samsung-avf", "avf", "Samsung Flip7", "+8613800000002"), env)).status, 202);

  const response = await worker.fetch(post("/v1/devices/status", {
    device_id: registration.device_id,
    device_secret: registration.device_secret,
  }), env);
  const status = await response.json();
  assert.equal(status.active_agent_id, "samsung-avf");
  assert.equal(status.agents.length, 2);
  assert.deepEqual(status.agents.map((agent) => agent.agent_id).sort(), ["samsung-avf", "xiaomi-standalone"]);
  assert.equal(status.agents.find((agent) => agent.agent_id === "xiaomi-standalone").phone_number, "+8613800000001");
});

test("wrong device secret is rejected before APNs", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const response = await worker.fetch(post("/v1/events/sms", {
    event: "incoming_sms", device_id: registration.device_id,
    device_secret: "wrong-secret-value", delivery_id: "sms-2",
    sender: "10010", content: "test", timestamp: new Date().toISOString(),
  }), env);
  assert.equal(response.status, 401);
});

test("old SMS keep their original time and sync without an alert, including encrypted retries", async () => {
  await withCapturedPushes(async (sms, pushes) => {
    const old = Date.now() - 8 * 24 * 60 * 60 * 1000;
    for (const [delivery_id, fields] of [
      ["legacy", { sender: "10010", content: "离线补收" }],
      ["sealed", { e2e: ENVELOPE }],
      ["recent-carrier-time", { content: "补收", received_at_ms: old, timestamp: new Date().toISOString() }],
      ["invalid-receipt", { e2e: ENVELOPE, received_at_ms: "unreadable" }],
      ["future-receipt", { e2e: ENVELOPE, received_at_ms: Date.now() + 600_000 }],
    ]) {
      const request = { delivery_id, timestamp: new Date(old).toISOString(), ...fields };
      const before = pushes.length;
      assert.equal((await sms(request)).status, 202);
      assert.deepEqual(await (await sms(request)).json(), { duplicate: true });
      assert.equal(pushes.length, before + 1);
      const { body, headers } = pushes[before];
      const payload = JSON.parse(body);
      assert.equal(headers["apns-push-type"], "background");
      assert.equal(headers["apns-priority"], "5");
      assert.deepEqual(payload.aps, { "content-available": 1 });
      assert.equal(payload.timestamp, request.timestamp);
      assert.equal(payload.delivery_id, delivery_id);
      if (fields.e2e) {
        assert.deepEqual(payload.e2e, ENVELOPE);
        assert.equal("content" in payload, false);
      } else assert.equal(payload.content, fields.content);
    }
  });
});

test("SMS freshness uses receipt on the Android device, never the time a queued SMS is retried", async () => {
  await withCapturedPushes(async (sms, pushes) => {
    const now = Date.now();
    const timestamp = new Date(now - 8 * 86_400_000).toISOString();
    for (const [id, age] of [["new", 0], ["short-delay", 14 * 60_000], ["backlog", 15 * 60_000 + 1]]) {
      const received_at_ms = now - age;
      const response = await sms({ delivery_id: id, e2e: ENVELOPE, timestamp, received_at_ms });
      assert.equal(response.status, 202);
      const { body, headers } = pushes.at(-1);
      const payload = JSON.parse(body);
      assert.equal(payload.timestamp, timestamp);
      assert.equal(payload.received_at_ms, received_at_ms);
      if (id === "backlog") {
        assert.equal(headers["apns-push-type"], "background");
        assert.equal("alert" in payload.aps, false);
      } else {
        assert.equal(headers["apns-push-type"], "alert");
        assert.equal(headers["apns-priority"], "10");
        assert.equal(payload.aps.sound, "default");
      }
    }
  });
});

test("retry across the SMS alert cutoff becomes background sync, with separate dashboard outcomes", async (t) => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  let now = Date.now();
  t.mock.method(Date, "now", () => now);
  const sent = [];
  t.mock.method(globalThis, "fetch", async (_url, options) => {
    sent.push(options.headers["apns-push-type"]);
    return new Response("", { status: sent.length === 1 ? 503 : 200 });
  });
  const message = { event: "incoming_sms", device_id: registration.device_id, device_secret: registration.device_secret,
    delivery_id: "queued-sms", agent_id: "android-A", content: "test-message",
    timestamp: new Date(now - 900_000).toISOString() };
  const submit = () => worker.fetch(post("/v1/events/sms", message), env);
  assert.equal((await submit()).status, 502);
  now += 1;
  assert.equal((await submit()).status, 202);
  assert.deepEqual(await (await submit()).json(), { duplicate: true });
  assert.deepEqual(sent, ["alert", "background"]);
  const response = await worker.fetch(new Request("https://push.airsim.example/dashboard/api/summary", {
    headers: { authorization: `Bearer ${env.DASHBOARD_TOKEN}` },
  }), env);
  const events = (await response.json()).events.filter(e => e.type === "sms");
  assert.deepEqual(events.map(e => [e.channel, e.status]), [["background", "delivered"], ["alert", "failed"]]);
  assert.equal(JSON.stringify(events).includes(message.content), false);
});

test("incoming SMS without an originating address still reaches iPhone", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (_url, options) => {
    captured.push(JSON.parse(options.body));
    return new Response("", { status: 200 });
  };
  try {
    const response = await worker.fetch(post("/v1/events/sms", {
      event: "incoming_sms", device_id: registration.device_id,
      device_secret: registration.device_secret, delivery_id: "senderless-sms-1",
      sender: "", content: "运营商提醒", timestamp: new Date().toISOString(),
    }), env);
    assert.equal(response.status, 202);
    assert.equal(captured.length, 1);
    assert.equal(captured[0].sender, "未知号码");
    assert.equal(captured[0].aps.alert.title, "未知号码");
    assert.equal(captured[0].content, "运营商提醒");
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("registration is pinned to the signed app bundle", () => {
  assert.equal(validateRegistration({ ...registration, bundle_id: "com.attacker.app" }, "com.example.airsim"), "bundle id is not allowed");
});

test("provider JWT is ES256-shaped and names the Apple key", async () => {
  const env = testEnvironment();
  const token = await createProviderToken(env, Date.parse("2026-08-20T12:00:00Z"));
  const parts = token.split(".");
  assert.equal(parts.length, 3);
  const header = JSON.parse(Buffer.from(parts[0], "base64url").toString());
  const claims = JSON.parse(Buffer.from(parts[1], "base64url").toString());
  assert.deepEqual(header, { alg: "ES256", kid: "KEYTEST001" });
  assert.equal(claims.iss, "TEAMTEST01");
  assert.equal(Buffer.from(parts[2], "base64url").length, 64);
});

test("Agent call-state end returns the current Live Activity to cloud standby", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  await worker.fetch(post("/v1/live-activities/register", {
    device_id: registration.device_id, device_secret: registration.device_secret,
    activity_id: "activity-state", call_id: "call-state", update_token: "f".repeat(64),
  }), env);
  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    captured.push({ options, payload: JSON.parse(options.body) });
    return new Response("", { status: 200 });
  };
  try {
    const response = await worker.fetch(post("/v1/events/call-state", {
      event: "call_state", device_id: registration.device_id,
      device_secret: registration.device_secret, call_id: "call-state",
      call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9", phase: "ended",
    }), env);
    assert.equal(response.status, 202);
  } finally { globalThis.fetch = originalFetch; }
  assert.equal(captured.length, 1);
  assert.equal(captured[0].payload.aps.event, "update");
  assert.equal(captured[0].payload.aps["content-state"].phase, "cloud_standby");
  assert.equal(captured[0].payload.aps["content-state"].displayName, "公网中继已连接");
});

test("status-only clients keep CallKit delivery without starting or overwriting device activities", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", {
    ...registration, live_activity_presentation: "agent_status",
  }), env);
  // An older Android/Agent re-registering tokens must not undo the iOS capability.
  await worker.fetch(post("/v1/devices/register", registration), env);
  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    captured.push(options.headers["apns-push-type"]);
    return new Response("", { status: 200 });
  };
  try {
    const now = Date.now();
    const call = {
      device_id: registration.device_id, device_secret: registration.device_secret,
      call_id: "status-surface-call", call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
    };
    // No registered update token: the legacy implementation would push-to-start.
    const incoming = await worker.fetch(post("/v1/events/call", {
      ...call, event: "incoming_call", number: "10086",
      issued_at: new Date(now).toISOString(), expires_at: new Date(now + 45000).toISOString(),
    }), env);
    assert.equal(incoming.status, 202);
    assert.equal((await incoming.json()).voip_pushed, true);
    assert.ok(captured.includes("voip"));
    assert.ok(!captured.includes("liveactivity"));
    // Existing status activity: neither ownership nor terminal events may erase
    // its verified device rows or replace local availability with cloud standby.
    await worker.fetch(post("/v1/live-activities/register", {
      device_id: registration.device_id, device_secret: registration.device_secret,
      activity_id: "status-card", call_id: "", update_token: "f".repeat(64),
    }), env);
    const owner = await worker.fetch(post("/v1/events/call-owner", {
      ...call, event: "call_owner", phase: "active", owner: "iphone",
    }), env);
    assert.equal(owner.status, 202);
    const ended = await worker.fetch(post("/v1/events/call-state", {
      ...call, event: "call_state", phase: "ended",
    }), env);
    assert.equal(ended.status, 202);
    assert.ok(captured.includes("background"));
    assert.ok(!captured.includes("liveactivity"));
  } finally { globalThis.fetch = originalFetch; }
});

test("call lifecycle reducer rejects stale and terminal resurrection events", () => {
  const base = {
    call_id: "call-state", call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
    generation: 2, phase: "ended", source: "agent",
    timestamp: "2026-09-04T10:00:02.000Z", trace_id: "trace-ended",
  };
  assert.equal(applyCallLifecycle(base, {
    ...base, phase: "active", timestamp: "2026-09-04T10:00:03.000Z",
  }).accepted, false);
  assert.equal(applyCallLifecycle(base, {
    ...base, generation: 1, phase: "active", timestamp: "2026-09-04T10:00:03.000Z",
  }).reason, "stale_generation");
  const next = applyCallLifecycle(base, {
    ...base, generation: 3, phase: "ringing", timestamp: "2026-09-04T10:00:04.000Z",
  });
  assert.equal(next.accepted, true);
  assert.equal(next.snapshot.phase, "ringing");
});

test("expired ActivityKit token never turns a delivered VoIP call into a relay failure", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => new Response(
    options.headers["apns-push-type"] === "liveactivity" ? '{"reason":"BadDeviceToken"}' : "",
    { status: options.headers["apns-push-type"] === "liveactivity" ? 410 : 200 },
  );
  try {
    const now = new Date();
    const response = await worker.fetch(post("/v1/events/call", {
      event: "incoming_call", device_id: registration.device_id,
      device_secret: registration.device_secret, call_id: "call-expired-activity",
      call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
      number: "10086", issued_at: now.toISOString(),
      expires_at: new Date(now.getTime() + 45_000).toISOString(),
    }), env);
    assert.equal(response.status, 202);
    assert.equal((await response.json()).pushed, true);
  } finally { globalThis.fetch = originalFetch; }
});

test("relay shortens long SMS until the APNs payload fits 4096 bytes", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    captured.push({ bytes: new TextEncoder().encode(options.body).byteLength, payload: JSON.parse(options.body) });
    return new Response("", { status: 200 });
  };
  const sms = (id, content) => worker.fetch(post("/v1/events/sms", {
    event: "incoming_sms", device_id: registration.device_id, device_secret: registration.device_secret,
    agent_id: "android-" + "a".repeat(32), delivery_id: id, sender: "95588",
    content, timestamp: new Date().toISOString(),
  }), env);
  try {
    // 617 CJK characters fit; the old 700-code-point cut produced 4591 bytes and a 502.
    for (const [id, original] of [["cjk", "短".repeat(1000)], ["emoji", "😀".repeat(1000)]]) {
      const response = await sms(id, original);
      assert.equal(response.status, 202, `${id} SMS is delivered`);
      const { bytes, payload } = captured.at(-1);
      assert.ok(bytes <= 4096, `${id} payload is ${bytes} bytes`);
      assert.equal(payload.content_truncated, true);
      assert.equal(payload.aps.alert.body, payload.content);
      assert.ok(payload.content.endsWith("…"));
      assert.ok(original.startsWith(payload.content.slice(0, -1)), `${id} content is a prefix`);
    }
    const short = await sms("short", "余额提醒");
    assert.equal(short.status, 202);
    assert.equal(captured.at(-1).payload.content, "余额提醒");
    assert.equal(captured.at(-1).payload.content_truncated, false);
  } finally { globalThis.fetch = originalFetch; }
});

test("battery travels through authenticated heartbeat and disappears when the producer omits it", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const sample = { percent: 0, charging: true, observed_at_ms: Date.now() };
  const base = { event: "agent_heartbeat", device_id: registration.device_id,
    device_secret: registration.device_secret, agent_id: "battery-phone", at_ok: true, cellular_state: "registered" };
  assert.equal((await worker.fetch(post("/v1/events/heartbeat", {...base, battery: sample}), env)).status, 202);
  const status = async () => (await worker.fetch(post("/v1/devices/status", {
    device_id: registration.device_id, device_secret: registration.device_secret }), env)).json();
  assert.deepEqual((await status()).agents.find(a => a.agent_id === "battery-phone").battery, sample);
  assert.equal((await worker.fetch(post("/v1/events/heartbeat", base), env)).status, 202);
  assert.equal((await status()).agents.find(a => a.agent_id === "battery-phone").battery, undefined);
});

const ENVELOPE = { v: 1, kid: "3f9c1a7e", n: "AAECAwQFBgcICQoL", ct: "Y2lwaGVydGV4dC1hbmQtdGFnLWZvci10ZXN0cw" };

async function withCapturedPushes(run) {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const pushes = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (_url, options) => {
    pushes.push({ body: options.body, headers: options.headers, bytes: new TextEncoder().encode(options.body).byteLength });
    return new Response("", { status: 200 });
  };
  const sms = (fields) => worker.fetch(post("/v1/events/sms", {
    event: "incoming_sms", device_id: registration.device_id, device_secret: registration.device_secret,
    agent_id: "android-A", delivery_id: "e2e-1", timestamp: new Date().toISOString(), ...fields,
  }), env);
  try { await run(sms, pushes); } finally { globalThis.fetch = originalFetch; }
}

test("healthz advertises end-to-end encrypted SMS support", async () => {
  const health = await worker.fetch(new Request("https://relay.example/healthz"), testEnvironment());
  const body = await health.json();
  assert.deepEqual(body.capabilities, { agent_command_routing: 1, e2e_sms: 1, media_phase_stats: 1 });
  assert.equal(body.version, "0.2.1");
});

test("encrypted SMS reaches iPhone without any plaintext", async () => {
  await withCapturedPushes(async (sms, pushes) => {
    const response = await sms({
      e2e: { ...ENVELOPE, extra: "x" }, sender: "95588", content: "验证码 123456", code: "123456",
    });
    assert.equal(response.status, 202);
    assert.deepEqual(await response.json(), { pushed: true });
    assert.equal(pushes.length, 1);
    const payload = JSON.parse(pushes[0].body);
    assert.deepEqual(payload.aps.alert, { title: "AirSIM", body: "新短信" });
    assert.equal(payload.aps["mutable-content"], 1);
    assert.equal(payload.aps["content-available"], 1);
    assert.equal(payload.aps["thread-id"], "airsim-sms-agent-android-A");
    assert.equal(payload.event, "incoming_sms");
    assert.equal(payload.delivery_id, "e2e-1");
    assert.equal(payload.agent_id, "android-A");
    assert.equal(typeof payload.timestamp, "string");
    assert.deepEqual(payload.e2e, ENVELOPE);
    for (const key of ["sender", "content", "content_truncated", "code"]) {
      assert.equal(key in payload, false, `${key} is not pushed`);
    }
    for (const text of ["95588", "123456", "验证码"]) {
      assert.equal(pushes[0].body.includes(text), false, `${text} is not pushed`);
    }
  });
});

test("encrypted SMS needs no plaintext fields", async () => {
  await withCapturedPushes(async (sms, pushes) => {
    const response = await sms({ e2e: ENVELOPE });
    assert.equal(response.status, 202);
    assert.equal(pushes.length, 1);
  });
});

test("malformed encryption envelopes are rejected before any push", async () => {
  await withCapturedPushes(async (sms, pushes) => {
    const { ct: _ct, ...withoutCiphertext } = ENVELOPE;
    const malformed = [
      null, "x", { ...ENVELOPE, v: 2 }, { ...ENVELOPE, v: "1" },
      { ...ENVELOPE, kid: "3F9C1A7E" }, { ...ENVELOPE, kid: "3f9c1a7" },
      { ...ENVELOPE, n: "AAECAwQFBgcICQo" }, { ...ENVELOPE, n: "AAECAwQFBgcICQo+" },
      { ...ENVELOPE, ct: "A".repeat(22) }, { ...ENVELOPE, ct: "Y2lwaGVy=" + "A".repeat(20) },
      withoutCiphertext,
    ];
    for (const [index, e2e] of malformed.entries()) {
      const response = await sms({ e2e, delivery_id: `bad-${index}` });
      assert.equal(response.status, 400, `envelope ${index}`);
      assert.deepEqual(await response.json(), { error: "invalid encrypted SMS" }, `envelope ${index}`);
    }
    assert.equal(pushes.length, 0);
  });
});

test("an envelope at Android's plaintext cap still fits the APNs limit", async () => {
  await withCapturedPushes(async (sms, pushes) => {
    // 2,400 bytes of plaintext plus the 16-byte GCM tag, base64url-encoded.
    const response = await sms({
      e2e: { ...ENVELOPE, ct: "A".repeat(3222) }, received_at_ms: Date.now(),
      agent_id: "android-" + "a".repeat(56), delivery_id: "android-sms-" + "f".repeat(64),
    });
    assert.equal(response.status, 202);
    assert.equal(pushes.length, 1);
    assert.ok(pushes[0].bytes <= 4096, `payload is ${pushes[0].bytes} bytes`);
  });
});

test("an oversized envelope is a final 400 and does not burn its delivery id", async () => {
  await withCapturedPushes(async (sms, pushes) => {
    const big = await sms({ e2e: { ...ENVELOPE, ct: "A".repeat(4000) }, delivery_id: "big-1" });
    assert.equal(big.status, 400);
    assert.deepEqual(await big.json(), { error: "encrypted SMS too large" });
    assert.equal(pushes.length, 0);
    const retry = await sms({ e2e: ENVELOPE, delivery_id: "big-1" });
    assert.equal(retry.status, 202);
    assert.deepEqual(await retry.json(), { pushed: true });
    assert.equal(pushes.length, 1);
  });
});


test("encrypted SMS rejects impossible and noncanonical base64url without consuming IDs", async () => {
  await withCapturedPushes(async (sms, pushes) => {
    for (const [i, ct] of ["A".repeat(25), "A".repeat(22) + "B"].entries()) {
      const delivery_id = `encoding-${i}`;
      const rejected = await sms({ e2e: { ...ENVELOPE, ct }, delivery_id });
      assert.equal(rejected.status, 400);
      assert.deepEqual(await rejected.json(), { error: "invalid encrypted SMS" });
      assert.equal(pushes.length, i);
      const corrected = await sms({ e2e: ENVELOPE, delivery_id });
      assert.equal(corrected.status, 202);
      assert.equal(pushes.length, i + 1);
    }
  });
});

test("SMS SIM selection survives durable delivery only to its target Android", async () => {
  const env = testEnvironment(); env.COMMANDS = new MemoryCommandNamespace();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const payload = {device_id: registration.device_id, device_secret: registration.device_secret,
    command_id: crypto.randomUUID(), target_agent_id: "android-A", type: "send_sms",
    number: "10086", message: "synthetic SMS", sim_account: "opaque:SIM-2"};
  assert.equal((await worker.fetch(post("/v2/commands/enqueue", payload), env)).status, 202);
  const b = await worker.fetch(post("/v2/commands/pull", {...payload, agent_id: "android-B"}), env);
  assert.deepEqual((await b.json()).commands, []);
  const a = await worker.fetch(post("/v2/commands/pull", {...payload, agent_id: "android-A"}), env);
  const commands = (await a.json()).commands;
  assert.equal(commands.length, 1);
  assert.equal(commands[0].sim_account, "opaque:SIM-2");
  for (const bad of [3, "bad\nslot", "x".repeat(513)]) {
    assert.equal((await worker.fetch(post("/v2/commands/enqueue", {
      ...payload, command_id: crypto.randomUUID(), sim_account: bad}), env)).status, 400);
  }
});

test("relay preserves optional early media negotiation and scoped status without changing call state", () => {
  const agent = new MemoryMediaSocket("agent");
  const iphone = new MemoryMediaSocket("iphone");
  const state = new MemoryMediaState([agent, iphone]);
  const session = new CallMediaSession(state, {});
  const identity = { call_id: "carrier", call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9", generation: 8 };
  session.webSocketMessage(iphone, JSON.stringify({ action: "answer", ...identity, early_media_version: 1, audio_buffer_version: 1, audio_buffer_mode: "manual", audio_buffer_ms: 720 }));
  assert.equal(JSON.parse(agent.sent.at(-1)).early_media_version, 1);
  const forwarded = JSON.parse(agent.sent.at(-1));
  assert.equal(forwarded.audio_buffer_version, 1);
  assert.equal(forwarded.audio_buffer_mode, "manual");
  assert.equal(forwarded.audio_buffer_ms, 720);
  assert.equal(forwarded.call_uuid, identity.call_uuid);
  assert.equal(forwarded.generation, identity.generation);
  const ready = JSON.stringify({ status: "early_media_ready_v1", ...identity });
  session.webSocketMessage(agent, ready);
  assert.equal(iphone.sent.at(-1), ready);
  assert.equal(iphone.sent.some(message => typeof message === "string" && JSON.parse(message).status === "active"), false);
});

test("PR33 missed notifications require explicit facts and isolate agent/generation", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const captured = [], originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    captured.push({ options, payload: JSON.parse(options.body) });
    return new Response("", { status: 200 });
  };
  const base = {event:"call_owner", device_id:registration.device_id, device_secret:registration.device_secret,
    call_id:"native-call", call_uuid:"d9b59660-05bb-4ea8-9aeb-4505b35c93f9", agent_id:"phone-a",
    generation:1, owner:"android", direction:"incoming", phase:"ended", number:"10086", slot_index:1};
  try {
    const send = async event => {
      const response = await worker.fetch(post("/v1/events/call-owner", event), env);
      assert.equal(response.status, 202);
    };
    await send(base);
    assert.equal(captured.at(-1).options.headers["apns-push-type"], "background");
    await send({...base, generation:2, missed:true});
    assert.equal(captured.at(-1).options.headers["apns-push-type"], "alert");
    assert.equal(captured.at(-1).payload.agent_id, "phone-a");
    assert.match(captured.at(-1).payload.aps.alert.body, /10086.*SIM 2/);
    assert.equal(captured.at(-1).payload.aps.sound, undefined);
    const count = captured.length;
    await send({...base, generation:2, missed:true});
    await send({...base, generation:2, phase:"active"});
    assert.equal(captured.length, count);
    await send({...base, generation:2, agent_id:"phone-b", phase:"active"});
    await send({...base, generation:2, agent_id:"phone-b", missed:true});
    assert.equal(captured.at(-1).payload.missed, false);
    await send({...base, generation:3, direction:"outgoing", missed:true});
    assert.equal(captured.at(-1).options.headers["apns-push-type"], "background");
  } finally { globalThis.fetch = originalFetch; }
});

test("cloud SIM roster is authenticated, Agent scoped, bounded and clears on removal", async () => {
  const env = testEnvironment(); env.STATUS = new MemoryStatusNamespace();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const auth = {device_id: registration.device_id, device_secret: registration.device_secret};
  const heartbeat = { ...auth, event:"agent_heartbeat", agent_id:"android-A", at_ok:true, cellular_state:"registered" };
  const slots = [{id:androidSIM, label:"SIM 1", slot_index:0, default:true, signal:{level:1,observed_at_ms:Date.now()}},
    {id:"account-A/2", label:"SIM 2", slot_index:1, default:false, signal:{level:4,observed_at_ms:Date.now()}}];
  const send = body => worker.fetch(post("/v1/events/heartbeat", body), env);
  const status = async () => (await (await worker.fetch(post("/v1/devices/status", auth),env)).json()).agents;
  assert.equal((await send({...heartbeat,sim_slots:slots})).status,202);
  await send({...heartbeat,agent_id:"android-B",sim_slots:[]});
  assert.deepEqual((await status()).find(a=>a.agent_id==="android-A").sim_slots,slots);
  assert.deepEqual((await status()).find(a=>a.agent_id==="android-B").sim_slots,[]);
  assert.equal((await send({...heartbeat,device_secret:"wrong",sim_slots:[]})).status,401);
  assert.deepEqual((await status()).find(a=>a.agent_id==="android-A").sim_slots,slots);
  await send({...heartbeat,sim_slots:[...slots,slots[0],{id:"bad\n",label:"bad"},{id:"x",label:7}]});
  assert.deepEqual((await status()).find(a=>a.agent_id==="android-A").sim_slots,slots);
  await send({...heartbeat,sim_slots:[{id:"x".repeat(513),label:"SIM"}, {id:"x",label:"bad\n"}]});
  assert.deepEqual((await status()).find(a=>a.agent_id==="android-A").sim_slots,[]);
  await send({...heartbeat,sim_slots:Array.from({length:12},(_,i)=>({id:`sim-${i}`,label:"SIM"}))});
  assert.equal((await status()).find(a=>a.agent_id==="android-A").sim_slots.length,8);
  await send({...heartbeat,sim_slots:[]});
  assert.deepEqual((await status()).find(a=>a.agent_id==="android-A").sim_slots,[]);
  await send(heartbeat);
  assert.equal((await status()).find(a=>a.agent_id==="android-A").sim_slots,undefined);
});

test("dial and SMS preserve selected SIM and reject changes to an existing intent", async () => {
  for (const type of ["dial", "send_sms"]) {
    const env = testEnvironment(); env.COMMANDS = new MemoryCommandNamespace();
    await worker.fetch(post("/v1/devices/register", registration),env);
    const auth={device_id:registration.device_id,device_secret:registration.device_secret};
    const command={...auth,command_id:"c87f982a-1750-4f03-9a96-6553e454f522",type,
      target_agent_id:"android-A",number:"10086",message:"synthetic",sim_account:androidSIM};
    const enqueue = body => worker.fetch(post("/v2/commands/enqueue",body),env);
    for (const invalid of [123, null, "bad\n", androidSIM + "\n", androidSIM.replaceAll("\n", "\r\n"), androidSIM.replace("UserHandle{0}", "bad"), "x".repeat(513)]) {
      assert.equal((await enqueue({...command,sim_account:invalid})).status,400);
    }
    assert.equal((await enqueue(command)).status,202);
    assert.equal((await enqueue(command)).status,202);
    assert.equal((await enqueue({...command,sim_account:"account/1"})).status,409);
    const pulled=await (await worker.fetch(post("/v2/commands/pull",{...auth,agent_id:"android-A"}),env)).json();
    assert.equal(pulled.commands.length,1);
    assert.equal(pulled.commands[0].sim_account,androidSIM);
    const other=await (await worker.fetch(post("/v2/commands/pull",{...auth,agent_id:"android-B"}),env)).json();
    assert.deepEqual(other.commands,[]);
    const legacy={...command,command_id:"d87f982a-1750-4f03-9a96-6553e454f522"};
    delete legacy.sim_account;
    assert.equal((await enqueue(legacy)).status,202);
  }
});


test("Android Telecom SIM IDs allow only structured LF separators and preserve identity", () => {
  const invalid = [null, 1, "", "   ", "bad\n", androidSIM + "\n", androidSIM.replaceAll("\n", "\r\n"),
    androidSIM.replace("opaque-account-2", ""), androidSIM.replace("UserHandle{0}", "user0"),
    androidSIM.replace("com.android.phone/", "bad component/"), androidSIM.replace("opaque-account-2", "bad\tvalue"),
    androidSIM.replace("opaque-account-2", "bad\u0000value"), "a".repeat(513), "é".repeat(257),
    androidSIM.replace("opaque-account-2", "a".repeat(512))];
  for (const id of invalid) {
    assert.equal(validSIMAccountID(id), false);
    assert.deepEqual(simSlots([{id,label:"SIM"}]), []);
  }
  for (const id of [androidSIM, androidSIM.replace("UserHandle{0}", "UserHandle{10}"),
    "com.vendor.phone/.TelephonyService\nopaque-id\nUserHandle{0}", "opaque/2", "a".repeat(512)]) {
    assert.equal(validSIMAccountID(id), true);
    assert.equal(simSlots([{id,label:"SIM"}])[0].id, id);
  }
  assert.deepEqual(simSlots([{id:androidSIM,label:"bad\nlabel"}]), []);
});


test("SIM signal sanitizer preserves distinct and zero levels, rejects malformed samples without hiding SIMs", () => {
  for (const level of [0, 1, 2, 3, 4]) {
    const signal = {level, observed_at_ms: 1795150000000};
    assert.deepEqual(simSlots([{id:androidSIM,label:"SIM 1",signal}])[0].signal, signal);
  }
  for (const signal of [null, {}, {level:5,observed_at_ms:1}, {level:-1,observed_at_ms:1},
    {level:1.5,observed_at_ms:1}, {level:"4",observed_at_ms:1}, {level:1,observed_at_ms:0},
    {level:1,observed_at_ms:Infinity}]) {
    assert.deepEqual(simSlots([{id:androidSIM,label:"SIM 1",signal}]), [{id:androidSIM,label:"SIM 1"}]);
  }
});


test("cloud module signal preserves observation time per Agent without renewing old samples", async () => {
  const env = testEnvironment(); env.STATUS = new MemoryStatusNamespace();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const auth = {device_id: registration.device_id, device_secret: registration.device_secret};
  const heartbeat = {...auth, event:"agent_heartbeat", agent_id:"module-A", at_ok:true, cellular_state:"registered"};
  const send = body => worker.fetch(post("/v1/events/heartbeat", body), env);
  const status = async () => (await (await worker.fetch(post("/v1/devices/status", auth), env)).json()).agents;
  const observed = Date.now() - 600_000;
  const sample = {...heartbeat, signal_dbm:-73, signal_observed_at_ms:observed};
  assert.equal((await send(sample)).status, 202);
  await send(sample);
  await send({...sample, agent_id:"module-B", signal_dbm:-105});
  assert.equal((await status()).find(a=>a.agent_id==="module-A").signal_observed_at_ms, observed);
  assert.equal((await status()).find(a=>a.agent_id==="module-B").signal_dbm, -105);
  assert.equal((await send({...sample, device_secret:"wrong", signal_dbm:-60})).status,401);
  assert.equal((await status()).find(a=>a.agent_id==="module-A").signal_dbm,-73);
  for (const invalid of [0, -1, "123", 1.5, Date.now()+120_000]) {
    await send({...sample, signal_observed_at_ms:invalid});
    assert.equal((await status()).find(a=>a.agent_id==="module-A").signal_observed_at_ms, undefined);
  }
  await send({...heartbeat, signal_dbm:-75});
  assert.equal((await status()).find(a=>a.agent_id==="module-A").signal_observed_at_ms, undefined);
  await send({...sample, signal_dbm:99});
  assert.equal((await status()).find(a=>a.agent_id==="module-A").signal_dbm, undefined);
  await send(heartbeat);
  assert.equal((await status()).find(a=>a.agent_id==="module-A").signal_observed_at_ms, undefined);
});

for (const mode of ["accepted", "missing", "rejected"]) {
  test(`iPhone call notification has one owner when VoIP is ${mode}, including retries`, async () => {
    const env = testEnvironment();
    const device = { ...registration, ...(mode === "missing" ? { voip_token: "" } : {}) };
    assert.equal((await worker.fetch(post("/v1/devices/register", device), env)).status, 200);
    const captured = [];
    const originalFetch = globalThis.fetch;
    globalThis.fetch = async (_url, options) => {
      const payload = JSON.parse(options.body);
      captured.push({ headers: options.headers, payload });
      if (mode === "rejected" && options.headers["apns-topic"] === `${device.bundle_id}.voip`) {
        return new Response(JSON.stringify({ reason: "BadDeviceToken" }), { status: 400 });
      }
      return new Response("", { status: 200 });
    };
    try {
      const now = Date.now();
      const call = {
        event: "incoming_call", device_id: device.device_id, device_secret: device.device_secret,
        agent_id: "android-test", call_id: "notification-owner", generation: 1,
        call_uuid: "d9b59660-05bb-4ea8-9aeb-4505b35c93f9",
        call_secret: "watch-call-secret-0123456789abcdef", number: "10010",
        issued_at: new Date(now).toISOString(), expires_at: new Date(now + 45_000).toISOString(),
      };
      const first = await worker.fetch(post("/v1/events/call", call), env);
      assert.equal(first.status, 202);
      assert.equal((await first.json()).alert_pushed, mode !== "accepted");
      const retry = await worker.fetch(post("/v1/events/call", call), env);
      // The failed VoIP channel remains retryable; its delivered fallback must not repeat.
      assert.equal(retry.status, mode === "rejected" ? 502 : 202);
      const mirrors = captured.filter(x => x.payload.event === "incoming_call_mirror");
      assert.equal(mirrors.length, mode === "accepted" ? 0 : 1);
      assert.equal(captured.filter(x => x.headers["apns-topic"] === `${device.bundle_id}.watchkitapp.voip`).length, 1,
        "Watch delivery is independent and never cancels iPhone fallback");
    } finally { globalThis.fetch = originalFetch; }
  });
}

test("duplicate SMS from alternate endpoints alerts once but distinct deliveries remain visible", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const captured = [];
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (_url, options) => {
    captured.push(JSON.parse(options.body));
    return new Response("", { status: 200 });
  };
  try {
    const message = { event: "incoming_sms", device_id: registration.device_id,
      device_secret: registration.device_secret, agent_id: "same-phone", delivery_id: "same-sms",
      sender: "10010", content: "fixture", timestamp: new Date().toISOString() };
    for (const event of [message, message, { ...message, agent_id: "another-phone" },
                         { ...message, delivery_id: "another-sms" }]) {
      assert.equal((await worker.fetch(post("/v1/events/sms", event), env)).status, 202);
    }
    assert.equal(captured.length, 3);
  } finally { globalThis.fetch = originalFetch; }
});

for (const mode of ["registry", "KV"]) {
  test(`concurrent SMS never acknowledges an unfinished push (${mode})`, async () => {
    const env = testEnvironment();
    if (mode === "registry") env.STATUS = new MemoryStatusNamespace();
    await worker.fetch(post("/v1/devices/register", registration), env);
    const message = { event: "incoming_sms", device_id: registration.device_id,
      device_secret: registration.device_secret, agent_id: "android-A", delivery_id: "sms",
      e2e: ENVELOPE, timestamp: new Date().toISOString() };
    const send = () => worker.fetch(post("/v1/events/sms", message), env);
    const originalFetch = globalThis.fetch;
    let calls = 0;
    let release;
    try {
      for (const status of [502, 200]) {
        const held = new Promise(resolve => { release = resolve; });
        globalThis.fetch = async () => {
          calls++;
          await held;
          return new Response("", { status });
        };
        const requests = [send(), send()];
        const pending = await Promise.race(requests);
        assert.equal(pending.status, 503, "only a finished delivery may be acknowledged");
        release();
        const responses = await Promise.all(requests);
        assert.deepEqual(responses.map(r => r.status).sort(), [status === 200 ? 202 : 502, 503]);
        assert.equal(calls, status === 200 ? 2 : 1, "one APNs attempt per race");
      }
      assert.deepEqual(await (await send()).json(), { duplicate: true });
      assert.equal(calls, 2);
    } finally {
      release?.();
      globalThis.fetch = originalFetch;
    }
  });
}

test("SMS claim expiry does not let a stale owner release the next attempt", async () => {
  const status = new MemoryStatusNamespace();
  const key = "dedupe:sms:recipient:android-A:sms";
  const change = async (owner, action) => {
    const response = await status.get().fetch("https://status.internal/sms-delivery", {
      method: "POST", body: JSON.stringify({ key, owner, action }),
    });
    return (await response.json()).status;
  };
  assert.equal(await change("old", "claim"), "claimed");
  const pending = await status.storage.get(key);
  await status.storage.put(key, { ...pending, expires_at_ms: Date.now() - 1 });
  assert.equal(await change("new", "claim"), "claimed");
  assert.equal(await change("old", "release"), "expired");
  assert.equal(await change("old", "sent"), "expired");
  assert.equal(await change("third", "claim"), "pending");
  const now = Date.now();
  assert.equal(await change("new", "sent"), "sent");
  const receipt = await status.storage.get(key);
  assert.equal(receipt.value, "1");
  assert.ok(receipt.expires_at_ms >= now + 7 * 24 * 60 * 60 * 1000);
  assert.equal(await change("third", "claim"), "sent");
  await status.storage.put(key, { ...receipt, expires_at_ms: 1 });
  assert.equal(await change("third", "claim"), "claimed", "expired receipt is replaced");
});

test("different SMS with long, common agent and delivery prefixes have independent APNs alerts", async () => {
  const env = testEnvironment();
  env.STATUS = new MemoryStatusNamespace();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const originalFetch = globalThis.fetch;
  const pushed = [];
  globalThis.fetch = async (_, options) => {
    pushed.push(options.headers["apns-collapse-id"]);
    return new Response("", { status: 200 });
  };
  const agent = "android-" + "A".repeat(56);
  const send = delivery => worker.fetch(post("/v1/events/sms", {
    event: "incoming_sms", device_id: registration.device_id, device_secret: registration.device_secret,
    agent_id: agent, delivery_id: delivery, sender: "10000", content: "same", timestamp: new Date().toISOString(),
  }), env);
  try {
    await env.DEVICES.put("dedupe:sms:" + registration.device_id + ":" + agent + ":legacy", "1");
    assert.deepEqual(await (await send("legacy")).json(), { duplicate: true });
    const prefix = "android-sms-" + "a".repeat(63);
    const results = await Promise.all([send(prefix + "1"), send(prefix + "2")]);
    assert.deepEqual(results.map(r => r.status), [202, 202]);
    assert.equal(pushed.length, 2);
    assert.notEqual(pushed[0], pushed[1]);
    assert.ok(pushed.every(id => Buffer.byteLength(id) <= 64));
  } finally { globalThis.fetch = originalFetch; }
});

test("an unavailable STATUS cannot bypass a claim and failed telemetry cannot undo a push", async () => {
  const env = testEnvironment();
  await worker.fetch(post("/v1/devices/register", registration), env);
  const originalFetch = globalThis.fetch;
  let calls = 0;
  globalThis.fetch = async () => { calls++; return new Response("", { status: 200 }); };
  const send = () => worker.fetch(post("/v1/events/sms", {
    event: "incoming_sms", device_id: registration.device_id, device_secret: registration.device_secret,
    agent_id: "android-A", delivery_id: "sms", e2e: ENVELOPE, timestamp: new Date().toISOString(),
  }), env);
  try {
    env.STATUS = new UnavailableStatusNamespace();
    assert.equal((await send()).status, 503);
    assert.equal(calls, 0);
    env.STATUS = new MemoryStatusNamespace();
    const store = env.STATUS.storage;
    const put = store.put.bind(store);
    store.put = (key, value) => {
      if (key.startsWith("dashboard:event:")) throw new Error("dashboard offline");
      return put(key, value);
    };
    assert.deepEqual(await (await send()).json(), { pushed: true });
    assert.deepEqual(await (await send()).json(), { duplicate: true });
    assert.equal(calls, 1);
  } finally { globalThis.fetch = originalFetch; }
});

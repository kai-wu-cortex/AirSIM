import {
  privateEnabled, privateRegistrationError, privateClientRequest, checkPrivateClaim,
  publishPrivateEvent, closePrivateRing
} from "./private-relay.mjs";
import { simSlots, validSIMAccountID } from "./sim-slots.mjs";
import {
  dashboardAuthorized,
  dashboardHTMLResponse,
  dashboardSummary,
  dashboardVirtualCall,
  deleteDashboardDevice,
  pruneDashboardDevices,
  recordDashboardEvent,
} from "./dashboard.mjs";
import { constantTimeEqual, sha256Hex } from "./auth-crypto.mjs";
import { handleFeedback } from "./feedback.mjs";
import { batteryStatus } from "./battery-status.mjs";
import { RoutingError, parseAgentID, agentSocketKey, matchesTarget, resolveTarget, requestAgentID } from "./command-routing.mjs";
import {
  authenticateAndReadAgentHeartbeats,
  authenticateAndWriteAgentHeartbeat,
  claimSMSDelivery,
  deleteRelayState,
  readAgentHeartbeat,
  readAgentHeartbeats,
  readAgentHeartbeatsFromKV,
  readDeviceRecord,
  readDeviceRecordFromKV,
  readRelayState,
  writeAgentHeartbeat,
  writeDeviceRecord,
  writeRelayState,
} from "./status-store.mjs";
export { AgentStatusRegistry } from "./status-store.mjs";

const MAX_BODY_BYTES = 64 * 1024;
const MAX_APNS_PAYLOAD_BYTES = 4096;
const SMS_ALERT_WINDOW_MS = 15 * 60_000;
const TOKEN_PATTERN = /^[0-9a-f]{16,512}$/i;
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const encoder = new TextEncoder();
const MEDIA_CLIENT_ROLES = new Set(["watch", "iphone"]);
/** Owners allowed to end/displace an iPhone ringing page. Android must not act as a media client. */
const CALL_OWNERS = new Set(["watch", "iphone", "android"]);
const COMMAND_TYPES = new Set(["dial", "send_sms", "dtmf"]);
const MEDIA_TRANSPORTS = new Set(["legacy_pcm", "webrtc"]);

let cachedProviderToken = "";
let cachedProviderTokenAt = 0;
let cachedProviderTokenKey = "";

export default {
  async fetch(request, env) {
    return handleRequest(request, env);
  },
  async scheduled(event, env, ctx) {
    // Keep the relay registration table small: remove devices that have not
    // registered in 30 days and are not currently sending heartbeats.
    const before = new Date(Date.now() - 30 * 24 * 60 * 60 * 1_000).toISOString();
    ctx.waitUntil(pruneDashboardDevices(env, { before, onlyOffline: true }));
  },
};

export async function handleRequest(request, env) {
  try { return await routeRequest(request, env); }
  catch (error) {
    if (isDurableObjectQuotaError(error)) return durableObjectQuotaResponse();
    if (error instanceof RoutingError) return jsonResponse(error.status,{error:error.code});
    console.error("relay request failed", safeError(error));
    return jsonResponse(500,{error:"relay internal error"});
  }
}

function routingV2(request) { return new URL(request.url).pathname.startsWith("/v2/"); }
function agentHeaders(request, value) {
  const headers = new Headers();
  const agentID = routingV2(request) ? parseAgentID(value.agent_id) : null;
  if (agentID !== null) headers.set("x-airsim-agent-id",encodeURIComponent(agentID));
  return headers;
}

async function routeRequest(request, env) {
  const url = new URL(request.url);
  if (routingV2(request)) {
    if (!/^\/v2\/(commands\/(enqueue|pull|complete|result)|events\/(call|call-state)|devices\/[^/]+\/commands\/connect|calls\/[^/]+\/actions(?:\/[^/]+)?)$/.test(url.pathname)) {
      return jsonResponse(404,{error:"not found"});
    }
    url.pathname = url.pathname.replace(/^\/v2\//,"/v1/");
  }
  const isPrivate = privateEnabled(env);
  if (isPrivate && ["/v1/feedback", "/v1/live-activities/register", "/dashboard/api/virtual-call"].includes(url.pathname)) {
    return jsonResponse(404, { error: "unavailable on private relay" });
  }
  if (request.method === "GET" && url.pathname === "/") {
    return Response.redirect(`${url.origin}/dashboard`, 302);
  }
  if (request.method === "GET" && url.pathname === "/dashboard") {
    return dashboardHTMLResponse();
  }
  if (request.method === "POST" && url.pathname === "/v1/feedback") {
    return handleFeedback(request, env);
  }
  const dashboardDevice = url.pathname.match(/^\/dashboard\/api\/devices\/([0-9a-f]{32})$/);
  if (request.method === "DELETE" && dashboardDevice) {
    const auth = dashboardAuthorized(request, env);
    if (!auth.configured) return jsonResponse(503, { error: "dashboard is not configured" });
    if (!auth.authorized) return jsonResponse(401, { error: "unauthorized" });
    try {
      const deleted = await deleteDashboardDevice(env, dashboardDevice[1]);
      return deleted ? jsonResponse(200, { deleted: true }) : jsonResponse(404, { error: "device not found" });
    } catch {
      return jsonResponse(500, { error: "device delete failed" });
    }
  }
  if (request.method === "POST" && url.pathname === "/dashboard/api/devices/prune") {
    const auth = dashboardAuthorized(request, env);
    if (!auth.configured) return jsonResponse(503, { error: "dashboard is not configured" });
    if (!auth.authorized) return jsonResponse(401, { error: "unauthorized" });
    const value = await readJSON(request);
    const result = await pruneDashboardDevices(env, {
      keepControlIDs: Array.isArray(value.keep_control_ids) ? value.keep_control_ids : [],
      before: typeof value.before === "string" ? value.before : null,
      limit: Number(value.limit) || 500,
    });
    return jsonResponse(200, { ok: true, ...result });
  }
  if (request.method === "GET" && url.pathname === "/dashboard/api/summary") {
    const auth = dashboardAuthorized(request, env);
    if (!auth.configured) return jsonResponse(503, { error: "dashboard is not configured" });
    if (!auth.authorized) return jsonResponse(401, { error: "unauthorized" });
    try {
      return jsonResponse(200, await dashboardSummary(env));
    } catch (error) {
      console.error("dashboard summary failed", safeError(error));
      return jsonResponse(500, { error: "dashboard temporarily unavailable" });
    }
  }
  if (request.method === "POST" && url.pathname === "/dashboard/api/virtual-call") {
    const auth = dashboardAuthorized(request, env);
    if (!auth.configured) return jsonResponse(503, { error: "dashboard is not configured" });
    if (!auth.authorized) return jsonResponse(401, { error: "unauthorized" });
    try {
      return await dashboardVirtualCall(request, env, sendAPNs);
    } catch (error) {
      console.error("dashboard virtual call failed", safeError(error));
      return jsonResponse(500, { error: "Relay 暂时不可用，请稍后重试" });
    }
  }
  if (request.method === "GET" && url.pathname === "/healthz") {
    return jsonResponse(200, { ok: true, service: "airsim-push-relay", version: "0.2.1",
      ...(isPrivate ? { origin: env.PRIVATE_ORIGIN, wake_gateway: env.WAKE_GATEWAY_URL || "",
                        private_bundle_id: env.ALLOWED_BUNDLE_ID } : {}),
      capabilities: { agent_command_routing: 1, e2e_sms: 1, media_phase_stats: 1,
        ...(isPrivate ? { private_relay: 1 } : {}) } });
  }
  const callConnect = url.pathname.match(/^\/v1\/calls\/([0-9a-f-]+)\/connect$/i);
  if (request.method === "GET" && callConnect) {
    return connectCallMedia(request, env, callConnect[1]);
  }
  const callActionResult = url.pathname.match(
    /^\/v1\/calls\/([0-9a-f-]+)\/actions\/([0-9a-f-]+)$/i,
  );
  if (request.method === "GET" && callActionResult) {
    return readCallActionResult(request, env, callActionResult[1], callActionResult[2]);
  }
  const commandConnect = url.pathname.match(/^\/v1\/devices\/([^/]+)\/commands\/connect$/);
  if (request.method === "GET" && commandConnect) {
    return connectDeviceCommands(request, env, decodeURIComponent(commandConnect[1]));
  }
  if (request.method !== "POST") {
    return jsonResponse(405, { error: "method not allowed" });
  }
  try {
    if (isPrivate && url.pathname === "/v1/private/claim") return await registerDevice(request, env, true);
    if (isPrivate && ["/v1/private/events", "/v1/private/wake"].includes(url.pathname)) {
      const input = await readJSON(request);
      const auth = await authenticate(input, env);
      if (auth.response) return auth.response;
      return await privateClientRequest(env, auth.device, url.pathname, input);
    }
    if (url.pathname === "/v1/devices/register") {
      return await registerDevice(request, env);
    }
    if (url.pathname === "/v1/live-activities/register") {
      return await registerLiveActivity(request, env);
    }
    if (url.pathname === "/v1/events/call") {
      return await receiveCall(request, env);
    }
    if (url.pathname === "/v1/events/call-owner") {
      return await receiveCallOwner(request, env);
    }
    if (url.pathname === "/v1/events/call-state") {
      return await receiveCallState(request, env);
    }
    if (url.pathname === "/v1/events/sms") {
      return await receiveSMS(request, env);
    }
    if (url.pathname === "/v1/events/heartbeat") {
      return await receiveAgentHeartbeat(request, env);
    }
    if (url.pathname === "/v1/devices/status") {
      return await receiveDeviceStatus(request, env);
    }
    if (url.pathname === "/v1/commands/enqueue") {
      return await enqueueDeviceCommand(request, env);
    }
    if (url.pathname === "/v1/commands/result") {
      return await readDeviceCommandResult(request, env);
    }
    if (url.pathname === "/v1/commands/pull") {
      return await pullDeviceCommands(request, env);
    }
    if (url.pathname === "/v1/commands/complete") {
      return await completeDeviceCommand(request, env);
    }
    const callAction = url.pathname.match(/^\/v1\/calls\/([0-9a-f-]+)\/actions$/i);
    if (callAction) {
      return await enqueueCallAction(request, env, callAction[1]);
    }
    return jsonResponse(404, { error: "not found" });
  } catch (error) {
    if (isDurableObjectQuotaError(error)) return durableObjectQuotaResponse();
    if (error instanceof RoutingError) return jsonResponse(error.status,{error:error.code});
    console.error("relay request failed", safeError(error));
    return jsonResponse(500, { error: "relay internal error" });
  }
}

async function connectDeviceCommands(request, env, deviceID) {
  if (!nonEmpty(deviceID) || deviceID.length > 128 || !env.COMMANDS) {
    return jsonResponse(503, { error: "device command relay unavailable" });
  }
  if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") {
    return jsonResponse(426, { error: "websocket upgrade required" });
  }
  const authorization = request.headers.get("authorization") || "";
  const secret = authorization.match(/^Bearer\s+(.+)$/i)?.[1] || "";
  const authenticated = await authenticate({ device_id: deviceID, device_secret: secret }, env);
  if (authenticated.response) return authenticated.response;

  const stub = env.COMMANDS.get(env.COMMANDS.idFromName(deviceID));
  const headers = new Headers(request.headers);
  headers.delete("x-airsim-agent-id");
  if (routingV2(request)) headers.set("x-airsim-agent-id",encodeURIComponent(
    parseAgentID(new URL(request.url).searchParams.get("agent_id"))));
  headers.set("x-airsim-device-id", deviceID);
  return stub.fetch(new Request("https://commands.internal/connect", { headers }));
}

async function enqueueDeviceCommand(request, env) {
  if (!env.COMMANDS) return jsonResponse(503, { error: "device command relay unavailable" });
  const value = await readJSON(request);
  const authenticated = await authenticate(value, env);
  if (authenticated.response) return authenticated.response;
  const validation = validateDeviceCommand(value);
  if (validation) return jsonResponse(400, { error: validation });
  let target = routingV2(request) ? parseAgentID(value.target_agent_id) : undefined;
  let dtmfCall = null;
  if (target === undefined) {
    const resolver = env.COMMANDS.get(env.COMMANDS.idFromName(authenticated.device.device_id));
    const resolved = await resolver.fetch("https://commands.internal/resolve", {method:"POST"});
    if (!resolved.ok) return resolved;
    target = (await resolved.json()).target_agent_id;
  }
  if (routingV2(request) && value.type === "dtmf") {
    const call = await readRelayRecord(env, `call:${stringValue(value.call_uuid).toLowerCase()}`);
    if (!call || call.device_id !== authenticated.device.device_id) return jsonResponse(404,{error:"call not found"});
    const expiry = Date.parse(call.media_expires_at || call.expires_at);
    if (value.generation !== (Number(call.generation) || 1) || !matchesTarget(call.agent_id,target)
        || !Number.isFinite(expiry) || expiry <= Date.now()) return jsonResponse(409,{error:"call identity mismatch"});
    target = call.agent_id;
    dtmfCall = {call_id:call.call_id,call_uuid:call.call_uuid,generation:Number(call.generation)||1,agent_id:target};
  }

  const command = {
    command_id: value.command_id.toLowerCase(),
    type: value.type,
    ...(target !== undefined ? {target_agent_id:target} : {}),
    issued_at: new Date().toISOString(),
    expires_at: new Date(Date.now() + (value.type === "send_sms" ? 5 : 2) * 60_000).toISOString(),
    number: normalizePhoneNumber(value.number),
    ...(value.type === "send_sms" ? { message: value.message.trim() } : {}),
    ...(["dial", "send_sms"].includes(value.type) && value.sim_account ? { sim_account: value.sim_account } : {}),
    ...(dtmfCall ? {call:dtmfCall,owner:"iphone"} : {}),
  };
  let call = null;
  if (value.type === "dial") {
    const callUUID = crypto.randomUUID().toLowerCase();
    const callSecret = randomToken(32);
    const callID = `outgoing-${command.command_id}`;
    const origin = privateEnabled(env) ? env.PRIVATE_ORIGIN : new URL(request.url).origin;
    // Watch 当前只支持 PCM；已认证的发起方可要求向后兼容的媒体格式。
    const mediaTransport = assignedMediaTransport(
      authenticated.device, env, value.media_transport === "legacy_pcm" ? "legacy_pcm" : ""
    );
    command.call = {
      call_id: callID,
      call_uuid: callUUID,
      generation: 1,
      call_secret: callSecret,
      relay_url: origin,
      direction: "outgoing",
      agent_id: target ?? null,
      media_transport: mediaTransport,
    };
    await writeRelayState(env, `call:${callUUID}`, JSON.stringify({
      device_id: authenticated.device.device_id,
      call_id: callID,
      call_uuid: callUUID,
      generation: 1,
      direction: "outgoing",
      agent_id: target ?? null,
      secret_hash: await sha256Hex(callSecret),
      expires_at: command.expires_at,
      media_expires_at: new Date(Date.now() + 5 * 60 * 60 * 1_000).toISOString(),
      media_transport: mediaTransport,
    }), 5 * 60 * 60);
    call = {
      call_id: callID,
      call_uuid: callUUID,
      generation: 1,
      call_secret: callSecret,
      media_url: `${origin.replace(/^http/, "ws")}/v1/calls/${callUUID}/connect`,
      media_transport: mediaTransport,
    };
  }

  const stub = env.COMMANDS.get(env.COMMANDS.idFromName(authenticated.device.device_id));
  const response = await stub.fetch("https://commands.internal/enqueue", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(command),
  });
  const result = await response.json();
  if (call && (result.duplicate || !response.ok)) {
    await deleteRelayState(env, `call:${call.call_uuid}`);
  }
  if (result.call) {
    const stored = result.call;
    call = {call_id:stored.call_id,call_uuid:stored.call_uuid,generation:stored.generation,
      call_secret:stored.call_secret,agent_id:stored.agent_id ?? null,media_transport:stored.media_transport,
      media_url:`${stored.relay_url.replace(/^http/,"ws")}/v1/calls/${stored.call_uuid}/connect`};
  }
  await recordDashboardEvent(env, {
    type: value.type === "dial" ? "call" : "sms",
    device_id: authenticated.device.device_id,
    status: "queued",
    channel: "relay",
    environment: authenticated.device.environment,
  });
  return jsonResponse(response.status, { ...result, ...(call ? { call } : {}) });
}

async function readDeviceCommandResult(request, env) {
  if (!env.COMMANDS) return jsonResponse(503, { error: "device command relay unavailable" });
  const value = await readJSON(request);
  const authenticated = await authenticate(value, env);
  if (authenticated.response) return authenticated.response;
  if (!UUID_PATTERN.test(value.command_id || "")) {
    return jsonResponse(400, { error: "invalid command id" });
  }
  const stub = env.COMMANDS.get(env.COMMANDS.idFromName(authenticated.device.device_id));
  const query = routingV2(request) ? `?target_agent_id=${encodeURIComponent(parseAgentID(value.target_agent_id))}` : "";
  return stub.fetch(`https://commands.internal/result/${value.command_id.toLowerCase()}${query}`);
}

async function pullDeviceCommands(request, env) {
  if (!env.COMMANDS) return jsonResponse(503, { error: "device command relay unavailable" });
  const value = await readJSON(request);
  const authenticated = await authenticate(value, env);
  if (authenticated.response) return authenticated.response;
  const stub = env.COMMANDS.get(env.COMMANDS.idFromName(authenticated.device.device_id));
  return stub.fetch("https://commands.internal/pending", { method: "POST", headers:agentHeaders(request,value) });
}

async function completeDeviceCommand(request, env) {
  if (!env.COMMANDS) return jsonResponse(503, { error: "device command relay unavailable" });
  const value = await readJSON(request);
  const authenticated = await authenticate(value, env);
  if (authenticated.response) return authenticated.response;
  if (!UUID_PATTERN.test(value.command_id || "") ||
      !["completed", "failed"].includes(value.status)) {
    return jsonResponse(400, { error: "invalid command completion" });
  }
  const stub = env.COMMANDS.get(env.COMMANDS.idFromName(authenticated.device.device_id));
  return stub.fetch("https://commands.internal/complete", {
    method: "POST",
    headers: new Headers([...agentHeaders(request,value),["content-type","application/json"]]),
    body: JSON.stringify({
      command_id: value.command_id.toLowerCase(),
      status: value.status,
      ...(value.result && typeof value.result === "object" ? { result: value.result } : {}),
      ...(value.error ? { error: stringValue(value.error).slice(0, 1_024) } : {}),
    }),
  });
}

async function enqueueCallAction(request, env, pathCallUUID) {
  if (!env.COMMANDS) return jsonResponse(503, { error: "call control relay unavailable" });
  if (!UUID_PATTERN.test(pathCallUUID)) return jsonResponse(400, { error: "invalid call UUID" });
  const value = await readJSON(request);
  const authenticated = await authenticate(value, env);
  if (authenticated.response) return authenticated.response;
  const callUUID = pathCallUUID.toLowerCase();
  const call = await readRelayRecord(env, `call:${callUUID}`);
  if (!call) return jsonResponse(404, { error: "call not found" });
  if (call.device_id !== authenticated.device.device_id) {
    return jsonResponse(403, { error: "call belongs to another device" });
  }
  const generation = Number.isSafeInteger(value.generation) && value.generation > 0
    ? value.generation
    : 1;
  const validation = validateCallAction(value, call, callUUID, generation);
  if (validation.status) return jsonResponse(validation.status, { error: validation.error });

  const now = Date.now();
  const callDeadline = Date.parse(call.media_expires_at || call.expires_at || "");
  const expiresAt = Math.min(
    now + 30_000,
    Number.isFinite(callDeadline) ? callDeadline : now + 30_000,
  );
  if (expiresAt <= now) return jsonResponse(410, { error: "call expired" });
  const command = {
    command_id: value.command_id.toLowerCase(),
    type: "call_control",
    target_agent_id: call.agent_id ?? null,
    action: value.action,
    trace_id: stringValue(value.trace_id).slice(0, 128),
    owner: value.owner,
    issued_at: new Date(now).toISOString(),
    expires_at: new Date(expiresAt).toISOString(),
    call: {
      call_id: call.call_id,
      call_uuid: callUUID,
      generation,
      direction: call.direction || "incoming",
    },
  };
  const stub = env.COMMANDS.get(env.COMMANDS.idFromName(authenticated.device.device_id));
  return stub.fetch("https://commands.internal/enqueue", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(command),
  });
}

async function readCallActionResult(request, env, pathCallUUID, commandID) {
  if (!env.COMMANDS) return jsonResponse(503, { error: "call control relay unavailable" });
  if (!UUID_PATTERN.test(pathCallUUID) || !UUID_PATTERN.test(commandID)) {
    return jsonResponse(400, { error: "invalid call control identity" });
  }
  const authorization = request.headers.get("authorization") || "";
  const deviceSecret = authorization.match(/^Bearer\s+(.+)$/i)?.[1] || "";
  const deviceID = request.headers.get("x-airsim-device-id") || "";
  const authenticated = await authenticate({
    device_id: deviceID,
    device_secret: deviceSecret,
  }, env);
  if (authenticated.response) return authenticated.response;
  const callUUID = pathCallUUID.toLowerCase();
  const call = await readRelayRecord(env, `call:${callUUID}`);
  if (!call) return jsonResponse(404, { error: "call not found" });
  if (call.device_id !== authenticated.device.device_id) {
    return jsonResponse(403, { error: "call belongs to another device" });
  }
  const stub = env.COMMANDS.get(env.COMMANDS.idFromName(authenticated.device.device_id));
  return stub.fetch(
    `https://commands.internal/result/${commandID.toLowerCase()}?call_uuid=${callUUID}`,
  );
}

function validateCallAction(value, call, callUUID, generation) {
  if (!UUID_PATTERN.test(value.command_id || "") ||
      !["answer", "reject", "end"].includes(value.action)) {
    return { status: 400, error: "invalid call action" };
  }
  if (stringValue(value.call_id) !== stringValue(call.call_id) ||
      stringValue(value.call_uuid).toLowerCase() !== callUUID) {
    return { status: 409, error: "call identity mismatch" };
  }
  if (generation !== (Number(call.generation) || 1)) {
    return { status: 409, error: "stale call generation" };
  }
  if (value.owner !== "iphone" && value.owner !== "watch") {
    return { status: 400, error: "invalid call owner" };
  }
  if (typeof value.trace_id !== "string" || value.trace_id.length > 128) {
    return { status: 400, error: "invalid trace id" };
  }
  return { status: 0, error: "" };
}

function validateDeviceCommand(value) {
  if (!UUID_PATTERN.test(value.command_id || "") || !COMMAND_TYPES.has(value.type)) {
    return "invalid device command";
  }
  if (value.media_transport !== undefined &&
      (value.type !== "dial" || value.media_transport !== "legacy_pcm")) {
    return "invalid media transport";
  }
  const number = normalizePhoneNumber(value.number);
  if (!number || number.length > 82) return "invalid phone number";
  if (value.type === "dtmf" && (number.length !== 1 || !/^[0-9*#]$/.test(number))) {
    return "invalid DTMF digit";
  }
  if (value.type === "send_sms") {
    if (typeof value.message !== "string" || !value.message.trim() ||
        [...value.message].length > 2_000) return "invalid SMS content";
  }
  if (["dial", "send_sms"].includes(value.type)) {
    if (value.sim_account !== undefined &&
        value.sim_account !== "" && !validSIMAccountID(value.sim_account)) return "invalid SIM account";
  }
  return "";
}

function normalizePhoneNumber(value) {
  if (typeof value !== "string") return "";
  const trimmed = value.trim();
  if (!/^[0-9+*# ()-]+$/.test(trimmed)) return "";
  return trimmed.replace(/[ ()-]/g, "");
}

function randomToken(byteCount) {
  const data = new Uint8Array(byteCount);
  crypto.getRandomValues(data);
  return base64url(data);
}

export class DeviceCommandSession {
  constructor(state, env = {}) {
    this.supportsStandby = privateEnabled(env);
    this.state = state;
    this.storage = state.storage;
    this.operations = Promise.resolve();
  }

  serialize(operation) {
    const result = this.operations.then(operation);
    this.operations = result.catch(() => {});
    return result;
  }

  fetch(request) { return this.serialize(() => this.handleFetch(request)); }

  async handleFetch(request) {
    try { return await this.dispatch(request); }
    catch (error) {
      if (error instanceof RoutingError) return jsonResponse(error.status, {error:error.code});
      throw error;
    }
  }

  agentSockets(agentID) {
    return this.state.getWebSockets("agent").filter(socket =>
      (socket.readyState === undefined || socket.readyState === 1) &&
      matchesTarget(socket.deserializeAttachment()?.agent_id, agentID));
  }

  async dispatch(request) {
    const url = new URL(request.url);
    const callerAgentID = requestAgentID(request);
    if (url.pathname === "/channel-state" && request.method === "GET") {
      // Internal only, scoped to the authenticated device's command object.
      return jsonResponse(200, this.state.getWebSockets("agent")
        .filter(s => s.readyState === 1)
        .map(s => s.deserializeAttachment()?.agent_id || "legacy"));
    }
    if (url.pathname === "/resolve") {
      return jsonResponse(200,{target_agent_id:resolveTarget(undefined,
        this.state.getWebSockets("agent").filter(s => s.readyState === undefined || s.readyState === 1)
          .map(s => s.deserializeAttachment()?.agent_id ?? null))});
    }
    if (url.pathname === "/connect") {
      if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") {
        return jsonResponse(426, { error: "websocket upgrade required" });
      }
      if (callerAgentID === null && this.agentSockets(null).length) {
        return new Response(JSON.stringify({error:"legacy_agent_busy"}), {
          status:429, headers:{"content-type":"application/json","retry-after":"60"},
        });
      }
      for (const socket of this.agentSockets(callerAgentID)) {
        try { socket.close(4001, "replaced by a newer connection"); } catch {}
      }
      const pair = new WebSocketPair();
      const [client, server] = Object.values(pair);
      server.serializeAttachment({ role: "agent", agent_id:callerAgentID, connection_id:crypto.randomUUID() });
      this.state.acceptWebSocket(server, ["agent", agentSocketKey(callerAgentID)]);
      await this.flushPending(server);
      return new Response(null, { status: 101, webSocket: client });
    }
    if (url.pathname === "/enqueue" && request.method === "POST") {
      const command = await request.json();
      command.target_agent_id = resolveTarget(command.target_agent_id,
        this.state.getWebSockets("agent").filter(s => s.readyState === undefined || s.readyState === 1)
          .map(s => s.deserializeAttachment()?.agent_id ?? null));
      const key = `command:${command.command_id}`;
      const existing = await this.storage.get(key);
      if (existing) {
        if (!sameCommandIntent(existing.command, command)) {
          return jsonResponse(409, { error: "command id belongs to another operation" });
        }
        return jsonResponse(202, {
          accepted: true,
          command_id: command.command_id,
          status: existing.status,
          agent_connected: this.agentSockets(existing.command.target_agent_id).length > 0,
          duplicate: true,
          ...(existing.command.type === "dial" && existing.command.call ? {call:existing.command.call} : {}),
          ...(existing.rescue_command_id ? { rescue_command_id: existing.rescue_command_id } : {}),
          ...(existing.result ? { result: existing.result } : {}),
          ...(existing.error ? { error: existing.error } : {}),
        });
      }
      const record = {
        command,
        status: "pending",
        created_at_ms: Date.now(),
        accepted_at: new Date().toISOString(),
        attempts: 0,
        retry_count: 0,
        expires_at_ms: Date.parse(command.expires_at),
        ...(["end", "reject"].includes(command.action)
          ? { rescue_due_at_ms: Date.now() + 8_000 }
          : {}),
      };
      if (this.supportsStandby) record.retry_due_at_ms = this.commandRetryAt(record);
      await this.storage.put(key, record);
      const agents = this.agentSockets(command.target_agent_id);
      for (const socket of agents) {
        try {
          socket.send(JSON.stringify(command));
          record.attempts += 1;
        } catch {}
      }
      if (agents.length > 0) {
        record.status = "delivered";
        record.delivered_at = new Date().toISOString();
        await this.storage.put(key, record);
      }
      await this.scheduleAlarm(record);
      return jsonResponse(202, {
        accepted: true,
        command_id: command.command_id,
        status: record.status,
        agent_connected: agents.length > 0,
        ...(command.type === "dial" && command.call ? {call:command.call} : {}),
      });
    }
    const result = url.pathname.match(/^\/result\/([0-9a-f-]+)$/i);
    if (result && request.method === "GET") {
      const record = await this.storage.get(`command:${result[1].toLowerCase()}`);
      if (!record) return jsonResponse(404, { error: "command not found" });
      if (url.searchParams.has("target_agent_id") && !matchesTarget(record.command?.target_agent_id,
          parseAgentID(url.searchParams.get("target_agent_id")))) return jsonResponse(403, {error:"wrong_agent"});
      const requestedCallUUID = url.searchParams.get("call_uuid")?.toLowerCase() || "";
      const recordCallUUID = stringValue(record.command?.call?.call_uuid).toLowerCase();
      if (requestedCallUUID && requestedCallUUID !== recordCallUUID) {
        return jsonResponse(404, { error: "command not found" });
      }
      return jsonResponse(200, {
        command_id: result[1].toLowerCase(),
        status: record.status,
        ...(record.rescue_command_id ? { rescue_command_id: record.rescue_command_id } : {}),
        ...(record.result ? { result: record.result } : {}),
        ...(record.error ? { error: record.error } : {}),
      });
    }
    if (url.pathname === "/pending" && request.method === "POST") {
      const commands = [];
      const records = await this.storage.list({ prefix: "command:" });
      const now = Date.now();
      for (const [key, record] of records) {
        if (commands.length >= 16) break;
        if (!matchesTarget(record.command?.target_agent_id, callerAgentID)) continue;
        if (!["pending", "delivered"].includes(record?.status)) continue;
        if (!Number.isFinite(record.expires_at_ms) || record.expires_at_ms <= now) {
          record.status = "expired";
          record.error = "云端命令已过期";
          record.completed_at_ms = now;
          record.completed_at = new Date(now).toISOString();
          await this.storage.put(key, record);
          continue;
        }
        record.status = "delivered";
        record.attempts = Number(record.attempts || 0) + 1;
        record.delivered_at = new Date(now).toISOString();
        await this.storage.put(key, record);
        commands.push(record.command);
      }
      await this.scheduleNextPendingAlarm();
      return jsonResponse(200, { commands });
    }
    if (url.pathname === "/complete" && request.method === "POST") {
      const value = await request.json();
      if (!UUID_PATTERN.test(value?.command_id || "") ||
          !["completed", "failed"].includes(value?.status)) {
        return jsonResponse(400, { error: "invalid command completion" });
      }
      const updated = await this.completeCommand(value, callerAgentID);
      return updated ? jsonResponse(202, { received: true }) : jsonResponse(404, { error: "command not found" });
    }
    return jsonResponse(404, { error: "not found" });
  }

  webSocketMessage(socket, message) { return this.serialize(() => this.handleSocketMessage(socket, message)); }

  async handleSocketMessage(socket, message) {
    if (typeof message !== "string" || encoder.encode(message).byteLength > 64 * 1024) return;
    let value;
    try { value = JSON.parse(message); } catch { return; }
    if (this.supportsStandby && value?.event === "standby_v1") {
      // Only the owning authenticated Android socket can request probes. No
      // heartbeat, online flag or command is synthesized by the server.
      if (typeof value.enabled !== "boolean" || (socket.readyState ?? 1) !== 1) return;
      const attachment = socket.deserializeAttachment();
      if (attachment?.role !== "agent" || !attachment.agent_id) return;
      if (value.enabled) {
        const now = Date.now();
        attachment.probe_at_ms ??= now + 60_000;
        attachment.probe_until_ms = now + 185_000;
        socket.serializeAttachment(attachment);
        await this.scheduleEarlier(attachment.probe_at_ms);
      } else if (attachment.probe_at_ms) {
        delete attachment.probe_at_ms;
        delete attachment.probe_until_ms;
        socket.serializeAttachment(attachment);
        await this.scheduleNextPendingAlarm({ preserveEarlier: true });
      }
      return;
    }
    if (!UUID_PATTERN.test(value?.command_id || "") ||
        !["completed", "failed"].includes(value?.status)) return;
    if (socket.readyState !== undefined && socket.readyState !== 1) return;
    try { await this.completeCommand(value, socket.deserializeAttachment()?.agent_id ?? null); }
    catch (error) { if (!(error instanceof RoutingError)) throw error; }
  }

  async completeCommand(value, callerAgentID = null) {
    const key = `command:${value.command_id.toLowerCase()}`;
    const record = await this.storage.get(key);
    if (!record) return false;
    if (!matchesTarget(record.command?.target_agent_id, callerAgentID)) throw new RoutingError(403,"wrong_agent");
    if (["completed", "failed", "expired"].includes(record.status)) return true;
    record.status = value.status;
    record.completed_at_ms = Date.now();
    record.completed_at = new Date().toISOString();
    if (value.status === "completed" && value.result && typeof value.result === "object") {
      record.result = value.result;
      delete record.error;
    } else {
      record.error = stringValue(value.error).slice(0, 1_024) || "Agent command failed";
    }
    await this.storage.put(key, record);
    await this.propagateLinkedCompletion(record);
    await this.scheduleNextPendingAlarm();
    return true;
  }

  async propagateLinkedCompletion(record) {
    const linkedID = record.command?.parent_command_id || record.rescue_command_id;
    if (!linkedID) return;
    const linkedKey = `command:${linkedID}`;
    const linked = await this.storage.get(linkedKey);
    if (!linked || !["pending", "delivered"].includes(linked.status)) return;
    if (!matchesTarget(linked.command?.target_agent_id, record.command?.target_agent_id)) return;
    linked.status = record.status;
    linked.completed_at_ms = record.completed_at_ms;
    linked.completed_at = record.completed_at;
    if (record.result) linked.result = record.result;
    if (record.error) linked.error = record.error;
    if (record.command?.parent_command_id) linked.rescue_command_id = record.command.command_id;
    await this.storage.put(linkedKey, linked);
  }

  webSocketClose(socket, code, reason) {
    try { socket.close(code, reason); } catch {}
  }

  webSocketError(socket) {
    try { socket.close(1011, "command relay error"); } catch {}
  }

  async flushPending(socket) {
    const records = await this.storage.list({ prefix: "command:" });
    const now = Date.now();
    for (const [key, record] of records) {
      if (!matchesTarget(record.command?.target_agent_id, socket.deserializeAttachment()?.agent_id)) continue;
      if (Number.isFinite(record?.expires_at_ms) && record.expires_at_ms <= now) {
        if (!["completed", "failed", "expired"].includes(record.status)) {
          record.status = "expired";
          record.error = "云端命令已过期";
          record.completed_at_ms = now;
          record.completed_at = new Date(now).toISOString();
          await this.storage.put(key, record);
        } else if (now - (record.completed_at_ms || now) > 10 * 60_000) {
          await this.storage.delete(key);
        }
        continue;
      }
      if (!["pending", "delivered"].includes(record?.status)) continue;
      try {
        socket.send(JSON.stringify(record.command));
        record.status = "delivered";
        record.attempts = Number(record.attempts || 0) + 1;
        record.delivered_at = new Date().toISOString();
        await this.storage.put(key, record);
      } catch {}
    }
    await this.scheduleNextPendingAlarm();
  }

  alarm() { return this.serialize(() => this.handleAlarm()); }

  async handleAlarm() {
    if (this.supportsStandby) this.standbyDeadline(Date.now());
    const records = await this.storage.list({ prefix: "command:" });
    const now = Date.now();
    for (const [key, record] of records) {
      const agents = this.agentSockets(record.command?.target_agent_id);
      if (!["pending", "delivered"].includes(record?.status)) continue;
      if (!Number.isFinite(record.expires_at_ms) || record.expires_at_ms <= now) {
        record.status = "expired";
        record.error = "云端命令已过期";
        record.completed_at_ms = now;
        record.completed_at = new Date(now).toISOString();
        await this.storage.put(key, record);
        continue;
      }
      // The same alarm drives private probes and command retries. A probe or
      // another agent's retry must never redeliver a fresh answer command.
      if (this.rescueDue(record, now)) {
        await this.createRescue(record, agents, now);
      } else if (this.supportsStandby && record.retry_due_at_ms > now) {
        continue;
      }
      record.retry_count = Number(record.retry_count || 0) + 1;
      if (this.supportsStandby) record.retry_due_at_ms = this.commandRetryAt(record);
      for (const socket of agents) {
        try {
          socket.send(JSON.stringify(record.command));
          record.status = "delivered";
          record.attempts = Number(record.attempts || 0) + 1;
          record.delivered_at = new Date(now).toISOString();
          await this.storage.put(key, record);
        } catch {}
      }
    }
    await this.scheduleNextPendingAlarm();
  }

  rescueDue(record, now) {
    return ["end", "reject"].includes(record.command?.action) &&
      Number.isFinite(record.rescue_due_at_ms) && record.rescue_due_at_ms <= now &&
      !record.rescue_command_id;
  }

  async createRescue(parent, agents, now) {
    const commandID = crypto.randomUUID().toLowerCase();
    const command = {
      ...parent.command,
      command_id: commandID,
      action: "rescue_hangup",
      parent_command_id: parent.command.command_id,
      issued_at: new Date(now).toISOString(),
    };
    const record = {
      command,
      status: "pending",
      created_at_ms: now,
      accepted_at: new Date(now).toISOString(),
      attempts: 0,
      retry_count: 0,
      expires_at_ms: parent.expires_at_ms,
    };
    if (this.supportsStandby) record.retry_due_at_ms = this.commandRetryAt(record);
    parent.rescue_command_id = commandID;
    await this.storage.put(`command:${parent.command.command_id}`, parent);
    for (const socket of agents) {
      try {
        socket.send(JSON.stringify(command));
        record.attempts += 1;
      } catch {}
    }
    if (record.attempts > 0) {
      record.status = "delivered";
      record.delivered_at = new Date(now).toISOString();
    }
    await this.storage.put(`command:${commandID}`, record);
  }

  // Probe leases live only on a single connection. Stop if the device no
  // longer renews, and never replay pulses missed during a service restart.
  standbyDeadline(sendAt = null) {
    let next = Number.POSITIVE_INFINITY;
    for (const socket of this.state.getWebSockets("agent")) {
      if ((socket.readyState ?? 1) !== 1) continue;
      const a = socket.deserializeAttachment();
      if (!a?.probe_at_ms || !a.agent_id) continue;
      if (sendAt !== null && a.probe_at_ms <= sendAt) {
        // Retire expired or failed leases, or the old deadline would
        // immediately re-arm this alarm until the peer disappears.
        let sent = false;
        if (sendAt < a.probe_until_ms) {
          try {
            socket.send('{"event":"heartbeat_probe_v1"}');
            sent = true;
          } catch {}
        }
        if (sent) {
          a.probe_at_ms = sendAt + 60_000;
        } else {
          delete a.probe_at_ms;
          delete a.probe_until_ms;
        }
        socket.serializeAttachment(a);
        if (!sent) continue;
      }
      next = Math.min(next, a.probe_at_ms);
    }
    return next;
  }

  async scheduleEarlier(when) {
    const current = await this.storage.getAlarm();
    if (current == null || current > when) await this.storage.setAlarm(when);
  }

  commandRetryAt(record) {
    const retries = Math.max(0, Number(record.retry_count || 0));
    const delays = [1_000, 2_000, 4_000, 8_000];
    return Math.min(Date.now() + delays[Math.min(retries, delays.length - 1)], record.expires_at_ms);
  }

  async scheduleAlarm(record) {
    if (!["pending", "delivered"].includes(record?.status) ||
        typeof this.storage.setAlarm !== "function") return;
    const when = record.retry_due_at_ms ?? this.commandRetryAt(record);
    if (this.supportsStandby) await this.scheduleEarlier(when);
    else await this.storage.setAlarm(when);
  }

  async scheduleNextPendingAlarm({ preserveEarlier = false } = {}) {
    if (typeof this.storage.setAlarm !== "function") return;
    const records = await this.storage.list({ prefix: "command:" });
    const pending = [...records.values()].filter((record) =>
      ["pending", "delivered"].includes(record?.status));
    const probeAt = this.supportsStandby ? this.standbyDeadline() : Number.POSITIVE_INFINITY;
    if (pending.length === 0 && !Number.isFinite(probeAt)) {
      if (typeof this.storage.deleteAlarm === "function") await this.storage.deleteAlarm();
      return;
    }
    const next = pending.reduce((minimum, record) => {
      const candidate = Math.min(
        record.retry_due_at_ms ?? this.commandRetryAt(record),
        Number.isFinite(record.rescue_due_at_ms) && !record.rescue_command_id
          ? record.rescue_due_at_ms
          : Number.POSITIVE_INFINITY,
        record.expires_at_ms,
      );
      return Math.min(minimum, candidate);
    }, probeAt);
    if (!Number.isFinite(next)) return;
    if (preserveEarlier && pending.length) await this.scheduleEarlier(next);
    else await this.storage.setAlarm(next);
  }
}

function sameCommandIntent(left, right) {
  if (left?.type !== right?.type) return false;
  if (!matchesTarget(left?.target_agent_id, right?.target_agent_id)) return false;
  if (left?.type !== "call_control" && (left?.number !== right?.number || left?.message !== right?.message)) return false;
  if (left?.type === "dtmf") return stringValue(left.call?.call_uuid).toLowerCase() === stringValue(right.call?.call_uuid).toLowerCase()
    && (Number(left.call?.generation)||1) === (Number(right.call?.generation)||1);
  if (["dial", "send_sms"].includes(left?.type) &&
      stringValue(left.sim_account) !== stringValue(right.sim_account)) return false;
  if (left?.type !== "call_control") return true;
  return left.action === right.action &&
    left.owner === right.owner &&
    stringValue(left.call?.call_id) === stringValue(right.call?.call_id) &&
    stringValue(left.call?.call_uuid).toLowerCase() === stringValue(right.call?.call_uuid).toLowerCase() &&
    (Number(left.call?.generation) || 1) === (Number(right.call?.generation) || 1);
}

async function connectCallMedia(request, env, callUUID) {
  if (!UUID_PATTERN.test(callUUID)) return jsonResponse(400, { error: "invalid call UUID" });
  if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") {
    return jsonResponse(426, { error: "websocket upgrade required" });
  }
  const url = new URL(request.url);
  const role = url.searchParams.get("role") || "";
  if (role !== "agent" && !MEDIA_CLIENT_ROLES.has(role)) {
    return jsonResponse(400, { error: "invalid media role" });
  }
  const token = url.searchParams.get("token") || "";
  const call = await readRelayRecord(env, `call:${callUUID}`);
  if (!call || !constantTimeEqual(call.secret_hash, await sha256Hex(token))) {
    return jsonResponse(401, { error: "call authentication failed" });
  }
  const expiresAt = Date.parse(call.media_expires_at || call.expires_at);
  if (!Number.isFinite(expiresAt) || expiresAt < Date.now() - 5_000) {
    return jsonResponse(410, { error: "call expired" });
  }
  if (!env.MEDIA) return jsonResponse(503, { error: "media relay unavailable" });

  const id = env.MEDIA.idFromName(callUUID.toLowerCase());
  const stub = env.MEDIA.get(id);
  const headers = new Headers(request.headers);
  headers.set("x-airsim-role", role);
  headers.set("x-airsim-call-id", call.call_id || "");
  headers.set("x-airsim-call-uuid", callUUID.toLowerCase());
  headers.set("x-airsim-generation", String(call.generation || 1));
  const forwarded = new Request("https://media.internal/session", { headers });
  return stub.fetch(forwarded);
}

// One 20 ms PCM frame is 320 bytes. V1 carries an extra 20-byte ASPM header.
// Observe framing only, never retain samples or change what is forwarded.
function mediaFrameCount(message) {
  if (message.byteLength % 320 === 0) return message.byteLength / 320;
  if (message.byteLength !== 340) return 0;
  const header = new Uint8Array(message.buffer ?? message, message.byteOffset ?? 0, 8);
  return header[0] === 65 && header[1] === 83 && header[2] === 80 && header[3] === 77
    && header[4] === 1 && header[6] === 0 && header[7] === 20 ? 1 : 0;
}

function mediaCounters() {
  return {
    packets: 0, wire_bytes: 0, rx_frames: 0, rx_bytes: 0, tx_frames: 0, tx_bytes: 0,
    invalid: 0, no_owner: 0, wrong_owner: 0, no_peer: 0, write_failed: 0,
  };
}

function mediaTraceTag(id) {
  return typeof id === "string" && UUID_PATTERN.test(id) ? id.slice(0, 8).toLowerCase() : "";
}

// Observe transport only. Ringback, short transitions and calls without an
// explicit carrier signal must never count as missing caller speech.
function uplinkObservation(stats, elapsed) {
  if (stats.carrier_phase !== "active" || !stats.owner || elapsed < 4500
      || stats.downlink.tx_frames < 125) return "unclassified";
  const up = stats.uplink;
  if (up.wrong_owner || up.invalid || up.no_owner) return "rejected_or_invalid";
  if (!up.rx_frames) return "no_ingress";
  if (up.no_peer) return "missing_peer";
  if (up.write_failed) return "send_failed";
  return up.rx_frames * 20 < elapsed * 0.75 ? "sparse" : "enqueued";
}

export class CallMediaSession {
  constructor(state, env) {
    this.state = state;
    this.env = env;
    // A Durable Object is scoped to a single call. Counters are best effort
    // across hibernation; keep the media path free of timers and storage writes.
    this.mediaWindow = null;
    this.carrierPhase = "unknown";
    this.phaseAgent = null;
  }

  async fetch(request) {
    if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") {
      return jsonResponse(426, { error: "websocket upgrade required" });
    }
    const role = request.headers.get("x-airsim-role");
    if (role !== "agent" && !MEDIA_CLIENT_ROLES.has(role)) {
      return jsonResponse(400, { error: "invalid media role" });
    }
    let inheritsOwnership = false;
    let inheritedPendingControl = "";
    for (const existing of this.state.getWebSockets(role)) {
      const attachment = existing.deserializeAttachment() || {};
      inheritsOwnership ||= attachment.owner === true;
      if (typeof attachment.pendingControl === "string" && attachment.pendingControl) {
        inheritedPendingControl = attachment.pendingControl;
      }
      existing.close(4001, "replaced by a newer connection");
    }
    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    server.serializeAttachment({
      role,
      owner: inheritsOwnership,
      pendingControl: inheritedPendingControl,
      callID: request.headers.get("x-airsim-call-id") || "",
      callUUID: request.headers.get("x-airsim-call-uuid") || "",
      generation: Number(request.headers.get("x-airsim-generation")) || 1,
    });
    this.state.acceptWebSocket(server, [role]);
    if (inheritsOwnership) this.mediaStats(server.deserializeAttachment(), role).inherited++;
    if (role === "agent") {
      this.resetCarrierPhase();
      this.phaseAgent = server;
      this.flushPendingControls(server);
    }
    this.broadcastStatus("peer_connected", role);
    return new Response(null, { status: 101, webSocket: client });
  }

  webSocketMessage(socket, message) {
    const attachment = socket.deserializeAttachment() || {};
    const role = attachment.role;
    if (role !== "agent" && !MEDIA_CLIENT_ROLES.has(role)) {
      socket.close(1008, "missing media role");
      return;
    }
    const binary = typeof message !== "string";
    const size = binary ? message.byteLength : encoder.encode(message).byteLength;
    if (size <= 0 || size > 64 * 1024) {
      if (binary) this.recordBinary(attachment, this.ownerRole(), message, 0, 0, true);
      socket.close(1009, "media frame too large");
      return;
    }
    const owner = this.ownerRole();
    if (role !== "agent" && !this.acceptClientMessage(socket, role, message, owner)) {
      if (binary) this.recordBinary(attachment, owner, message, 0, 0);
      return;
    }
    const outbound = role === "agent" ? message : bindMediaOwner(message, role);
    if (role === "agent" && !binary) this.observeCarrierPhase(socket, attachment, message, owner);
    const control = role === "agent" ? null : callControlMetadata(outbound);
    if (control) this.logControl("received", attachment, control);
    const peers = this.mediaPeers(role, owner);
    if (role !== "agent" && peers.length === 0 && this.isControlMessage(outbound)) {
      const current = socket.deserializeAttachment() || {};
      socket.serializeAttachment({ ...current, role, pendingControl: outbound });
      this.logControl("queued", attachment, control);
      try { socket.send(callControlReceipt("action_queued", control)); } catch {}
      return;
    }
    let failed = 0;
    for (const peer of peers) {
      try { peer.send(outbound); } catch { failed++; }
    }
    if (binary) this.recordBinary(attachment, owner, message, peers.length, failed);
    if (role !== "agent" && peers.length > 0 && this.isControlMessage(outbound)) {
      const current = socket.deserializeAttachment() || {};
      socket.serializeAttachment({ ...current, role, pendingControl: "" });
      this.logControl("forwarded", attachment, control);
      try { socket.send(callControlReceipt("action_forwarded", control)); } catch {}
    }
  }

  acceptClientMessage(socket, role, message, owner = this.ownerRole()) {
    if (owner && owner !== role) {
      try { socket.send(JSON.stringify({ status: "ownership_lost", owner })); } catch {}
      return false;
    }
    if (typeof message !== "string") return owner === role;
    let action = "";
    try { action = JSON.parse(message)?.action || ""; } catch { return false; }
    if (action === "answer") {
      if (!owner) this.claimOwner(socket, role);
      return true;
    }
    // 未接听时任一系统界面都可以拒接；接通后只有媒体所有者可以挂断。
    if (action === "reject") return !owner || owner === role;
    if (action === "end") return owner === role;
    return owner === role;
  }

  claimOwner(socket, role) {
    const current = socket.deserializeAttachment() || {};
    socket.serializeAttachment({ ...current, role, owner: true });
    this.mediaStats(current, role).claimed++;
    for (const peer of this.state.getWebSockets()) {
      if (peer === socket) continue;
      const attachment = peer.deserializeAttachment() || {};
      if (!MEDIA_CLIENT_ROLES.has(attachment.role)) continue;
      try { peer.send(JSON.stringify({ status: "ownership_lost", owner: role })); } catch {}
      try { peer.close(4002, "answered on another device"); } catch {}
    }
    this.broadcastStatus("owner_claimed", role);
  }

  isControlMessage(message) {
    if (typeof message !== "string") return false;
    try { return ["answer", "reject", "end"].includes(JSON.parse(message)?.action); }
    catch { return false; }
  }

  flushPendingControls(agentSocket) {
    for (const role of MEDIA_CLIENT_ROLES) {
      for (const client of this.state.getWebSockets(role)) {
        const attachment = client.deserializeAttachment() || {};
        if (typeof attachment.pendingControl !== "string" || !attachment.pendingControl) continue;
        try {
          agentSocket.send(attachment.pendingControl);
          client.serializeAttachment({ ...attachment, pendingControl: "" });
          const control = callControlMetadata(attachment.pendingControl);
          this.logControl("forwarded_after_reconnect", attachment, control);
          client.send(callControlReceipt("action_forwarded", control));
        } catch {}
      }
    }
  }

  ownerRole() {
    for (const socket of this.state.getWebSockets()) {
      const attachment = socket.deserializeAttachment() || {};
      if (attachment.owner === true && MEDIA_CLIENT_ROLES.has(attachment.role)) {
        return attachment.role;
      }
    }
    return "";
  }

  mediaPeers(role, owner = this.ownerRole()) {
    if (role !== "agent") return this.state.getWebSockets("agent");
    if (owner) return this.state.getWebSockets(owner);
    return [...this.state.getWebSockets("watch"), ...this.state.getWebSockets("iphone")];
  }

  // Only the authenticated Agent's matching identity can label a window.
  // The label is best effort and never drives routing, ownership or controls.
  observeCarrierPhase(socket, attachment, message, owner) {
    if (this.phaseAgent && socket !== this.phaseAgent) return;
    let control;
    try { control = JSON.parse(message); } catch { return; }
    if (!attachment.callID || !attachment.callUUID || typeof control?.call_uuid !== "string" || control.action != null
        || control.call_uuid.toLowerCase() !== attachment.callUUID.toLowerCase()
        || control.call_id !== attachment.callID || control.generation !== attachment.generation) return;
    let phase;
    if (control.status === "active") {
      if (control.carrier_state != null && !["held", "active"].includes(control.carrier_state)) return;
      phase = control.carrier_state === "held" ? "held" : "active";
    } else if (["early_media", "early_media_ready_v1"].includes(control.status)
        && this.carrierPhase === "unknown") {
      phase = "early";
    } else return;
    if (phase === this.carrierPhase) return;
    this.phaseAgent = socket;
    const previous = this.mediaWindow;
    if (previous && (previous.uplink.packets || previous.downlink.packets)) {
      this.flushMediaStats("phase_changed");
    }
    this.carrierPhase = phase;
    const next = this.mediaStats(attachment, owner);
    next.carrier_phase = phase;
    next.started = Date.now();
  }

  resetCarrierPhase(socket) {
    if (socket && socket !== this.phaseAgent) return;
    this.flushMediaStats("agent_changed");
    this.phaseAgent = null;
    this.carrierPhase = "unknown";
  }

  mediaStats(attachment, owner) {
    if (this.mediaWindow && this.mediaWindow.owner !== owner) this.flushMediaStats("owner_changed");
    if (!this.mediaWindow) {
      this.mediaWindow = {
        started: Date.now(), call_tag: mediaTraceTag(attachment.callUUID),
        carrier_phase: this.carrierPhase,
        owner, claimed: 0, inherited: 0, uplink: mediaCounters(), downlink: mediaCounters(),
      };
    }
    return this.mediaWindow;
  }

  recordBinary(attachment, owner, message, peers, failed, rejectedSize = false) {
    const stats = this.mediaStats(attachment, owner);
    const up = attachment.role !== "agent";
    const direction = up ? stats.uplink : stats.downlink;
    const frames = rejectedSize ? 0 : mediaFrameCount(message);
    direction.packets++;
    direction.wire_bytes += message.byteLength;
    if (!frames) direction.invalid++;
    direction.rx_frames += frames;
    direction.rx_bytes += frames * 320;
    if (!rejectedSize) {
      if (up && !owner) direction.no_owner++;
      else if (up && owner !== attachment.role) direction.wrong_owner++;
      else if (!peers) direction.no_peer++;
      // A successful send is evidence of local enqueue only. Before an owner
      // exists, one Agent packet can legitimately fan out to multiple peers.
      direction.write_failed += failed;
      direction.tx_frames += frames * (peers - failed);
      direction.tx_bytes += frames * 320 * (peers - failed);
    }
    if (rejectedSize) this.flushMediaStats("invalid_size", attachment.role);
    else if (Date.now() - stats.started >= 5000) this.flushMediaStats("interval");
  }

  flushMediaStats(stage, disconnectedRole) {
    if (!this.mediaWindow) return;
    const { started, ...summary } = this.mediaWindow;
    this.mediaWindow = null;
    const elapsed = Math.max(0, Date.now() - started);
    console.log(JSON.stringify({
      event: "call_media_stats", stage, ...summary, owner: summary.owner || "none",
      disconnected_role: disconnectedRole, elapsed_ms: elapsed,
      uplink_observation: uplinkObservation(summary, elapsed),
    }));
  }

  webSocketClose(socket, code, reason) {
    const role = socket.deserializeAttachment()?.role || "unknown";
    this.flushMediaStats("close", role);
    if (role === "agent") this.resetCarrierPhase(socket);
    try { socket.close(code, reason); } catch {}
    this.broadcastStatus("peer_disconnected", role);
  }

  logControl(stage, attachment, control) {
    if (!control) return;
    // Keep receipts intact, but correlate server logs with the authenticated
    // call instead of logging arbitrary client-supplied IDs or trace strings.
    console.log(JSON.stringify({
      event: "call_control_trace", stage, role: attachment.role, action: control.action,
      generation: attachment.generation,
      call_tag: mediaTraceTag(attachment.callUUID), command_tag: mediaTraceTag(control.command_id),
    }));
  }

  webSocketError(socket) {
    const role = socket.deserializeAttachment()?.role || "unknown";
    this.flushMediaStats("error", role);
    if (role === "agent") this.resetCarrierPhase(socket);
    try { socket.close(1011, "media relay error"); } catch {}
    this.broadcastStatus("peer_disconnected", role);
  }

  broadcastStatus(event, role) {
    const message = JSON.stringify({ event, role });
    for (const peer of this.state.getWebSockets()) {
      try { peer.send(message); } catch {}
    }
  }
}

export function bindMediaOwner(message, role) {
  if (typeof message !== "string" || !MEDIA_CLIENT_ROLES.has(role)) return message;
  try {
    const value = JSON.parse(message);
    if (!["answer", "reject", "end"].includes(value?.action)) return message;
    return JSON.stringify({ ...value, owner: role });
  } catch {
    return message;
  }
}

export function callControlMetadata(message) {
  if (typeof message !== "string") return null;
  try {
    const value = JSON.parse(message);
    if (!["answer", "reject", "end"].includes(value?.action)) return null;
    return {
      action: stringValue(value.action),
      call_id: stringValue(value.call_id),
      call_uuid: stringValue(value.call_uuid).toLowerCase(),
      generation: Number.isSafeInteger(value.generation) && value.generation > 0 ? value.generation : 1,
      command_id: stringValue(value.command_id).toLowerCase(),
      trace_id: stringValue(value.trace_id).slice(0, 128),
    };
  } catch {
    return null;
  }
}

function callControlReceipt(status, control) {
  return JSON.stringify({ status, ...(control || {}) });
}

async function registerDevice(request, env, claim = false) {
  const device = await readJSON(request);
  const invite = device.invite;
  if (claim) delete device.invite;
  const validationError = privateEnabled(env) ? privateRegistrationError(device, env.ALLOWED_BUNDLE_ID)
    : validateRegistration(device, env.ALLOWED_BUNDLE_ID);
  if (validationError) return jsonResponse(400, { error: validationError });

  const secretHash = await sha256Hex(device.device_secret);
  const existing = await readDeviceRecord(env, device.device_id.trim());
  if (privateEnabled(env) && (claim ? !await checkPrivateClaim(env, device, invite) : !existing)) {
    return jsonResponse(403, { error: "valid invitation required" });
  }
  if (existing && !constantTimeEqual(existing.secret_hash, secretHash)) {
    return jsonResponse(401, { error: "device authentication failed" });
  }

  const record = {
    device_id: device.device_id.trim(),
    secret_hash: secretHash,
    voip_token: (device.voip_token || "").toLowerCase(),
    alert_token: (device.alert_token || "").toLowerCase(),
    watch_voip_token: (device.watch_voip_token || "").toLowerCase(),
    watch_bundle_id: stringValue(device.watch_bundle_id),
    live_activity_push_to_start_token: (device.live_activity_push_to_start_token || "").toLowerCase(),
    // Older clients omit this capability and retain legacy call activities.
    // Agent re-registration may omit newer iOS fields, so preserve the opt-in.
    live_activity_presentation: device.live_activity_presentation === "agent_status"
      ? "agent_status" : (existing?.live_activity_presentation || "call"),
    bundle_id: device.bundle_id,
    environment: device.environment,
    registered_at: new Date().toISOString(),
    media_transport_requested: MEDIA_TRANSPORTS.has(device.media_transport)
      ? device.media_transport : (existing?.media_transport_requested || "legacy_pcm"),
    app_media_capabilities: normalizedMediaCapabilities(
      device.app_media_capabilities ?? existing?.app_media_capabilities,
    ),
    agent_media_capabilities: normalizedMediaCapabilities(
      device.agent_media_capabilities ?? existing?.agent_media_capabilities,
    ),
    force_legacy_pcm: device.force_legacy_pcm === true,
  };
  record.media_transport = assignedMediaTransport(record, env);
  await writeDeviceRecord(env, record.device_id, record);
  await recordDashboardEvent(env, {
    type: "registration", device_id: record.device_id, status: "delivered",
    channel: "relay", environment: record.environment,
  });
  // Keep the public response shape stable for older App/Agent builds. The
  // negotiated transport lives in the device record and each call descriptor.
  return jsonResponse(200, { registered: true });
}

async function registerLiveActivity(request, env) {
  const value = await readJSON(request);
  const authenticated = await authenticate(value, env);
  if (authenticated.response) return authenticated.response;
  if (!nonEmpty(value.activity_id) || value.activity_id.length > 128 ||
      typeof value.call_id !== "string" || value.call_id.length > 128 ||
      !TOKEN_PATTERN.test(value.update_token || "")) {
    return jsonResponse(400, { error: "invalid live activity registration" });
  }
  await writeRelayState(
    env,
    `liveactivity:current:${authenticated.device.device_id}`,
    JSON.stringify({
      activity_id: value.activity_id,
      call_id: value.call_id,
      update_token: value.update_token.toLowerCase(),
      updated_at: new Date().toISOString(),
    }),
    8 * 60 * 60,
  );
  return jsonResponse(200, { registered: true });
}

async function receiveCall(request, env) {
  const call = await readJSON(request);
  const authenticated = await authenticate(call, env);
  if (authenticated.response) return authenticated.response;
  const agentID = routingV2(request) ? parseAgentID(call.agent_id) : null;
  if (!privateEnabled(env) && !authenticated.device.voip_token && !authenticated.device.watch_voip_token) {
    return jsonResponse(409, { error: "VoIP token unavailable" });
  }

  const now = Date.now();
  const expiresAt = Date.parse(call.expires_at);
  const callSecretSupplied = typeof call.call_secret === "string" && call.call_secret.length > 0;
  const mediaReady = typeof call.call_secret === "string" &&
    call.call_secret.length >= 24 && call.call_secret.length <= 256;
  const generation = Number.isSafeInteger(call.generation) && call.generation > 0
    ? call.generation
    : 1;
  const mediaTransport = assignedMediaTransport(authenticated.device, env, call.media_transport);
  if (call.event !== "incoming_call" || !nonEmpty(call.call_id) ||
      !UUID_PATTERN.test(call.call_uuid || "") || !Number.isFinite(expiresAt) ||
      (privateEnabled(env) && (!agentID || !mediaReady || expiresAt <= now || call.call_id.length > 256 ||
        typeof call.expires_at !== "string" || call.expires_at.length > 64 ||
        (call.issued_at != null && (typeof call.issued_at !== "string" || call.issued_at.length > 64)) ||
        stringValue(call.caller_name).length > 128 || stringValue(call.number).length > 128)) ||
      (callSecretSupplied && !mediaReady) ||
      expiresAt <= now - 5_000 || expiresAt > now + 120_000) {
    return jsonResponse(400, { error: "invalid incoming call" });
  }

  const existingCall = await bestEffortReadRelayRecord(env, `call:${call.call_uuid.toLowerCase()}`);
  if (existingCall && (existingCall.device_id !== authenticated.device.device_id ||
      !matchesTarget(existingCall.agent_id, agentID))) {
    return jsonResponse(403, { error: "wrong_agent" });
  }
  const lifecycleKey = callLifecycleKey(authenticated.device.device_id, agentID, call.call_uuid);
  const lifecycle = applyCallLifecycle(await readScopedCallLifecycle(env, lifecycleKey,
    authenticated.device.device_id, call.call_uuid), {
    call_id: call.call_id.trim(),
    call_uuid: call.call_uuid.toLowerCase(),
    generation,
    phase: "ringing",
    source: "agent",
    timestamp: nonEmpty(call.issued_at) && Number.isFinite(Date.parse(call.issued_at))
      ? call.issued_at : new Date(now).toISOString(),
    trace_id: nonEmpty(call.trace_id) ? call.trace_id : null,
    failure: null,
  });
  if (!lifecycle.accepted) {
    console.warn("incoming call lifecycle rejected", { reason: lifecycle.reason });
    return jsonResponse(409, { accepted: false, reason: lifecycle.reason, lifecycle: lifecycle.snapshot });
  }
  const storeCall = privateEnabled(env) ? writeRelayState : bestEffortWriteRelayState;
  await storeCall(env, lifecycleKey, JSON.stringify(lifecycle.snapshot), 5 * 60 * 60);

  const voipDedupeKey = `dedupe:call:voip:${authenticated.device.device_id}:${call.call_uuid}`;
  const watchDedupeKey = `dedupe:call:watch:${authenticated.device.device_id}:${call.call_uuid}`;
  const alertDedupeKey = `dedupe:call:alert:${authenticated.device.device_id}:${call.call_uuid}`;
  const activityDedupeKey = `dedupe:call:liveactivity:${authenticated.device.device_id}:${call.call_uuid}`;
  const voipDuplicate = !authenticated.device.voip_token ||
    Boolean(await bestEffortReadRelayState(env, voipDedupeKey));
  const watchDuplicate = !mediaReady || !authenticated.device.watch_voip_token ||
    Boolean(await bestEffortReadRelayState(env, watchDedupeKey));
  let alertDuplicate = !authenticated.device.alert_token ||
    Boolean(await bestEffortReadRelayState(env, alertDedupeKey));
  const currentActivity = await bestEffortReadRelayRecord(
    env,
    `liveactivity:current:${authenticated.device.device_id}`,
  );
  const activityToken = authenticated.device.live_activity_presentation === "agent_status" ? ""
    : (currentActivity?.update_token || authenticated.device.live_activity_push_to_start_token || "");
  const activityDuplicate = !activityToken || Boolean(await bestEffortReadRelayState(env, activityDedupeKey));
  let activityPushed = false;

  const mediaURL = `${(privateEnabled(env) ? env.PRIVATE_ORIGIN : new URL(request.url).origin).replace(/^http/, "ws")}/v1/calls/${call.call_uuid}/connect`;
  if (mediaReady) {
    await storeCall(env, `call:${call.call_uuid.toLowerCase()}`, JSON.stringify({
      device_id: authenticated.device.device_id,
      call_id: call.call_id,
      call_uuid: call.call_uuid.toLowerCase(),
      generation,
      direction: "incoming",
      agent_id: agentID,
      secret_hash: await sha256Hex(call.call_secret),
      expires_at: call.expires_at,
      media_expires_at: new Date(now + 4 * 60 * 60 * 1000).toISOString(),
      media_transport: mediaTransport,
    }), 5 * 60 * 60);
  }

  const voipPayload = {
    aps: { "content-available": 1 },
    event: "incoming_call",
    agent_id: agentID,
    call_id: call.call_id,
    call_uuid: call.call_uuid,
    generation,
    number: stringValue(call.number),
    caller_name: stringValue(call.caller_name),
    issued_at: call.issued_at,
    expires_at: call.expires_at,
    ...(mediaReady ? { call_secret: call.call_secret, media_url: mediaURL } : {}),
    media_transport: mediaTransport,
  };

  if (privateEnabled(env)) {
    return publishPrivateEvent(env, call, "call", { ...voipPayload,
      slot_index: Number.isInteger(call.slot_index) ? call.slot_index : -1 });
  }

  let voipPushed = false;
  let watchPushed = false;
  try {
    if (!voipDuplicate) {
      await sendAPNs(env, authenticated.device, authenticated.device.voip_token, {
        topic: `${authenticated.device.bundle_id}.voip`,
        pushType: "voip",
        priority: "10",
        expiration: Math.floor(expiresAt / 1000),
        collapseID: call.call_uuid,
        payload: voipPayload,
      });
      await bestEffortWriteRelayState(env, voipDedupeKey, "1", 180);
      voipPushed = true;
    }
  } catch (error) {
    // The ordinary alert below must still be attempted when the VoIP token is
    // stale or APNs rejects the VoIP push.
    console.error("APNs VoIP delivery failed", safeError(error));
  }

  try {
    if (!watchDuplicate) {
      await sendAPNs(env, authenticated.device, authenticated.device.watch_voip_token, {
        topic: `${authenticated.device.watch_bundle_id}.voip`,
        pushType: "voip",
        priority: "10",
        expiration: Math.floor(expiresAt / 1000),
        collapseID: call.call_uuid,
        payload: voipPayload,
      });
      await bestEffortWriteRelayState(env, watchDedupeKey, "1", 180);
      watchPushed = true;
    }
  } catch (error) {
    console.error("APNs watch VoIP delivery failed", safeError(error));
  }

  // One iPhone ringing surface: CallKit via VoIP, or an ordinary fallback.
  // A successful prior VoIP delivery also owns retries. Watch delivery does not
  // suppress the iPhone fallback when its own token is missing/rejected.
  const iphoneVoIPDelivered = voipPushed || (Boolean(authenticated.device.voip_token) && voipDuplicate);
  alertDuplicate ||= iphoneVoIPDelivered;
  let alertPushed = false;
  try {
    if (!alertDuplicate) {
      const displayName = stringValue(call.caller_name) || stringValue(call.number) || "未知号码";
      const alertBody = [stringValue(call.caller_name) && stringValue(call.number) && displayName !== stringValue(call.number)
        ? `${displayName} · ${stringValue(call.number)}` : displayName,
        Number.isInteger(call.slot_index) && call.slot_index >= 0 ? `SIM ${call.slot_index + 1}` : ""
      ].filter(Boolean).join(" · ");
      const alertPayload = {
        aps: {
          alert: { title: "AirSIM 来电", body: alertBody },
          sound: "default",
          category: "AIRSIM_INCOMING_CALL_MIRROR",
          "thread-id": `airsim-call-${call.call_uuid}`,
          "interruption-level": "time-sensitive",
        },
        event: "incoming_call_mirror",
        generation: call.generation || 1,
        agent_id: agentID,
        slot_index: Number.isInteger(call.slot_index) ? call.slot_index : -1,
        call_id: call.call_id,
        call_uuid: call.call_uuid,
        number: stringValue(call.number),
        caller_name: stringValue(call.caller_name),
        issued_at: call.issued_at,
        expires_at: call.expires_at,
      };
      try {
        await sendAPNs(env, authenticated.device, authenticated.device.alert_token, {
          topic: authenticated.device.bundle_id,
          pushType: "alert",
          priority: "10",
          expiration: Math.floor(expiresAt / 1000),
          collapseID: call.call_uuid,
          payload: alertPayload,
        });
        await bestEffortWriteRelayState(env, alertDedupeKey, "1", 180);
        alertPushed = true;
      } catch (error) {
        // CallKit/VoIP may already have failed. Do not let the ordinary alert
        // prevent the remaining delivery attempts.
        console.error("APNs call alert delivery failed", safeError(error));
      }
    }

    if (!activityDuplicate) {
      const isUpdate = Boolean(currentActivity?.update_token);
      try {
        await sendAPNs(env, authenticated.device, activityToken, {
          topic: `${authenticated.device.bundle_id}.push-type.liveactivity`,
          pushType: "liveactivity",
          priority: "10",
          expiration: Math.floor(expiresAt / 1000),
          collapseID: call.call_uuid,
          payload: liveActivityPayload({
            event: isUpdate ? "update" : "start",
            callID: call.call_id,
            number: stringValue(call.number),
            displayName: stringValue(call.caller_name) || stringValue(call.number) || "未知号码",
            phase: "incoming",
            startedAt: call.issued_at,
          }),
        });
        await bestEffortWriteRelayState(env, activityDedupeKey, "1", 180);
        activityPushed = true;
      } catch (error) {
        // Live Activity 是来电展示增强，token 失效不能反向破坏已经成功的 VoIP/CallKit。
        if (isUpdate) {
          await bestEffortDeleteRelayState(env, `liveactivity:current:${authenticated.device.device_id}`);
        }
        console.error("APNs Live Activity delivery failed", safeError(error));
      }
    }

    if (voipDuplicate && watchDuplicate && alertDuplicate && activityDuplicate) {
      return jsonResponse(202, { duplicate: true });
    }
    if (!voipPushed && !watchPushed && !alertPushed && !activityPushed) {
      await recordDashboardEvent(env, {
        type: "call", device_id: authenticated.device.device_id, status: "failed",
        channel: "relay", environment: authenticated.device.environment,
      });
      return jsonResponse(502, { error: "APNs delivery failed" });
    }
    await recordDashboardEvent(env, {
      type: "call", device_id: authenticated.device.device_id, status: "delivered",
      channel: voipPushed ? "iphone" : watchPushed ? "watch" : alertPushed ? "alert" : "live_activity",
      environment: authenticated.device.environment,
    });
    return jsonResponse(202, {
      pushed: true,
      voip_pushed: voipPushed,
      watch_pushed: watchPushed,
      alert_pushed: alertPushed,
      live_activity_pushed: activityPushed,
    });
  } catch (error) {
    await recordDashboardEvent(env, {
      type: "call", device_id: authenticated.device.device_id, status: "failed",
      channel: "relay", environment: authenticated.device.environment,
    });
    console.error("APNs incoming call delivery failed", safeError(error));
    return jsonResponse(502, { error: "APNs delivery failed" });
  }
}

async function receiveSMS(request, env) {
  const message = await readJSON(request);
  const authenticated = await authenticate(message, env);
  if (authenticated.response) return authenticated.response;
  if (!privateEnabled(env) && !authenticated.device.alert_token) {
    return jsonResponse(409, { error: "alert token unavailable" });
  }

  // An end-to-end encrypted SMS carries only an envelope; the Relay never sees its text.
  const encrypted = message.e2e !== undefined;
  const envelope = encrypted ? parseE2EEnvelope(message.e2e) : null;
  if (encrypted && !envelope) return jsonResponse(400, { error: "invalid encrypted SMS" });

  if (privateEnabled(env) && (typeof message.timestamp !== "string" || message.timestamp.length > 64)) {
    return jsonResponse(400, { error: "invalid incoming SMS" });
  }
  const timestamp = Date.parse(message.timestamp);
  const now = Date.now();
  if (message.event !== "incoming_sms" || !nonEmpty(message.delivery_id) ||
      (!encrypted && !nonEmpty(message.content)) || !Number.isFinite(timestamp) ||
      timestamp > now + 300_000) {
    return jsonResponse(400, { error: "invalid incoming SMS" });
  }
  const sender = nonEmpty(message.sender) ? message.sender.trim() : "未知号码";
  const simSlot = /^SIM [1-9][0-9]?$/.test(stringValue(message.sim_slot).trim())
    ? stringValue(message.sim_slot).trim() : "";
  // A carrier may deliver a newly received SMS hours after sending it.
  // Legacy agents have only the carrier time. A retry is never a new receipt.
  const receipt = message.received_at_ms;
  const hasReceipt = Number.isSafeInteger(receipt) && receipt > 0 && receipt <= now + 300_000;
  const history = (hasReceipt ? receipt : timestamp) < now - SMS_ALERT_WINDOW_MS;
  const channel = history ? "background" : "alert";
  const timing = { timestamp: message.timestamp, ...(hasReceipt ? { received_at_ms: receipt } : {}) };
  const encryptedPayload = envelope && encryptedSMSPayload({
    agentID: stringValue(message.agent_id), deliveryID: message.delivery_id,
    timing, envelope, history,
  });
  if (privateEnabled(env)) {
    if (!encryptedPayload || message.delivery_id.length > 256 ||
        Object.keys(message).some(key => !["event","device_id","device_secret","agent_id","delivery_id",
          "timestamp","received_at_ms","e2e"].includes(key)) ||
        Object.keys(message.e2e).some(key => !["v","n","ct","kid"].includes(key)))
      return jsonResponse(400, { error: "invalid encrypted SMS" });
    parseAgentID(message.agent_id);
    return publishPrivateEvent(env, message, "sms", encryptedPayload, { history });
  }
  // The Relay cannot shorten ciphertext, so an envelope that can never fit is rejected here,
  // before its delivery ID is marked as seen. Android drops an SMS only on the Relay's exact
  // 400 bodies (CloudSMSUploader.rejected), so both e2e error strings are an interface: keep them.
  if (encryptedPayload &&
      encoder.encode(JSON.stringify(encryptedPayload)).byteLength > MAX_APNS_PAYLOAD_BYTES) {
    return jsonResponse(400, { error: "encrypted SMS too large" });
  }

  const payload = encryptedPayload || fittedSMSPayload(message.content, (content, truncated) => ({
    aps: history ? { "content-available": 1 } : {
      alert: { title: sender, subtitle: simSlot ? `接收于 ${simSlot}` : "SIM 未知", body: content },
      sound: "default",
      "thread-id": `airsim-sms-${sender}`.slice(0, 64),
      "content-available": 1,
      "mutable-content": 1,
    },
    event: "incoming_sms",
    delivery_id: message.delivery_id,
    agent_id: stringValue(message.agent_id),
    sender,
    sim_slot: simSlot,
    content,
    content_truncated: truncated,
    code: stringValue(message.code),
    ...timing,
  }));
  const dedupeKey = `dedupe:sms:${authenticated.device.device_id}:${stringValue(message.agent_id)}:${message.delivery_id}`;
  const delivery = await claimSMSDelivery(env, dedupeKey);
  if (delivery.status === "sent") return jsonResponse(202, { duplicate: true });
  // The original may still fail. Let Android retry instead of acknowledging it early.
  if (delivery.status !== "claimed") {
    return jsonResponse(503, { error: delivery.status === "pending"
      ? "SMS delivery in progress" : "SMS delivery status unavailable" });
  }
  try {
    await sendAPNs(env, authenticated.device, authenticated.device.alert_token, {
      topic: authenticated.device.bundle_id,
      pushType: channel,
      priority: history ? "5" : "10",
      expiration: Math.floor(now / 1000) + 24 * 60 * 60,
      collapseID: `${stringValue(message.agent_id)}:${message.delivery_id}`,
      payload,
    });
  } catch (error) {
    await delivery.finish(false);
    await recordDashboardEvent(env, {
      type: "sms", device_id: authenticated.device.device_id, status: "failed",
      channel, environment: authenticated.device.environment,
    });
    console.error("APNs SMS delivery failed", safeError(error));
    return jsonResponse(502, { error: "APNs delivery failed" });
  }
  await delivery.finish(true);
  await recordDashboardEvent(env, {
    type: "sms", device_id: authenticated.device.device_id, status: "delivered",
    channel, environment: authenticated.device.environment,
  });
  return jsonResponse(202, { pushed: true });
}

async function receiveAgentHeartbeat(request, env) {
  const heartbeat = await readJSON(request);
  if (heartbeat.event !== "agent_heartbeat" ||
      !["registered", "searching", "denied", "unregistered"].includes(heartbeat.cellular_state) ||
      typeof heartbeat.at_ok !== "boolean") {
    const authenticated = await authenticate(heartbeat, env);
    if (authenticated.response) return authenticated.response;
    return jsonResponse(400, { error: "invalid agent heartbeat" });
  }
  const agentID = stringValue(heartbeat.agent_id) || "legacy";
  const battery = batteryStatus(heartbeat.battery);
  const record = {
    received_at_ms: Date.now(),
    ...(battery ? { battery } : {}),
    agent_id: agentID,
    ...(heartbeat.command_routing_version === 1 ? {command_routing_version:1} : {}),
    ...(nonEmpty(heartbeat.agent_kind) ? { agent_kind: heartbeat.agent_kind.trim() } : {}),
    ...(nonEmpty(heartbeat.device_name) ? { device_name: heartbeat.device_name.trim() } : {}),
    ...(nonEmpty(heartbeat.manufacturer) ? { manufacturer: heartbeat.manufacturer.trim() } : {}),
    ...(nonEmpty(heartbeat.model) ? { model: heartbeat.model.trim() } : {}),
    // Heartbeats from current Agents always carry phone_number. An empty
    // value after a SIM swap is authoritative and must clear the old number;
    // older Agents that omit the field leave the previous value untouched.
    ...(Object.prototype.hasOwnProperty.call(heartbeat, "phone_number")
      ? { phone_number: stringValue(heartbeat.phone_number).trim() }
      : {}),
    ...(Array.isArray(heartbeat.sim_slots) ? { sim_slots: simSlots(heartbeat.sim_slots) } : {}),
    agent_version: stringValue(heartbeat.agent_version),
    at_ok: heartbeat.at_ok,
    cellular_state: heartbeat.cellular_state,
    cellular_registration: stringValue(heartbeat.cellular_registration),
    cellular_recovery: stringValue(heartbeat.cellular_recovery),
    ecm_carrier: stringValue(heartbeat.ecm_carrier),
    ...(Number.isInteger(heartbeat.signal_dbm) && heartbeat.signal_dbm >= -140 && heartbeat.signal_dbm <= -20
      ? { signal_dbm: heartbeat.signal_dbm,
          ...(Number.isSafeInteger(heartbeat.signal_observed_at_ms) && heartbeat.signal_observed_at_ms > 0 &&
              heartbeat.signal_observed_at_ms <= Date.now() + 60_000
            ? { signal_observed_at_ms: heartbeat.signal_observed_at_ms } : {}) }
      : {}),
  };
  // Heartbeat must stay on the Durable Object path. KV has a free daily
  // put() limit; writing every heartbeat there exhausts it and breaks online
  // status for all devices. KV remains a read-only fallback.
  const directResponse = await authenticateAndWriteAgentHeartbeat(env, heartbeat, agentID, record);
  if (directResponse) return directResponse;
  const authenticated = await authenticate(heartbeat, env);
  if (authenticated.response) return authenticated.response;
  await writeAgentHeartbeat(env, authenticated.device.device_id, agentID, record);
  return jsonResponse(202, { received: true });
}

function deviceStatusResponse(heartbeats, diagnostics = null) {
  const now = Date.now();
  const onlineWindowMS = 150_000;
  const agents = heartbeats
    .filter((item) => item && Number.isFinite(item.received_at_ms))
    .sort((left, right) => right.received_at_ms - left.received_at_ms)
    .map((item) => {
      const { received_at_ms: receivedAtMS, ...status } = item;
      if (diagnostics) {
        status.heartbeat_age_ms = Math.max(0, now - receivedAtMS);
        if (diagnostics.connected) status.command_connected = diagnostics.connected.has(status.agent_id);
      }
      return { ...status, cloud_online: now - receivedAtMS <= onlineWindowMS };
    });
  const heartbeat = heartbeats
    .filter((item) => item && Number.isFinite(item.received_at_ms) && now - item.received_at_ms <= onlineWindowMS)
    .sort((left, right) => right.received_at_ms - left.received_at_ms)[0];
  if (!heartbeat) {
    return jsonResponse(200, { cloud_online: false, agents, capabilities: { agent_command_routing: 1 } });
  }
  const { received_at_ms: _, ...publicStatus } = heartbeat;
  return jsonResponse(200, {
    cloud_online: true,
    capabilities: { agent_command_routing: 1 },
    ...publicStatus,
    active_agent_id: publicStatus.agent_id || "legacy",
    agents,
  });
}

async function receiveDeviceStatus(request, env) {
  const query = await readJSON(request);
  const kvDeviceID = String(query.device_id || "").trim();
  const kvDevice = await readDeviceRecordFromKV(env, kvDeviceID);
  if (kvDevice && !constantTimeEqual(kvDevice.secret_hash,
      await sha256Hex(String(query.device_secret || "")))) {
    return jsonResponse(401, { error: "unauthorized" });
  }
  let directResponse = null;
  try {
    directResponse = await authenticateAndReadAgentHeartbeats(env, query);
  } catch {
    // The status Durable Object can time out while the rest of Relay stays
    // healthy. Fall through to authenticated KV data below.
  }
  if (directResponse?.status === 401) return directResponse;
  let heartbeats;
  if (directResponse?.ok) {
    heartbeats = await directResponse.json();
    if (heartbeats.length === 0) {
      heartbeats = await readAgentHeartbeatsFromKV(env, query.device_id.trim());
    }
  } else {
    const authenticated = await authenticate(query, env);
    if (authenticated.response) return authenticated.response;
    heartbeats = await readAgentHeartbeatsFromKV(env, authenticated.device.device_id);
  }
  if (!privateEnabled(env)) return deviceStatusResponse(heartbeats);
  // Missing command diagnostics must not turn a successful heartbeat query into an outage.
  let connected;
  if (heartbeats.length && env.COMMANDS && kvDeviceID) {
    try {
      const stub = env.COMMANDS.get(env.COMMANDS.idFromName(kvDeviceID));
      const response = await stub.fetch(new Request("https://commands.internal/channel-state", {
        signal: AbortSignal.timeout(1200),
      }));
      if (response.ok) connected = new Set(await response.json());
    } catch { /* Older/unavailable command object: report unknown, not disconnected. */ }
  }
  return deviceStatusResponse(heartbeats, { connected });
}

async function receiveCallOwner(request, env) {
  const event = await readJSON(request);
  const authenticated = await authenticate(event, env);
  if (authenticated.response) return authenticated.response;
  if (!privateEnabled(env) && !authenticated.device.alert_token) {
    return jsonResponse(409, { error: "alert token unavailable" });
  }
  if (event.event !== "call_owner" || !nonEmpty(event.call_id) ||
      !UUID_PATTERN.test(event.call_uuid || "") || !CALL_OWNERS.has(event.owner) ||
      (event.phase !== "active" && event.phase !== "ended")) {
    return jsonResponse(400, { error: "invalid call ownership event" });
  }
  const generation = Number.isInteger(event.generation) && event.generation > 0 ? event.generation : 1;
  const agentID = stringValue(event.agent_id);
  if (privateEnabled(env)) {
    const call = await readRelayRecord(env, "call:" + event.call_uuid.toLowerCase());
    if (event.call_id.length > 256 || stringValue(event.number).length > 128 || stringValue(event.timestamp).length > 64)
      return jsonResponse(400, {error:"invalid call owner"});
    if (!call || call.device_id !== event.device_id || call.call_id !== event.call_id ||
        !matchesTarget(call.agent_id, parseAgentID(agentID)) ||
        call.generation !== generation) return jsonResponse(403, {error:"invalid call owner"});
  }
  const scope = JSON.stringify([authenticated.device.device_id, agentID, event.call_uuid, generation]);
  const dedupeKey = `dedupe:owner:${scope}:${event.phase}`;
  if (await readRelayState(env, dedupeKey)) return jsonResponse(202, { duplicate: true });

  const notificationKey = `call-notification:${scope}`;
  const observed = await bestEffortReadRelayRecord(env, notificationKey);
  // Terminal is monotonic for this agent/UUID/generation. A delayed active
  // event must not resurrect the UI after the authoritative terminal event.
  if (event.phase === "active" && observed?.ended) return jsonResponse(202, { stale: true });
  const missed = event.owner === "android" && event.phase === "ended"
    && event.direction === "incoming" && event.missed === true && observed?.answered !== true;
  await bestEffortWriteRelayState(env, notificationKey, JSON.stringify({
    answered: observed?.answered === true || event.phase === "active",
    ended: event.phase === "ended",
  }), 5 * 60 * 60);
  const payload = {
    aps: { "content-available": 1 },
    event: "call_owner",
    agent_id: agentID,
    call_id: event.call_id,
    call_uuid: event.call_uuid,
    owner: event.owner,
    phase: event.phase,
    direction: event.direction === "incoming" ? "incoming" : event.direction === "outgoing" ? "outgoing" : "",
    number: stringValue(event.number),
    slot_index: Number.isInteger(event.slot_index) ? event.slot_index : -1,
    timestamp: stringValue(event.timestamp),
    notification_status: missed ? "missed" : event.phase === "active" ? "answered" : "ended",
    missed,
    generation: Number.isInteger(event.generation) && event.generation > 0
      ? event.generation : 1,
  };
  if (missed) {
    payload.aps.alert = { title: "AirSIM 未接来电", body: [stringValue(event.number) || "未知号码",
      Number.isInteger(event.slot_index) && event.slot_index >= 0 ? `SIM ${event.slot_index + 1}` : ""
    ].filter(Boolean).join(" · ") };
    payload.aps["mutable-content"] = 1;
    // The call already rang. A missed-call record must not ring a second time.
    payload.aps.category = "AIRSIM_MISSED_CALL";
    payload.aps["thread-id"] = `airsim-call-${event.call_uuid}`;
  }
  if (privateEnabled(env)) return publishPrivateEvent(env, event, "owner", payload);
  try {
    await sendAPNs(env, authenticated.device, authenticated.device.alert_token, {
      topic: authenticated.device.bundle_id,
      pushType: missed ? "alert" : "background",
      priority: missed ? "10" : "5",
      expiration: Math.floor(Date.now() / 1000) + 120,
      collapseID: missed ? event.call_uuid : `${event.call_uuid}-${event.phase}`,
      payload,
    });
    await writeRelayState(env, dedupeKey, "1", 180);
    await recordDashboardEvent(env, {
      type: "call_owner", device_id: authenticated.device.device_id, status: "delivered",
      channel: event.owner === "watch" ? "watch"
        : (event.owner === "android" ? "android" : "iphone"),
      environment: authenticated.device.environment,
    });
    const currentActivity = await readRelayRecord(
      env,
      `liveactivity:current:${authenticated.device.device_id}`,
    );
    if (currentActivity?.update_token && authenticated.device.live_activity_presentation !== "agent_status") {
      await sendAPNs(env, authenticated.device, currentActivity.update_token, {
        topic: `${authenticated.device.bundle_id}.push-type.liveactivity`,
        pushType: "liveactivity",
        priority: "10",
        expiration: Math.floor(Date.now() / 1000) + 120,
        collapseID: `${event.call_uuid}-${event.phase}`,
        payload: liveActivityPayload({
          event: "update",
          callID: event.phase === "ended" ? "" : event.call_id,
          number: "",
          displayName: event.phase === "ended" ? "公网中继已连接" : "通话中",
          phase: event.phase === "ended" ? "cloud_standby" : "active",
          startedAt: new Date().toISOString(),
        }),
      });
    }
    return jsonResponse(202, { pushed: true });
  } catch (error) {
    console.error("APNs call ownership delivery failed", safeError(error));
    return jsonResponse(502, { error: "APNs delivery failed" });
  }
}

async function receiveCallState(request, env) {
  const event = await readJSON(request);
  if (routingV2(request)) {
    const auth = await authenticate(event,env);
    if (auth.response) return auth.response;
    const agentID = parseAgentID(event.agent_id);
    const call = await readRelayRecord(env, `call:${stringValue(event.call_uuid).toLowerCase()}`);
    if (!call || call.device_id !== auth.device.device_id) return jsonResponse(404,{error:"call not found"});
    if (!matchesTarget(call.agent_id,agentID)) return jsonResponse(403,{error:"wrong_agent"});
  }
  const authenticated = await authenticate(event, env);
  if (authenticated.response) return authenticated.response;
  const generation = Number.isInteger(event.generation) && event.generation > 0
    ? event.generation : 1;
  const source = nonEmpty(event.source) ? event.source.trim().toLowerCase() : "agent";
  const timestamp = nonEmpty(event.timestamp) ? event.timestamp : new Date().toISOString();
  if (event.event !== "call_state" || !nonEmpty(event.call_id) ||
      !UUID_PATTERN.test(event.call_uuid || "") ||
      !CALL_LIFECYCLE_PHASES.has(event.phase) || !CALL_LIFECYCLE_SOURCES.has(source) ||
      !Number.isFinite(Date.parse(timestamp))) {
    return jsonResponse(400, { error: "invalid call state event" });
  }
  const agentID = routingV2(request) ? parseAgentID(event.agent_id) : null;
  const lifecycleKey = callLifecycleKey(authenticated.device.device_id, agentID, event.call_uuid);
  const currentLifecycle = await readScopedCallLifecycle(env, lifecycleKey,
    authenticated.device.device_id, event.call_uuid);
  const transition = applyCallLifecycle(currentLifecycle, {
    call_id: event.call_id.trim(),
    call_uuid: event.call_uuid.toLowerCase(),
    generation,
    phase: event.phase,
    source,
    timestamp,
    trace_id: nonEmpty(event.trace_id) ? event.trace_id : null,
    failure: nonEmpty(event.failure) ? event.failure : null,
  });
  if (!transition.accepted) {
    return jsonResponse(409, { accepted: false, reason: transition.reason, lifecycle: transition.snapshot });
  }
  await writeRelayState(env, lifecycleKey, JSON.stringify(transition.snapshot), 5 * 60 * 60);
  if (privateEnabled(env)) {
    if (["active","ended","failed"].includes(event.phase)) {
      await closePrivateRing(env, event, agentID, event.call_uuid, generation);
    }
    return jsonResponse(202, { accepted: true, lifecycle: transition.snapshot });
  }
  const dedupeKey = `dedupe:call-state:${authenticated.device.device_id}:${event.call_uuid}:${generation}:${event.phase}`;
  if (await readRelayState(env, dedupeKey)) return jsonResponse(202, { duplicate: true });
  const currentActivity = await readRelayRecord(
    env,
    `liveactivity:current:${authenticated.device.device_id}`,
  );
  if (!currentActivity?.update_token || authenticated.device.live_activity_presentation === "agent_status") {
    await writeRelayState(env, dedupeKey, "1", 180);
    return jsonResponse(202, { accepted: true, lifecycle: transition.snapshot, live_activity_unavailable: true });
  }
  try {
    const activityPhase = event.phase === "ringing"
      ? "incoming"
      : (["ended", "failed"].includes(event.phase) ? "cloud_standby" : "active");
    await sendAPNs(env, authenticated.device, currentActivity.update_token, {
      topic: `${authenticated.device.bundle_id}.push-type.liveactivity`,
      pushType: "liveactivity",
      priority: "10",
      expiration: Math.floor(Date.now() / 1000) + 120,
      collapseID: `${event.call_uuid}-${event.phase}`,
      payload: liveActivityPayload({
        event: "update",
        callID: ["ended", "failed"].includes(event.phase) ? "" : event.call_id,
        number: "",
        displayName: ["ended", "failed"].includes(event.phase) ? "公网中继已连接" : "通话中",
        phase: activityPhase,
        startedAt: timestamp,
      }),
    });
    await writeRelayState(env, dedupeKey, "1", 180);
    return jsonResponse(202, { pushed: true });
  } catch (error) {
    console.error("APNs call state delivery failed", safeError(error));
    return jsonResponse(502, { error: "APNs delivery failed" });
  }
}

const CALL_LIFECYCLE_PHASES = new Set([
  "idle", "ringing", "connecting", "active", "ending", "ended", "failed",
]);
const CALL_LIFECYCLE_SOURCES = new Set(["app", "callkit", "agent", "relay"]);

// A lost terminal event must never block every future call on an iPhone. Keep
// ordering/tombstones per Agent AND call UUID; existing five-hour state TTL still
// bounds retention. Different calls no longer need to overwrite an active call.
function callLifecycleKey(deviceID, agentID, uuid) {
  return `call-lifecycle:v2:${deviceID}:${encodeURIComponent(agentID ?? "legacy")}:${uuid.toLowerCase()}`;
}

async function readScopedCallLifecycle(env, key, deviceID, uuid) {
  const scoped = await bestEffortReadRelayRecord(env, key);
  if (scoped) return scoped;
  // Migrate only the SAME call: preserve old terminal replay protection without
  // importing an unrelated stale ringing/active record into a new call.
  const legacy = await bestEffortReadRelayRecord(env, `call-lifecycle:${deviceID}`);
  return legacy?.call_uuid?.toLowerCase() === uuid.toLowerCase() ? legacy : null;
}

export function applyCallLifecycle(current, candidate) {
  const generation = Number(candidate?.generation || 0);
  if (!candidate || !nonEmpty(candidate.call_id) ||
      !UUID_PATTERN.test(candidate.call_uuid || "") || generation <= 0 ||
      !CALL_LIFECYCLE_PHASES.has(candidate.phase) || candidate.phase === "idle") {
    return { accepted: false, reason: "invalid_event", snapshot: current ?? null };
  }
  if (!current) return { accepted: true, snapshot: { ...candidate, generation } };
  const currentGeneration = Number(current.generation || 1);
  const sameIdentity = current.call_id === candidate.call_id &&
    current.call_uuid.toLowerCase() === candidate.call_uuid.toLowerCase();
  if (!sameIdentity) {
    if (!["ended", "failed"].includes(current.phase) ||
        !["ringing", "connecting"].includes(candidate.phase)) {
      return { accepted: false, reason: "identity_mismatch", snapshot: current };
    }
    return { accepted: true, snapshot: { ...candidate, generation } };
  }
  if (generation < currentGeneration) {
    return { accepted: false, reason: "stale_generation", snapshot: current };
  }
  if (generation > currentGeneration) {
    return { accepted: true, snapshot: { ...candidate, generation } };
  }
  if (Date.parse(candidate.timestamp) < Date.parse(current.timestamp)) {
    return { accepted: false, reason: "stale_timestamp", snapshot: current };
  }
  const allowed = {
    idle: ["ringing", "connecting", "active", "failed"],
    ringing: ["ringing", "connecting", "active", "ending", "ended", "failed"],
    connecting: ["connecting", "active", "ending", "ended", "failed"],
    active: ["active", "ending", "ended", "failed"],
    ending: ["ending", "ended", "failed"],
    ended: ["ended"],
    failed: ["failed"],
  };
  if (!(allowed[current.phase] || []).includes(candidate.phase)) {
    return { accepted: false, reason: "illegal_transition", snapshot: current };
  }
  return { accepted: true, snapshot: { ...candidate, generation } };
}

function normalizedMediaCapabilities(value) {
  const capabilities = Array.isArray(value) ? value : ["legacy_pcm"];
  const normalized = [...new Set(capabilities.filter((item) => MEDIA_TRANSPORTS.has(item)))];
  return normalized.includes("legacy_pcm") ? normalized : ["legacy_pcm", ...normalized];
}

function stableMediaRolloutBucket(deviceID) {
  let hash = 2166136261;
  for (const byte of encoder.encode(String(deviceID || ""))) {
    hash ^= byte;
    hash = Math.imul(hash, 16777619) >>> 0;
  }
  return hash % 100;
}

export function selectMediaTransport({
  deviceID,
  requested = "legacy_pcm",
  appCapabilities = ["legacy_pcm"],
  agentCapabilities = ["legacy_pcm"],
  relayCapabilities = ["legacy_pcm", "webrtc"],
  rolloutPercent = 0,
  forceLegacy = false,
} = {}) {
  if (forceLegacy || requested !== "webrtc") return "legacy_pcm";
  const app = normalizedMediaCapabilities(appCapabilities);
  const agent = normalizedMediaCapabilities(agentCapabilities);
  const relay = normalizedMediaCapabilities(relayCapabilities);
  if (!app.includes("webrtc") || !agent.includes("webrtc") || !relay.includes("webrtc")) {
    return "legacy_pcm";
  }
  const percentage = Math.max(0, Math.min(100, Number(rolloutPercent) || 0));
  return stableMediaRolloutBucket(deviceID) < percentage ? "webrtc" : "legacy_pcm";
}

function assignedMediaTransport(device, env, requestedOverride = "") {
  const relayCapabilities = env.WEBRTC_TRANSPORT_READY === "true"
    ? ["legacy_pcm", "webrtc"]
    : ["legacy_pcm"];
  return selectMediaTransport({
    deviceID: device.device_id,
    requested: MEDIA_TRANSPORTS.has(requestedOverride)
      ? requestedOverride
      : device.media_transport_requested,
    appCapabilities: device.app_media_capabilities,
    agentCapabilities: device.agent_media_capabilities,
    relayCapabilities,
    rolloutPercent: env.WEBRTC_ROLLOUT_PERCENT,
    forceLegacy: device.force_legacy_pcm === true,
  });
}

function liveActivityPayload({ event, callID, number, displayName, phase, startedAt }) {
  const parsedStartedAt = Date.parse(startedAt);
  const contentState = {
    callID,
    number,
    displayName,
    phase,
    // Swift Codable 的 Date 默认使用 2001-01-01 reference date 秒数。
    startedAt: (Number.isFinite(parsedStartedAt) ? parsedStartedAt : Date.now()) / 1000 - 978307200,
  };
  const aps = {
    timestamp: Math.floor(Date.now() / 1000),
    event,
    "content-state": contentState,
  };
  if (event === "start") {
    // iOS 18+ 要求显式请求该活动自己的 update token；App 随后会回传 Relay。
    aps["input-push-token"] = 1;
    aps["attributes-type"] = "AirSIMCallActivityAttributes";
    aps.attributes = { moduleName: "AirSIM" };
    aps.alert = { title: displayName, body: "模块语音来电", sound: "default" };
  }
  return { aps };
}

async function authenticate(event, env) {
  if (privateEnabled(env) && (typeof event.device_id !== "string" || !/^[0-9a-f]{32}$/.test(event.device_id))) {
    return { response: jsonResponse(401, { error: "unauthorized" }) };
  }
  if (!nonEmpty(event.device_id) || typeof event.device_secret !== "string") {
    return { response: jsonResponse(401, { error: "unauthorized" }) };
  }
  const device = await readDeviceRecord(env, event.device_id.trim());
  if (!device) return { response: jsonResponse(401, { error: "unauthorized" }) };
  const suppliedHash = await sha256Hex(event.device_secret);
  if (!constantTimeEqual(device.secret_hash, suppliedHash)) {
    return { response: jsonResponse(401, { error: "unauthorized" }) };
  }
  return { device };
}

export async function sendAPNs(env, device, token, options) {
  if (privateEnabled(env)) throw new Error("direct APNs disabled");
  const body = JSON.stringify(options.payload);
  if (encoder.encode(body).byteLength > MAX_APNS_PAYLOAD_BYTES) {
    throw new Error("APNs payload too large");
  }
  const providerToken = await createProviderToken(env);
  const origin = device.environment === "sandbox"
    ? "https://api.sandbox.push.apple.com"
    : "https://api.push.apple.com";
  const response = await fetch(`${origin}/3/device/${token}`, {
    method: "POST",
    headers: {
      authorization: `bearer ${providerToken}`,
      "content-type": "application/json",
      "apns-push-type": options.pushType,
      "apns-priority": options.priority,
      "apns-topic": options.topic,
      "apns-expiration": String(options.expiration),
      "apns-collapse-id": await boundedCollapseID(options.collapseID),
    },
    body,
  });
  if (!response.ok) {
    const detail = (await response.text()).slice(0, 1024);
    throw new Error(`APNs HTTP ${response.status}: ${detail}`);
  }
}

export async function createProviderToken(env, now = Date.now()) {
  if (!env.APNS_TEAM_ID || !env.APNS_KEY_ID || !env.APNS_P8) {
    throw new Error("APNs credentials are incomplete");
  }
  const cacheKey = `${env.APNS_TEAM_ID}:${env.APNS_KEY_ID}`;
  if (cachedProviderToken && cachedProviderTokenKey === cacheKey &&
      now - cachedProviderTokenAt < 50 * 60 * 1000) {
    return cachedProviderToken;
  }

  const header = base64url(encoder.encode(JSON.stringify({ alg: "ES256", kid: env.APNS_KEY_ID })));
  const claims = base64url(encoder.encode(JSON.stringify({
    iss: env.APNS_TEAM_ID,
    iat: Math.floor(now / 1000),
  })));
  const unsigned = `${header}.${claims}`;
  const privateKey = await crypto.subtle.importKey(
    "pkcs8",
    pemToBytes(env.APNS_P8),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const generated = new Uint8Array(await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    privateKey,
    encoder.encode(unsigned),
  ));
  const signature = normalizeECDSASignature(generated);
  cachedProviderToken = `${unsigned}.${base64url(signature)}`;
  cachedProviderTokenAt = now;
  cachedProviderTokenKey = cacheKey;
  return cachedProviderToken;
}

export function validateRegistration(device, allowedBundleID) {
  if (!nonEmpty(device.device_id) || device.device_id.trim().length > 128 ||
      typeof device.device_secret !== "string" || device.device_secret.length < 16 ||
      device.device_secret.length > 512) return "invalid device identity";
  const voip = device.voip_token || "";
  const alert = device.alert_token || "";
  const watchVoIP = device.watch_voip_token || "";
  const liveActivity = device.live_activity_push_to_start_token || "";
  if (!voip && !alert && !watchVoIP && !liveActivity) return "at least one APNs token is required";
  if ((voip && !TOKEN_PATTERN.test(voip)) || (alert && !TOKEN_PATTERN.test(alert)) ||
      (watchVoIP && !TOKEN_PATTERN.test(watchVoIP)) ||
      (liveActivity && !TOKEN_PATTERN.test(liveActivity))) {
    return "invalid APNs token";
  }
  if (device.bundle_id !== allowedBundleID) return "bundle id is not allowed";
  if (watchVoIP && device.watch_bundle_id !== `${allowedBundleID}.watchkitapp`) {
    return "watch bundle id is not allowed";
  }
  if (device.environment !== "sandbox" && device.environment !== "production") {
    return "invalid APNs environment";
  }
  return "";
}

async function readJSON(request) {
  const declared = Number(request.headers.get("content-length") || "0");
  if (declared > MAX_BODY_BYTES) throw new Error("request body too large");
  const body = await request.text();
  if (encoder.encode(body).byteLength > MAX_BODY_BYTES) throw new Error("request body too large");
  const value = JSON.parse(body);
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error("invalid JSON");
  return value;
}

async function readRelayRecord(env, key) {
  const value = await readRelayState(env, key);
  if (!value) return null;
  try { return JSON.parse(value); } catch { return null; }
}

/** APNs delivery is the priority path. DO lifecycle/dedupe is best effort. */
async function bestEffortReadRelayRecord(env, key) {
  try { return await readRelayRecord(env, key); }
  catch (error) { console.warn("relay record read degraded", safeError(error)); return null; }
}
async function bestEffortReadRelayState(env, key) {
  try { return await readRelayState(env, key); }
  catch (error) { console.warn("relay state read degraded", safeError(error)); return null; }
}
async function bestEffortWriteRelayState(env, key, value, ttlSeconds = null) {
  try { await writeRelayState(env, key, value, ttlSeconds); return true; }
  catch (error) { console.warn("relay state write degraded", safeError(error)); return false; }
}
async function bestEffortDeleteRelayState(env, key) {
  try { await deleteRelayState(env, key); }
  catch (error) { console.warn("relay state delete degraded", safeError(error)); }
}

function deviceKey(deviceID) {
  return `device:${deviceID.trim()}`;
}

async function boundedCollapseID(value) {
  const text = stringValue(value);
  if (encoder.encode(text).byteLength <= 64) return text;
  return `airsim-${(await sha256Hex(text)).slice(0, 57)}`;
}

/**
 * APNs rejects payloads over 4096 bytes and the SMS text appears twice (alert body and
 * `content`). Keep the longest prefix, at most 700 code points, whose payload still fits.
 */
function fittedSMSPayload(content, build) {
  const attempt = (limit) => {
    const payload = build(...truncateCodePoints(content, limit));
    return encoder.encode(JSON.stringify(payload)).byteLength <= MAX_APNS_PAYLOAD_BYTES ? payload : null;
  };
  let fitted = attempt(700);
  if (fitted) return fitted;
  // Every candidate below is cut and ends in "…", so the size grows with the limit.
  let low = 0;
  let high = Math.min([...content].length, 700) - 1;
  fitted = attempt(low);
  while (low < high) {
    const middle = Math.ceil((low + high) / 2);
    const payload = attempt(middle);
    if (payload) { fitted = payload; low = middle; } else { high = middle - 1; }
  }
  // Only an absurdly long sender can miss even at zero; sendAPNs then reports it as before.
  return fitted ?? build(...truncateCodePoints(content, 0));
}

/** The four fields of an end-to-end encrypted SMS envelope (issue #24), or null when malformed. */
function parseE2EEnvelope(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const { v, kid, n, ct } = value;
  if (v !== 1 || typeof kid !== "string" || !/^[0-9a-f]{8}$/.test(kid) ||
      typeof n !== "string" || !/^[A-Za-z0-9_-]{16}$/.test(n) ||
      typeof ct !== "string" || !/^[A-Za-z0-9_-]{23,8192}$/.test(ct)) {
    return null;
  }
  // Regex alone accepts impossible lengths and nonzero unused padding bits.
  // Reject before deduplication so a corrected envelope can reuse the delivery ID.
  try {
    const decoded = Uint8Array.from(atob(ct.replace(/-/g, "+").replace(/_/g, "/")), c => c.charCodeAt(0));
    if (decoded.length < 17 || base64url(decoded) !== ct) return null;
  } catch { return null; }
  return { v, kid, n, ct };
}

/** Placeholder text for the iPhone's Notification Service Extension to replace after decrypting. */
function encryptedSMSPayload({ agentID, deliveryID, timing, envelope, history }) {
  return {
    aps: history ? { "content-available": 1 } : {
      alert: { title: "AirSIM", body: "新短信" },
      sound: "default",
      "thread-id": `airsim-sms-agent-${agentID}`.slice(0, 64),
      "content-available": 1,
      "mutable-content": 1,
    },
    event: "incoming_sms",
    delivery_id: deliveryID,
    agent_id: agentID,
    ...timing,
    e2e: envelope,
  };
}

function truncateCodePoints(value, maximum) {
  const points = [...value];
  if (points.length <= maximum) return [value, false];
  return [points.slice(0, maximum).join("") + "…", true];
}

function normalizeECDSASignature(signature) {
  if (signature.length === 64) return signature;
  if (signature[0] !== 0x30) throw new Error("unsupported ECDSA signature encoding");
  let offset = 2;
  if (signature[1] & 0x80) offset = 2 + (signature[1] & 0x7f);
  if (signature[offset++] !== 0x02) throw new Error("invalid ECDSA signature");
  const rLength = signature[offset++];
  const r = signature.slice(offset, offset + rLength); offset += rLength;
  if (signature[offset++] !== 0x02) throw new Error("invalid ECDSA signature");
  const sLength = signature[offset++];
  const s = signature.slice(offset, offset + sLength);
  const raw = new Uint8Array(64);
  raw.set(r.slice(Math.max(0, r.length - 32)), 32 - Math.min(32, r.length));
  raw.set(s.slice(Math.max(0, s.length - 32)), 64 - Math.min(32, s.length));
  return raw;
}

function pemToBytes(pem) {
  const encoded = pem.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g, "");
  if (!encoded) throw new Error("APNs P8 is not PEM");
  return Uint8Array.from(atob(encoded), (character) => character.charCodeAt(0));
}

function base64url(bytes) {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}

function nonEmpty(value) {
  return typeof value === "string" && value.trim() !== "";
}

function stringValue(value) {
  return typeof value === "string" ? value : "";
}

function safeError(error) {
  return error instanceof Error ? error.message.slice(0, 1024) : "unknown error";
}

function isDurableObjectQuotaError(error) {
  return error instanceof Error &&
    error.message.includes("Exceeded allowed volume of requests in Durable Objects free tier");
}

function durableObjectQuotaResponse() {
  // Do not acknowledge a heartbeat that was never persisted, or switch the
  // high-frequency stream to KV and exhaust a second storage quota.
  const response = jsonResponse(503, {
    error: "relay_capacity_exhausted",
    message: "云端 Durable Objects 额度已耗尽，心跳未写入；请等待额度恢复或联系部署者调整套餐",
    retry_after_seconds: 300,
  });
  response.headers.set("Retry-After", "300");
  return response;
}

function jsonResponse(status, value) {
  return new Response(JSON.stringify(value) + "\n", {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
      "x-content-type-options": "nosniff",
    },
  });
}

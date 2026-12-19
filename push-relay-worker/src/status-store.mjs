import { constantTimeEqual, sha256Hex } from "./auth-crypto.mjs";

const HEARTBEAT_PREFIX = "heartbeat:";
const DEVICE_PREFIX = "device:";
const DASHBOARD_EVENT_PREFIX = "dashboard:event:";
const REGISTRY_NAME = "agent-heartbeats";
const SMS_SENT_TTL_SECONDS = 7 * 24 * 60 * 60;
const SMS_PENDING_MS = 60_000;
// A degraded DO/KV path can fail on every request. Keep one diagnostic per
// minute so a status outage does not burn the Workers Logs event quota.
const degradedWarnAt = new Map();
function warnDegraded(key, message, error) {
  const now = Date.now();
  if (now - (degradedWarnAt.get(key) || 0) < 60_000) return;
  degradedWarnAt.set(key, now);
  console.warn(message, error ? safeError(error) : undefined);
}

export class AgentStatusRegistry {
  constructor(state) {
    this.storage = state.storage;
  }

  async fetch(request) {
    const url = new URL(request.url);
    const match = url.pathname.match(/^\/heartbeat\/([^/]+)$/);
    const agentMatch = url.pathname.match(/^\/heartbeat\/([^/]+)\/([^/]+)$/);
    const rosterMatch = url.pathname.match(/^\/heartbeats\/([^/]+)$/);
    const rateMatch = url.pathname.match(/^\/rate\/([^/]+)$/);
    const deviceMatch = url.pathname.match(/^\/device\/([^/]+)$/);
    const stateMatch = url.pathname.match(/^\/state\/([^/]+)$/);

    if (url.pathname === "/authenticated-heartbeat" && request.method === "POST") {
      const { device_id: deviceID, device_secret: secret, agent_id: agentID, record } = await request.json();
      if (!(await this.authorized(deviceID, secret))) {
        return Response.json({ error: "unauthorized" }, { status: 401 });
      }
      const normalizedDeviceID = deviceID.trim();
      await this.storage.put(`${HEARTBEAT_PREFIX}${normalizedDeviceID}:agent:${agentID}`, record);
      await this.storage.put(`${HEARTBEAT_PREFIX}${normalizedDeviceID}`, record);
      return Response.json({ received: true }, { status: 202 });
    }

    if (url.pathname === "/authenticated-status" && request.method === "POST") {
      const { device_id: deviceID, device_secret: secret } = await request.json();
      if (!(await this.authorized(deviceID, secret))) {
        return Response.json({ error: "unauthorized" }, { status: 401 });
      }
      const entries = await this.storage.list({
        prefix: `${HEARTBEAT_PREFIX}${deviceID.trim()}:agent:`,
      });
      if (entries.size > 0) return Response.json([...entries.values()]);
      const legacy = await this.storage.get(`${HEARTBEAT_PREFIX}${deviceID.trim()}`);
      return Response.json(legacy ? [legacy] : []);
    }

    if (url.pathname === "/events") {
      if (request.method === "POST") {
        const { key, record, expires_at_ms: expiresAtMS } = await request.json();
        if (typeof key !== "string" || !key.startsWith(DASHBOARD_EVENT_PREFIX) ||
            !record || typeof record !== "object") {
          return Response.json({ error: "invalid event record" }, { status: 400 });
        }
        await this.storage.put(key, {
          value: record,
          expires_at_ms: Number.isFinite(expiresAtMS) ? expiresAtMS : null,
        });
        return Response.json({ stored: true }, { status: 202 });
      }
      if (request.method === "GET") {
        const requestedLimit = Number(url.searchParams.get("limit"));
        const limit = Number.isFinite(requestedLimit)
          ? Math.max(1, Math.min(100, Math.floor(requestedLimit)))
          : 60;
        const entries = await this.storage.list({ prefix: DASHBOARD_EVENT_PREFIX, limit: 1_000 });
        const now = Date.now();
        const records = [];
        for (const [key, stored] of entries) {
          if (Number.isFinite(stored?.expires_at_ms) && stored.expires_at_ms <= now) {
            await this.storage.delete(key);
            continue;
          }
          if (stored?.value && typeof stored.value === "object") records.push(stored.value);
          if (records.length >= limit) break;
        }
        return Response.json(records);
      }
      return new Response("method not allowed", { status: 405 });
    }

    if (url.pathname === "/sms-delivery" && request.method === "POST") {
      const { key, owner, action } = await request.json();
      if (typeof key !== "string" || !key.startsWith("dedupe:sms:") || !owner ||
          !["claim", "sent", "release"].includes(action)) {
        return Response.json({ error: "invalid SMS claim" }, { status: 400 });
      }
      // Only the lease holder can finish a send. A crashed worker must not
      // permanently consume the delivery or erase a later retry's receipt.
      const status = await this.storage.transaction(async (tx) => {
        const record = await tx.get(key);
        const now = Date.now();
        if (action === "claim") {
          if (record && (record.expires_at_ms == null || record.expires_at_ms > now)) {
            return record.value === "1" ? "sent" : "pending";
          }
          await tx.put(key, { owner, expires_at_ms: now + SMS_PENDING_MS });
          return "claimed";
        }
        if (record?.owner !== owner) return "expired";
        if (action === "sent") {
          await tx.put(key, { value: "1", expires_at_ms: now + SMS_SENT_TTL_SECONDS * 1_000 });
        } else {
          await tx.delete(key);
        }
        return action;
      });
      return Response.json({ status });
    }

    if (stateMatch) {
      const key = decodeURIComponent(stateMatch[1]);
      if (request.method === "PUT") {
        const { value, ttl_seconds: ttlSeconds } = await request.json();
        const ttl = Number(ttlSeconds);
        await this.storage.put(key, {
          value,
          expires_at_ms: Number.isFinite(ttl) && ttl > 0 ? Date.now() + ttl * 1_000 : null,
        });
        return Response.json({ stored: true }, { status: 202 });
      }
      if (request.method === "GET") {
        const record = await this.storage.get(key);
        if (!record) return Response.json({ error: "not found" }, { status: 404 });
        if (Number.isFinite(record.expires_at_ms) && record.expires_at_ms <= Date.now()) {
          await this.storage.delete(key);
          return Response.json({ error: "not found" }, { status: 404 });
        }
        return Response.json({ value: record.value });
      }
      if (request.method === "DELETE") {
        await this.storage.delete(key);
        return new Response(null, { status: 204 });
      }
      return new Response("method not allowed", { status: 405 });
    }

    if (url.pathname === "/devices" && request.method === "GET") {
      const entries = await this.storage.list({ prefix: DEVICE_PREFIX });
      return Response.json([...entries.values()]);
    }

    if (deviceMatch) {
      const key = `${DEVICE_PREFIX}${decodeURIComponent(deviceMatch[1])}`;
      if (request.method === "PUT") {
        const record = await request.json();
        await this.storage.put(key, record);
        return Response.json({ stored: true }, { status: 202 });
      }
      if (request.method === "GET") {
        const record = await this.storage.get(key);
        return record
          ? Response.json(record)
          : Response.json({ error: "not found" }, { status: 404 });
      }
      if (request.method === "DELETE") {
        await this.storage.delete(key);
        const heartbeats = await this.storage.list({
          prefix: `heartbeat:${decodeURIComponent(deviceMatch[1])}`,
        });
        for (const heartbeatKey of heartbeats.keys()) await this.storage.delete(heartbeatKey);
        return new Response(null, { status: 204 });
      }
      return new Response("method not allowed", { status: 405 });
    }

    if (rateMatch) {
      const key = `rate:${decodeURIComponent(rateMatch[1])}`;
      if (request.method === "PUT") {
        const { now, window_ms: windowMS } = await request.json();
        const previous = Number(await this.storage.get(key));
        if (Number.isFinite(previous) && now - previous < windowMS) {
          return Response.json({ allowed: false, retry_after_ms: windowMS - (now - previous) });
        }
        await this.storage.put(key, now);
        return Response.json({ allowed: true });
      }
      if (request.method === "DELETE") {
        await this.storage.delete(key);
        return new Response(null, { status: 204 });
      }
      return new Response("method not allowed", { status: 405 });
    }

    if (rosterMatch && request.method === "GET") {
      const deviceID = decodeURIComponent(rosterMatch[1]);
      const prefix = `${HEARTBEAT_PREFIX}${deviceID}:agent:`;
      const entries = await this.storage.list({ prefix });
      return Response.json([...entries.values()]);
    }

    if (agentMatch) {
      const deviceID = decodeURIComponent(agentMatch[1]);
      const agentID = decodeURIComponent(agentMatch[2]);
      const key = `${HEARTBEAT_PREFIX}${deviceID}:agent:${agentID}`;
      if (request.method === "PUT") {
        const record = await request.json();
        await this.storage.put(key, record);
        await this.storage.put(`${HEARTBEAT_PREFIX}${deviceID}`, record);
        return Response.json({ stored: true }, { status: 202 });
      }
      if (request.method === "GET") {
        const record = await this.storage.get(key);
        return record ? Response.json(record) : Response.json({ error: "not found" }, { status: 404 });
      }
      return new Response("method not allowed", { status: 405 });
    }

    if (!match) return new Response("not found", { status: 404 });
    const deviceID = decodeURIComponent(match[1]);
    const key = `${HEARTBEAT_PREFIX}${deviceID}`;

    if (request.method === "PUT") {
      const record = await request.json();
      await this.storage.put(key, record);
      return Response.json({ stored: true }, { status: 202 });
    }
    if (request.method === "GET") {
      const record = await this.storage.get(key);
      return record
        ? Response.json(record)
        : Response.json({ error: "not found" }, { status: 404 });
    }
    return new Response("method not allowed", { status: 405 });
  }

  async authorized(deviceID, secret) {
    if (typeof deviceID !== "string" || !deviceID.trim() || typeof secret !== "string") return false;
    const device = await this.storage.get(`${DEVICE_PREFIX}${deviceID.trim()}`);
    return device && constantTimeEqual(device.secret_hash, await sha256Hex(secret));
  }
}

function registryStub(env) {
  if (!env.STATUS) return null;
  return env.STATUS.get(env.STATUS.idFromName(REGISTRY_NAME));
}

export async function authenticateAndWriteAgentHeartbeat(env, heartbeat, agentID, record) {
  const stub = registryStub(env);
  if (!stub) return null;
  return stub.fetch("https://status.internal/authenticated-heartbeat", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      device_id: heartbeat.device_id,
      device_secret: heartbeat.device_secret,
      agent_id: agentID,
      record,
    }),
  });
}

export async function authenticateAndReadAgentHeartbeats(env, query) {
  const stub = registryStub(env);
  if (!stub) return null;
  return withTimeout(stub.fetch("https://status.internal/authenticated-status", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      device_id: query.device_id,
      device_secret: query.device_secret,
    }),
  }), 2_500);
}

function withTimeout(promise, timeoutMS) {
  let timer;
  return new Promise((resolve, reject) => {
    timer = setTimeout(() => reject(new Error("status registry timed out")), timeoutMS);
    promise.then(
      (value) => { clearTimeout(timer); resolve(value); },
      (error) => { clearTimeout(timer); reject(error); },
    );
  });
}

export async function writeAgentHeartbeat(env, deviceID, agentID, record) {
  const normalizedAgentID = agentID || "legacy";
  const stub = registryStub(env);
  if (!stub) {
    // Keep local tests and an intentionally old deployment configuration working.
    await env.DEVICES.put(`${HEARTBEAT_PREFIX}${deviceID}`, JSON.stringify(record), {
      expirationTtl: 300,
    });
    await env.DEVICES.put(
      `${HEARTBEAT_PREFIX}${deviceID}:agent:${normalizedAgentID}`,
      JSON.stringify(record),
      { expirationTtl: 30 * 24 * 60 * 60 },
    );
    return;
  }
  const options = {
    method: "PUT",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(record),
  };
  const response = await stub.fetch(
    `https://status.internal/heartbeat/${encodeURIComponent(deviceID)}/${encodeURIComponent(normalizedAgentID)}`,
    options,
  );
  if (!response.ok) throw new Error(`status registry returned HTTP ${response.status}`);
}

export async function readAgentHeartbeats(env, deviceID) {
  const stub = registryStub(env);
  if (stub) {
    try {
      const response = await stub.fetch(
        `https://status.internal/heartbeats/${encodeURIComponent(deviceID)}`,
      );
      if (response.ok) {
        const records = await response.json();
        if (Array.isArray(records) && records.length > 0) return records;
      }
    } catch (error) {
      warnDegraded("roster", "status registry roster read failed; using KV mirrors", error);
    }
  }
  const mirrored = await readKVAgentRoster(env, deviceID);
  if (mirrored.length > 0) return mirrored;
  const latest = await readAgentHeartbeat(env, deviceID);
  return latest ? [latest] : [];
}

export async function readAgentHeartbeatsFromKV(env, deviceID) {
  const mirrored = await readKVAgentRoster(env, deviceID);
  if (mirrored.length > 0) return mirrored;
  const latest = await readKVRecord(env.DEVICES, `${HEARTBEAT_PREFIX}${deviceID}`);
  return latest ? [latest] : [];
}

async function readKVAgentRoster(env, deviceID) {
  try {
    const prefix = `${HEARTBEAT_PREFIX}${deviceID}:agent:`;
    const available = [];
    let cursor;
    do {
      const listing = await env.DEVICES.list({ prefix, limit: 100, ...(cursor ? { cursor } : {}) });
      const records = await Promise.all((listing.keys || []).map((item) => readKVRecord(env.DEVICES, item.name)));
      available.push(...records.filter(Boolean));
      if (listing.list_complete !== false) break;
      if (!listing.cursor || listing.cursor === cursor) throw new Error("KV roster pagination did not advance");
      cursor = listing.cursor;
    } while (cursor);
    if (available.length > 0) return available;
  } catch (error) {
    warnDegraded("kv-roster", "KV heartbeat roster read failed; using latest heartbeat", error);
  }
  return [];
}

export async function readAgentHeartbeat(env, deviceID) {
  const stub = registryStub(env);
  if (!stub) return readKVRecord(env.DEVICES, `${HEARTBEAT_PREFIX}${deviceID}`);
  try {
    const response = await withTimeout(stub.fetch(
      `https://status.internal/heartbeat/${encodeURIComponent(deviceID)}`,
    ), 1_500);
    if (response.ok) return response.json();
    if (response.status !== 404) {
      warnDegraded("status-http", `status registry returned HTTP ${response.status}; using KV heartbeat mirror`);
    }
  } catch (error) {
    warnDegraded("heartbeat-read", "status registry heartbeat read failed; using KV mirror", error);
  }
  return readKVRecord(env.DEVICES, `${HEARTBEAT_PREFIX}${deviceID}`);
}

export async function writeDeviceRecord(env, deviceID, record) {
  const stub = registryStub(env);
  if (!stub) {
    await env.DEVICES.put(`${DEVICE_PREFIX}${deviceID}`, JSON.stringify(record));
    return;
  }
  try {
    const response = await stub.fetch(`https://status.internal/device/${encodeURIComponent(deviceID)}`, {
      method: "PUT",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(record),
    });
    if (!response.ok) throw new Error(`device registry returned HTTP ${response.status}`);
  } catch (error) {
    // Registration and APNs tokens must survive a Durable Objects quota/outage.
    // KV remains the authoritative fallback for the push path.
    warnDegraded("device-write", "device registry write failed; using KV mirror", error);
  }
  await bestEffortKVPut(env.DEVICES, `${DEVICE_PREFIX}${deviceID}`, record);
}

export async function readDeviceRecord(env, deviceID) {
  const stub = registryStub(env);
  if (stub) {
    try {
      const response = await withTimeout(
        stub.fetch(`https://status.internal/device/${encodeURIComponent(deviceID)}`), 2_500);
      if (response.ok) return response.json();
      if (response.status !== 404) throw new Error(`device registry returned HTTP ${response.status}`);
    } catch (error) {
      warnDegraded("device-read", "device registry read failed; using KV mirror", error);
    }
  }
  return readKVRecord(env.DEVICES, `${DEVICE_PREFIX}${deviceID}`);
}

export async function readDeviceRecordFromKV(env, deviceID) {
  return readKVRecord(env.DEVICES, DEVICE_PREFIX + deviceID);
}

export async function deleteDeviceRecord(env, deviceID) {
  const id = String(deviceID || "").trim();
  if (!id) return false;
  const stub = registryStub(env);
  if (stub) {
    await stub.fetch("https://status.internal/device/" + encodeURIComponent(id), { method: "DELETE" });
  }
  if (env.DEVICES) {
    await env.DEVICES.delete(DEVICE_PREFIX + id);
    if (typeof env.DEVICES.list === "function") {
      const keys = await env.DEVICES.list({ prefix: "heartbeat:" + id, limit: 500 });
      for (const item of keys?.keys || []) await env.DEVICES.delete(item.name);
    }
  }
  return true;
}

export async function listDeviceRecords(env) {
  const records = new Map();
  if (typeof env.DEVICES?.list === "function") {
    try {
      const keys = await env.DEVICES.list({ prefix: DEVICE_PREFIX, limit: 500 });
      for (const item of keys?.keys || []) {
        const record = await readKVRecord(env.DEVICES, item.name);
        if (record?.device_id) records.set(record.device_id, record);
      }
    } catch (error) {
      warnDegraded("kv-device-list", "KV device mirror list failed; using status registry records", error);
    }
  }
  if (records.size === 0) {
    const stub = registryStub(env);
    if (stub) {
      try {
        const response = await withTimeout(
          stub.fetch("https://status.internal/devices"), 2_500);
        if (!response.ok) throw new Error(`device registry returned HTTP ${response.status}`);
        for (const record of await response.json()) {
          if (record?.device_id) records.set(record.device_id, record);
        }
      } catch (error) {
        warnDegraded("device-list", "device registry list failed", error);
      }
    }
  }
  return [...records.values()];
}

export async function writeDashboardEvent(env, key, record, ttlSeconds) {
  const stub = registryStub(env);
  if (!stub) {
    await bestEffortKVPut(env.DEVICES, key, record, { expirationTtl: ttlSeconds });
    return;
  }
  const response = await stub.fetch("https://status.internal/events", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      key,
      record,
      expires_at_ms: Date.now() + ttlSeconds * 1_000,
    }),
  });
  if (!response.ok) throw new Error(`dashboard event registry returned HTTP ${response.status}`);
}

export async function listDashboardEvents(env, limit = 60) {
  const stub = registryStub(env);
  if (stub) {
    try {
      const response = await stub.fetch(
        `https://status.internal/events?limit=${encodeURIComponent(limit)}`,
      );
      if (!response.ok) throw new Error(`dashboard event registry returned HTTP ${response.status}`);
      return await response.json();
    } catch (error) {
      warnDegraded("event-registry", "dashboard event registry unavailable; using KV fallback", error);
    }
  }
  if (typeof env.DEVICES?.list !== "function") return [];
  try {
    const result = await env.DEVICES.list({ prefix: DASHBOARD_EVENT_PREFIX, limit });
    const records = [];
    for (const item of result?.keys || []) {
      const record = await readKVRecord(env.DEVICES, item.name);
      if (record) records.push(record);
    }
    return records;
  } catch (error) {
    warnDegraded("kv-events", "KV dashboard events unavailable", error);
    return [];
  }
}

// Older installations without STATUS can only coordinate within one isolate.
const pendingSMS = new Map();

export async function claimSMSDelivery(env, key) {
  let finish;
  if (env.STATUS) {
    try {
      const stub = registryStub(env);
      const owner = crypto.randomUUID();
      const update = async (action) => {
        const response = await withTimeout(stub.fetch("https://status.internal/sms-delivery", {
          method: "POST", body: JSON.stringify({ key, owner, action }),
        }), 2_500);
        if (!response.ok) throw new Error("SMS status registry unavailable");
        return (await response.json()).status;
      };
      const status = await update("claim");
      if (status !== "claimed") return { status };
      finish = async (sent) => {
        try { await update(sent ? "sent" : "release"); }
        catch (error) {
          warnDegraded("sms-finish", "SMS receipt update degraded", error);
          if (sent) await saveSMSReceiptToKV(env, key);
        }
      };
    } catch (error) {
      // A timeout can mean the registry acquired the lease but lost its
      // response. Another send through KV would bypass that lease.
      warnDegraded("sms-claim", "SMS claim unavailable", error);
      return { status: "unavailable" };
    }
  } else {
    const now = Date.now();
    for (const [id, until] of pendingSMS) if (until <= now) pendingSMS.delete(id);
    if (pendingSMS.has(key)) return { status: "pending" };
    const until = now + SMS_PENDING_MS;
    pendingSMS.set(key, until);
    finish = async (sent) => {
      if (sent) await saveSMSReceiptToKV(env, key);
      if (pendingSMS.get(key) === until) pendingSMS.delete(key);
    };
  }
  // Retain receipts from KV-only deployments after enabling STATUS.
  try {
    if (await env.DEVICES.get(key)) {
      await finish(false);
      return { status: "sent" };
    }
  } catch (error) { warnDegraded("sms-kv", "SMS receipt lookup degraded", error); }
  return { status: "claimed", finish };
}

async function saveSMSReceiptToKV(env, key) {
  try { await env.DEVICES.put(key, "1", { expirationTtl: SMS_SENT_TTL_SECONDS }); }
  catch (error) { warnDegraded("sms-put", "SMS receipt write degraded", error); }
}

export async function writeRelayState(env, key, value, ttlSeconds = null) {
  const stub = registryStub(env);
  if (!stub) {
    const options = Number.isFinite(ttlSeconds) && ttlSeconds > 0
      ? { expirationTtl: ttlSeconds }
      : undefined;
    await env.DEVICES.put(key, value, options);
    return;
  }
  const response = await stub.fetch(`https://status.internal/state/${encodeURIComponent(key)}`, {
    method: "PUT",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ value, ttl_seconds: ttlSeconds }),
  });
  if (!response.ok) throw new Error(`relay state registry returned HTTP ${response.status}`);
}

export async function readRelayState(env, key) {
  const stub = registryStub(env);
  if (stub) {
    const response = await stub.fetch(`https://status.internal/state/${encodeURIComponent(key)}`);
    if (response.ok) return (await response.json()).value ?? null;
    if (response.status !== 404) throw new Error(`relay state registry returned HTTP ${response.status}`);
  }
  return env.DEVICES.get(key);
}

export async function deleteRelayState(env, key) {
  const stub = registryStub(env);
  if (stub) {
    const response = await stub.fetch(`https://status.internal/state/${encodeURIComponent(key)}`, {
      method: "DELETE",
    });
    if (!response.ok) throw new Error(`relay state registry returned HTTP ${response.status}`);
    return;
  }
  await env.DEVICES.delete(key);
}

export async function claimRateLimit(env, key, now, windowMS) {
  const stub = registryStub(env);
  if (!stub) {
    const kvKey = `dashboard:virtual-call-rate:${key}`;
    const previous = Number(await env.DEVICES.get(kvKey));
    if (Number.isFinite(previous) && now - previous < windowMS) return false;
    await env.DEVICES.put(kvKey, String(now), { expirationTtl: 60 });
    return true;
  }
  const response = await stub.fetch(`https://status.internal/rate/${encodeURIComponent(key)}`, {
    method: "PUT",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ now, window_ms: windowMS }),
  });
  if (!response.ok) throw new Error(`status rate limiter returned HTTP ${response.status}`);
  return (await response.json()).allowed === true;
}

export async function clearRateLimit(env, key) {
  const stub = registryStub(env);
  if (!stub) {
    await env.DEVICES.delete(`dashboard:virtual-call-rate:${key}`);
    return;
  }
  const response = await stub.fetch(`https://status.internal/rate/${encodeURIComponent(key)}`, {
    method: "DELETE",
  });
  if (!response.ok) throw new Error(`status rate limiter returned HTTP ${response.status}`);
}

async function readKVRecord(kv, key) {
  if (typeof kv?.get !== "function") return null;
  const value = await kv.get(key);
  if (!value) return null;
  try { return JSON.parse(value); } catch { return null; }
}

async function bestEffortKVPut(kv, key, record, options) {
  if (typeof kv?.put !== "function") return;
  try {
    await kv.put(key, JSON.stringify(record), options);
  } catch {
    // Durable Object remains authoritative when KV is exhausted or unavailable.
  }
}

function safeError(error) {
  return error instanceof Error ? error.message : String(error);
}

// This profile is provisioned only by the self-hosted entrypoint. A request
// flag must never lower the authentication requirements of the public Relay.
import { sha256Hex } from "./auth-crypto.mjs";

const utf8 = new TextEncoder();
const hex32 = /^[0-9a-f]{32}$/;
const hex64 = /^[0-9a-f]{64}$/;
const fields = new Set(["device_id", "device_secret", "bundle_id", "environment", "relay_mode",
  "media_transport", "app_media_capabilities", "agent_media_capabilities", "force_legacy_pcm",
  "live_activity_presentation"]);

export function privateOrigin(input) {
  if (typeof input !== "string" || !/^https:\/\/[a-zA-Z0-9.-]+(?::[0-9]{1,5})?\/?$/.test(input)) return null;
  try {
    const url = new URL(input);
    const rawHost = input.slice(8).split(/[/:]/)[0].toLowerCase();
    if (url.port === "0" || rawHost !== url.hostname || rawHost.length > 253 ||
        rawHost.split(".").some(label => !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label))) return null;
    return url.origin;
  } catch { return null; }
}

export function privateRegistrationError(input, bundle) {
  if (input.relay_mode !== "private_v1" || Object.keys(input).some(field => !fields.has(field)))
    return "invalid private registration fields";
  if (typeof input.device_id !== "string" || !hex32.test(input.device_id) ||
      typeof input.device_secret !== "string" || !hex64.test(input.device_secret)) return "invalid device identity";
  if (!bundle || input.bundle_id !== bundle || !["production", "sandbox"].includes(input.environment))
    return "invalid app identity";
  return "";
}

export function privateEnabled(env) {
  return !!(env.PRIVATE && env.PRIVATE_ORIGIN);
}

export function privateState(env, deviceID, op, body) {
  const ns = env.PRIVATE;
  const stub = ns.get(ns.idFromName(deviceID ? "inbox:" + deviceID : "invitations"));
  return stub.fetch("https://private.internal/" + op, { method: "POST", body: JSON.stringify(body) });
}

export async function checkPrivateClaim(env, device, invite) {
  if (typeof invite !== "string" || !hex64.test(invite)) return false;
  const reply = await privateState(env, null, "redeem", {
    invite: await sha256Hex(invite),
    identity: await sha256Hex(device.device_id + ":" + device.device_secret)
  });
  return reply.ok;
}

export function privateClientRequest(env, device, path, input) {
  const invalid = () => Response.json({error: "invalid private request"}, {status: 400});
  if (path === "/v1/private/events") {
    const { ack = [], retry_later = [], wait_ms = 0 } = input;
    const validIDs = ids => Array.isArray(ids) && ids.length <= 40 &&
      ids.every(id => typeof id === "string" && hex64.test(id));
    if (!validIDs(ack) || !validIDs(retry_later) ||
        !Number.isInteger(wait_ms) || wait_ms < 0 || wait_ms > 20000) return invalid();
    return privateState(env, device.device_id, "events", {ack, retry_later, wait_ms});
  }
  if (path === "/v1/private/wake") {
    const { enabled, route, ticket, gateway } = input;
    if (enabled === false) return privateState(env, device.device_id, "wake", {enabled:false});
    if (!env.WAKE_GATEWAY_URL || gateway !== env.WAKE_GATEWAY_URL || enabled !== true ||
        typeof route !== "string" || !hex32.test(route) ||
        typeof ticket !== "string" || !hex64.test(ticket)) return invalid();
    return privateState(env, device.device_id, "wake", {enabled:true, route, ticket});
  }
  return Response.json({error:"not found"}, {status:404});
}

// Standard HKDF-SHA256 and AES-GCM. No phone numbers, device credentials,
// SMS, call UUID, or private host names should be visible to the wake gateway.
export async function privateEnvelope(identity, kind, id, exp, payload) {
  const material = await crypto.subtle.importKey("raw", utf8.encode(identity.device_secret), "HKDF", false, ["deriveKey"]);
  const key = await crypto.subtle.deriveKey({
    name: "HKDF", hash: "SHA-256", salt: utf8.encode(identity.device_id), info: utf8.encode("AirSIM/private-events/v1"),
  }, material, {name: "AES-GCM", length: 256}, false, ["encrypt"]);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const encrypted = new Uint8Array(await crypto.subtle.encrypt({
    name: "AES-GCM", iv, additionalData: utf8.encode([1, kind, id, exp].join("|"))
  }, key, utf8.encode(JSON.stringify(payload))));
  const combined = new Uint8Array(iv.length + encrypted.length);
  combined.set(iv);
  combined.set(encrypted, 12);
  const box = btoa(String.fromCharCode(...combined)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  return {v:1, kind, id, exp, box};
}

export async function publishPrivateEvent(env, identity, kind, payload, {history = false} = {}) {
  const now = Date.now();
  const group = await sha256Hex(JSON.stringify([identity.device_id, payload.agent_id,
    kind === "sms" ? payload.delivery_id : payload.call_uuid.toLowerCase(), payload.generation ?? 0]));
  const id = await sha256Hex(group + ":" + kind + ":" + (payload.phase ?? ""));
  const exp = kind === "call" ? Date.parse(payload.expires_at) :
    now + (kind === "sms" ? 7 * 86400000 : 120000);
  const event = await privateEnvelope(identity, kind, id, exp, payload);
  return privateState(env, identity.device_id, "publish", {group, event, history});
}

export async function closePrivateRing(env, identity, agentID, callUUID, generation) {
  const group = await sha256Hex(JSON.stringify([identity.device_id, agentID, callUUID.toLowerCase(), generation]));
  const result = await privateState(env, identity.device_id, "close", {group});
  if (!result.ok) throw new Error("private call state unavailable");
}

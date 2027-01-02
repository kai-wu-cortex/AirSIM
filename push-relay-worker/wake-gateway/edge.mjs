// Deploy on the wake path only. This Worker has no Apple credentials, Durable
// Objects, device database or access to ordinary Relay traffic.
import { privateOrigin } from "../src/private-relay.mjs";
import { requestIP } from "./ip-https.mjs";

export function createWakeEdge(connect) {
  return {
    fetch(request, env) {
      const url = new URL(request.url);
      if (url.origin !== privateOrigin(env.OFFICIAL_WAKE_PUBLIC) || env.PRIVATE || env.PRIVATE_ORIGIN) {
        return jsonResponse(404, {});
      }
      return forwardOfficialWake(request, url, env.OFFICIAL_WAKE_ORIGIN, connect);
    }
  };
}

export default createWakeEdge();

function jsonResponse(status, body) {
  return Response.json(body, {
    status, headers:{"cache-control":"no-store","x-content-type-options":"nosniff"}
  });
}

const WAKE_ROUTES = new Map([
  ["/v1/wake/healthz", {method:"GET", status:200, flags:["ok"]}],
  ["/v1/wake/enroll", {method:"POST", status:200, flags:["registered"]}],
  ["/v1/wake/revoke", {method:"POST", status:200, flags:["revoked"]}],
  ["/v1/wake/deliver", {method:"POST", status:202, flags:["accepted","duplicate"]}],
]);

// Bound streamed bodies too. Avoid logging or reflecting push credentials if
// the origin is unavailable, returns a proxy error page or sends a redirect.
async function wakeJSON(message) {
  const limit = 16 * 1024;
  if (Number(message.headers.get("content-length")) > limit) throw new RangeError();
  const reader = message.body?.getReader();
  if (!reader) throw new SyntaxError();
  const bytes = new Uint8Array(limit);
  let size = 0;
  for (;;) {
    const {done, value} = await reader.read();
    if (done) break;
    if (size + value.byteLength > limit) {
      void reader.cancel().catch(() => {});
      throw new RangeError();
    }
    bytes.set(value, size);
    size += value.byteLength;
  }
  const data = JSON.parse(new TextDecoder("utf-8", {fatal:true}).decode(bytes.subarray(0, size)));
  if (!data || typeof data !== "object" || Array.isArray(data)) throw new SyntaxError();
  return data;
}

async function forwardOfficialWake(request, url, configuredOrigin, connect) {
  const route = WAKE_ROUTES.get(url.pathname);
  if (!route || url.search) return jsonResponse(404, {});
  const {method} = route;
  if (request.method !== method) return jsonResponse(405, {});
  const origin = privateOrigin(configuredOrigin);
  if (!origin || origin === url.origin) return jsonResponse(503, {error:"wake unavailable"});
  const headers = {accept:"application/json"};
  let body;
  if (method === "POST") {
    if (request.headers.get("content-type")?.split(";")[0].trim().toLowerCase() !== "application/json") {
      return jsonResponse(415, {});
    }
    headers["content-type"] = "application/json";
    try { body = JSON.stringify(await wakeJSON(request)); }
    catch (error) { return jsonResponse(error instanceof RangeError ? 413 : 400, {}); }
  }
  const abort = new AbortController();
  const timeout = setTimeout(() => abort.abort(), 10_000);
  try {
    const options = {method, headers, body, signal:abort.signal, redirect:"manual", cache:"no-store"};
    const reply = /^[0-9.]+$/.test(new URL(origin).hostname)
      ? await requestIP(connect, origin, url.pathname, options)
      : await fetch(origin + url.pathname, options);
    if (reply.status >= 400) return jsonResponse(reply.status, {error:"wake request failed"});
    if (reply.status !== route.status || reply.headers.get("content-type")?.split(";")[0].trim().toLowerCase() !== "application/json") {
      return jsonResponse(502, {error:"invalid wake response"});
    }
    const result = await wakeJSON(reply);
    // Clients rely on a successful HTTP status to commit a change. Only
    // acknowledge the operation we actually requested, never echo extra fields.
    const flag = route.flags.find(key => result[key] === true);
    if (!flag || (method === "GET" && result.service !== "airsim-wake")) {
      return jsonResponse(502, {error:"invalid wake service"});
    }
    return jsonResponse(reply.status, method === "GET" ? {ok:true,service:"airsim-wake"} : {[flag]:true});
  } catch {
    return jsonResponse(503, {error:"wake unavailable"});
  } finally {
    clearTimeout(timeout);
  }
}

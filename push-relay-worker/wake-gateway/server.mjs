import { createServer } from "node:http";
import { readFileSync, realpathSync, mkdirSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { appleProvider } from "./apple.mjs";
import { WakeGateway } from "./gateway.mjs";

// Terminate TLS on a separate reverse proxy; bind only to loopback.
// No request/response bodies, APNs diagnostics, credentials or client addresses in logs.
export function wakeServer(gateway) {
  let windowStart = 0, deliveries = 0, enrollments = 0;
  const server = createServer(async (req,res)=>{
    const finish = (status, body={}) => {
      res.writeHead(status,{"content-type":"application/json","cache-control":"no-store"});
      res.end(JSON.stringify(body));
    };
    // A staging operator can bring up TLS before provisioning the Apple provider.
    // Never treat a listening TCP socket alone as a functioning push gateway.
    const ready = typeof gateway?.handle === "function";
    // The developer's HTTPS listener may also serve the ordinary Relay at /healthz.
    if (req.method === "GET" && (req.url === "/v1/wake/healthz" || req.url === "/healthz"))
      return finish(ready ? 200 : 503,{ok:ready,service:"airsim-wake"});
    if (req.method !== "POST" || !["/v1/wake/enroll","/v1/wake/revoke","/v1/wake/deliver"].includes(req.url))
      return finish(404);
    if (!ready) return finish(503,{error:"unavailable"});
    if (req.headers["content-type"]?.split(";")[0] !== "application/json") return finish(415);
    const now = Date.now();
    if (now-windowStart >= 60_000) { windowStart = now; deliveries = 0; enrollments = 0; }
    if (req.url === "/v1/wake/enroll" ? ++enrollments>240 : ++deliveries>6000) return finish(429);
    let parsed;
    try {
      const chunks = [];
      let size = 0;
      for await (const chunk of req) {
        size += chunk.length;
        if (size>16384) return finish(413);
        chunks.push(chunk);
      }
      parsed = JSON.parse(Buffer.concat(chunks));
    } catch { return finish(400); }
    try {
      const {status,body} = await gateway.handle(req.url,parsed);
      finish(status,body);
    } catch { finish(503,{error:"unavailable"}); }
  });
  server.requestTimeout = 12000;
  server.headersTimeout = 8000;
  return server;
}

if (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href) {
  process.umask(0o077);
  const env = process.env;
  const root = env.WAKE_DATA_DIR || "./data";
  mkdirSync(root,{recursive:true,mode:0o700});
  const environment = env.APPLE_ENVIRONMENT;
  const apple = appleProvider({environment, team:env.APPLE_TEAM_ID, apnsKeyID:env.APNS_KEY_ID,
    apnsKey:readFileSync(env.APNS_P8_PATH), checkKeyID:env.DEVICECHECK_KEY_ID, checkKey:readFileSync(env.DEVICECHECK_P8_PATH)});
  const gateway = new WakeGateway({path:join(root, "wake.sqlite"), environment,
    bundle:env.ALLOWED_BUNDLE_ID, verify:apple.verify, send:apple.send});
  const interval = setInterval(()=>gateway.clean(), 300_000);
  const server = wakeServer(gateway);
  server.listen(Number(env.WAKE_PORT || 8792),"127.0.0.1");
  const close = () => {
    clearInterval(interval);
    server.close(()=>{ apple.close(); gateway.close(); });
  };
  process.once("SIGTERM",close);
  process.once("SIGINT",close);
}

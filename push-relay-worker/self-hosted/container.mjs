import { randomBytes } from "node:crypto";
import { spawn } from "node:child_process";
import { mkdirSync, realpathSync, writeFileSync } from "node:fs";
import { isIPv4 } from "node:net";
import { request } from "node:https";
import { checkServerIdentity } from "node:tls";
import { pathToFileURL } from "node:url";
import { generateConfig } from "./configure.mjs";
import { privateOrigin } from "../src/private-relay.mjs";
import QRCode from "qrcode-terminal/vendor/QRCode/index.js";
import QRLevel from "qrcode-terminal/vendor/QRCode/QRErrorCorrectLevel.js";

export function settings(env) {
  const origin = privateOrigin(env.PRIVATE_ORIGIN);
  const external = env.RELAY_TLS_MODE === "external";
  if (!origin || (env.RELAY_TLS_MODE && !["external","auto"].includes(env.RELAY_TLS_MODE)))
    throw new Error("Set a valid HTTPS origin and TLS mode");
  const {hostname,port} = new URL(origin);
  if (!external && (port || !hostname.includes("."))) throw new Error("Automatic TLS needs a domain or public IPv4 on port 443");
  const bundle = env.ALLOWED_BUNDLE_ID || "com.eric3u.airsim";
  if (!/^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$/.test(bundle)) throw new Error("Invalid app identifier");
  const gateway = env.WAKE_GATEWAY_URL ? privateOrigin(env.WAKE_GATEWAY_URL) : "";
  if (gateway === null || gateway === origin) throw new Error("Invalid wake gateway");
  return {origin,external,hostname,bundle,gateway};
}

export function caddyfile({origin,external,hostname}) {
  // Public IPv4 needs explicit ACME. Caddy's default IP issuer is a local CA.
  const tls = external ? "" : isIPv4(hostname) ? [
    " tls {", "  issuer acme {", "   dir https://acme-v02.api.letsencrypt.org/directory",
    "   profile shortlived", "  }", " }"
  ].join("\n") : "";
  // Disable access / request error logs: WebSocket upgrade URLs can contain media tickets.
  return [
    "{", " admin off", " persist_config off", " http_port 8080", " https_port 8443",
    // IP literals are sent without TLS SNI. Behind Docker's port mapping the
    // address Caddy sees locally is not the public IP on the certificate.
    ...(!external && isIPv4(hostname) ? [" default_sni " + hostname] : []),
    " log {", "  output discard", " }", "}",
    (external ? ":8080" : origin) + " {", tls,
    " @relay path /healthz /v1/* /v2/*",
    " handle @relay {",
    "  request_body {", "   max_size 256KB", "  }",
    "  header Cache-Control no-store",
    "  reverse_proxy 127.0.0.1:8787 {",
    "   header_up X-Forwarded-Proto https",
    "   header_up Host " + new URL(origin).host,
    "   flush_interval -1",
    "  }", " }",
    " respond 404", "}", ""
  ].join("\n");
}

export function invitationURI({origin,invite,expires}, now = Date.now()) {
  if (typeof origin !== "string" || privateOrigin(origin) !== origin || typeof invite !== "string" ||
      !/^[0-9a-f]{64}$/.test(invite) || !Number.isSafeInteger(expires) || expires<=now || expires>now+300000)
    throw new Error("Invalid invitation");
  return "airsim://relay/v1?" + new URLSearchParams({origin,invite,expires:String(expires)});
}

// Explicit light background, dark squares and a four-module quiet zone in
// both light and dark terminals. Use two modules per character vertically.
export function terminalQR(uri) {
  const qr = new QRCode(-1, QRLevel.M);
  qr.addData(uri);
  qr.make();
  const n = qr.getModuleCount();
  const dark = (y,x) => y>=0 && x>=0 && y<n && x<n && qr.isDark(y,x);
  const rows = [];
  for (let y=-4; y<n+4; y+=2) {
    let line = "";
    for (let x=-4; x<n+4; x++) line += [" ","▀","▄","█"][Number(dark(y,x))+2*Number(dark(y+1,x))];
    rows.push("\x1b[30;107m" + line + "\x1b[0m");
  }
  return rows.join("\n");
}

async function healthy({origin,external,hostname}) {
  const signal = AbortSignal.timeout(3500);
  const result = external ?
    await (await fetch("http://127.0.0.1:8080/healthz",{signal})).json() :
    await new Promise((resolve,reject)=>{
      const req = request({host:"127.0.0.1",port:8443,path:"/healthz",signal,
        servername:isIPv4(hostname) ? "" : hostname, checkServerIdentity:(_host,cert)=>checkServerIdentity(hostname,cert),
        headers:{Host:hostname}}, res=>{
        const chunks=[];
        res.on("data",b=>chunks.push(b));
        res.on("end",()=>{try{resolve(JSON.parse(Buffer.concat(chunks)));}catch{reject(Error());}});
      });
      req.on("error",reject); req.end();
    });
  if (!result.ok || result.origin !== origin || result.capabilities?.private_relay !== 1)
    throw new Error("Relay is not ready");
}

async function main() {
  process.umask(0o077);
  const mode = process.argv[2], config = settings(process.env);
  if (mode === "health") return healthy(config);
  if (mode === "pair") {
    await healthy(config);
    const res = await fetch("http://127.0.0.1:8789/private/invite",{method:"POST",signal:AbortSignal.timeout(4000)});
    if (!res.ok) throw new Error("Invitation unavailable");
    const uri = invitationURI(await res.json());
    if (process.argv[3] === "--uri") return console.log(uri);
    console.log("AirSIM · " + config.origin + "\n请使用 iPhone「设置 → 云端 Relay」扫码。5 分钟内有效，仅限一台 iPhone。");
    console.log(terminalQR(uri));
    return;
  }
  if (mode !== "serve") throw new Error("Expected serve, health or pair");
  const dataDir = "/var/lib/airsim/relay";
  mkdirSync(dataDir,{recursive:true,mode:0o700});
  const text = generateConfig({dataDir,config:{ALLOWED_BUNDLE_ID:config.bundle,PRIVATE_ORIGIN:config.origin,
    WAKE_GATEWAY_URL:config.gateway,DASHBOARD_TOKEN:randomBytes(32).toString("hex")}});
  writeFileSync("/tmp/relay.capnp",text,{mode:0o600});
  writeFileSync("/tmp/Caddyfile",caddyfile(config),{mode:0o600});
  const children = [spawn("./node_modules/.bin/workerd",["serve","/tmp/relay.capnp"],{stdio:"inherit"}),
    spawn("caddy",["run","--config","/tmp/Caddyfile","--adapter","caddyfile"],{stdio:"inherit"})];
  let stopping = false;
  function stop(code) {
    if (stopping) return;
    stopping = true;
    process.exitCode = code;
    for (const child of children) if (child.exitCode === null) child.kill("SIGTERM");
    setTimeout(()=>{for (const child of children) if (child.exitCode === null) child.kill("SIGKILL");},6500).unref();
  }
  for (const proc of children) {
    proc.on("exit",()=>stop(1));
    proc.on("error",()=>stop(1));
  }
  process.on("SIGTERM",()=>stop(0));
  process.on("SIGINT",()=>stop(0));
}

if (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href) {
  main().catch(()=>{
    console.error("Relay unavailable. Check the configured host, DNS, certificate, ports and persistent volume.");
    process.exitCode=1;
  });
}

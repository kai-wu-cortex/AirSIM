#!/bin/sh
# No host networking, real ACME, trusted root changes or mounted folders.
set -eu
image=airsim-private-relay:${AIRSIM_PRIVATE_PROJECT:-airsim-private}
for host in relay.example.com 192.0.2.5; do
  docker run --rm --network none --read-only --cap-drop ALL --security-opt=no-new-privileges \
    --tmpfs /tmp:mode=1777,size=32m -e "PRIVATE_ORIGIN=https://$host" \
    -e XDG_DATA_HOME=/tmp/data -e XDG_CONFIG_HOME=/tmp \
    -i --entrypoint node "$image" --input-type=module <<'JS'
import { caddyfile, settings } from "./container.mjs";
import { writeFileSync, existsSync } from "node:fs";
import { spawn, spawnSync } from "node:child_process";
import { createServer } from "node:http";
import { setTimeout as wait } from "node:timers/promises";
import { once } from "node:events";
import assert from "node:assert/strict";

const cfg = settings(process.env);
const source = caddyfile(cfg);
const verify = spawnSync("caddy", ["validate","--config","-","--adapter","caddyfile"], {input:source});
assert.equal(verify.status,0,verify.stderr.toString());
// Replace only the issuer for the local handshake. Use the real health check
// with its normal name and chain checks, scoped to this throwaway test root.
const conf = source.replace(/ tls \{[\s\S]*?\n \}/,"")
  .replace(" admin off"," admin off\n skip_install_trust").replace(" @relay path"," tls internal\n @relay path");
writeFileSync("/tmp/Caddyfile",conf);
const server = createServer((req,res) => {
  assert.equal(req.url, "/healthz");
  assert.equal(req.headers.host, cfg.hostname);
  assert.equal(req.headers["x-forwarded-proto"], "https");
  res.end(JSON.stringify({ok:true,capabilities:{private_relay:1},origin:cfg.origin}));
});
server.listen(8787,"127.0.0.1");
const proc = spawn("caddy",["run","--config","/tmp/Caddyfile","--adapter","caddyfile"],{stdio:"ignore"});
try {
  const root = "/tmp/data/caddy/pki/authorities/local/root.crt";
  for (let i=0;i<80 && !existsSync(root);i++) await wait(80);
  assert.ok(existsSync(root));
  let status;
  for (let attempt=0;attempt<4;attempt++) {
    await wait(250);
    const job = spawn("node",["container.mjs","health"],{env:{...process.env,NODE_EXTRA_CA_CERTS:root}});
    [status] = await once(job,"exit");
    if (status === 0) break;
  }
  assert.equal(status,0);
  console.log("TLS handshake and health check passed",cfg.origin);
} finally {
  proc.kill();
  server.close();
}
JS
done

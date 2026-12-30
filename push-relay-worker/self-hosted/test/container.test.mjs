import test from "node:test";
import assert from "node:assert/strict";
import { caddyfile, settings, invitationURI, terminalQR } from "../container.mjs";

test("TLS is automatic on the domain, public IP requests short-lived ACME, external mode never falls back to plain HTTP URLs", () => {
  const cfg = origin => settings({PRIVATE_ORIGIN:origin});
  const domain=caddyfile(cfg("https://relay.example"));
  assert.match(domain,/https:\/\/relay.example \{/);
  assert.match(domain,/reverse_proxy 127.0.0.1:8787/);
  assert.doesNotMatch(domain,/8789|8790|admin localhost/);
  assert.match(domain,/@relay path \/healthz \/v1\/\* \/v2\/\*/);
  const ip=caddyfile(cfg("https://192.0.2.5"));
  assert.match(ip,/issuer acme/);
  assert.match(ip,/default_sni 192\.0\.2\.5/);
  assert.doesNotMatch(domain,/default_sni/);
  assert.match(ip,/profile shortlived/);
  const external = settings({PRIVATE_ORIGIN:"https://relay.example:8443",RELAY_TLS_MODE:"external"});
  assert.equal(external.gateway,"");
  assert.match(caddyfile(external),/:8080 \{/);
  assert.match(caddyfile(external),/header_up Host relay.example:8443/);
  for (const value of ["http://relay.example","https://foo:8888","https://foo.bar/path","https://127.1","https://foo.bar\n}"])
    assert.throws(()=>cfg(value));
  assert.throws(()=>settings({PRIVATE_ORIGIN:"https://relay.example",WAKE_GATEWAY_URL:"https://relay.example"}));
});

test("QR carries just origin, one-use invitation and expiration, plus a scan margin", () => {
  const now=Date.now(), invite="a".repeat(64), expires=now+300000, origin="https://relay.example";
  const uri=invitationURI({origin,invite,expires,secret:"local-only",gateway:"local-only"},now);
  const url=new URL(uri);
  assert.equal(url.protocol,"airsim:");
  assert.equal(url.host,"relay");
  assert.equal(url.pathname,"/v1");
  assert.deepEqual(Object.fromEntries(url.searchParams),{origin,invite,expires:String(expires)});
  const lines=terminalQR(uri).replace(/\x1b\[[0-9;]+m/g,"").split("\n");
  assert.ok(lines.length>20 && lines.every(line=>line.length===lines.length*2-1 && /^    .*    $/.test(line)));
  assert.ok(lines.slice(0,2).concat(lines.slice(-2)).every(line=>!line.trim()));
  assert.throws(()=>invitationURI({origin,invite,expires:now},now));
  assert.throws(()=>invitationURI({origin,invite:"abc",expires},now));
});

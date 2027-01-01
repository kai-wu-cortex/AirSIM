import test from 'node:test';
import assert from 'node:assert/strict';
import { nginxIPConfig, wakeHTTP, wakeLocation } from '../configure-ip.mjs';

test('IP endpoint keeps APIs off plaintext and preserves HTTPS/WSS origin', () => {
  const bootstrap = nginxIPConfig('118.178.109.247');
  assert.match(bootstrap, /location \/ \{ return 404; \}/);
  assert.doesNotMatch(bootstrap, /proxy_pass|listen 443/);
  const config = nginxIPConfig('118.178.109.247', true);
  assert.match(config, /listen 443 ssl/);
  assert.match(config, /proxy_set_header Host 118\.178\.109\.247;/);
  assert.match(config, /proxy_set_header X-Forwarded-Proto https;/);
  assert.match(config, /proxy_set_header Upgrade \$http_upgrade;/);
  assert.match(config, /access_log off;/);
  assert.doesNotMatch(config, /8789|8790|8792|\/v1\/wake/);
  assert.throws(() => nginxIPConfig('example.com; injected {}'));
});

test('operator can share HTTPS 443 without sending ordinary Relay or media traffic to wake', () => {
  const ip = '192.0.2.10';
  assert.throws(() => nginxIPConfig(ip, false, true), /--tls/);
  const config = nginxIPConfig(ip, true, true);
  const [plain, tls] = config.split('listen 443 ssl');
  assert.ok(plain.includes('http {' + wakeHTTP));
  assert.doesNotMatch(plain.replace(wakeHTTP, ''), /wake|proxy_pass/);
  assert.match(wakeHTTP, /limit_req_zone \$airsim_wake_enrollment zone=airsim_wake_enroll:/);
  assert.match(wakeHTTP, /limit_conn_zone \$binary_remote_addr zone=airsim_wake_connections:/);
  const location = tls.match(/location ~ (\S+) \{[^}]+\}/);
  assert.ok(location);
  const match = new RegExp(location[1]);
  for (const leaf of ['healthz', 'enroll', 'revoke', 'deliver'])
    assert.ok(match.test('/v1/wake/' + leaf));
  for (const path of ['/healthz', '/v1/wake', '/v1/wake/enroll/extra', '/v1/private/wake',
    '/v1/devices/register', '/v1/calls/test/connect', '/v2/media', '/dashboard'])
    assert.equal(match.test(path), false);
  assert.match(location[0], /proxy_pass http:\/\/127\.0\.0\.1:8792;/);
  assert.match(location[0], /limit_req zone=airsim_wake_enroll /);
  assert.match(location[0], /limit_conn airsim_wake_connections /);
  assert.match(location[0], /proxy_next_upstream off;/);
  assert.match(location[0], /access_log off;/);
  assert.match(location[0], /client_max_body_size 16k;/);
  assert.match(tls, /location \/ \{\s+proxy_pass http:\/\/127\.0\.0\.1:8787;/);
  assert.equal(config.replace(wakeHTTP, '').replace(wakeLocation, ''), nginxIPConfig(ip, true));
});

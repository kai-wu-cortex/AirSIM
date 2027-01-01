import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { setTimeout as delay } from 'node:timers/promises';
import net from 'node:net';
import { randomUUID, randomBytes } from 'node:crypto';
import { WakeGateway } from '../../wake-gateway/gateway.mjs';
import { wakeServer } from '../../wake-gateway/server.mjs';
import WebSocket from 'ws';
import { generateConfig } from '../configure.mjs';

async function freePort() {
  const server = net.createServer().listen(0, '127.0.0.1');
  await once(server, 'listening'); const port = server.address().port;
  await new Promise(r => server.close(r)); return port;
}

test('real workerd: private invitations, no Apple, E2E inbox, both PCM directions, cancellation and restart', { timeout: process.env.AIRSIM_TEST_STANDBY ? 115000 : 40000 }, async t => {
  const dir = await mkdtemp(join(tmpdir(), 'airsim-host-test-'));
  const dataDir = join(dir, 'data'); await mkdir(dataDir);
  const [httpPort, maintenancePort, apnsPort] = await Promise.all([freePort(), freePort(), freePort()]);
  const origin = `http://127.0.0.1:${httpPort}`;
  const config = {PRIVATE_ORIGIN:'https://private.example:8443', DASHBOARD_TOKEN: 'test-only-'.repeat(8), ALLOWED_BUNDLE_ID: 'com.example.airsim'};
  assert.throws(()=>generateConfig({config:{...config,APNS_P8:'not allowed'},dataDir}));
  assert.throws(()=>generateConfig({config:{...config,WAKE_GATEWAY_URL:config.PRIVATE_ORIGIN},dataDir}));
  // A test server can expose two independent HTTPS services on the same host.
  assert.doesNotThrow(()=>generateConfig({config:{...config,
    PRIVATE_ORIGIN:"https://192.0.2.11:18443",WAKE_GATEWAY_URL:"https://192.0.2.11:18444"},dataDir}));
  const configPath = join(dir, 'config.capnp');
  await writeFile(configPath, generateConfig({ config, dataDir, httpPort, maintenancePort, apnsPort }));
  let child, logs = '', sockets = [];
  async function start() {
    child = spawn(resolve('node_modules/.bin/workerd'), ['serve', configPath], { stdio: ['ignore','pipe','pipe'] });
    child.stdout.on('data', b => { logs += b; }); child.stderr.on('data', b => { logs += b; });
    for (let i = 0; i < 100; i++) {
      if (child.exitCode !== null) throw new Error('workerd exited: ' + logs);
      try { if ((await fetch(origin + '/healthz')).ok) return; } catch {}
      await delay(50);
    }
    throw new Error('workerd not ready: ' + logs);
  }
  async function stop() {
    for (const s of sockets) s.terminate(); sockets = [];
    if (child && child.exitCode === null) { const exit = once(child, 'exit'); child.kill('SIGTERM'); const timer = setTimeout(() => child.kill('SIGKILL'), 1500); await exit; clearTimeout(timer); }
  }
  t.after(async () => { await stop(); await rm(dir, { recursive: true, force: true }); });
  const post = (path, value, headers = {}) => fetch(origin + path, { method: 'POST', headers: { 'content-type': 'application/json', ...headers }, body: JSON.stringify(value) });
  const auth = { device_id: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb', device_secret: 'c'.repeat(64) };
  const reg = { ...auth, relay_mode: 'private_v1', bundle_id: config.ALLOWED_BUNDLE_ID, environment: 'sandbox' };
  async function socket(path, options) {
    const ws = new WebSocket(origin.replace('http:', 'ws:') + path, options); sockets.push(ws);
    ws.messages = [];
    ws.on('message', (data, binary) => ws.messages.push({ data, binary }));
    await once(ws, 'open'); return ws;
  }
  async function until(check) { for (let i = 0; i < 100; i++) { if (check()) return; await delay(20); } assert.fail('event missing: ' + logs); }
  await start();
  assert.equal((await (await fetch(origin + '/healthz')).json()).capabilities.media_phase_stats, 1);
  assert.equal((await fetch(origin + '/dashboard')).status, 200);
  assert.equal((await fetch(origin + '/dashboard/api/summary')).status, 401);
  assert.equal((await post('/scheduled', {})).status, 404);
  const health=await (await fetch(origin+'/healthz')).json();
  assert.equal(health.origin,config.PRIVATE_ORIGIN);
  assert.equal(health.capabilities.private_relay,1);
  assert.equal(health.wake_gateway,'');
  assert.equal((await post('/private/invite', {})).status,404);
  assert.equal((await post('/v1/devices/register', reg)).status,403);
  assert.equal((await post('/v1/private/claim', {...reg,invite:'0'.repeat(64)})).status,403);
  const issue=async()=> (await fetch('http://127.0.0.1:'+maintenancePort+'/private/invite',{method:'POST'})).json();
  const qr=await issue();
  assert.match(qr.invite,/^[0-9a-f]{64}$/);
  assert.equal(qr.origin,config.PRIVATE_ORIGIN);
  assert.ok(qr.expires>Date.now()+295000 && qr.expires<=Date.now()+300000);
  const claim={...reg,invite:qr.invite};
  assert.equal((await post('/v1/private/claim', {...claim,voip_token:'0'.repeat(64)})).status,400);
  assert.equal((await post('/v1/private/claim',claim)).status,200);
  assert.equal((await post('/v1/private/claim',claim)).status,200);
  assert.equal((await post('/v1/private/claim',{...claim,device_id:'0'.repeat(32)})).status,403);
  const race=(await issue()).invite;
  const claims=await Promise.all(['1','2'].map(c=>post('/v1/private/claim',{...reg,device_id:c.repeat(32),invite:race})));
  assert.deepEqual(claims.map(c=>c.status).sort(),[200,403]);
  assert.equal((await post('/v1/private/events',{device_id:reg.device_id})).status,401);
  assert.equal((await post('/v1/private/events',{...auth,wait_ms:30000})).status,400);
  assert.equal((await post('/v1/private/events',{...auth,retry_later:["invalid"]})).status,400);
  assert.equal((await post('/v1/private/wake',{...auth,enabled:true})).status,400);
  assert.equal((await post('/v1/private/wake',{...auth,enabled:false})).status,200);
  assert.equal((await post('/v1/devices/register', reg)).status,200);
  assert.equal((await post('/v1/devices/register', { ...reg, device_secret: 'a'.repeat(64) })).status, 401);
  const heartbeat = { ...auth, event: 'agent_heartbeat', agent_id: 'synthetic-agent', at_ok: true, cellular_state: 'registered' };
  assert.equal((await post('/v1/events/heartbeat', heartbeat)).status, 202);
  // Heartbeat and command socket must stay independent and scoped to an authenticated agent.
  const channel = async () => (await (await post('/v1/devices/status', auth)).json()).agents
    .find(agent => agent.agent_id === heartbeat.agent_id);
  const idleChannel = await channel();
  assert.equal(idleChannel.cloud_online, true);
  assert.equal(idleChannel.command_connected, false);
  assert.ok(Number.isSafeInteger(idleChannel.heartbeat_age_ms) && idleChannel.heartbeat_age_ms >= 0);
  assert.equal((await post('/v1/devices/status', {...auth,device_secret:'a'.repeat(64)})).status,401);
  const otherSocket = await socket('/v2/devices/'+auth.device_id+'/commands/connect?agent_id=another-agent',
      { headers: { Authorization: 'Bearer ' + auth.device_secret } });
  assert.equal((await channel()).command_connected, false);
  otherSocket.terminate();
  await once(otherSocket,'close');
  const agentCommands = await socket('/v2/devices/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/commands/connect?agent_id=synthetic-agent', { headers: { Authorization: 'Bearer ' + auth.device_secret } });
  const connected = await channel();
  assert.equal(connected.command_connected, true);
  assert.equal(connected.received_at_ms, undefined);
  assert.ok(!JSON.stringify(connected).includes(auth.device_secret));
  if (process.env.AIRSIM_TEST_STANDBY) {
    // Opt in to the full real-time alarm cycle on an isolated local workerd.
    agentCommands.send(JSON.stringify({event:"standby_v1", enabled:true}));
    for (let i=0; i<68 && agentCommands.messages.length===0; i++) await delay(1000);
    assert.equal(agentCommands.messages.length, 1, "expected one standby pulse: "+logs.slice(-700));
    assert.deepEqual(JSON.parse(agentCommands.messages.shift().data.toString()), {event:"heartbeat_probe_v1"});
    assert.ok((await channel()).heartbeat_age_ms >= 59000, "a probe does not refresh a heartbeat");
    agentCommands.send(JSON.stringify({event:"standby_v1", enabled:false}));
  }
  const command = { ...auth, command_id: 'c87f982a-1750-4f03-9a96-6553e454f522', type: 'dial', number: '123456', target_agent_id: 'synthetic-agent' };
  const first = await post('/v2/commands/enqueue', command, { 'x-forwarded-proto': 'https' });
  assert.equal(first.status, 202); const result = await first.json();
  assert.ok(result.call.media_url.startsWith('wss://private.example:8443/'));
  const duplicate = await (await post('/v2/commands/enqueue', command)).json();
  assert.equal(duplicate.duplicate, true);
  assert.equal(duplicate.call.call_uuid, result.call.call_uuid);
  await until(() => agentCommands.messages.length === 1);
  const path = `/v1/calls/${result.call.call_uuid}/connect?token=${result.call.call_secret}`;
  const agent = await socket(path + '&role=agent');
  const iphone = await socket(path + '&role=iphone');
  iphone.send(JSON.stringify({ action: 'answer' }));
  await until(() => agent.messages.some(m => !m.binary && m.data.toString().includes('answer')));
  agent.send(Buffer.from([1,2,3,4])); iphone.send(Buffer.from([5,6,7,8]));
  await until(() => iphone.messages.some(m => m.binary) && agent.messages.some(m => m.binary));
  assert.deepEqual(iphone.messages.find(m => m.binary).data, Buffer.from([1,2,3,4]));
  assert.deepEqual(agent.messages.find(m => m.binary).data, Buffer.from([5,6,7,8]));
  const active = JSON.stringify({ status: 'active', carrier_state: 'active', uplink_bundle_frames: 4,
    call_id: result.call.call_id, call_uuid: result.call.call_uuid, generation: result.call.generation || 1 });
  agent.send(active);
  await until(() => iphone.messages.some(m => !m.binary && m.data.toString() === active));
  const bundle = Buffer.alloc(4 * 320);
  for (let i = 0; i < 4; i++) bundle.fill(i + 1, i * 320, (i + 1) * 320);
  iphone.send(bundle);
  await until(() => agent.messages.some(m => m.binary && m.data.equals(bundle)));
  agent.send(JSON.stringify({ ...JSON.parse(active), carrier_state: 'held' }));
  await until(() => iphone.messages.some(m => !m.binary && m.data.toString().includes('"carrier_state":"held"')));
  assert.equal(agent.messages.filter(m => m.binary && m.data.length === bundle.length).length, 1);
  const poll=async (ack=[],wait_ms=0)=>{
    const resp=await post('/v1/private/events',{...auth,ack,wait_ms});
    assert.equal(resp.status,200,logs);
    const reply=await resp.json();
    assert.equal(reply.wake_enabled,false);
    return reply.events;
  };
  const id={...auth,agent_id:'synthetic-agent',call_id:'synthetic-incoming',call_uuid:randomUUID(),generation:1};
  const incoming={...id,event:'incoming_call',call_secret:'synthetic-secret'.repeat(2),
    number:'private-number',issued_at:new Date().toISOString(),expires_at:new Date(Date.now()+30000).toISOString()};
  const wait=poll([],3000);
  await delay(60);
  assert.equal((await post('/v2/events/call',incoming)).status,202,logs);
  const rings=await wait;
  assert.equal(rings.length,1);
  assert.equal(rings[0].kind,'call');
  assert.ok(!JSON.stringify(rings).includes('private-number'));
  assert.equal((await post('/v2/events/call',incoming)).status,202);
  assert.deepEqual(await poll(),rings);
  assert.equal((await post('/v2/events/call-state',{...id,event:'call_state',phase:'ended'})).status,202,logs);
  assert.deepEqual(await poll(),[]);
  assert.equal((await post('/v1/events/call-owner',{...id,event:'call_owner',phase:'ended',owner:'android'})).status,202);
  const terminal=await poll();
  assert.equal(terminal[0].kind,'owner');
  assert.deepEqual(await poll([terminal[0].id]),[]);
  const sms={...auth,event:'incoming_sms',delivery_id:'delivery-one',agent_id:id.agent_id,timestamp:new Date().toISOString()};
  assert.equal((await post('/v1/events/sms',{...sms,content:'no plaintext'})).status,400);
  sms.e2e={v:1,kid:'aaaaaaaa',n:'x'.repeat(16),ct:Buffer.alloc(4000,1).toString('base64url')};
  for (const timestamp of [[sms.timestamp], ' '.repeat(100)+sms.timestamp]) {
    assert.equal((await post('/v1/events/sms',{...sms,timestamp})).status,400);
  }
  for (const field of ["sender","content","sim_slot","sim_number","sim_carrier"]) {
    assert.equal((await post('/v1/events/sms',{...sms,[field]:"not allowed"})).status,400);
  }
  assert.equal((await post('/v1/events/sms',sms)).status,202,logs);
  const backlog=await poll();
  assert.equal(backlog[0].kind,'sms');
  assert.ok(!JSON.stringify(backlog).includes('delivery-one'));
  await stop(); await start();
  assert.deepEqual(await poll(),backlog);
  assert.deepEqual(await poll([backlog[0].id]),[]);
  assert.equal((await (await post('/v1/events/sms',sms)).json()).duplicate,true);
  assert.deepEqual(await poll(),[]);
  assert.equal((await post('/v1/events/sms',{...sms,agent_id:'another-agent'})).status,202);
  assert.notEqual((await poll())[0].id,backlog[0].id);
  // Run the actual alarm -> HTTP gateway path without ever contacting a public
  // service. Only this test's generated outbound binding points at loopback.
  await stop();
  const deliveries=[];
  let transientFailures=0;
  const gateway = new WakeGateway({path:":memory:",bundle:config.ALLOWED_BUNDLE_ID,environment:"sandbox",
    verify:async()=>true,send:async (token,push)=>{
      if (transientFailures>0) { transientFailures--; return 503; }
      deliveries.push({token,push});
      return 200;
    }});
  const apple = wakeServer(gateway);
  apple.listen(apnsPort,"127.0.0.1"); await once(apple,"listening");
  t.after(()=>{apple.closeAllConnections();apple.close();gateway.close();});
  const token = () => randomBytes(32).toString("hex");
  const grant={route:token().slice(0,32),ticket:token(),owner:token(),
    device_token:randomBytes(80).toString("base64"),environment:"sandbox",bundle_id:config.ALLOWED_BUNDLE_ID,
    voip_token:token(),alert_token:token()};
  assert.equal((await gateway.handle("/v1/wake/enroll",grant)).status,200);
  config.WAKE_GATEWAY_URL="https://wake.example";
  const cfg=generateConfig({config,dataDir,httpPort,maintenancePort,apnsPort})
    .replace('(name = "INTERNET", service = "internet")','(name = "INTERNET", service = "apns")');
  assert(!cfg.includes('(name = "INTERNET", service = "internet")'));
  await writeFile(configPath,cfg);
  await start();
  const wake={...auth,enabled:true,gateway:config.WAKE_GATEWAY_URL,route:grant.route,ticket:grant.ticket};
  const publicHealth=await (await fetch(origin+"/healthz")).json();
  assert.equal(publicHealth.origin,config.PRIVATE_ORIGIN);
  assert.equal(publicHealth.wake_gateway,config.WAKE_GATEWAY_URL);
  assert.equal((await post("/v1/private/wake",{...wake,gateway:"https://else.example"})).status,400);
  assert.equal((await post("/v1/private/wake",wake)).status,200);
  const ring={...incoming,call_uuid:randomUUID(),call_id:"second",expires_at:new Date(Date.now()+30000).toISOString()};
  assert.equal((await post("/v2/events/call",ring)).status,202);
  await until(()=>deliveries.length===1);
  assert.equal(deliveries[0].token,grant.voip_token);
  assert.equal(deliveries[0].push.pushType,"voip");
  assert.ok(deliveries[0].push.payload.airsim_private.box);
  assert.ok(!JSON.stringify(deliveries).includes("private-number"));
  assert.equal((await post("/v1/events/sms",{...sms,delivery_id:"oversize"})).status,202);
  await until(()=>deliveries.length===2);
  assert.equal(deliveries[1].token,grant.alert_token);
  assert.equal(deliveries[1].push.payload.airsim_private.box,undefined);
  const queued=await (await post("/v1/private/events",auth)).json();
  assert.equal(queued.wake_enabled,true);
  assert.ok(queued.events.some(e=>e.kind==="sms" && e.box.length>3300));
  await post("/v1/private/events",{...auth,ack:queued.events.map(e=>e.id)});
  await post("/v1/events/sms",{...sms,delivery_id:"history",timestamp:new Date(Date.now()-86400000).toISOString()});
  await delay(450);
  assert.equal(deliveries.length,2);
  const old=await (await post("/v1/private/events",auth)).json();
  assert.equal(old.events.length,1);
  const live=post("/v1/private/events",{...auth,ack:[old.events[0].id],wait_ms:2000});
  await delay(100);
  await post("/v1/events/sms",{...sms,delivery_id:"immediate"});
  const handled=await (await live).json();
  assert.equal(handled.events.length,1);
  await post("/v1/private/events",{...auth,ack:[handled.events[0].id]});
  await delay(1250);
  assert.equal(deliveries.length,2);
  await post("/v1/private/wake",{...auth,enabled:false});
  await post("/v1/events/sms",{...sms,delivery_id:"off"});
  await delay(450);
  assert.equal(deliveries.length,2);
  assert.equal((await post("/v1/private/wake",wake)).status,200);
  transientFailures=1;
  await post("/v1/events/sms",{...sms,delivery_id:"transient-failure"});
  await until(()=>deliveries.length===3);
  assert.equal(transientFailures,0);
  await stop();
  // A deployment change may not redirect the user's existing ticket.
  await writeFile(configPath,cfg.replaceAll("https://wake.example","https://moved.example"));
  await start();
  const migrated=await (await fetch(origin+"/healthz")).json();
  assert.equal(migrated.origin,config.PRIVATE_ORIGIN);
  assert.equal(migrated.wake_gateway,"https://moved.example");
  assert.equal((await (await post("/v1/private/events",auth)).json()).wake_enabled,false);
  await post("/v1/events/sms",{...sms,delivery_id:"changed-gateway"});
  await delay(450);
  assert.equal(deliveries.length,3);
  for (let page=0;page<21;page++) {
    assert.equal((await post("/v1/events/sms",{...sms,delivery_id:"page-"+page})).status,202);
  }
  const locked = await poll();
  assert.equal(locked.length,20);
  const nextPage = await (await post("/v1/private/events",{...auth,retry_later:locked.map(e=>e.id)})).json();
  assert.ok(nextPage.events.length > 0 && nextPage.events.every(e=>!locked.some(previous=>previous.id===e.id)));
  assert.ok(!logs.includes(reg.device_secret) && !logs.includes(qr.invite) && !logs.includes(grant.ticket));
});

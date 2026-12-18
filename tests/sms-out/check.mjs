import { fixture } from './fixture.mjs';
import { createDecipheriv, createHash, hkdfSync, randomUUID } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import assert from 'node:assert/strict';

let count = 0;
function check(ok, name) { assert.ok(ok, name); count++; }
const now = Math.floor(Date.now()/1000);
const f = fixture('synthetic-client', 'synthetic-agent', Buffer.alloc(64, 83).toString('base64'));
const { phone, swift, slots } = f;
const sample = { number: '00000012345001', body: 'SYNTHETIC-SMS-TEST-中文', slot: slots[0] };
const send = fields => swift('send', { ...sample, ...fields });
const receipt = (request, result, fields) => swift('receipt', { request, box: result.response.result.box, ...fields });

const vectorFile = new URL('vector.json', import.meta.url);
if (process.argv.includes('--generate-vector')) {
  const { command, request } = send({});
  const box = phone('send', command).response.result.box;
  writeFileSync(vectorFile, JSON.stringify({ ...f.registration, command, request, box }, null, 2) + '\n');
}
const vector = JSON.parse(readFileSync(vectorFile));
check(swift('receipt', vector).code === 'sent', 'Android vector to Swift');
function decrypt(box, purpose, id) {
  const field = s => {
    const n = Buffer.alloc(4);
    n.writeUInt32BE(Buffer.byteLength(s));
    return Buffer.concat([n, Buffer.from(s)]);
  };
  const aad = Buffer.concat([Buffer.from('AirSIM/SMS-Out/v1'), ...[purpose,vector.device_id,vector.agent,id].map(field)]);
  const data = Buffer.from(box, 'base64url');
  const key = hkdfSync('sha256', Buffer.from(f.root, 'base64'), data.subarray(0,32), aad, 32);
  const aes = createDecipheriv('aes-256-gcm', key, data.subarray(32,44));
  aes.setAAD(aad);
  aes.setAuthTag(data.subarray(-16));
  return JSON.parse(Buffer.concat([aes.update(data.subarray(44,-16)), aes.final()]));
}
const v = decrypt(vector.command.box, 'send', vector.command.command_id);
check(v.number === sample.number && v.body === sample.body && v.subscription === 41, 'Swift vector');
check(decrypt(vector.box, 'receipt', vector.command.command_id).digest ===
  createHash('sha256').update(Buffer.from(vector.command.box,'base64url')).digest('base64url'), 'request commitment');
const { command, request } = send({});
const other = send({ id: request.id, body: 'changed' });
check(command.box.slice(0,58) !== other.command.box.slice(0,58), 'fresh salt and nonce');
check(swift('unverified', sample).rejected, 'unconfirmed pairing');
for (const change of [{number:'*123#'}, {body:'a'.repeat(2001)}, {slot:{...slots[0],sub_id:-1}}])
  check(send(change).rejected, 'invalid input');
const roster = phone('roster').response.sms_out_v1;
check(swift('roster', {box:roster}).length === 2, 'verified roster');
check(swift('roster', {box:roster,time:now+500}).rejected, 'expired roster');
const flip = box => (box[0] === 'a' ? 'b' : 'a') + box.slice(1);
for (const [mode, change, fields] of [
  ['tamper',{box:flip(command.box)}], ['tag',{box:command.box.slice(0,-6)+'AAABBB'}],
  ['target',{target_agent_id:'other'}], ['request',{command_id:randomUUID()}],
  ['device',{}, {registration:{ ...f.registration,device_id:'another-client' }}],
  ['generation',{}, {root:Buffer.alloc(64,44).toString('base64')}],
  ['direction',{box:roster}], ['outer',{sim_account:slots[1].id}], ['outer',{number:'000000123'}],
  ['media',{}], ['blocked',{}], ['revoked',{}], ['unverified',{}], ['missing',{}], ['replaced',{}], ['credentials',{}], ['cleared',{}], ['localOnly',{}],
  ['plaintext',{type:'send_sms',number:sample.number,message:sample.body}],
  ['expired',send({time:now-300}).command], ['future',send({time:now+300}).command],
]) {
  const denied = phone(mode,{ ...command, ...change },fields);
  check(denied.calls.length === 0 && denied.response.status === 'failed', mode);
}
for (const [mode, list, code] of [
  ['removed',[], 'line'], ['swap',[{...slots[0],sub_id:88}], 'line'],
  ['move',[{...slots[0],slot_index:1}], 'line'], ['replace',[{...slots[0],id:'new'}], 'line'],
  ['ambiguous',[...slots,slots[0]], 'line'], ['duplicateSubscription',[slots[0],{...slots[1],sub_id:41}], 'line'],
  ['moveLate',slots,'line'], ['revokeLate',slots,'line'], ['default',slots,'line'],
  ['permission',slots,'permission'], ['failed',slots,'failed']
]) {
  const item = send({});
  const result = phone(mode,item.command,{slots:list});
  check(result.calls.length === (mode === 'failed' ? 1 : 0) && receipt(item.request,result).code === code, mode);
  check(phone('retry',item.command).calls.length === 0, mode+' retry');
}
const long = send({body: '分段'.repeat(1000), slot: slots[1]});
const multi = phone('send',long.command);
check(multi.calls.length === 1 && multi.calls[0].sub === 42 && multi.calls[0].segments > 1 &&
  receipt(long.request,multi).segments === multi.calls[0].segments, 'multipart on second SIM');
check(multi.progress.length === 1 && receipt(long.request,{response:multi.progress[0]}).code === 'submitted',
  'authenticated progress distinct from success');
check(!multi.log && !JSON.stringify(multi.response).includes(slots[1].id), 'no sensitive log or result');
const race = phone('race',command,{slots:[...slots].reverse()});
check(race.calls.length === 1 && race.calls[0].sub === 41 && receipt(request,race).code === 'sent', '8 concurrent deliveries');
const again = phone('restarted',command);
check(again.calls.length === 0 && receipt(request,again).code === 'sent', 'process restart');
check(again.response.result.box !== race.response.result.box, 'fresh receipt key');
check(phone('collision',other.command).response.status === 'failed', 'same ID new intent');
for (const change of [{box:flip(race.response.result.box)}, {box:command.box}, {box:roster},
  {request:{ ...request,id:randomUUID() }}, {request:other.request}, {root:Buffer.alloc(64,0).toString('base64')}])
  check(receipt(request,race,change).rejected, 'forged or misbound receipt');
const crash = send({});
check(phone('crash',crash.command).calls.length === 1, 'hard crash after modem handoff');
const unknown = phone('restart',crash.command);
check(!unknown.calls.length && receipt(crash.request,unknown).code === 'unknown', 'no resend after crash');
const local = {request_id:command.command_id,phone:sample.number,message:sample.body,sim_account:slots[0].id,
  slot:'0',subscription:'41',time:String(now)};
check(!phone('local',local).calls.length, 'no LAN replay after cloud');
const alt = send({});
local.request_id = alt.command.command_id;
const first = phone('local',local);
check(first.response.sent && first.calls.length === 1 && first.calls[0].sub === 41, 'authenticated LAN gateway');
check(!phone('local',local).calls.length && !phone('cross',alt.command).calls.length, 'LAN repeat and cloud collision');
const ble = send({});
const control = {sms_request_id:ble.command.command_id, number:sample.number, message:sample.body,
  sim_account:slots[0].id, slot:0, subscription:41, timestamp_ms:now*1000};
check(phone('bluetooth',control).calls.length === 1, 'authenticated BLE gateway');
check(!phone('bluetooth',control).calls.length && !phone('cross',ble.command).calls.length, 'BLE and cloud collision');
check(!phone('bluetooth',{...control,sms_request_id:command.command_id}).calls.length, 'no BLE replay after cloud');
const ledger = readFileSync(f.dir+'/sms-out.json','utf8');
check(![sample.number, sample.body, slots[0].id, f.root].some(value=>ledger.includes(value)), 'journal minimization');
const data = JSON.parse(ledger);
data.clock = now + 1000;
writeFileSync(f.dir+'/sms-out.json', JSON.stringify(data));
check(!phone('rollback',send({}).command).calls.length,'clock rollback');
writeFileSync(f.dir+'/sms-out.json', '{');
check(!phone('corrupt',send({}).command).calls.length,'corrupt ledger');
console.log('PASS '+count+' checks, production Standalone gateway, fake Android framework and SmsManager');

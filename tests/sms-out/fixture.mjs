import { spawnSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import assert from 'node:assert/strict';
import { mkdtempSync } from 'node:fs';
import { join } from 'node:path';

export function fixture(device_id, agent, root = randomBytes(64).toString('base64')) {
  const dir = mkdtempSync(join(process.env.AIRSIM_SMS_TEST, 'phone-'));
  const registration = { device_id, agent, relay_url: 'https://127.0.0.1' };
  const slots = [0, 1].map(slot_index => ({
    id: 'synthetic-account-' + slot_index, slot_index, sub_id: 41 + slot_index,
    label: 'Synthetic SIM ' + (slot_index + 1),
  }));
  function cli(client, mode, fields) {
    const input = JSON.stringify({ registration, slots, root, mode, ...fields });
    const result = spawnSync(client ? join(process.env.AIRSIM_SMS_TEST, 'client') : 'java',
      client ? [] : ['-cp', process.env.AIRSIM_SMS_CP, 'com.airsim.phonecontrol.Fixture', dir],
      { input, encoding: 'utf8', timeout: 10000 });
    if (result.status !== (mode === 'crash' ? 42 : 0)) {
      console.error(result.stderr?.split('\n').slice(0, 5).join('\n'));
      assert.fail('fixture process failed: ' + mode);
    }
    return JSON.parse(result.stdout);
  }
  return { dir, slots, registration, root,
    swift: (mode, fields) => cli(true, mode, fields),
    phone: (mode, command, fields) => cli(false, mode, { command, ...fields }) };
}

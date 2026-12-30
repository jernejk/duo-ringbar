import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, readdirSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { now } from '../public/status.js';
import { samples } from '../public/sample.js';
import { week } from '../public/usage.js';
import { tailnetServer } from '../server/tailnet.js';

const owner = 'fixture@example.invalid';
const config = {
  owner: createHash('sha256').update(owner).digest('hex'), origin: 'https://127.0.0.1:8478',
  readers: ['100.64.1.2'], machines: {
    notebook: { name: 'Notebook', addresses: ['100.64.1.3'] },
    desktop: { name: 'Desktop', addresses: ['100.64.1.4'] },
  },
};
const status = '/phone/machines/notebook/v1/status';
const session = '/phone/session';
const ip = 'x-forwarded-for';
function fixture() {
  const capturedAt = now() - 2;
  const reading = samples(capturedAt)[0].status;
  return { capturedAt, hours: [[Math.floor(capturedAt / 3600) * 3600, 123]],
    status: { ...reading, rejected: 0, source: 'ringbar', extra: 'discard', events: [] } };
}

async function start(t, dir) {
  const server = tailnetServer(config, dir);
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => server.close());
  const headers = { host: '127.0.0.1:8478', 'x-ringbar': '1', 'tailscale-user-login': owner,
    'x-forwarded-proto': 'https', [ip]: '100.64.1.2' };
  // Test the loopback side of the proxy, including the original host header.
  const request = async (path, extra, body) => {
    const { request: send } = await import('node:http');
    return new Promise((resolve, reject) => {
      const req = send({ host: '127.0.0.1', port: server.address().port, path, method: body ? 'PUT' : 'GET',
        headers: { ...headers, ...extra } }, res => {
        let text = '';
        res.on('data', chunk => { text += chunk; });
        res.on('end', () => resolve({ code: res.statusCode, headers: res.headers, text }));
      });
      req.on('error', reject);
      req.end(body);
    });
  };
  return { request, put: (data, extra) => request('/phone/snapshot',
    { [ip]: '100.64.1.3', 'content-type': 'application/json', ...extra }, JSON.stringify(data)) };
}

function directory(t) {
  const dir = mkdtempSync(join(tmpdir(), 'ringbar-tailnet-'));
  t.after(() => rmSync(dir, { recursive: true }));
  return dir;
}

test('only the configured reader and sender roles may use their own routes', async t => {
  const { request, put } = await start(t, directory(t));
  assert.match((await request('/')).text, /ringbar-source/);
  for (const headers of [{ host: 'other.invalid' }, { origin: 'https://other.invalid' },
    { 'tailscale-user-login': 'someone@example.invalid' }, { 'x-forwarded-proto': 'http' },
    { [ip]: '100.64.1.2, 100.64.1.9' }, { [ip]: '100.64.1.3' }, { 'x-ringbar': '' }]) {
    assert.equal((await request(session, headers)).code, 403);
  }
  assert.equal((await request('/settings.json')).code, 404);
  assert.equal((await put(fixture(), { [ip]: '100.64.1.2' })).code, 403);
  assert.equal((await put(fixture(), { origin: config.origin })).code, 403);
  assert.equal((await request(status)).code, 503);
});

test('replacement survives restart, never adds a retry twice and cannot overwrite another machine', async t => {
  const dir = directory(t);
  const { put } = await start(t, dir);
  const data = fixture();
  assert.equal((await put(data)).code, 204);
  assert.equal((await put(data)).code, 204);
  assert.equal((await put({ ...data, hours: [] })).code, 409);
  assert.equal((await put({ ...data, capturedAt: data.capturedAt - 1 })).code, 409);
  const newer = { ...data, capturedAt: data.capturedAt + 1 };
  assert.equal((await put(newer)).code, 204);
  assert.deepEqual(readdirSync(dir), ['notebook.snapshot.json']);
  assert.equal(statSync(join(dir, readdirSync(dir)[0])).mode & 0o777, 0o600);
  const { request } = await start(t, dir);
  const result = await request(status);
  assert.equal(result.code, 200);
  assert.equal(result.headers['cache-control'], 'no-store');
  assert.equal(JSON.parse(result.text).extra, undefined);
  const machines = JSON.parse((await request(session)).text).machines;
  assert.deepEqual(machines[0].hours, data.hours);
  assert.equal(machines[0].capturedAt, newer.capturedAt);
  assert.equal(machines[1].capturedAt, null);
});

test('reject partial or stale publications, untrusted time and invalid hours', async t => {
  const { put } = await start(t, directory(t));
  const data = fixture();
  for (const edit of [{ hours: [[0, 1]] }, { hours: [...data.hours, ...data.hours] },
    { hours: [[data.hours[0][0], -1]] }, { capturedAt: now() - 600 },
    { status: { ...data.status, source: 'demo' } }, { status: { ...data.status, rejected: 1 } }]) {
    assert.equal((await put({ ...data, ...edit })).code, 400);
  }
});

test('local days include the current hour and distinguish a missing day from zero', () => {
  const at = +new Date(2026, 8, 4, 12) / 1000;
  const days = week({ capturedAt: at - 86400, hours: [[at - 86400, 7], [at - 90000, 2]] }, at);
  assert.deepEqual(days.map(d => d.total), [0, 0, 0, 0, 0, 9, null]);
});

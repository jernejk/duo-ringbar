import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, readdirSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { now } from '../public/status.js';
import { samples } from '../public/sample.js';
import { week } from '../public/usage.js';
import { defaults } from '../public/rules.js';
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

async function start(t, dir, push) {
  const settings = push ? { ...config, readers: [...config.readers, '100.64.1.5'],
    push: { enabled: true, addresses: config.readers } } : config;
  const server = tailnetServer(settings, dir, push);
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => server.close());
  const headers = { host: '127.0.0.1:8478', 'x-ringbar': '1', 'tailscale-user-login': owner,
    'x-forwarded-proto': 'https', [ip]: '100.64.1.2' };
  // Test the loopback side of the proxy, including the original host header.
  const request = async (path, extra, body, method = body ? 'PUT' : 'GET') => {
    const { request: send } = await import('node:http');
    return new Promise((resolve, reject) => {
      const req = send({ host: '127.0.0.1', port: server.address().port, path, method,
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

const pushPath = '/phone/push';
const subscription = { endpoint: 'https://web.push.apple.com/synthetic',
  keys: { auth: 'a'.repeat(22), p256dh: 'b'.repeat(87) } };
const registration = JSON.stringify({ subscription, rules: defaults });
const write = { origin: config.origin, 'content-type': 'application/json' };

test('only the assigned phone can see push state, register with Apple or change delivery', async t => {
  const sent = [];
  const { request } = await start(t, directory(t), { key: 'example', send: async (_, body) => sent.push(body) });
  const peer = { [ip]: '100.64.1.5' };
  const describe = async headers => JSON.parse((await request(session, headers)).text);
  assert.equal((await describe()).pushKey, 'example');
  assert.equal((await describe(peer)).pushKey, null);
  for (const headers of [peer, { origin: '' }, { origin: 'https://example.invalid' },
    { 'x-ringbar': '' }, { [ip]: '100.64.1.3' }]) {
    assert.equal((await request(pushPath, { ...write, ...headers }, registration)).code, 403);
  }
  assert.equal((await request(pushPath, write, registration.replace('web.push.apple.com','fcm.googleapis.com'))).code, 400);
  assert.equal((await request(pushPath, write, registration.replace('web.push.apple.com','127.0.0.1'))).code, 400);
  assert.equal((await request(pushPath, write, 'x'.repeat(9000))).code, 413);
  assert.equal(sent.length, 0);
  assert.equal((await request(pushPath, write, registration)).code, 200);
  assert.equal((await request(pushPath, write, registration)).code, 200);
  assert.deepEqual(sent, ['Background notifications are on.']);
  assert.equal((await describe()).subscribed, true);
  assert.equal((await describe(peer)).subscribed, false);
  assert.equal((await request(pushPath, { ...write, ...peer }, undefined, 'DELETE')).code, 403);
  assert.equal((await request('/phone/rules', write, JSON.stringify({ ...defaults, thresholds: [33] }))).code, 200);
  assert.deepEqual((await describe()).rules.thresholds, [33]);
  assert.equal((await request(pushPath, write, undefined, 'DELETE')).code, 200);
  assert.equal((await describe()).subscribed, false);
  assert.equal((await request('/phone/rules', write, JSON.stringify(defaults))).code, 409);
});

test('failed confirmation leaves the phone unsubscribed', async t => {
  const { request } = await start(t, directory(t), { key: 'example', send: async () => { throw new Error('offline'); } });
  assert.equal((await request(pushPath, write, registration)).code, 502);
  assert.equal(JSON.parse((await request(session)).text).subscribed, false);
});

test('laptop uploads trigger background notifications, survive a restart and stop after opt-out', async t => {
  const dir = directory(t);
  const sent = [];
  const push = { key: 'example', send: async (_, body) => sent.push(body) };
  const a = await start(t, dir, push);
  const data = fixture();
  assert.equal((await a.put(data)).code, 204);
  assert.equal((await a.put(data, { [ip]: '100.64.1.4' })).code, 204);
  assert.equal((await a.request(pushPath, write, registration)).code, 200);
  assert.equal(statSync(join(dir, 'phone-push.json')).mode & 0o777, 0o600);
  assert.equal(sent.length, 1);
  const newer = structuredClone(data);
  newer.capturedAt++;
  Object.assign(newer.status.plans[0], { remaining: .18, observedAt: now() - 4 });
  assert.equal((await a.put(newer)).code, 204);
  assert.equal((await a.put(newer, { [ip]: '100.64.1.4' })).code, 204);
  const get = async server => JSON.parse((await server.request(session)).text);
  assert.equal((await get(a)).history.length, 2);
  assert.match(sent[1], /Notebook · Codex crossed 20%/);
  assert.match(sent[2], /Desktop · Codex crossed 20%/);
  const b = await start(t, dir, push);
  assert.equal((await get(b)).subscribed, true);
  assert.equal(sent.length, 3);
  assert.equal((await b.request(pushPath, write, undefined, 'DELETE')).code, 200);
  newer.capturedAt++;
  Object.assign(newer.status.plans[0], { remaining: 0, observedAt: now() - 1 });
  assert.equal((await b.put(newer)).code, 204);
  assert.equal((await get(b)).history.length, 0);
  assert.equal(sent.length, 3);
});

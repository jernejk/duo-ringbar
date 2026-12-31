import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { phoneServer } from '../server/http.js';
import { createHub } from '../server/hub.js';
import { machineConfig, readMachine, subscriptionFor, delivery } from '../server/monitor.js';
import { samples } from '../public/sample.js';
import { defaults } from '../public/rules.js';
import { now } from '../public/status.js';

const origin = 'https://phone.example';
const secret = 'synthetic-phone-fake-token-not-for-use';
const token = 'synthetic-server-token';
const subscription = { endpoint: 'https://web.push.apple.com/fake-only',
  keys: { auth: 'a'.repeat(22), p256dh: 'b'.repeat(87) } };

function scratch(t) {
  const path = mkdtempSync(join(tmpdir(), 'phone-test-'));
  t.after(() => rmSync(path, { recursive: true, force: true }));
  return path;
}

async function start(t, server) {
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => server.close());
  return 'http://127.0.0.1:' + server.address().port;
}

test('shell exposes only packaged assets, optional monitor absent by default', async t => {
  const url = await start(t, phoneServer());
  for (const path of ['/', '/manifest.webmanifest', '/worker.js', '/icon-512.png']) {
    const res = await fetch(url + path);
    assert.equal(res.status, 200);
    assert.ok(res.headers.get('content-security-policy').includes("frame-ancestors 'none'"));
  }
  for (const path of ['/phone/session', '/private/config.json', '/server/hub.js', '/phone-state.json', '/v1/status']) {
    assert.equal((await fetch(url + path)).status, 404);
  }
  assert.equal(await delivery({}, {}), null);
});

test('machine URL policy, independent credentials, sidecar and refused redirect', async t => {
  const hits = [];
  const url = await start(t, createServer((req, res) => {
    hits.push([req.url, req.headers.authorization]);
    if (req.url.startsWith('/redirect')) return res.writeHead(302, { location: '/elsewhere' }).end();
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ ...samples(now())[0].status, ignored: 'private' }));
  }));
  const eventsFile = join(scratch(t), 'news.json');
  const event = { id: 'announcement-1', planId: 'codex', kind: 'announcement', occurredAt: now(), resetAt: null };
  writeFileSync(eventsFile, JSON.stringify([event]));
  const config = { slug: 'mini', name: 'Mini', url: url + '/v1/status', tokenEnv: 'TEST', eventsFile };
  const make = item => machineConfig([item], { TEST: token })[0];
  const status = await readMachine(make(config));
  assert.deepEqual(status.events, [event]);
  assert.equal(status.ignored, undefined);
  await assert.rejects(readMachine(make({ ...config, url: url + '/redirect/v1/status' })));
  assert.deepEqual(hits, [['/v1/status', 'Bearer ' + token], ['/redirect/v1/status', 'Bearer ' + token]]);
  for (const target of ['http://public.example/v1/status', 'https://x:y@local/v1/status', 'https://private.example/other',
    'https://private.example/v1/status?x=1']) assert.throws(() => make({ ...config, url: target }));
  assert.throws(() => machineConfig([config, config], { TEST: token }));
  assert.throws(() => machineConfig([config], {}));
});

test('subscription destinations are restricted to Web Push services', () => {
  assert.deepEqual(subscriptionFor(subscription), subscription);
  for (const endpoint of ['https://127.0.0.1/push', 'https://web.push.apple.com.bad.example/x',
    'http://web.push.apple.com/x', 'https://web.push.apple.com:8443/x', 'https://foo@web.push.apple.com/x']) {
    assert.throws(() => subscriptionFor({ ...subscription, endpoint }));
  }
  assert.throws(() => subscriptionFor({ ...subscription, keys: {} }));
});

async function fixture(t, push = null) {
  const path = join(scratch(t), 'state.json');
  const machines = [{ slug: 'mini', name: 'Mac mini', token }, { slug: 'studio', name: 'Studio', token }];
  const statuses = machines.map(() => ({ ...samples(now())[0].status, source: 'bundle' }));
  const options = { origin, secret, machines, stateFile: path, push, read: async machine => {
    const item = statuses[machines.indexOf(machine)];
    if (!item) throw new Error('machine unavailable');
    return item;
  } };
  const hub = createHub(options);
  const url = await start(t, phoneServer(hub));
  let cookie = '';
  async function call(method, path, data, headers = {}) {
    return fetch(url + '/phone/' + path, { method, body: JSON.stringify(data), headers: {
      origin, cookie, 'X-RingBar': '1', 'Content-Type': 'application/json', ...headers } });
  }
  async function login() {
    const response = await call('POST', 'session', undefined, { Authorization: 'Bearer ' + secret });
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    assert.match(response.headers.get('set-cookie'), /HttpOnly; Secure; SameSite=Strict; Path=\/phone\//);
    cookie = response.headers.get('set-cookie').split(';')[0];
    return response.json();
  }
  const session = async () => (await call('GET', 'session')).json();
  return { hub, path, call, login, statuses, session, restart: () => createHub(options) };
}

test('authenticated hub lists machines and rejects foreign requests and disabled push', async t => {
  const { call, login, statuses, path } = await fixture(t);
  assert.equal((await call('GET', 'session')).status, 401);
  assert.equal((await call('POST', 'session', undefined, { Authorization: 'Bearer wrong' })).status, 401);
  const data = await login();
  assert.deepEqual(data.machines, [{ slug: 'mini', name: 'Mac mini' }, { slug: 'studio', name: 'Studio' }]);
  assert.equal(data.pushKey, null);
  assert.equal(statSync(path).mode & 0o777, 0o600);
  assert.ok(!readFileSync(path, 'utf8').includes(secret));
  assert.equal((await call('GET', 'session', undefined, { 'X-RingBar': '' })).status, 403);
  assert.equal((await call('DELETE', 'session', undefined, { origin: 'https://elsewhere.example' })).status, 403);
  assert.equal((await call('GET', 'machines/other/v1/status')).status, 404);
  assert.deepEqual(await (await call('GET', 'machines/mini/v1/status')).json(), statuses[0]);
  assert.equal((await call('PUT', 'push', { subscription, rules: defaults })).status, 404);
  assert.equal((await call('DELETE', 'session')).status, 200);
  assert.equal((await call('GET', 'session')).status, 401);
});

test('independent monitor, failure isolation, persistent dedup and removal without network delivery', async t => {
  const captured = [];
  const push = { key: 'fake', send: async (sub, body) => captured.push([sub, body]) };
  const { hub, call, login, statuses, session, restart } = await fixture(t, push);
  await login();
  const register = rules => call('PUT', 'push', { subscription, rules });
  assert.equal((await register({})).status, 400);
  assert.equal((await register(defaults)).status, 200);
  await hub.tick();
  assert.deepEqual(captured, []);
  statuses[1] = null;
  const p = statuses[0].plans[0];
  Object.assign(p, { remaining: .19, pace: 'over', observedAt: now() - 10 });
  await hub.tick();
  assert.equal(captured.length, 1);
  assert.match(captured[0][1], /Mac mini · Codex is over pace/);
  assert.deepEqual((await session()).history.map(e => e.kind), ['fast', 'threshold']);
  await restart().tick();
  assert.equal(captured.length, 1);
  const rules = { ...defaults, zero: false, thresholds: [] };
  assert.equal((await call('PUT', 'rules', rules)).status, 200);
  Object.assign(p, { remaining: 0, observedAt: now() - 5 });
  await hub.tick();
  assert.equal(captured.length, 1);
  statuses[0].events = [{ kind: 'announcement', id: 'early', planId: 'claude', occurredAt: now() }];
  await hub.tick();
  assert.equal(captured.length, 2);
  assert.match(captured[1][1], /reset announced/);
  await call('DELETE', 'push');
  statuses[0].events.push({ kind: 'reset', id: 'early', planId: 'claude', occurredAt: now() });
  await hub.tick();
  assert.equal(captured.length, 2);
  assert.equal((await session()).subscribed, false);
});

test('sample statuses never dispatch and a retired endpoint stops receiving attempts', async t => {
  let sent = 0;
  const push = { key: 'test', async send() { sent++; throw { statusCode: 410 }; } };
  const { hub, call, login, statuses, session } = await fixture(t, push);
  await login();
  await call('PUT', 'push', { subscription, rules: defaults });
  statuses[0].source = 'demo';
  await hub.tick();
  Object.assign(statuses[0].plans[0], { observedAt: now(), remaining: 0 });
  await hub.tick();
  assert.equal(sent, 0);
  Object.assign(statuses[1].plans[1], { observedAt: now(), remaining: 0 });
  await hub.tick();
  assert.equal(sent, 1);
  assert.equal((await session()).subscribed, false);
  assert.equal((await session()).deliveryError, true);
});

test('a sleeping machine can publish a timestamped v1 file, independent of file modification time', async t => {
  const statusFile = join(scratch(t), 'export.json');
  const data = { ...samples(now() - 4500)[0].status, source: 'ava' };
  const input = { slug: 'book', name: 'MacBook', statusFile };
  const [machine] = machineConfig([input], {});
  writeFileSync(statusFile, JSON.stringify(data));
  const result = await readMachine(machine);
  assert.equal(result.plans[0].observedAt, data.plans[0].observedAt);
  assert.throws(() => machineConfig([{ ...input, statusFile: 'relative' }], {}));
  assert.throws(() => machineConfig([{ ...input, url: 'https://other.example/v1/status' }], {}));
  data.plans[0].observedAt = null;
  writeFileSync(statusFile, JSON.stringify(data));
  await assert.rejects(readMachine(machine));
});

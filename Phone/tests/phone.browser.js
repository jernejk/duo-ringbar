import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { createServer as createTlsServer } from 'node:https';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { chromium, webkit } from 'playwright';
import axe from 'axe-core';
import { phoneServer } from '../server/http.js';
import { createHub } from '../server/hub.js';
import { tailnetServer } from '../server/tailnet.js';
import { samples } from '../public/sample.js';
import { now } from '../public/status.js';

const evidence = process.env.EVIDENCE ?? 'evidence';
mkdirSync(evidence, { recursive: true });
const manifest = '/manifest.webmanifest';
const staticRoute = phoneServer().listeners('request')[0];
const app = createServer(staticRoute);
const listen = server => new Promise(resolve => server.listen(0, '127.0.0.1', () => resolve('http://127.0.0.1:' + server.address().port)));
const url = await listen(app);
test.after(() => app.close());
const viewports = [[320, 568], [375, 667], [390, 844], [430, 932]];

async function device(t, browser, width, height, origin = url, init) {
  const context = await browser.newContext({ viewport: { width, height }, hasTouch: true, isMobile: true,
    ignoreHTTPSErrors: origin.startsWith('https://127.0.0.1:'),
    deviceScaleFactor: width === 390 ? 2 : 1, timezoneId: 'Australia/Brisbane', reducedMotion: 'reduce' });
  const page = await context.newPage();
  page.setDefaultTimeout(5000);
  const errors = [], external = [];
  page.on('pageerror', error => errors.push(error.message));
  page.on('request', req => { if (new URL(req.url()).origin !== origin) external.push(req.url()); });
  if (init) await page.addInitScript(init);
  await page.goto(origin);
  await page.locator('.dial').waitFor();
  t.after(async () => {
    await context.close();
    assert.deepEqual(errors, []);
    assert.deepEqual(external, []);
  });
  const text = selector => page.locator(selector).innerText();
  const tap = selector => page.locator(selector).tap();
  const nav = tab => tap(`nav [data-tab="${tab}"]`);
  const action = name => tap(`[data-action="${name}"]`);
  const fill = (name, value) => page.locator(`input[name="${name}"]`).fill(value);
  const shot = async name => {
    const overflow = await page.evaluate(() => {
      const dialog = document.querySelector('dialog[open]');
      return Math.max(document.documentElement.scrollWidth - innerWidth,
        dialog ? dialog.scrollWidth - dialog.clientWidth : 0);
    });
    assert.ok(overflow <= 1, name + ' horizontal overflow ' + overflow);
    if (width === 390 && browser.browserType() === webkit) {
      await page.screenshot({ caret: 'initial', path: join(evidence, name + '.png') });
    }
  };
  return { context, page, text, tap, nav, action, fill, shot, errors };
}

// A throwaway loopback certificate lets both engines exercise real Secure
// cookies and Origin checks. No fixture secrets or private keys leave this test.
async function privateSite(t) {
  const dir = mkdtempSync(join(tmpdir(), 'ringbar-pairing-'));
  t.after(() => rmSync(dir, { force: true, recursive: true }));
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
    '-subj', '/CN=127.0.0.1', '-keyout', 'key.pem', '-out', 'cert.pem'], { cwd: dir, stdio: 'ignore' });
  const server = createTlsServer({ key: readFileSync(join(dir, 'key.pem')), cert: readFileSync(join(dir, 'cert.pem')) });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => server.close());
  const origin = 'https://127.0.0.1:' + server.address().port;
  return { dir, server, origin };
}

async function pairing(t, browser) {
  const { dir, server, origin } = await privateSite(t);
  const secret = 'synthetic-sample-test-pairing-key';
  const statusFile = join(dir, 'machine.json');
  const sample = { ...samples(now())[0].status, source: 'bundle' };
  writeFileSync(statusFile, JSON.stringify(sample));
  const hub = createHub({ origin, stateFile: join(dir, 'sessions.json'), secret,
    machines: [{ name: 'Offline laptop', slug: 'book', statusFile }] });
  server.on('request', phoneServer(hub).listeners('request')[0]);
  const { page, context, action, nav, fill, tap, text } = await device(t, browser, 390, 844, origin);
  await nav('servers');
  await action('hub');
  await fill('token', secret);
  await tap('#connect .primary');
  await page.locator('[data-machine="hub:book"]').waitFor();
  await page.locator('.dial').waitFor();
  assert.equal(await text('.legend .codex strong'), '76%');
  const cookie = (await context.cookies()).find(c => c.name === 'ringbar_session');
  assert.ok(cookie?.secure && cookie.httpOnly && cookie.sameSite === 'Strict');
  assert.equal(cookie.path, '/phone/');
  const state = await page.evaluate(() => JSON.stringify(localStorage) + JSON.stringify(sessionStorage));
  assert.ok(!state.includes(secret) && !state.includes(cookie.value));
  sample.plans[0].remaining = .5;
  writeFileSync(statusFile, JSON.stringify(sample));
  await page.reload();
  await page.getByText('50%', { exact: true }).waitFor();
  await nav('servers');
  await action('disconnect');
  await page.locator('[data-action=hub]').waitFor();
  assert.ok(!(await context.cookies()).some(c => c.name === 'ringbar_session'));
}

async function phoneNotifications(t, browser) {
  const { dir, server, origin } = await privateSite(t);
  const owner = 'owner@example.invalid', ip = '100.64.1.2';
  const calls = [];
  writeFileSync(join(dir, 'book.snapshot.json'), JSON.stringify({ capturedAt: now(), hours: [],
    status: { ...samples(now())[0].status, source: 'ringbar', rejected: 0 } }));
  const site = tailnetServer({
    origin, owner: createHash('sha256').update(owner).digest('hex'),
    readers: [ip], machines: { book: { name: 'Notebook', addresses: ['100.64.1.3'] } },
    push: { enabled: true, addresses: [ip] },
  }, dir, { key: 'dGVzdA', send: async (_sub, body) => calls.push(body) });
  server.on('request', (req, res) => {
    req.headers['tailscale-user-login'] = owner;
    req.headers['x-forwarded-proto'] = 'https';
    req.headers['x-forwarded-for'] = ip;
    site.emit('request', req, res);
  });
  const { page, nav, action, shot, tap, fill } = await device(t, browser, 390, 844, origin, () => {
    Object.defineProperty(navigator, 'standalone', { value: true, configurable: true });
    Object.defineProperty(window, 'PushManager', { value: {} });
    Object.defineProperty(window, 'Notification', { value: { permission: 'default' } });
    const subscription = { toJSON: () => ({ endpoint: 'https://web.push.apple.com/demo',
      keys: { auth: 'a'.repeat(22), p256dh: 'b'.repeat(87) } }),
      unsubscribe: async () => { window.unsubscribed = true; } };
    const worker = { active: true, pushManager: {
      subscribe: async options => {
        window.subscribedFromTap = navigator.userActivation.isActive && options.userVisibleOnly;
        return subscription;
      }, getSubscription: async () => subscription,
    } };
    Object.defineProperty(navigator.serviceWorker, 'ready', { value: Promise.resolve(worker) });
    navigator.serviceWorker.getRegistration = async () => worker;
  });
  await nav('alerts');
  await shot('mini-push');
  assert.equal(calls.length, 0);
  await action('push');
  await page.getByText('Server push on', { exact: true }).waitFor();
  assert.equal(await page.evaluate(() => window.subscribedFromTap), true);
  assert.deepEqual(calls, ['Background notifications are on.']);
  await action('rules');
  await fill('thresholds', '40, 15');
  await tap('#rules .primary');
  await page.locator('dialog').waitFor({ state: 'hidden' });
  await page.reload();
  await page.getByText('40%, 15% remaining').waitFor();
  await action('push');
  await page.getByText('Enable server push').waitFor();
  assert.equal(await page.evaluate(() => window.unsubscribed), true);
  await page.evaluate(() => Object.defineProperty(navigator, 'standalone', { value: false }));
  await nav('alerts');
  await page.getByText('Add to Home Screen', { exact: true }).waitFor();
  assert.equal(await page.locator('[data-action=push]').count(), 0);
}

async function accessibility(page) {
  if (!await page.evaluate(() => Boolean(window.axe))) await page.evaluate(axe.source);
  const issues = await page.evaluate(async () => {
    const result = await window.axe.run(document, { runOnly: { type: 'tag', values: ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'] } });
    return result.violations.map(item => [item.id, item.nodes.map(node => node.target)]);
  });
  assert.deepEqual(issues, []);
}

async function walkthrough(t, browser, width, height) {
  const { page, text, tap, nav, action, fill, shot } = await device(t, browser, width, height);
  assert.deepEqual(await page.locator('.legend strong').allTextContents(), ['76%', '54%', '8%']);
  assert.match(await text('.callout'), /Copilot may run out/);
  assert.match(await text('header'), /Sample data/);
  await shot('rings');
  if (width === 390) await accessibility(page);
  await tap('.callout');
  assert.match(await text('dialog'), /Far over pace/);
  assert.match(await text('dialog'), /Projected runout/);
  await action('close');
  await tap('.legend .codex');
  assert.match(await text('dialog'), /66%/);
  assert.match(await text('dialog'), /Room to burn/);
  await shot('plan');
  await action('rules');
  await shot('rules');
  if (width === 390) await accessibility(page);
  await tap('label:has(input[name="fast"])');
  for (const bad of ['0', '100', '5.5', '1,2,3,4,5,6,7,8,9']) {
    await fill('thresholds', bad);
    await tap('#rules .primary');
    assert.match(await text('[role=alert]'), /whole/);
  }
  await fill('thresholds', '15, 37, 15');
  await tap('#rules .primary');
  await nav('alerts');
  assert.match(await text('main'), /37%, 15% remaining/);
  assert.match(await text('main'), /While RingBar is open/);
  await action('preview');
  const preview = await text('dialog');
  for (const s of ['reset announced', 'reset observed', '0% left', 'crossed 37%']) assert.ok(preview.includes(s));
  assert.doesNotMatch(preview, /over pace/);
  await shot('preview');
  await action('close');
  await nav('rings');
  await tap('[data-machine="book"]');
  assert.match(await text('.hero'), /No reading/);
  assert.match(await text('.hero'), /Stale reading/);
  await shot('stale');
  await tap('.row.grok');
  assert.match(await text('dialog'), /Reading expired/);
  await action('close');
  await tap('.row.antigravity');
  assert.match(await text('dialog'), /Waiting for new reading/);
  await action('close');
  await page.reload();
  await page.locator('.hero').waitFor();
  assert.equal(await text('.picker [aria-pressed=true]'), 'MacBook Pro');
  await nav('alerts');
  await shot('alerts');
  await action('rules');
  assert.equal(await page.locator('[name=fast]').isChecked(), false);
  assert.equal(await page.locator('[name=thresholds]').inputValue(), '37, 15');
  await fill('thresholds', '');
  await tap('#rules .primary');
  assert.match(await text('main'), /No custom thresholds/);
  await nav('servers');
  await shot('servers');
  if (width === 390) await accessibility(page);
  await action('install');
  assert.match(await text('dialog'), /Add to Home Screen/);
  await action('close');
  await action('add');
  await shot('connect');
  await fill('name', 'My server');
  await fill('base', 'https://elsewhere.example');
  await fill('token', 'synthetic-test');
  await tap('#connect .primary');
  assert.match(await text('[role=alert]'), /No other hosts/);
  await action('close');
  await tap('[data-machine="mini"]');
  await page.setViewportSize({ width: height, height: width });
  await shot('landscape');
  await tap('.legend .claude');
  await action('close');
}

async function offline(t, browser) {
  const { context, page, nav, action, tap, text } = await device(t, browser, 375, 812);
  await page.waitForFunction(() => navigator.serviceWorker.controller);
  const data = await page.evaluate(async path => (await fetch(path)).json(), manifest);
  assert.equal(data.display, 'standalone');
  assert.equal(data.start_url, '/');
  for (const item of data.icons) {
    const size = await page.evaluate(async src => {
      const img = new Image();
      img.src = src;
      await img.decode();
      return img.naturalWidth + 'x' + img.naturalHeight;
    }, item.src);
    assert.equal(size, item.sizes);
  }
  await context.setOffline(true);
  await page.reload();
  await page.locator('.dial').waitFor();
  await tap('[data-machine="book"]');
  await nav('alerts');
  await action('preview');
  assert.match(await text('dialog'), /reset announced/);
  assert.match(await text('dialog'), /over pace/);
}

async function wake(t, browser) {
  const { page, text, action, nav, shot } = await device(t, browser, 320, 640);
  const box = await page.locator('.dial').boundingBox();
  await page.touchscreen.tap(box.x + box.width * .935, box.y + box.height / 2);
  assert.equal(await text('#sheet-title'), 'Codex');
  assert.match(await text('.detail'), /76%/);
  const start = Date.now();
  async function resume(minutes) {
    await page.clock.setFixedTime(new Date(start + minutes * 60000));
    await page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
  }
  await resume(31);
  assert.match(await text('dialog'), /Stale reading/);
  await resume(3 * 1440);
  assert.match(await text('dialog'), /Waiting for new reading/);
  assert.doesNotMatch(await text('dialog'), /76%/);
  await action('close');
  await nav('alerts');
  assert.match(await text('main'), /No changes detected/);
  await nav('rings');
  await action('refresh');
  await page.evaluate(() => { document.documentElement.style.fontSize = '24px'; });
  await shot('large-text');
  await nav('alerts');
  await action('rules');
  await shot('large-text-rules');
}

async function apiFixture(t) {
  const hits = [];
  const [first, second] = samples(now());
  first.status.source = 'ringbar';
  second.status.source = 'ava';
  const mode = { first, second, fail: false, bad: false };
  const server = createServer((req, res) => {
    if (!req.url.endsWith('/v1/status') && req.url !== '/redirected') return staticRoute(req, res);
    const key = req.url.split('/')[1];
    hits.push([key, req.headers.authorization, req.headers.cookie]);
    if (key === 'bounce') return res.writeHead(302, { Location: '/redirected' }).end();
    if (mode.fail && key === 'first') return res.writeHead(503).end();
    if (req.headers.authorization !== 'Bearer fake-' + key) return res.writeHead(401).end();
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify(mode.bad && key === 'first' ? { version: 2 } : mode[key]?.status));
  });
  const origin = await listen(server);
  t.after(() => server.close());
  return { hits, mode, origin };
}

async function direct(t, browser) {
  const { hits, mode, origin } = await apiFixture(t);
  const { page, nav, tap, action, fill, shot, text, errors } = await device(t, browser, 390, 844, origin);
  await page.waitForFunction(() => navigator.serviceWorker.controller);
  const connect = async (name, base, token) => {
    await fill('name', name);
    await fill('base', base);
    await fill('token', token);
    await tap('#connect .primary');
  };
  const closed = () => page.locator('dialog').waitFor({ state: 'hidden' });
  const refresh = async () => {
    await action('refresh');
    await page.locator('[data-action=refresh]:enabled').waitFor();
  };
  await nav('servers');
  await action('add');
  await connect('Mini', '/first', 'no');
  await page.locator('[role=alert]:not(:empty)').waitFor();
  assert.match(await text('[role=alert]'), /Access denied/);
  await connect('Mini', '/bounce', 'fake-bounce');
  await page.locator('[role=alert]').filter({ hasText: 'Couldn’t reach' }).waitFor();
  assert.ok(!hits.some(([key]) => key === 'redirected'));
  // WebKit also reports the intentional fetch redirect refusal as a page error.
  if (browser.browserType() === webkit && errors.length) {
    assert.ok(errors[0].endsWith(new URL(origin).host + '/bounce/v1/status due to access control checks.'));
    errors.shift();
  }
  await connect('Mini', origin + '/first/', 'fake-first');
  await closed();
  assert.equal(await text('.picker'), 'Mini');
  await tap('header .source');
  await action('add');
  await connect('Studio', '/second', 'fake-second');
  await closed();
  assert.equal(await text('[aria-pressed=true]'), 'Studio');
  assert.match(await text('.hero'), /Stale reading/);
  const { plans } = mode.first.status;
  Object.assign(plans[0], { remaining: .18, pace: 'over', observedAt: now() - 1 });
  mode.first.status.events.push({ id: 'news', kind: 'announcement', planId: 'claude', occurredAt: now() });
  await refresh();
  await nav('alerts');
  for (const s of ['Claude reset announced', 'Codex is over pace', 'crossed 20%', 'Mini']) assert.ok((await text('main')).includes(s));
  await refresh();
  assert.equal(await page.locator('main .group:last-child .row').count(), 3);
  await nav('rings');
  await tap('[data-machine="api:/first"]');
  assert.equal(await text('.legend .codex strong'), '18%');
  mode.fail = true;
  await refresh();
  assert.match(await text('.callout'), /Last successful check/);
  mode.fail = false;
  mode.bad = true;
  await refresh();
  assert.match(await text('.callout'), /Invalid RingBar/);
  mode.bad = false;
  plans.push({ ...plans[0], id: '<img src="bad" onerror="alert(1)">' + 'x'.repeat(85) });
  await refresh();
  assert.equal(await page.locator('main img').count(), 0);
  await shot('long-label');
  const stored = await page.evaluate(async () => ({
    settings: [JSON.stringify(localStorage), JSON.stringify(sessionStorage), document.cookie].join(' '),
    cached: (await Promise.all((await caches.keys()).map(async k => (await (await caches.open(k)).keys()).map(r => r.url)))).flat(),
  }));
  assert.doesNotMatch(stored.settings, /fake-|remaining|plans|Bearer/);
  assert.ok(stored.cached.includes(origin + '/app.js'));
  assert.ok(!stored.cached.some(s => s.includes('/v1/status')));
  assert.ok(hits.slice(2).every(([key, auth, cookie]) => !cookie && auth === 'Bearer fake-' + key));
  await page.reload();
  await page.getByText('Reconnect to see readings.').waitFor();
  await nav('servers');
  await tap('[data-machine="api:/first"]');
  assert.equal(await page.locator('[name=token]').inputValue(), '');
  assert.ok(await page.locator('[name=base]').getAttribute('readonly') != null);
  await fill('token', 'fake-first');
  await tap('#connect .primary');
  await closed();
  assert.equal(await text('.legend .codex strong'), '18%');
  await nav('servers');
  await tap('[data-edit="api:/first"]');
  await action('remove');
  assert.equal(await page.locator('[data-machine="api:/first"]').count(), 0);
}

async function hubUI(t, browser) {
  const calls = [];
  let subscribed = false;
  let rules;
  const server = createServer(async (req, res) => {
    if (!req.url.startsWith('/phone/')) return staticRoute(req, res);
    let body = '';
    for await (const chunk of req) body += chunk;
    calls.push({ method: req.method, path: req.url, auth: req.headers.authorization });
    if (req.url === '/phone/push') {
      subscribed = req.method === 'PUT';
      if (subscribed) rules = JSON.parse(body).rules;
    }
    if (req.url === '/phone/rules') rules = JSON.parse(body);
    res.writeHead(200, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
    if (req.url.endsWith('/v1/status')) {
      const machine = samples(now())[req.url.includes('studio') ? 1 : 0];
      return res.end(JSON.stringify({ ...machine.status, source: 'bundle' }));
    }
    res.end(JSON.stringify({ machines: [{ slug: 'mini', name: 'Home mini' }, { slug: 'studio', name: 'Studio' }],
      subscribed, rules, pushKey: 'dGVzdA', history: subscribed
        ? [{ kind: 'reset', machine: 'Home mini', planId: 'codex', occurredAt: now() }] : [] }));
  });
  const origin = await listen(server);
  t.after(() => server.close());
  // Permission, subscription and delivery are stand-ins, including on browsers with Push API support.
  const { page, action, nav, tap, fill, text } = await device(t, browser, 375, 812, origin, () => {
    window.testPhone = { prompts: 0, unsubscribed: false };
    Object.defineProperty(window, 'Notification', { value: { requestPermission: async () => {
      window.testPhone.prompts++;
      return 'granted';
    } } });
    Object.defineProperty(window, 'PushManager', { value: {} });
    const subscription = { toJSON: () => ({ endpoint: 'stub' }),
      unsubscribe: async () => { window.testPhone.unsubscribed = true; } };
    navigator.serviceWorker.getRegistration = async () => ({ active: true, pushManager: {
      subscribe: async () => subscription, getSubscription: async () => subscription,
    } });
  });
  await nav('servers');
  await action('hub');
  await fill('token', 'fake-hub');
  await tap('#connect .primary');
  await page.locator('.picker [data-machine="hub:studio"]').waitFor();
  await tap('[data-machine="hub:studio"]');
  await page.locator('.hero').waitFor();
  assert.match(await text('.hero'), /Stale reading/);
  await nav('alerts');
  assert.equal(await page.evaluate(() => window.testPhone.prompts), 0);
  await action('push');
  await page.getByText('Server push on', { exact: true }).waitFor();
  assert.equal(await page.evaluate(() => window.testPhone.prompts), 1);
  await action('rules');
  await fill('thresholds', '33');
  await tap('#rules .primary');
  await page.locator('dialog').waitFor({ state: 'hidden' });
  assert.deepEqual(rules.thresholds, [33]);
  await page.reload();
  await page.getByText('Codex reset observed').waitFor();
  await action('push');
  await page.getByText('While RingBar is open', { exact: true }).waitFor();
  assert.equal(await page.evaluate(() => window.testPhone.unsubscribed), true);
  await nav('servers');
  await action('disconnect');
  await page.locator('[data-action=hub]').waitFor();
  assert.deepEqual(calls.filter(c => c.auth), [{ method: 'POST', path: '/phone/session', auth: 'Bearer fake-hub' }]);
  assert.equal(subscribed, false);
}

async function miniUI(t, browser, width, height) {
  const capturedAt = now();
  const hour = Math.floor(capturedAt / 3600) * 3600;
  const route = phoneServer({ tailnet: true, handle(req, res) {
    if (req.headers['x-ringbar'] !== '1' || req.method !== 'GET') return res.writeHead(403).end();
    if (req.url === '/phone/session') return { subscribed: false, machines: [
      { slug: 'macbook-pro', name: 'MacBook Pro', capturedAt, hours: [[hour, 987654321]] },
      { slug: 'desktop', name: 'Desktop', capturedAt: capturedAt - 86400, hours: [[hour - 86400, 72]] },
    ] };
    const status = samples(capturedAt)[0].status;
    const windows = req.url === '/phone/machines/desktop/v1/status';
    const ids = windows ? ['codex:default:primary_10080', 'claude-code:default:weekly_all',
      'github-copilot:sample:premium_interactions', 'grok-bot:default:weekly',
      'claude-code:default:weekly_scoped_fable'] : ['codex-personal', 'claude-personal', 'copilot-personal', 'grok-personal',
      'antigravity-personal', 'claude-personal:seven_day_fable', 'antigravity-personal:gemini-models-week',
      'antigravity-personal:gemini-models-5h', 'antigravity-personal:claude-and-gpt-models-5h',
      'antigravity-personal:claude-and-gpt-models-week'];
    return { ...status, source: windows ? 'ava' : 'ringbar', plans: ids.map((id, i) => ({ ...status.plans[i % 3], id })) };
  } });
  const origin = await listen(route);
  t.after(() => route.close());
  const { page, nav, text, tap, shot, action } = await device(t, browser, width, height, origin);
  assert.equal(await text('.source'), 'Tailscale');
  assert.equal(await text('.picker [aria-pressed="true"]'), 'MacBook Pro');
  assert.match(await text('.legend'), /Codex/);
  assert.equal(await page.locator('main .row[data-plan]').count(), 10);
  await shot('mini-rings');
  await tap('.callout.usage');
  assert.equal(await page.locator('.activity progress').count(), 14);
  assert.match(await text('main'), /987,654,321/);
  assert.equal(await text('.activity:last-child div:last-child strong'), '—');
  await shot('mini-usage');
  await nav('servers');
  assert.equal(await page.locator('[data-action="add"],[data-action="disconnect"]').count(), 0);
  await tap('[data-machine="hub:desktop"]');
  assert.match(await text('.callout.usage'), /No upload today/);
  for (const brand of ['codex', 'claude', 'copilot']) {
    assert.equal((await text('.legend .' + brand + ' span')).toLowerCase(), brand);
  }
  assert.equal(await page.locator('main .row[data-plan]').count(), 5);
  assert.match(await text('.row[data-plan="4"]'), /Claude Fable · week/);
  await shot('windows-rings');
  await page.reload();
  await page.locator('.dial').waitFor();
  assert.equal(await text('.picker [aria-pressed="true"]'), 'Desktop');
  await nav('alerts');
  assert.equal(await page.locator('[data-action="push"]').count(), 0);
  await action('rules');
  await action('close');
  await nav('rings');
  await tap('[data-machine="hub:macbook-pro"]');
  await tap('.row[data-plan="9"]');
  assert.match(await text('dialog'), /Claude & GPT · week/);
  await action('close');
  await page.context().setOffline(true);
  await page.locator('main .callout.warning').filter({ hasText: /Last successful check/ }).waitFor();
  await page.context().setOffline(false);
  await page.locator('main .callout.warning').filter({ hasText: /Last successful check/ }).waitFor({ state: 'hidden' });
}

for (const engine of [chromium, webkit]) {
  test(engine.name(), async t => {
    const browser = await engine.launch();
    t.after(() => browser.close());
    for (const [width, height] of viewports) {
      await t.test(`${width}×${height} touch walkthrough`, t => walkthrough(t, browser, width, height));
      await t.test(`${width}×${height} private mini, tokens and wake`, t => miniUI(t, browser, width, height));
    }
    await t.test('manifest, icon sizes and offline reload', t => offline(t, browser));
    await t.test('ring taps, aging across wake and larger text', t => wake(t, browser));
    await t.test('direct servers, isolation, alerts, reconnect and errors', t => direct(t, browser));
    await t.test('hub sign-in and mocked push lifecycle', t => hubUI(t, browser));
    await t.test('private HTTPS pairing, file refresh and cookie revocation', t => pairing(t, browser));
    await t.test('private HTTPS iPhone push, direct tap, rules and unsubscribe', t => phoneNotifications(t, browser));
  });
}

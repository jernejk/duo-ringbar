import { readFile } from 'node:fs/promises';
import { isAbsolute } from 'node:path';
import { now, parseStatus } from '../public/status.js';
import { advance, alerts, message } from '../public/rules.js';

export function machineConfig(items, env) {
  if (!Array.isArray(items) || !items.length || items.length > 32) throw new Error('Configure 1–32 machines.');
  const ids = new Set();
  return items.map(({ slug, name, url, tokenEnv, eventsFile, statusFile }) => {
    if (typeof slug !== 'string' || !/^[a-z0-9-]{1,48}$/.test(slug) || ids.has(slug)
      || typeof name !== 'string' || !name.trim() || name.length > 48
      || (eventsFile && !isAbsolute(eventsFile))) throw new Error('Invalid machine configuration.');
    ids.add(slug);
    if (statusFile) {
      if (url || tokenEnv || !isAbsolute(statusFile)) throw new Error('Expected one absolute status file.');
      return { slug, name, statusFile, eventsFile };
    }
    const target = new URL(url);
    const local = ['localhost', '[::1]', '127.0.0.1'].includes(target.hostname);
    if (target.username || target.password || target.search || target.hash
      || !target.pathname.endsWith('/v1/status')
      || !(target.protocol === 'https:' || (local && target.protocol === 'http:'))
      || !tokenEnv || !Object.hasOwn(env, tokenEnv) || !/^[!-~]+$/.test(env[tokenEnv])) throw new Error('Invalid status URL or token.');
    return { slug, name, url: target.href, token: env[tokenEnv], eventsFile };
  });
}

// The phone supplies a slug, never an upstream URL, token, query or pathname.
async function upstream(machine) {
  const response = await fetch(machine.url, { redirect: 'error', signal: AbortSignal.timeout(8000),
    headers: { Accept: 'application/json', Authorization: 'Bearer ' + machine.token } });
  if (!response.ok || !response.headers.get('content-type')?.includes('application/json')) {
    await response.body?.cancel();
    throw new Error('Status unavailable.');
  }
  return response.json();
}

export async function readMachine(machine) {
  const data = machine.statusFile ? JSON.parse(await readFile(machine.statusFile, 'utf8')) : await upstream(machine);
  // File modification time and a relative age baked into an export cannot
  // establish freshness. Require a real observation for every numeric balance.
  if (machine.statusFile && data.plans?.some(p => p.remaining != null && p.observedAt == null)) {
    throw new Error('A snapshot balance needs an observation time.');
  }
  if (machine.eventsFile) {
    const extra = JSON.parse(await readFile(machine.eventsFile, 'utf8'));
    if (!Array.isArray(extra)) throw new Error('Invalid event feed.');
    data.events = [...(data.events ?? []), ...extra];
  }
  return parseStatus(data);
}

export function subscriptionFor(value) {
  const url = new URL(value.endpoint);
  const allowed = url.hostname.endsWith('.push.apple.com')
    || ['fcm.googleapis.com', 'updates.push.services.mozilla.com'].includes(url.hostname);
  if (!allowed || url.protocol !== 'https:' || url.port || url.username || url.password
    || url.hash || url.href.length > 2048 || url.pathname === '/'
    || !/^[\w-]{22}$/.test(value.keys?.auth) || !/^[\w-]{87}$/.test(value.keys?.p256dh)) {
    throw new Error('Invalid push subscription.');
  }
  return { endpoint: url.href, keys: { auth: value.keys.auth, p256dh: value.keys.p256dh } };
}

export async function delivery(settings, env) {
  if (!settings?.enabled) return null;
  const { setVapidDetails, sendNotification } = await import('web-push');
  setVapidDetails(settings.subject, settings.publicKey, env.RINGBAR_VAPID_PRIVATE_KEY);
  return { key: settings.publicKey, send: (subscription, body) =>
    sendNotification(subscriptionFor(subscription), JSON.stringify({ body }), { TTL: 900, timeout: 10000 }) };
}

// Poll once per machine, independent of open browsers. Keep one cursor per
// subscription so a newly paired phone never receives someone else's backlog.
export function monitor({ machines, activeSessions, save, push, read = readMachine }) {
  let running = false;
  return async function tick() {
    if (running || !push) return;
    running = true;
    try {
      const sessions = activeSessions().filter(s => s.subscription);
      if (!sessions.length) return;
      await Promise.all(machines.map(async machine => {
        let status;
        try { status = await read(machine); }
        catch { return; }
        const at = now();
        await Promise.all(sessions.map(async s => {
          if (!s.subscription || (s.expires != null && s.expires <= at)) return;
          const result = advance(s.cursors[machine.slug], status, at);
          s.cursors[machine.slug] = result.cursor;
          if (status.source === 'demo') return;
          const items = alerts(result.changes, s.rules).map(e => ({ ...e, machine: machine.name }));
          if (!items.length) return;
          s.history = [...items, ...s.history].slice(0, 50);
          // Persist the decision before dispatch. No replay after restart.
          save();
          const subscription = s.subscription;
          const body = `${machine.name} · ${message(items[0])}${items.length > 1 ? ` (+${items.length - 1})` : ''}`;
          try {
            await push.send(subscription, body.slice(0, 180));
            s.deliveryError = false;
          } catch (error) {
            if (s.subscription !== subscription) return;
            s.deliveryError = true;
            if (error.statusCode === 404 || error.statusCode === 410) delete s.subscription;
          }
        }));
      }));
      save();
    } finally { running = false; }
  };
}

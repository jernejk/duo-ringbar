import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';
import { existsSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { defaults, parseRules } from '../public/rules.js';
import { now } from '../public/status.js';
import { monitor, readMachine, subscriptionFor } from './monitor.js';

const lifetime = 30 * 86400;
const digest = value => createHash('sha256').update(value).digest();
const cookie = (value, seconds) => 'ringbar_session=' + value
  + '; HttpOnly; Secure; SameSite=Strict; Path=/phone/; Max-Age=' + seconds;

async function json(req) {
  if (req.headers['content-type'] !== 'application/json') throw new Error();
  let body = '';
  req.setEncoding('utf8');
  for await (const part of req) {
    body += part;
    if (body.length > 8192) throw new Error();
  }
  return JSON.parse(body);
}

export function createHub({ secret, origin, machines, stateFile, push, read = readMachine }) {
  if (!/^https:\/\//.test(origin) || new URL(origin).origin !== origin || !/^[!-~]{32,}$/.test(secret ?? '')) {
    throw new Error('Set the private HTTPS origin and a strong phone token.');
  }
  let sessions = existsSync(stateFile) ? JSON.parse(readFileSync(stateFile, 'utf8')) : [];
  function save() {
    const tmp = stateFile + '.tmp';
    writeFileSync(tmp, JSON.stringify(sessions), { mode: 0o600 });
    renameSync(tmp, stateFile);
  }
  function activeSessions() {
    const valid = sessions.filter(s => s.expires > now());
    if (valid.length !== sessions.length) {
      sessions = valid;
      save();
    }
    return sessions;
  }
  function describe(s) {
    return { machines: machines.map(({ slug, name }) => ({ slug, name })),
      pushKey: push?.key ?? null, subscribed: Boolean(push && s.subscription),
      rules: s.rules, history: s.history, deliveryError: s.deliveryError };
  }

  const tick = monitor({ machines, activeSessions, save, push, read });
  async function handle(req, res) {
    const fail = code => res.writeHead(code).end();
    const { method, url, headers } = req;
    if (headers['x-ringbar'] !== '1' || (method !== 'GET' && headers.origin !== origin)
        || (headers.origin && headers.origin !== origin)) return fail(403);
    const value = /(?:^|;\s*)ringbar_session=([\w-]+)/.exec(headers.cookie)?.[1] ?? '';
    const id = digest(value).toString('hex');
    let s = activeSessions().find(item => item.id === id);
    if (url === '/phone/session' && method === 'POST') {
      if (!timingSafeEqual(digest(headers.authorization ?? ''), digest('Bearer ' + secret))) return fail(401);
      if (!s && sessions.length >= 16) return fail(429);
      const token = randomBytes(32).toString('base64url');
      if (!s) {
        s = { rules: defaults, cursors: {}, history: [] };
        sessions.push(s);
      }
      s.id = digest(token).toString('hex');
      s.expires = now() + lifetime;
      save();
      res.setHeader('Set-Cookie', cookie(token, lifetime));
      return describe(s);
    }
    if (!s) return fail(401);
    if (url === '/phone/session' && method === 'GET') return describe(s);
    if (url === '/phone/session' && method === 'DELETE') {
      delete s.subscription;
      sessions = sessions.filter(item => item !== s);
      save();
      res.setHeader('Set-Cookie', cookie('', 0));
      return {};
    }
    const slug = /^\/phone\/machines\/([a-z0-9-]+)\/v1\/status$/.exec(url)?.[1];
    if (method === 'GET' && slug) {
      const machine = machines.find(m => m.slug === slug);
      if (!machine) return fail(404);
      try { return await read(machine); }
      catch { return fail(502); }
    }
    if (url === '/phone/push' && method === 'DELETE') {
      delete s.subscription;
      s.deliveryError = false;
      s.cursors = {};
    } else if (url === '/phone/push' && method === 'PUT' && push) {
      try {
        const data = await json(req);
        const subscription = subscriptionFor(data.subscription);
        const rules = parseRules(data.rules);
        // A browser may reconnect after clearing cookies. Keep one registration per endpoint.
        for (const other of sessions) {
          if (other.subscription?.endpoint === subscription.endpoint) delete other.subscription;
        }
        Object.assign(s, { subscription, rules, deliveryError: false, cursors: {} });
      } catch { return fail(400); }
    } else if (url === '/phone/rules' && method === 'PUT' && s.subscription) {
      try { s.rules = parseRules(await json(req)); }
      catch { return fail(400); }
    } else return fail(404);
    save();
    if (url === '/phone/push' && method === 'PUT') {
      // Establish the first baseline promptly, even if the phone immediately locks.
      tick().catch(() => console.error('Could not establish a monitor baseline.'));
    }
    return {};
  }

  return { handle, tick };
}

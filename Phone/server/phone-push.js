import { createHash, randomUUID } from 'node:crypto';
import { existsSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { advance, parseRules } from '../public/rules.js';
import { now } from '../public/status.js';
import { monitor, subscriptionFor } from './monitor.js';

const reject = statusCode => { throw Object.assign(new Error('Notification request failed.'), { statusCode }); };

async function json(req) {
  if (req.headers['content-type'] !== 'application/json') reject(400);
  const chunks = [];
  let bytes = 0;
  for await (const chunk of req) {
    bytes += chunk.length;
    if (bytes > 8192) reject(413);
    chunks.push(chunk);
  }
  try { return JSON.parse(Buffer.concat(chunks).toString('utf8')); }
  catch { reject(400); }
}

// One authorized iPhone, including both Tailscale addresses. The other readers
// cannot see the subscription, edit rules or opt this device in or out.
export function phonePush({ config, dir, push, stored }) {
  const { addresses } = config.push;
  if (!Array.isArray(addresses) || !addresses.length || addresses.some(ip => !config.readers.includes(ip))) {
    throw new Error('Configure the phone as a reader before enabling push.');
  }
  const file = join(dir, 'phone-push.json');
  const binding = createHash('sha256').update(JSON.stringify([
    config.owner, config.origin, [...addresses].sort(), push.key,
  ])).digest('hex');
  const prior = existsSync(file) ? JSON.parse(readFileSync(file, 'utf8')) : null;
  let session = prior?.binding === binding ? prior : { binding, history: [], cursors: {} };
  const machines = Object.entries(config.machines).map(([slug, item]) => ({ slug, name: item.name }));
  function save(next = session) {
    const tmp = file + '.' + randomUUID();
    try {
      writeFileSync(tmp, JSON.stringify(next), { mode: 0o600, flag: 'wx' });
      renameSync(tmp, file);
      session = next;
    } finally { rmSync(tmp, { force: true }); }
  }
  const tick = monitor({ machines, activeSessions: () => [session], save, push,
    read: ({ slug }) => {
      if (!stored.has(slug)) throw new Error('No snapshot yet.');
      return stored.get(slug).status;
    },
  });

  // Serialize against registration, rule changes and concurrent laptop uploads.
  // A push service timeout must not hold the publisher's HTTP request open.
  let pending = Promise.resolve();
  function run(task) {
    const next = pending.then(task);
    pending = next.catch(() => {});
    return next;
  }
  function check() {
    run(tick).catch(() => console.error('RingBar notification check failed.'));
  }

  let lastAttempt = 0;
  async function handle(req) {
    if (req.method === 'DELETE') {
      return run(() => { save({ binding, history: [], cursors: {} }); return {}; });
    }
    const data = await json(req);
    const registration = req.url === '/phone/push';
    let rules, subscription;
    try {
      rules = parseRules(registration ? data.rules : data);
      if (registration) {
        subscription = subscriptionFor(data.subscription);
        if (!new URL(subscription.endpoint).hostname.endsWith('.push.apple.com')) reject(400);
      }
    } catch { reject(400); }

    return run(async () => {
      if (!registration) {
        if (!session.subscription) reject(409);
        save({ ...session, rules });
        return {};
      }
      if (JSON.stringify(session.subscription) === JSON.stringify(subscription)) {
        save({ ...session, rules });
        return {};
      }
      if (now() - lastAttempt < 10) reject(429);
      lastAttempt = now();
      const cursors = Object.fromEntries([...stored].map(([slug, entry]) =>
        [slug, advance(null, entry.status, now()).cursor]));
      // Confirm Apple accepts the subscription before the client reports success.
      try { await push.send(subscription, 'Background notifications are on.'); }
      catch { reject(502); }
      save({ binding, rules, subscription, cursors, history: [], deliveryError: false, confirmedAt: now() });
      return {};
    });
  }
  return {
    check, handle, allowed: ip => addresses.includes(ip),
    describe: () => ({ pushKey: push.key, subscribed: Boolean(session.subscription),
      history: session.history, rules: session.rules, deliveryError: session.deliveryError ?? false }),
  };
}

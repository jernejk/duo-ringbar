import { createHash, randomUUID } from 'node:crypto';
import { existsSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import { isIP } from 'node:net';
import { join } from 'node:path';
import { now, parseStatus } from '../public/status.js';
import { phoneServer } from './http.js';
import { phonePush } from './phone-push.js';

const maxBytes = 256 * 1024;
const fail = statusCode => { throw Object.assign(new Error('Rejected snapshot'), { statusCode }); };

// One local collector per Tailscale device. Never accept a client-supplied machine ID.
function snapshot(data) {
  const { capturedAt, hours } = data;
  if (!Number.isSafeInteger(capturedAt) || capturedAt < 1704067200 || capturedAt > now() + 120) fail(400);
  const status = parseStatus(data.status);
  if (!['ringbar', 'ava'].includes(status.source) || data.status.rejected !== 0
    || status.events.length || status.plans.some(p => p.observedAt == null || p.observedAt > capturedAt + 120
      || !/^[a-zA-Z0-9_.:%-]{1,160}$/.test(p.id))) fail(400);
  if (!Array.isArray(hours) || hours.length > 193) fail(400);
  let last = capturedAt - 8 * 86400 - 3600;
  for (const pair of hours) {
    if (!Array.isArray(pair) || pair.length !== 2) fail(400);
    const [hour, total] = pair;
    if (!Number.isSafeInteger(hour) || hour % 3600 || hour <= last || hour > capturedAt
        || !Number.isSafeInteger(total) || total < 0 || total > 1e12) fail(400);
    last = hour;
  }
  return { capturedAt, hours, status: { ...status, rejected: 0 } };
}

async function accept(req) {
  if (req.headers['content-type'] !== 'application/json' || req.headers.origin) fail(403);
  if (Number(req.headers['content-length']) > maxBytes) fail(413);
  const chunks = [];
  let length = 0;
  for await (const chunk of req) {
    length += chunk.length;
    if (length > maxBytes) fail(413);
    chunks.push(chunk);
  }
  try { return snapshot(JSON.parse(Buffer.concat(chunks).toString('utf8'))); }
  catch { fail(400); }
}

export function tailnetServer(config, dir, push) {
  const { owner, origin, readers, machines } = config;
  const url = new URL(origin);
  const entries = Object.entries(machines);
  if (url.protocol !== 'https:' || url.origin !== origin || !/^[a-f0-9]{64}$/.test(owner)
      || !readers.length || !readers.every(ip => isIP(ip)) || !entries.length) fail(500);
  const senders = new Map();
  const stored = new Map();
  const path = slug => join(dir, slug + '.snapshot.json');
  for (const [slug, machine] of entries) {
    if (!/^[a-z0-9-]{1,48}$/.test(slug) || !machine.name || typeof machine.name !== 'string'
        || !machine.addresses.length) fail(500);
    for (const ip of machine.addresses) {
      if (!isIP(ip) || senders.has(ip)) fail(500);
      senders.set(ip, slug);
    }
    if (existsSync(path(slug))) stored.set(slug, snapshot(JSON.parse(readFileSync(path(slug), 'utf8'))));
  }
  const notifications = push && config.push?.enabled ? phonePush({ config, dir, push, stored }) : null;
  const server = phoneServer({
    tailnet: true,
    allow(req) {
      const h = req.headers;
      // Only trust the last hop added by our own Tailscale Serve reverse proxy.
      const ip = h['x-forwarded-for']?.split(',').at(-1).trim();
      if (req.socket.remoteAddress !== '127.0.0.1' || h.host !== url.host || h['x-forwarded-proto'] !== 'https'
        || !h['tailscale-user-login'] || createHash('sha256').update(h['tailscale-user-login']).digest('hex') !== owner
        || (h.origin && h.origin !== origin) || h.authorization || !isIP(ip)) return false;
      req.peer = ip;
      if (req.url === '/phone/snapshot') return req.method === 'PUT' && senders.has(ip);
      if (req.url === '/phone/push' || req.url === '/phone/rules') {
        return notifications?.allowed(ip) && h.origin === origin
          && (req.method === 'PUT' || (req.method === 'DELETE' && req.url === '/phone/push'));
      }
      return req.method === 'GET' && readers.includes(ip);
    },
    async handle(req, res) {
      if (req.headers['x-ringbar'] !== '1') fail(403);
      if (req.url === '/phone/push' || req.url === '/phone/rules') return notifications.handle(req);
      if (req.url === '/phone/snapshot') {
        const slug = senders.get(req.peer);
        const entry = await accept(req);
        if (Math.abs(entry.capturedAt - now()) > 300) fail(400);
        const prior = stored.get(slug);
        if (prior && entry.capturedAt <= prior.capturedAt) {
          if (JSON.stringify(prior) !== JSON.stringify(entry)) fail(409);
        } else {
          const tmp = path(slug) + '.' + randomUUID();
          try {
            writeFileSync(tmp, JSON.stringify(entry), { flag: 'wx', mode: 0o600 });
            renameSync(tmp, path(slug));
          } finally { if (existsSync(tmp)) unlinkSync(tmp); }
          stored.set(slug, entry);
          notifications?.check();
        }
        res.writeHead(204).end();
        return;
      }
      if (req.url === '/phone/session') return {
        ...(notifications?.allowed(req.peer) ? notifications.describe() : { subscribed: false, history: [], pushKey: null }),
        machines: entries.map(([slug, { name }]) => {
          const entry = stored.get(slug);
          return { slug, name, capturedAt: entry?.capturedAt ?? null, hours: entry?.hours ?? [] };
        }),
      };
      const match = /^\/phone\/machines\/([a-z0-9-]+)\/v1\/status$/.exec(req.url);
      if (!match || !Object.hasOwn(machines, match[1])) fail(404);
      const entry = stored.get(match[1]);
      if (!entry) fail(503);
      return entry.status;
    },
  });
  server.requestTimeout = 15000;
  server.headersTimeout = 10000;
  server.maxConnections = 32;
  if (notifications) server.once('listening', notifications.check);
  return server;
}

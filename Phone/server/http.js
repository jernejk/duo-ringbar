import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';

const types = {
  html: 'text/html; charset=utf-8', css: 'text/css', js: 'text/javascript',
  webmanifest: 'application/manifest+json', png: 'image/png', svg: 'image/svg+xml',
};
const publicRoot = new URL('../public/', import.meta.url);

export function phoneServer(hub) {
  return createServer(async (req, res) => {
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Content-Security-Policy', "default-src 'self'; frame-ancestors 'none'; object-src 'none'; base-uri 'none'; form-action 'none'");
    res.setHeader('Referrer-Policy', 'no-referrer');
    res.setHeader('Cache-Control', 'no-store');
    try {
      if (hub?.allow && !hub.allow(req)) return res.writeHead(403).end();
      if (req.url.startsWith('/phone/')) {
        if (!hub) return res.writeHead(404).end();
        const data = await hub.handle(req, res);
        if (!res.writableEnded) res.writeHead(200, { 'Content-Type': 'application/json' }).end(JSON.stringify(data));
        return;
      }
      const path = req.url === '/' ? '/index.html' : req.url;
      const ext = /^\/[a-z0-9-]+\.([a-z]+)$/.exec(path)?.[1];
      if (req.method !== 'GET' || !Object.hasOwn(types, ext)) return res.writeHead(404).end();
      const file = await readFile(new URL(path.slice(1), publicRoot));
      if (hub?.tailnet && path === '/index.html') {
        res.writeHead(200, { 'Content-Type': types.html });
        return res.end(file.toString().replace('<head>', '<head><meta name="ringbar-source" content="tailscale">'));
      }
      res.writeHead(200, { 'Content-Type': types[ext], 'Cache-Control': 'no-cache' }).end(file);
    } catch (error) {
      // Never return or log upstream responses, URLs, tokens or push endpoints.
      res.writeHead(error.code === 'ENOENT' ? 404 : error.statusCode ?? 500).end();
    }
  });
}

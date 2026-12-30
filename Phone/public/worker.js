const cacheName = 'ringbar-shell-v3';
const shell = ['/', '/app.css', '/app.js', '/api.js', '/view.js', '/status.js', '/rules.js', '/marks.js',
  '/sample.js', '/usage.js', '/manifest.webmanifest', '/icon.svg', '/apple-touch-icon.png', '/icon-192.png', '/icon-512.png'];

self.addEventListener('install', event => {
  event.waitUntil(caches.open(cacheName).then(cache => cache.addAll(
    shell.map(path => new Request(path, { cache: 'reload', redirect: 'error', credentials: 'omit' }))
  )));
});

self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    for (const key of await caches.keys()) {
      if (key.startsWith('ringbar-shell-') && key !== cacheName) await caches.delete(key);
    }
    await self.clients.claim();
  })());
});

// Only exact, public shell URLs. API responses and requests with credentials
// never enter Cache Storage, including failures and redirects.
self.addEventListener('fetch', event => {
  const request = event.request;
  const url = new URL(request.url);
  if (request.method !== 'GET' || request.headers.has('Authorization') || url.origin !== location.origin
      || url.search || !shell.includes(url.pathname)) return;
  event.respondWith(caches.open(cacheName).then(async cache => (await cache.match(request)) || fetch(request)));
});

self.addEventListener('push', event => {
  let body = 'Open RingBar to check your plans.';
  try {
    const payload = event.data.json();
    if (typeof payload.body === 'string') body = payload.body.slice(0, 180);
  } catch { /* A push always produces a visible notification. */ }
  event.waitUntil(self.registration.showNotification('RingBar', { body, icon: '/icon-192.png' }));
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  event.waitUntil((async () => {
    const windows = await self.clients.matchAll({ type: 'window' });
    const app = windows.find(client => new URL(client.url).pathname === '/');
    if (!app) return self.clients.openWindow('/#alerts');
    app.postMessage('alerts');
    return app.focus();
  })());
});

import { parseStatus } from './status.js';

export function basePath(input, origin = location.origin) {
  const raw = input.trim();
  const local = new URL(origin);
  const path = raw.startsWith(origin + '/') || raw === origin ? raw.slice(origin.length) || '/' : raw;
  const loopback = ['127.0.0.1', '[::1]', 'localhost'].includes(local.hostname);
  if ((local.protocol !== 'https:' && !(local.protocol === 'http:' && loopback))
    || !/^\/(?:[a-zA-Z0-9_-]+\/)*[a-zA-Z0-9_-]*$/.test(path)
    || path.length > 200 || /^\/phone(?:\/|$)/.test(path)) {
    throw new Error('Use / or a path like /mini on this HTTPS site. No other hosts, queries or special characters.');
  }
  return path.replace(/\/$/, '') || '/';
}

export class RequestError extends Error {
  constructor(message, status) {
    super(message);
    this.status = status;
  }
}

async function request(path, { token, method = 'GET', body, hub = false } = {}) {
  const headers = { Accept: 'application/json' };
  if (hub) headers['X-RingBar'] = '1';
  if (token) headers.Authorization = 'Bearer ' + token;
  if (body) headers['Content-Type'] = 'application/json';
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), path === '/phone/push' ? 25000 : 10000);
  try {
    const response = await fetch(path, { method, headers, body: JSON.stringify(body),
      mode: 'same-origin', credentials: hub ? 'same-origin' : 'omit', cache: 'no-store',
      // WebKit sends Origin: null on a no-referrer POST. The hub verifies
      // the exact Origin for every write, including initial pairing.
      redirect: 'error', referrerPolicy: hub ? 'same-origin' : 'no-referrer', signal: controller.signal });
    if ([401, 403].includes(response.status)) throw new RequestError('Access denied. Reconnect with a valid token.', 401);
    if (path === '/phone/push' && response.status === 502) {
      throw new RequestError('Couldn’t send the confirmation notification. Try again shortly.', response.status);
    }
    if (!response.ok) throw new RequestError(response.status === 404 ? 'Check the server path.' : 'Server unavailable.', response.status);
    if (!response.headers.get('content-type')?.includes('application/json')) throw new RequestError('Expected a JSON response.');
    return await response.json();
  } catch (error) {
    if (error instanceof RequestError) throw error;
    throw new RequestError('Couldn’t reach RingBar. Check your connection and server.');
  } finally {
    clearTimeout(timer);
  }
}

export function hubRequest(path, method, body, token) {
  basePath('/'); // Same HTTPS (or loopback test) requirement as direct connections.
  return request('/phone/' + path, { method, body, token, hub: true });
}

export async function fetchStatus(machine) {
  if (machine.type === 'hub') {
    if (!/^[a-z0-9-]+$/.test(machine.slug)) throw new RequestError('Invalid machine.');
    return parseStatus(await hubRequest('machines/' + machine.slug + '/v1/status'));
  }
  if (!machine.token) throw new RequestError('Reconnect to see readings.', 401);
  const base = basePath(machine.base);
  return parseStatus(await request((base === '/' ? '' : base) + '/v1/status', { token: machine.token }));
}

export function supportsPush() {
  return 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;
}

// Always enter from a tap. No permission prompts for samples or plain status servers.
export async function subscribe(pushKey, rules, registration) {
  if (!supportsPush()) throw new Error('On iPhone, open RingBar from the Home Screen.');
  if (!registration) {
    const permission = await Notification.requestPermission();
    if (permission !== 'granted') throw new Error('Notifications are off. Check notification settings for RingBar.');
    registration = await navigator.serviceWorker.getRegistration();
  }
  if (!registration?.active) throw new Error('Reopen RingBar to finish installing.');
  const key = Uint8Array.from(atob(pushKey.replaceAll('-', '+').replaceAll('_', '/')), c => c.charCodeAt(0));
  // With a ready Home Screen worker this call stays in the original tap handler.
  const subscription = await registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: key })
    .catch(error => {
      if (error.name === 'NotAllowedError') throw new Error('Allow RingBar notifications in Settings → Notifications.');
      throw error;
    });
  try {
    await hubRequest('push', 'PUT', { subscription: subscription.toJSON(), rules });
  } catch (error) {
    await subscription.unsubscribe().catch(() => {});
    throw error;
  }
}

export async function unsubscribe() {
  await hubRequest('push', 'DELETE');
  if (!supportsPush()) return;
  const registration = await navigator.serviceWorker.getRegistration();
  const subscription = await registration?.pushManager.getSubscription();
  await subscription?.unsubscribe();
}

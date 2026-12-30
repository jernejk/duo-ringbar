import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';

test('synthetic worker push and click focus an open RingBar or open Alerts without using payload links', async () => {
  const handlers = {};
  const calls = [];
  const clients = [];
  const self = {
    addEventListener(name, fn) { handlers[name] = fn; },
    registration: { showNotification: (title, options) => calls.push([title, options.body]) },
    clients: { matchAll: async () => clients, openWindow: path => calls.push(path) },
  };
  runInNewContext(readFileSync(new URL('../public/worker.js', import.meta.url), 'utf8'), { self, URL });
  async function dispatch(kind, event) {
    let operation;
    handlers[kind]({ ...event, waitUntil: promise => { operation = promise; } });
    await operation;
  }
  const notification = { close() { calls.push('closed'); } };
  await dispatch('push', { data: { json: () => ({ body: 'Sample alert', url: 'https://ignored.example/' }) } });
  await dispatch('notificationclick', { notification });
  clients.push({ url: 'https://ringbar.example/', postMessage: msg => calls.push(msg), focus: () => calls.push('focused') });
  await dispatch('notificationclick', { notification });
  await dispatch('push', {});
  assert.deepEqual(calls, [['RingBar', 'Sample alert'], 'closed', '/#alerts', 'closed', 'alerts', 'focused',
    ['RingBar', 'Open RingBar to check your plans.']]);
});

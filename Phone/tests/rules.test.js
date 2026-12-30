import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { basePath } from '../public/api.js';
import { parseStatus, percent, planName, reading } from '../public/status.js';
import { advance, alerts, defaults, parseRules } from '../public/rules.js';
import { preview, samples } from '../public/sample.js';

const t = 1_800_000_000;
const [demo] = samples(t);
const original = { ...demo.status.plans[1], observedAt: t, remaining: .55 };
function status(seconds, changes = {}, events = []) {
  return { version: 1, source: 'ringbar', rate: 1, events, plans: [{ ...original, observedAt: t + seconds, ...changes }] };
}
function step(prior, s, at = t + 60, rules = defaults) {
  const { cursor, changes } = advance(prior, s, at);
  return { cursor, output: alerts(changes, rules) };
}
const initial = step(null, status(0), t).cursor;
const kinds = result => result.output.map(e => e.kind);

for (const rate of [1, 2]) test('CLI reference at ' + rate + '×, without extra timing fields', () => {
  const ref = JSON.parse(readFileSync(new URL(`status-${rate}.json`, import.meta.url)));
  const parsed = parseStatus(ref);
  assert.equal(parsed.rate, rate);
  const plans = parsed.plans.map(p => reading(p, t, t));
  assert.deepEqual(plans.map(p => percent(p.remaining)), ['8%', '76%', '54%', '84%', '—', '—']);
  assert.equal(percent(plans[1].projectedAtReset), rate === 1 ? '66%' : '56%');
  assert.equal(plans[0].runoutAt, null);
  assert.equal(plans[0].runoutSeconds, ref.plans[0].runoutSeconds);
  assert.equal(plans[3].pace, null);
  assert.deepEqual(step(null, parsed).output, []);
});

test('invalid v1 and ambiguous plan data are refused', () => {
  for (const bad of [{ version: 2 }, { source: 'guessed' }, { rate: Infinity },
    { plans: [original, original] }, { events: [{}] }]) assert.throws(() => parseStatus({ ...status(0), ...bad }));
  for (const bad of [{ id: '' }, { remaining: 1.1 }, { remaining: false }, { observedAt: '5' },
    { resetAt: -1 }, { projectedAtReset: -0.1 }, { runoutSeconds: NaN }, { pace: 'ok' }, { state: 'new' }]) {
    assert.throws(() => parseStatus(status(0, bad)));
  }
  assert.equal(planName('constructor'), 'constructor');
  assert.equal(percent(.002), '<1%');
  assert.equal(percent(.9999), '>99%');
});

test('time is anchored to observation, and a deadline retires a reading', () => {
  const p = { ...original, runoutSeconds: 100 };
  assert.equal(reading(p, t + 50, t + 60).runoutAt, t + 100);
  assert.equal(reading(p, t + 50, t + 1801).state, 'stale');
  assert.equal(reading(p, t + 50, t + 43201).state, 'expired');
  assert.equal(reading(p, t + 50, p.resetAt).remaining, null);
  assert.equal(reading({ ...p, observedAt: t + 121 }, t, t).remaining, null);
  assert.equal(reading({ ...p, observedAt: null, ageSeconds: 90 }, t, t + 60).age, 150);
});

test('thresholds validate, deduplicate, group simultaneous crossings and rearm', () => {
  const rules = parseRules({ ...defaults, thresholds: [7, 15, 7, 25] });
  assert.deepEqual(rules.thresholds, [25, 15, 7]);
  for (const thresholds of [[0], [100], [5.1], ['5'], [1,2,3,4,5,6,7,8,9]]) {
    assert.throws(() => parseRules({ ...defaults, thresholds }));
  }
  const one = step(initial, status(1, { remaining: .15 }), t + 1, rules);
  assert.deepEqual(one.output[0].crossed, [25, 15]);
  const two = step(one.cursor, status(2, { remaining: .1499 }), t + 2, rules);
  assert.deepEqual(kinds(two), []);
  const three = step(two.cursor, status(3, { remaining: .5 }));
  assert.deepEqual(step(three.cursor, status(4, { remaining: .1 })).output[0].crossed, [20, 10]);
  assert.deepEqual(kinds(step(initial, status(1, { remaining: .2 + 1e-16 }))), ['threshold']);
});

test('first, repeated, old, stale, missing and speculative readings are quiet', () => {
  assert.deepEqual(kinds(step(null, status(1, { remaining: 0 }))), []);
  for (const state of ['reset', 'stale', 'missing', 'expired']) {
    assert.deepEqual(kinds(step(initial, status(1, { state, remaining: 0 }))), []);
  }
  for (const observedAt of [t, null, t - 1, t + 600]) {
    assert.deepEqual(kinds(step(initial, status(1, { observedAt, remaining: 0 }))), []);
  }
  const used = status(1, { remaining: 0, pace: 'farOver' });
  const one = step(initial, used);
  assert.deepEqual(kinds(one), ['zero', 'threshold']);
  assert.deepEqual(kinds(step(one.cursor, used)), []);
  assert.deepEqual(kinds(step(one.cursor, status(2, { remaining: 0 }))), []);
  assert.deepEqual(kinds(step(initial, { ...used, source: 'ava' })), []);
});

test('burn means spare capacity, fast is a transition into either over-pace category', () => {
  const burn = step(initial, status(1, { pace: 'burn' }));
  assert.deepEqual(kinds(burn), []);
  const over = step(burn.cursor, status(2, { pace: 'over' }));
  assert.deepEqual(kinds(over), ['fast']);
  assert.deepEqual(kinds(step(over.cursor, status(3, { pace: 'farOver' }))), []);
  assert.deepEqual(kinds(step(initial, status(1, { pace: 'farOver' }))), ['fast']);
});

test('an announcement, a pending deadline and confirmed rollover are distinct', () => {
  const news = { kind: 'announcement', occurredAt: t + 1, planId: original.id, id: 'news-1' };
  const one = step(initial, status(1, {}, [news, news]));
  assert.deepEqual(kinds(one), ['announcement']);
  assert.deepEqual(kinds(step(one.cursor, status(2, { remaining: .95, resetAt: t + 90000 }, [news]))), []);
  assert.deepEqual(kinds(step(one.cursor, status(3, { state: 'reset', remaining: null }), original.resetAt)), []);
  const at = original.resetAt + 2;
  const next = status(at - t, { resetAt: at + 90000, remaining: .98 });
  assert.deepEqual(kinds(step(one.cursor, next, at)), ['reset']);
  assert.deepEqual(kinds(step(one.cursor, next, at - 1)), []);
  const reset = { ...news, kind: 'reset', occurredAt: at };
  const explicit = step(one.cursor, { ...next, events: [news, reset] }, at);
  assert.deepEqual(kinds(explicit), ['reset']);
  assert.deepEqual(kinds(step(explicit.cursor, { ...next, events: [reset] }, at)), []);
  assert.deepEqual(kinds(step(initial, status(2, {}, [{ ...news, kind: 'reset' }]))), ['reset']);
});

test('disabled rules and historical announcements do not replay', () => {
  const news = { kind: 'announcement', occurredAt: t, planId: 'codex', id: 'early' };
  const muted = { announcement: false, reset: false, fast: false, zero: false, thresholds: [] };
  const one = step(initial, status(1, { remaining: 0 }, [news]), t + 1, muted);
  assert.deepEqual(kinds(one), []);
  assert.deepEqual(kinds(step(one.cursor, status(2, { remaining: 0 }, [news]))), []);
  assert.deepEqual(kinds(step(null, status(1, {}, [news]))), []);
  assert.deepEqual(preview(muted, t), []);
  assert.deepEqual(preview(defaults, t).map(e => e.kind), ['announcement', 'reset', 'fast', 'threshold', 'zero']);
});

test('only explicit same-site machine paths may receive a bearer token', () => {
  const origin = 'https://ringbar.example';
  for (const value of ['/mini', '/mini/', origin + '/mini']) assert.equal(basePath(value, origin), '/mini');
  for (const value of ['//evil.example', 'https://ringbar.example.evil/', 'https://user@ringbar.example/',
    'https://ringbar.example:9000/', '/mini#abc', '/mini?token=', '/mini%2f', '/../', '/phone', '/phone/session',
    '/foo\\bar', 'https://ringbar.example//else', '']) assert.throws(() => basePath(value, origin));
  assert.throws(() => basePath('/', 'http://ringbar.example'));
  assert.equal(basePath('/', 'http://127.0.0.1:8000'), '/');
});

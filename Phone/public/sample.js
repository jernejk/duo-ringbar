import { parseStatus } from './status.js';
import { advance, alerts } from './rules.js';

export function samples(at) {
  const hour = 3600;
  function plan(id, remaining, pace, hours, projectedAtReset, ageSeconds, runoutSeconds = null, state = 'fresh') {
    return { id, state, pace, remaining, projectedAtReset, runoutSeconds, ageSeconds,
      observedAt: ageSeconds == null ? null : at - ageSeconds, resetAt: hours == null ? null : at + hours * hour };
  }
  function sample(id, name, plans) {
    return { id, name, type: 'sample', received: at, status: parseStatus({ version: 1, source: 'demo', rate: 1, plans }) };
  }
  return [
    sample('mini', 'Mac mini', [
      plan('codex', .76, 'burn', 49.25, .6611764705882353, 60),
      plan('claude', .54, 'onPace', 18.5, .08, 120),
      plan('copilot', .07999999999999996, 'farOver', 180, 0, 45, 33808.69565217389),
    ]),
    sample('book', 'MacBook Pro', [
      plan('codex', .42, 'onPace', 64, .03, 240),
      plan('claude', .84, 'under', 32, null, 5400, null, 'stale'),
      plan('copilot', null, null, null, null, null, null, 'missing'),
      plan('antigravity', null, null, -1, null, 7200, null, 'reset'),
      plan('grok', null, null, null, null, 48000, null, 'expired'),
    ]),
  ];
}

// A repeatable preview exercises the same transitions as two real polls.
// It never changes the dashboard, requests system permission or contacts a server.
export function preview(rules, at) {
  const base = samples(at)[0].status;
  const next = structuredClone(base);
  const [codex, claude, copilot] = next.plans;
  next.events.push({ kind: 'announcement', id: 'demo-news', planId: 'codex', occurredAt: at });
  base.plans[0].resetAt = at - 10;
  codex.observedAt = at;
  codex.remaining = .99;
  base.plans[1].remaining = 1;
  claude.remaining = (rules.thresholds[0] ?? 15) / 100;
  claude.observedAt = at;
  claude.pace = 'over';
  copilot.remaining = 0;
  copilot.observedAt = at;
  const first = advance(null, base, at - 15);
  return alerts(advance(first.cursor, next, at).changes, rules);
}

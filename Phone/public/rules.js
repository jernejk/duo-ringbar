import { fast, reading, planName, percent } from './status.js';

export const defaults = { announcement: true, reset: true, fast: true, zero: true, thresholds: [20, 10] };

export function parseRules(value) {
  if (!['announcement', 'reset', 'fast', 'zero'].every(k => typeof value?.[k] === 'boolean')
    || !Array.isArray(value.thresholds) || value.thresholds.length > 8
    || !value.thresholds.every(n => Number.isInteger(n) && n > 0 && n < 100)) {
    throw new Error('Choose up to eight whole percentages from 1 to 99.');
  }
  const { announcement, reset, fast, zero, thresholds } = value;
  return { announcement, reset, fast, zero, thresholds: [...new Set(thresholds)].sort((a, b) => b - a) };
}

// One cursor per machine. Serializable so a monitor can resume without replaying
// a whole feed. Evaluate even disabled rules to keep their baselines current.
export function advance(cursor, status, at) {
  const baseline = cursor?.source !== status.source;
  const previous = new Map(baseline ? [] : cursor.previous);
  const seen = new Set(baseline ? [] : cursor.seen);
  const changes = [];
  for (const e of status.events) {
    const key = JSON.stringify([e.kind, e.planId, e.id]);
    if (e.occurredAt > at || seen.has(key)) continue;
    seen.add(key);
    if (!baseline && at - e.occurredAt <= 86400) changes.push(e);
  }
  for (const raw of status.plans) {
    const p = reading(raw, at, at);
    if (p.state !== 'fresh' || p.observedAt == null || p.observedAt > at) continue;
    const old = previous.get(p.id);
    if (old && p.observedAt <= old.observedAt) continue;
    previous.delete(p.id);
    previous.set(p.id, { observedAt: p.observedAt, resetAt: p.resetAt,
      remaining: p.remaining, pace: p.pace });
    if (!old) continue;
    const emit = kind => changes.push({ kind, planId: p.id, occurredAt: p.observedAt,
      remaining: p.remaining, before: old.remaining });
    // A shift of the deadline or a larger balance alone could be a correction.
    if (old.resetAt != null && p.observedAt >= old.resetAt) {
      if (p.resetAt > p.observedAt && !status.events.some(e => e.kind === 'reset'
          && e.planId === p.id && e.occurredAt >= old.observedAt && e.occurredAt <= at)) emit('reset');
      continue;
    }
    if (changes.some(e => e.planId === p.id && e.kind === 'reset')) continue;
    if (old.remaining > 0 && p.remaining === 0) emit('zero');
    if (p.remaining > 0 && fast(p) && !fast(old)) emit('fast');
    if (p.remaining < old.remaining) emit('threshold');
  }
  return { cursor: { source: status.source, previous: [...previous].slice(-256), seen: [...seen].slice(-512) }, changes };
}

export function alerts(changes, rules) {
  return changes.flatMap(e => {
    if (e.kind !== 'threshold') return rules[e.kind] ? [e] : [];
    const crossed = rules.thresholds.filter(n => e.before > n / 100 + 1e-12 && e.remaining <= n / 100 + 1e-12);
    return crossed.length ? [{ ...e, crossed }] : [];
  });
}

export function message(e) {
  const name = planName(e.planId);
  switch (e.kind) {
    case 'announcement': return name + ' reset announced';
    case 'reset': return name + ' reset observed';
    case 'fast': return name + ' is over pace';
    case 'zero': return name + ' has 0% left';
    case 'threshold': return name + ' crossed ' + e.crossed.map(n => n + '%').join(' and ')
      + ' · ' + percent(e.remaining) + ' left';
  }
}

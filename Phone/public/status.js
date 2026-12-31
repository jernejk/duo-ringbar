// The v1 wire format is shared with the CLI. Keep validation here so the worker,
// browser and tests never treat a missing value as zero or a fetch as a reading.
const states = ['fresh', 'stale', 'missing', 'reset', 'expired'];
const paces = [null, 'under', 'onPace', 'over', 'farOver', 'burn'];
const sources = ['demo', 'ringbar', 'ava', 'bundle'];
export const now = () => Math.floor(Date.now() / 1000);
const validId = id => typeof id === 'string' && id.trim() && id.length <= 160 && !/[\x00-\x1f]/.test(id);
const validNumber = (n, max = 253402300799) => Number.isFinite(n) && n >= 0 && n <= max;
const optional = n => n == null || validNumber(n);
const fraction = n => n === null || validNumber(n, 1);

function check(ok) {
  if (!ok) throw new Error('Invalid RingBar v1 reading.');
}

export function parseStatus(data) {
  check(data?.version === 1 && sources.includes(data.source) && Number.isFinite(data.rate)
    && data.rate > 0 && Array.isArray(data.plans) && data.plans.length <= 256);
  const ids = new Set();
  const plans = data.plans.map(p => {
    check(validId(p?.id) && !ids.has(p.id) && states.includes(p.state) && paces.includes(p.pace)
      && fraction(p.remaining) && fraction(p.projectedAtReset)
      && (p.runoutSeconds === null || validNumber(p.runoutSeconds))
      && optional(p.observedAt) && optional(p.ageSeconds) && optional(p.resetAt));
    ids.add(p.id);
    const { id, state, pace, remaining, projectedAtReset, runoutSeconds,
      observedAt = null, resetAt = null, ageSeconds = null } = p;
    return { id, state, pace, remaining, projectedAtReset, runoutSeconds, observedAt, resetAt, ageSeconds };
  });
  // Optional provider evidence. A time on the calendar is never itself evidence of a reset.
  const events = data.events ?? [];
  check(Array.isArray(events) && events.length <= 128);
  return { version: 1, source: data.source, rate: data.rate, plans,
    events: events.map(e => {
      check(validId(e?.id) && validId(e.planId) && ['announcement', 'reset'].includes(e.kind)
        && validNumber(e.occurredAt) && optional(e.resetAt));
      return { id: e.id, planId: e.planId, kind: e.kind, occurredAt: e.occurredAt, resetAt: e.resetAt ?? null };
    }) };
}

export function reading(p, received, at) {
  const age = p.observedAt != null ? Math.max(0, at - p.observedAt)
    : p.ageSeconds != null ? p.ageSeconds + Math.max(0, at - received) : null;
  let state = p.state;
  if (state === 'fresh' || state === 'stale') {
    if (p.observedAt > at + 120 || p.remaining == null) state = 'missing';
    else if (p.resetAt != null && at >= p.resetAt) state = 'reset';
    else if ((age ?? at - received) > 43200) state = 'expired';
    else if ((age ?? at - received) > 1800) state = 'stale';
  }
  const fresh = state === 'fresh';
  const runoutAt = fresh && p.observedAt != null && p.runoutSeconds != null
    ? p.observedAt + p.runoutSeconds : null;
  return { ...p, state, age, runoutAt, pace: fresh ? p.pace : null,
    remaining: fresh || state === 'stale' ? p.remaining : null,
    projectedAtReset: fresh ? p.projectedAtReset : null };
}

export const fast = p => p.pace === 'over' || p.pace === 'farOver';
const names = { codex: 'Codex', claude: 'Claude', copilot: 'Copilot',
  antigravity: 'Antigravity', grok: 'Grok', gemini: 'Gemini' };
const quotas = {
  'antigravity-personal:claude-and-gpt-models-5h': 'Claude & GPT · 5h',
  'antigravity-personal:claude-and-gpt-models-week': 'Claude & GPT · week',
  'antigravity-personal:gemini-models-5h': 'Gemini · 5h',
  'antigravity-personal:gemini-models-week': 'Gemini · week',
  'claude-personal:seven_day_fable': 'Claude Fable · week',
};
// The Windows CLI encodes provider:account:metric. Keep the wire ID as the alert key.
const windowsLabels = {
  'codex:primary_10080': 'Codex',
  'codex:secondary_10080': 'Codex · week',
  'claude-code:weekly_all': 'Claude',
  'claude-code:weekly': 'Claude',
  'claude-code:seven_day': 'Claude',
  'claude-code:weekly_scoped_fable': 'Claude Fable · week',
  'github-copilot:premium_interactions': 'Copilot',
  'grok-bot:weekly': 'Grok',
};
export function planName(id) {
  const key = id.toLowerCase().replace(/-personal$/, '');
  const parts = key.split(':');
  if (parts.length === 3 && parts[1]) {
    const quota = parts[0] + ':' + parts[2];
    if (Object.hasOwn(windowsLabels, quota)) return windowsLabels[quota];
  }
  return Object.hasOwn(names, key) ? names[key] : Object.hasOwn(quotas, id) ? quotas[id] : id;
}
export function percent(n) {
  if (n == null) return '—';
  if (n > 0 && n < 0.01) return '<1%';
  if (n < 1 && n > 0.99) return '>99%';
  return Math.round(n * 100) + '%';
}

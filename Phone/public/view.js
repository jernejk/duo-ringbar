import { marks } from './marks.js';
import { now, fast, percent, planName, reading } from './status.js';
import { message } from './rules.js';

export function escape(value) {
  return String(value).replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;').replaceAll("'", '&#39;');
}

const paths = {
  usage: 'M4 20v-6m5 6V5m5 15V9m5 11V3',
  right: 'M9 5l7 7-7 7', down: 'M5 9l7 7 7-7', close: 'M6 6l12 12M6 18 18 6',
  refresh: 'M20 4v6h-6 M20 10a8.5 8.5 0 1 0 .1 4',
  display: 'M4 4h16q2 0 2 2v9q0 2-2 2H4q-2 0-2-2V6q0-2 2-2zM12 17v4M8 21h8',
  laptop: 'M4 16V6q0-2 2-2h12q2 0 2 2v10M1 16h22l-2 3H3z',
  rings: 'M12 2a10 10 0 1 1-6.4 2.3M12 6a6 6 0 1 1-5.8 4.5M12 10a2 2 0 1 1-1.4 3.4',
  alerts: 'M18.5 10a6.5 6.5 0 0 0-13 0c0 4-2.4 5-2.4 6.6q0 1.2 1.8 1.2h14.2q1.8 0 1.8-1.2c0-1.6-2.4-2.6-2.4-6.6M10 21q2 1.8 4 0M12 3.5V2',
  servers: 'M4 3h16q2 0 2 2v4q0 2-2 2H4q-2 0-2-2V5q0-2 2-2zM4 13h16q2 0 2 2v4q0 2-2 2H4q-2 0-2-2v-4q0-2 2-2zM6 7h1M6 17h1',
  clock: 'M12 2a10 10 0 1 1-.01 0M12 6v6l4 2',
  check: 'M4 12l5 5L20 6', plus: 'M5 12h14M12 5v14',
  fast: 'M2 17l7-7 4 4 9-9M15 5h7v7',
  reset: 'M4 4v6h6M4 10a8.4 8.4 0 1 1 0 5M12 7v5l3 2',
  announcement: 'M4 10h5l11-5v14L9 14H4q-2-2 0-4zM6 14l2 6h3l-2-6',
  zero: 'M12 2a10 10 0 1 1-.01 0M12 7v6m0 4v.1',
  threshold: 'M3 11l8 2 5-7 5 7M3 18h3m5 0h2m5 0h3',
  edit: 'M13 5H5q-2 0-2 2v12q0 2 2 2h12q2 0 2-2v-7M10 14l1-4 8-8 3 3-8 8z',
  share: 'M8 9H4v12h16V9h-4M12 15V2m-4 4 4-4 4 4',
  play: 'M7 4l13 8-13 8z',
};
export const icon = name => `<svg aria-hidden="true" class="icon ${name}" viewBox="0 0 24 24">
  <path fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" d="${paths[name]}"/></svg>`;

export const logo = `<svg aria-hidden="true" class="icon" viewBox="0 0 104 104">
  <g transform="rotate(-90 52 52)" fill="none" stroke-width="11" stroke-linecap="round">
    <circle cx="52" cy="52" r="45" stroke="#55e9bf" stroke-dasharray="251 300"/>
    <circle cx="52" cy="52" r="30" stroke="#ff976e" stroke-dasharray="134 200"/>
    <circle cx="52" cy="52" r="15" stroke="#b69aff" stroke-dasharray="47 100"/>
  </g></svg>`;

const colors = {
  codex: ['#54edc1', '#14b996'], claude: ['#ffa077', '#ec633f'], copilot: ['#bc9bff', '#8961ec'],
  antigravity: ['#84beff', '#418cea'], grok: ['#e0e5fa', '#99a1b8'], gemini: ['#81b4ff', '#6c78fe'],
  other: ['#a7c9ff', '#5d8de8'],
};

function brand(id) {
  const key = id.toLowerCase().replace(/^github-copilot:/, 'copilot:').split(/[-_ .:]/)[0];
  return Object.hasOwn(marks, key) ? key : 'other';
}

function mark(id) {
  const key = brand(id);
  if (key === 'other') return icon('rings');
  return `<svg viewBox="0 0 24 24" aria-hidden="true" class="mark"><path fill="currentColor" fill-rule="evenodd" d="${marks[key]}"/></svg>`;
}

export const balance = p => escape(percent(p.remaining));
const name = p => escape(planName(p.id));
export const time = at => at == null ? 'Unknown' : new Date(at * 1000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
export function date(at, full = false) {
  if (at == null) return 'Unknown';
  const d = new Date(at * 1000);
  const day = d.toLocaleDateString([], full ? { month: 'short', day: 'numeric', weekday: 'short' } : { weekday: 'long' });
  return `${day}, ${time(at)}`;
}

function duration(seconds) {
  if (seconds < 60) return 'Under 1m';
  const m = Math.floor(seconds / 60);
  const h = Math.floor(m / 60);
  const d = Math.floor(h / 24);
  if (d) return `${d}d` + (h % 24 ? ` ${h % 24}h` : '');
  return h ? `${h}h` + (m % 60 ? ` ${m % 60}m` : '') : `${m}m`;
}

export const ago = seconds => seconds == null ? 'Unknown' : seconds < 60 ? 'Just now' : duration(seconds) + ' ago';

export function pace(p) {
  if (p.state !== 'fresh') return { stale: 'Stale reading', expired: 'Reading expired',
    missing: 'No reading', reset: 'Waiting for new reading' }[p.state];
  if (p.remaining === 0) return 'Used up';
  return { burn: 'Room to burn', onPace: 'On pace', under: 'Under pace', over: 'Over pace', farOver: 'Far over pace' }[p.pace] ?? 'Pace unknown';
}

function dial(plans) {
  const arcs = plans.map((p, i) => {
    const radius = 89 - 25 * i;
    const length = 2 * Math.PI * radius;
    const [bright, dark] = colors[brand(p.id)];
    const value = p.remaining;
    const track = value == null ? 'stroke="#676a7b" stroke-dasharray="3 6"' : `stroke="${bright}" stroke-opacity=".145"`;
    const filled = value * length;
    return `<linearGradient id="arc${i}" x1="0" y1="1" x2="1" y2="0">
        <stop stop-color="${dark}"/><stop offset=".85" stop-color="${bright}"/></linearGradient>
      <g data-plan="${p.index}" fill="none" stroke-width="20" opacity="${p.state === 'stale' ? .52 : 1}">
        <circle cx="100" cy="100" r="${radius}" ${track}/>
        ${value > 0 ? `<circle cx="100" cy="100" r="${radius}" stroke="url(#arc${i})" stroke-linecap="round"
          transform="rotate(-90 100 100)" stroke-dasharray="${filled} ${length}"/>` : ''}
      </g>`;
  });
  return `<svg class="dial" viewBox="-2 -2 204 204" aria-hidden="true">${arcs.join('')}</svg>`;
}

function summary(plans, at) {
  const fresh = plans.filter(p => p.state === 'fresh');
  const empty = fresh.find(p => p.remaining === 0);
  const soon = fresh.filter(p => p.runoutAt != null && (p.resetAt == null || p.runoutAt < p.resetAt))
    .sort((a, b) => a.runoutAt - b.runoutAt)[0];
  const p = empty || soon || fresh.find(fast);
  if (!p) {
    const missing = plans.length - fresh.length;
    if (missing) return `<p class="callout">${icon('clock')}<span>${missing} ${missing > 1 ? 'plans need' : 'plan needs'} a fresh reading</span></p>`;
    if (fresh.length && fresh.every(p => p.pace)) return `<p class="callout good">${icon('check')}All plans are within pace</p>`;
    return '';
  }
  const title = empty ? `${name(p)} is out of allowance` : !soon ? `${name(p)} is over pace`
    : p.runoutAt <= at ? `${name(p)} may have run out`
    : `${name(p)} may run out in ${duration(p.runoutAt - at).toLowerCase()}`;
  const detail = !empty && soon && p.resetAt ? `${duration(p.resetAt - soon.runoutAt)} before reset`
    : p.resetAt ? `Resets ${date(p.resetAt)}` : 'Reset time unknown';
  return `<button class="callout warning" data-plan="${p.index}">${icon(empty ? 'zero' : 'fast')}
    <span><strong>${title}</strong><small>${detail}</small></span>${icon('right')}</button>`;
}

function resetRow(p, at) {
  const upcoming = p.resetAt != null && p.resetAt > at;
  return `<button class="row ${brand(p.id)}" data-plan="${p.index}">
    <span class="tile">${mark(p.id)}</span>
    <span class="grow"><strong>${name(p)}</strong><small>${upcoming ? date(p.resetAt) : p.state === 'reset' ? 'Awaiting reading' : 'Time unknown'}</small></span>
    <span class="end"><strong>${upcoming ? duration(p.resetAt - at) : '—'}</strong>
      <small class="${fast(p) || p.remaining === 0 ? 'warning' : p.pace === 'burn' ? 'spare' : ''}">${p.index >= 3 || p.state !== 'fresh' ? balance(p) + ' · ' : ''}${pace(p)}</small></span>${icon('right')}</button>`;
}

export function dashboard(machine, usage = '') {
  const at = now();
  if (!machine.status) return `<div class="empty">${icon('servers')}<h1>${escape(machine.name)}</h1>
    <p>${escape(machine.error || 'Waiting for a reading…')}</p>
    ${machine.error ? '<button class="primary" data-tab="servers">Manage servers</button>' : ''}</div>`;
  const plans = machine.status.plans.map((p, index) => ({ ...reading(p, machine.received, at), index }));
  const error = machine.error ? `<p class="callout warning">${icon('zero')}<span>${escape(machine.error)} Last successful check ${date(machine.received, true)}.</span></p>` : '';
  if (!plans.length) return error + '<h1>Remaining</h1><p>No plans reported by this server.</p>';
  const first = plans.slice(0, 3);
  const latest = Math.max(...plans.map(p => p.observedAt ?? 0));
  const checked = latest ? ago(at - latest) : 'Checked ' + ago(at - machine.received).toLowerCase();
  return `${error}<div class="heading"><h1>Remaining</h1><span class="caption">${machine.error ? 'Last reading' : checked}</span></div>
    <div class="hero">
      ${dial(first)}
      <div class="legend">${first.map(p => `<button class="${brand(p.id)} ${p.state}" data-plan="${p.index}">
        <span>${mark(p.id)}${name(p)}</span><strong>${balance(p)}</strong>
        ${p.state === 'fresh' ? '' : `<small>${pace(p)}</small>`}</button>`).join('')}</div>
    </div>
    ${machine.error ? '' : summary(plans, at)}
    ${usage}
    <h2>Next resets</h2>
    <div class="group">${[...plans].sort((a,b) => (a.resetAt > at ? a.resetAt : Infinity) - (b.resetAt > at ? b.resetAt : Infinity))
      .map(p => resetRow(p, at)).join('')}</div>`;
}

export function sheet(title, content) {
  return `<div class="heading"><h2 id="sheet-title">${title}</h2><button data-action="close" class="circle" aria-label="Close">${icon('close')}</button></div>${content}`;
}

export function detailReading(machine, index) {
  const p = reading(machine.status.plans[index], machine.received, now());
  const fields = [
    ['Pace', pace(p)],
    ['Projected at reset', p.projectedAtReset == null ? 'Unknown' : percent(p.projectedAtReset)],
    ['Projected runout', p.runoutAt != null ? date(p.runoutAt, true)
      : p.state === 'fresh' && p.runoutSeconds != null ? duration(p.runoutSeconds) + ' after reading'
      : p.projectedAtReset > 0 ? 'Lasts to reset' : 'Unknown'],
    ['Reset', date(p.resetAt, true)], ['Observed', p.observedAt == null ? ago(p.age) : date(p.observedAt, true)],
    ['Source', machine.name + ' · ' + machine.status.source],
  ];
  return `<div class="detail ${brand(p.id)}">${mark(p.id)}<strong>${balance(p)}</strong> remaining</div>
    <p class="hint">${escape(machine.name)} · ${p.state === 'fresh' ? ago(p.age) : pace(p)}</p>
    ${machine.error ? '<p class="warning">Last successful check ' + date(machine.received, true) + '</p>' : ''}
    <dl class="group">${fields.map(([key, value]) => `<div><dt>${key}</dt><dd>${escape(value)}</dd></div>`).join('')}</dl>
    <p class="hint">Projections use ${machine.status.rate}× pace at the time of the reading. A reset time alone doesn’t confirm a new allowance.</p>`;
}

export function details(machine, index) {
  return sheet(name(machine.status.plans[index]), `<div id="reading">${detailReading(machine, index)}</div>
    <button class="primary" data-action="rules">Alert rules</button>`);
}

export function eventList(events) {
  return `<div class="group">${events.map(e => `<div class="row"><span class="tile">${icon(e.kind)}</span>
    <span class="grow"><strong>${escape(message(e))}</strong><small>${escape(e.machine)} · ${date(e.occurredAt)}
    ${e.kind === 'announcement' && e.resetAt ? ` · Expected ${date(e.resetAt)}` : ''}</small></span></div>`).join('')}</div>`;
}

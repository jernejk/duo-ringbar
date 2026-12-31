import { basePath, fetchStatus, hubRequest, subscribe, unsubscribe } from './api.js';
import { samples, preview } from './sample.js';
import { now } from './status.js';
import { usageCard, usagePage } from './usage.js';
import { defaults, parseRules, advance, alerts, message } from './rules.js';
import { icon, logo, escape, dashboard, details, detailReading, sheet, eventList, ago } from './view.js';

const main = document.querySelector('main');
const dialog = document.querySelector('dialog');
const notice = document.querySelector('#notice');
let demos = samples(now());
const tailnet = !!document.querySelector('meta[name="ringbar-source"][content="tailscale"]');
const savedKey = tailnet ? 'ringbar.tailnet.v1' : 'ringbar.phone.v1';
let direct = [], hub = null, hubProblem = '', rules = defaults;
let page = location.hash === '#alerts' ? 'alerts' : 'rings';
let selected = tailnet ? 'hub:' : 'mini', events = [], unread = 0, busy = false;
let timer, openPlan, phoneWorker, hasHub = tailnet, editingHub = false;

try {
  const saved = JSON.parse(localStorage.getItem(savedKey));
  if (saved) {
    rules = parseRules(saved.rules);
    direct = saved.direct.map(({ name, base }) => ({
      name: String(name), base: basePath(base), id: 'api:' + basePath(base),
      type: 'api', error: 'Reconnect to see readings.',
    }));
    if (typeof saved.selected === 'string') selected = saved.selected;
    hasHub = tailnet || saved.hasHub === true;
  }
} catch {
  // Private browsing or an obsolete settings format.
}

function save() {
  try {
    localStorage.setItem(savedKey, JSON.stringify({ selected, rules, hasHub,
      direct: direct.map(({ name, base }) => ({ name, base })) }));
  } catch { toast('Settings will last only until you close RingBar.'); }
}
const connected = () => [...(hub?.machines ?? []), ...direct];
const machines = () => [...demos, ...connected()];
const current = () => machines().find(m => m.id === selected);

function toast(text) {
  clearTimeout(timer);
  notice.textContent = text;
  timer = setTimeout(() => { notice.textContent = ''; }, 5000);
}

function show(html, planId) {
  openPlan = planId;
  dialog.innerHTML = html;
  if (!dialog.open) dialog.showModal();
  dialog.scrollTop = 0;
}
dialog.addEventListener('close', () => { if (!dialog.open) dialog.replaceChildren(); });

function tab(next, id) {
  if (dialog.open) dialog.close();
  if (id) selected = id;
  page = next;
  if (page === 'alerts') unread = 0;
  history.replaceState(null, '', page === 'alerts' ? '#alerts' : '/');
  save();
  render();
  window.scrollTo(0, 0);
  main.focus({ preventScroll: true });
}

function groupPicker(list, active) {
  const items = list.map(m => `<button aria-pressed="${m === active}" data-machine="${escape(m.id)}">
    ${icon(m.id === 'book' || m.slug === 'macbook-pro' ? 'laptop' : 'display')}<span>${escape(m.name)}</span></button>`).join('');
  return `<div class="picker" aria-label="Machines" role="group">${items}</div>`;
}

function render() {
  const m = current();
  if (dialog.open && openPlan) {
    const index = m?.status?.plans.findIndex(p => p.id === openPlan) ?? -1;
    if (index < 0) dialog.close();
    else dialog.querySelector('#reading').innerHTML = detailReading(m, index);
  }
  const demo = m?.type === 'sample' || m?.status?.source === 'demo';
  document.querySelector('header').innerHTML = `<div class="wordmark">${logo}RingBar</div>
    <button class="source" data-tab="servers" aria-label="Choose server">
      ${demo ? 'Sample data' : tailnet ? 'Tailscale' : m?.type === 'hub' ? 'Phone hub' : 'Server'}${icon('down')}</button>
    <button class="circle" data-action="refresh" aria-label="Refresh readings" ${busy ? 'disabled' : ''}>${icon('refresh')}</button>`;
  document.querySelector('nav').innerHTML = Object.entries({ rings: 'Rings', ...(tailnet ? {usage: 'Usage'} : {}), alerts: 'Alerts', servers: 'Servers' })
    .map(([id, title]) => `<button data-tab="${id}" ${id === page ? 'aria-current="page"' : ''}>
      ${icon(id)}${title}${id === 'alerts' && unread ? `<span class="badge">${unread}</span>` : ''}</button>`).join('');
  if (page === 'rings') {
    if (m) {
      main.innerHTML = groupPicker(m.type === 'sample' ? demos : connected(), m) + dashboard(m, usageCard(m));
      const picker = main.querySelector('.picker');
      const active = picker.querySelector('[aria-pressed="true"]');
      picker.scrollLeft = active.offsetLeft - (picker.clientWidth - active.offsetWidth) / 2;
    } else {
      main.innerHTML = `<h1>${tailnet ? 'Tailscale' : 'Phone hub'}</h1><p>${escape(hubProblem || (hasHub ? 'Connecting…' : 'Reconnect to see readings.'))}</p>
        <button class="primary" data-tab="servers">Manage servers</button>`;
    }
  } else if (page === 'usage') main.innerHTML = (hubProblem ? `<p class="warning">${escape(hubProblem)}</p>` : '') + usagePage(connected());
  else if (page === 'servers') main.innerHTML = serversPage();
  else main.innerHTML = alertsPage();
}

function machineRow(m) {
  const status = m.type === 'sample' ? 'Sample data' : m.error || (m.capturedAt
    ? `Synced ${ago(now() - m.capturedAt).toLowerCase()}` : m.status
    ? `${m.status.source} · ${m.status.plans.length} plans · ${ago(now() - m.received)}` : 'Checking…');
  return `<div class="row machine"><button data-machine="${escape(m.id)}" class="grow">
    <span class="tile">${icon(m.id === 'book' || m.slug === 'macbook-pro' ? 'laptop' : 'display')}</span>
    <span class="grow"><strong>${escape(m.name)}</strong><small>${escape(status)}</small></span>
    ${m.id === selected ? icon('check') : ''}</button>
    ${m.type === 'api' ? `<button class="circle" data-edit="${escape(m.id)}" aria-label="Edit ${escape(m.name)}">${icon('edit')}</button>` : ''}</div>`;
}

function serversPage() {
  if (tailnet) return `<h1>Servers</h1>
    <h2>Mac mini</h2><p class="hint">Private connection over Tailscale. Each machine sends its own readings while awake.</p>
    ${hubProblem ? `<p class="callout warning">${escape(hubProblem)}</p>` : ''}
    <div class="group">${connected().map(machineRow).join('')}</div>
    <button class="text-button" data-action="refresh">${icon('refresh')} Check connection</button>
    <h2>Try RingBar</h2><div class="group">${demos.map(machineRow).join('')}</div>`;
  return `<h1>Servers</h1>
    ${hubProblem ? `<p class="callout warning">${escape(hubProblem)}</p>` : ''}
    ${hub ? `<h2>Phone hub</h2><div class="group">${hub.machines.map(machineRow).join('')}</div>
      <button class="text-button" data-action="disconnect">Disconnect this phone</button>` : ''}
    ${direct.length ? `<h2>Status servers</h2><div class="group">${direct.map(machineRow).join('')}</div>` : ''}
    <div class="group">
    <button class="row" data-action="add"><span class="tile">${icon('plus')}</span>
      <span class="grow"><strong>Add server</strong><small>Connect a status API on this site</small></span>${icon('right')}</button>
    ${hub ? '' : `<button class="row" data-action="hub"><span class="tile">${icon('servers')}</span>
      <span class="grow"><strong>Connect phone hub</strong><small>Multiple machines and optional push</small></span>${icon('right')}</button>`}
    </div>
    <h2>Try RingBar</h2><div class="group">${demos.map(machineRow).join('')}</div>
    <button class="text-button" data-action="install">${icon('share')} Install on iPhone</button>`;
}

function connectionSheet(machine, isHub = false) {
  const title = isHub ? 'Connect phone hub' : machine ? 'Reconnect server' : 'Add server';
  show(sheet(title, `<form id="connect" data-id="${escape(machine?.id ?? '')}" data-hub="${isHub}" autocomplete="off">
    ${isHub ? `<p>Connect to the monitor on ${escape(location.host)}. This device stays signed in for 30 days.</p>` : `
    <label>Name<input name="name" maxlength="36" required placeholder="Studio Mac" value="${escape(machine?.name ?? '')}"></label>
    <label>Server base URL<input name="base" required autocapitalize="none" spellcheck="false"
      value="${escape(machine?.base ?? '/')}" placeholder="/mini" ${machine ? 'readonly' : ''}></label>
    <p class="hint">Use a path on ${escape(location.host)}. RingBar adds /v1/status. A different path needs a separate connection.</p>`}
    <label>${isHub ? 'Hub' : 'Bearer'} token<input name="token" type="password" required autocomplete="off"
      autocapitalize="none" spellcheck="false" maxlength="1024"></label>
    <p class="hint">${isHub ? 'The hub keeps machine credentials on the server.' : 'Only the name and path are saved. Re-enter the token when you reopen RingBar.'}</p>
    <p role="alert"></p><button class="primary">Connect</button>
    ${machine ? '<button type="button" data-action="remove" class="danger text-button">Remove server</button>' : ''}</form>`));
}

function alertsPage() {
  const push = hub?.subscribed;
  const recent = [...events, ...(hub?.history ?? [])].sort((a, b) => b.occurredAt - a.occurredAt).slice(0, 50);
  const blocked = (push || hub?.pushKey) && window.Notification?.permission === 'denied';
  const delivery = blocked ? 'Notifications blocked' : push ? 'Server push on' : 'While RingBar is open';
  const help = push ? 'The hub monitors its machines while your phone is locked. Direct servers still need RingBar open.'
    : 'RingBar checks connected machines every minute while the app is visible.';
  let pushOption = hub?.pushKey
    ? `<button class="text-button" data-action="push">${push ? 'Turn off server push' : 'Enable server push'}</button>`
    : `<p class="hint">${hub ? 'Push is disabled on this hub.' : 'For lock screen alerts, connect a phone hub with Web Push enabled.'}</p>`;
  let description = blocked ? 'Allow notifications for RingBar in Settings to receive hub alerts.' : help;
  if (tailnet && hub) {
    if (!hub.pushKey) {
      pushOption = '<p class="hint">Manage background notifications on your designated iPhone.</p>';
    } else if (navigator.standalone === false && !matchMedia('(display-mode: standalone)').matches) {
      description = 'Open RingBar from the Home Screen to manage notifications.';
      pushOption = '<button class="text-button" data-action="install">Add to Home Screen</button>';
    } else if (blocked) {
      description = 'Open Settings → Notifications → RingBar and turn on Allow Notifications.';
      if (!push) pushOption = '';
    } else if (!push) {
      description = 'Get alerts from the Mac mini even when RingBar is closed. Plan names and alerts may appear on the Lock Screen.';
      pushOption = '<button class="primary" data-action="push">Enable server push</button><p class="hint">You’ll receive one confirmation notification.</p>';
    } else {
      description = 'The Mac mini checks both machines as readings arrive, even when your iPhone is locked.';
    }
  }
  return `<h1>Alerts</h1>
    ${hubProblem ? `<p class="callout warning">${escape(hubProblem)} Hub status unconfirmed.</p>` : ''}
    ${hub?.deliveryError ? '<p class="callout warning">A push could not be delivered. Check notification settings and reconnect.</p>' : ''}
    <div class="group inset"><strong>${delivery}</strong><p>${description}</p>${pushOption}</div>
    <div class="group"><button class="row" data-action="rules"><span class="tile">${icon('alerts')}</span>
      <span class="grow"><strong>Alert rules</strong><small>${rules.thresholds.length ? rules.thresholds.join('%, ') + '% remaining' : 'No custom thresholds'}</small></span>${icon('right')}</button>
    <button class="row" data-action="preview"><span class="tile">${icon('play')}</span>
      <span class="grow"><strong>Preview alerts</strong><small>Sample readings only · No notifications</small></span>${icon('right')}</button></div>
    <h2>Recent activity</h2>${recent.length ? eventList(recent) : '<p class="hint">No changes detected this session.</p>'}`;
}

function ruleSheet() {
  const switches = [
    ['announcement', 'Reset announced', 'When a provider shares reset news'],
    ['reset', 'Reset observed', 'When a new allowance is confirmed'],
    ['fast', 'Burning too fast', 'When a plan moves over pace'],
    ['zero', 'Nothing left', 'When a balance reaches 0%'],
  ];
  show(sheet('Alert rules', `<form id="rules">
    <div class="group">${switches.map(([key, label, detail]) => `<label class="row">
      <span class="grow"><strong>${label}</strong><small>${detail}</small></span>
      <input class="toggle" type="checkbox" name="${key}" ${rules[key] ? 'checked' : ''}></label>`).join('')}</div>
    <label>Remaining thresholds<input name="thresholds" value="${rules.thresholds.join(', ')}" placeholder="20, 10, 5" maxlength="40" autocapitalize="none"></label>
    <p class="hint">Enter up to eight percentages from 1 to 99, separated by commas. Leave blank to turn these off. Rules apply to all connected plans.</p>
    <p class="hint">Announcements need a provider event feed. A scheduled time alone won’t trigger a reset.</p>
    <p role="alert"></p><button class="primary">Save rules</button></form>`));
}

function remember(m, status) {
  const received = now();
  const result = advance(m.cursor, status, received);
  Object.assign(m, { received, status, cursor: result.cursor, error: '' });
  if (m.type === 'hub' && hub?.subscribed) return;
  const changes = alerts(result.changes, rules).map(e => ({ ...e, machine: m.name, machineId: m.id }));
  if (!changes.length) return;
  events = [...changes, ...events].slice(0, 50);
  if (page !== 'alerts') unread += changes.length;
  toast(`${m.name} · ${message(changes[0])}${changes.length > 1 ? ` (+${changes.length - 1})` : ''}`);
}

async function poll(m) {
  if (m.type === 'api' && !m.token) return;
  try {
    const status = await fetchStatus(m);
    if (connected().includes(m)) remember(m, status);
  } catch (error) {
    if (!connected().includes(m)) return;
    m.error = error.message;
    if (error.status === 401) {
      delete m.token;
      delete m.status;
      delete m.cursor;
    }
  }
}

function updateHub(data) {
  if (!Array.isArray(data.machines) || !data.machines.length || data.machines.some(m =>
    !/^[a-z0-9-]{1,48}$/.test(m?.slug ?? '') || typeof m?.name !== 'string')) throw new Error('Check the phone hub configuration.');
  if (data.subscribed) rules = parseRules(data.rules);
  hub = { ...data, machines: data.machines.map(({ slug, name, capturedAt, hours }) => {
    const machine = hub?.machines.find(m => m.slug === slug) ?? { slug, name, id: 'hub:' + slug, type: 'hub' };
    if (tailnet) Object.assign(machine, { capturedAt, hours });
    return machine;
  }) };
  hubProblem = '';
  hasHub = true;
  if (!current() && selected.startsWith('hub:')) selected = hub.machines[0].id;
}

async function refresh(manual = false) {
  if (busy || editingHub || document.hidden) return;
  busy = true;
  if (manual && current()?.type === 'sample') demos = samples(now());
  render();
  try {
    if (hasHub) {
      const original = hub;
      try {
        const data = await hubRequest('session');
        if (hasHub && !editingHub && hub === original) updateHub(data);
      } catch (error) {
        if (hasHub && !editingHub && hub === original) {
          hubProblem = tailnet ? 'Check Tailscale and the Mac mini connection.' : error.message;
          if (error.status === 401) {
            hub = null;
            hasHub = tailnet;
            save();
          }
        }
      }
    }
    await Promise.all(connected().map(poll));
    if (manual && current()?.type === 'sample') toast('Sample readings refreshed');
  } finally {
    busy = false;
    render();
  }
}

async function connect(form, fields) {
  const token = fields.get('token').trim();
  if (!/^[!-~]+$/.test(token)) throw new Error('Enter a token without spaces.');
  if (form.dataset.hub === 'true') {
    const data = await hubRequest('session', 'POST', undefined, token);
    updateHub(data);
    tab('rings', hub.machines[0].id);
    await Promise.all(hub.machines.map(poll));
    render();
    return;
  }
  const base = basePath(fields.get('base'));
  const name = fields.get('name').trim();
  if (!name) throw new Error('Enter a server name.');
  const prior = direct.find(m => m.base === base);
  if (prior && prior.id !== form.dataset.id) throw new Error('That server is saved. Edit it to reconnect.');
  const m = { type: 'api', base, id: 'api:' + base, name, token };
  const status = await fetchStatus(m);
  if (!form.isConnected || !dialog.open) return;
  remember(m, status);
  if (prior) direct[direct.indexOf(prior)] = m;
  else direct.push(m);
  tab('rings', m.id);
}

async function saveRules(fields) {
  const raw = fields.get('thresholds').trim();
  if (raw && !/^\d{1,2}(\s*,\s*\d{1,2})*$/.test(raw)) throw new Error('Use whole percentages separated by commas.');
  const next = parseRules({ ...Object.fromEntries(['announcement', 'reset', 'fast', 'zero'].map(k => [k, fields.has(k)])),
    thresholds: raw ? raw.split(',').map(Number) : [] });
  if (hub?.subscribed) {
    await hubRequest('rules', 'PUT', next);
    hub = { ...hub, rules: next };
  }
  rules = next;
  dialog.close();
  save();
  render();
  toast('Alert rules saved');
}

dialog.addEventListener('submit', async event => {
  event.preventDefault();
  const form = event.target;
  const fields = new FormData(form);
  const submit = form.querySelector('.primary');
  submit.disabled = true;
  editingHub = form.id === 'rules' || form.dataset.hub === 'true';
  try {
    if (form.id === 'rules') await saveRules(fields);
    else await connect(form, fields);
  } catch (error) {
    form.querySelector('[role=alert]').textContent = error.message;
  } finally {
    editingHub = false;
    submit.disabled = false;
  }
});

const actions = {
  close: () => dialog.close(),
  refresh: () => refresh(true),
  add: () => connectionSheet(),
  hub: () => connectionSheet(null, true),
  rules: ruleSheet,
  preview() {
    const items = preview(rules, now()).map(e => ({ ...e, machine: 'Sample' }));
    show(sheet('Preview alerts', `<p>Simulated changes with your current rules. Nothing is sent.</p>
      ${items.length ? eventList(items) : '<p>All rules are off.</p>'}<button class="primary" data-action="rules">Edit rules</button>`));
  },
  remove() {
    const id = dialog.querySelector('form').dataset.id;
    direct = direct.filter(m => m.id !== id);
    events = events.filter(e => e.machineId !== id);
    tab('servers', selected === id ? 'mini' : selected);
  },
  async disconnect() {
    if (hub.subscribed) await unsubscribe();
    await hubRequest('session', 'DELETE');
    hub = null;
    hasHub = false;
    hubProblem = '';
    events = events.filter(e => !e.machineId.startsWith('hub:'));
    tab('servers', current() ? selected : 'mini');
  },
  async push(button) {
    button.disabled = true;
    const enabled = hub.subscribed;
    if (enabled) await unsubscribe();
    else await subscribe(hub.pushKey, rules, phoneWorker);
    hub = { ...hub, subscribed: !enabled, deliveryError: false };
    toast(enabled ? 'Server push off' : 'Server push enabled');
    render();
  },
  install() {
    show(sheet('Install on iPhone', `<p>Open this private HTTPS site in Safari. Tap Share, choose Add to Home Screen and turn on Open as Web App if shown. Tap Add.</p>
      <p>Open RingBar from its icon. In Alerts, tap Enable server push and choose Allow.</p>`));
  },
};

document.addEventListener('click', async event => {
  const button = event.target.closest('button, .dial [data-plan]');
  if (!button) return;
  const d = button.dataset;
  if (d.tab) return tab(d.tab);
  if (d.machine || d.edit) {
    const m = machines().find(item => item.id === (d.machine || d.edit));
    if (d.edit || (m.type === 'api' && !m.token)) return connectionSheet(m);
    return tab('rings', m.id);
  }
  if (d.plan != null) return show(details(current(), Number(d.plan)), current().status.plans[d.plan].id);
  if (d.action) {
    const mutate = ['push', 'disconnect'].includes(d.action);
    if (mutate && editingHub) return;
    if (mutate) editingHub = true;
    try { await actions[d.action](button); }
    catch (error) { button.disabled = false; toast(error.message); }
    finally { if (mutate) editingHub = false; }
  }
});

if ('serviceWorker' in navigator) {
  navigator.serviceWorker.register('/worker.js').catch(() => toast('Offline mode unavailable.'));
  if (tailnet) navigator.serviceWorker.ready.then(worker => { phoneWorker = worker; });
  navigator.serviceWorker.addEventListener('message', event => {
    if (event.data === 'alerts') { tab('alerts'); refresh(); }
  });
}
document.addEventListener('visibilitychange', () => { if (!document.hidden) refresh(); });
window.addEventListener('online', () => refresh());
window.addEventListener('offline', () => {
  connected().forEach(m => { if (m.status) m.error = 'Offline.'; });
  render();
});
setInterval(refresh, 60000);
render();
if (hasHub) refresh();

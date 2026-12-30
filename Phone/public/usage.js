import { now } from './status.js';
import { escape, icon, ago, date } from './view.js';

const number = new Intl.NumberFormat(undefined, { notation: 'compact', maximumFractionDigits: 1 });
const dayName = new Intl.DateTimeFormat(undefined, { weekday: 'short' });

export function week(machine, at = now()) {
  const midnight = new Date(at * 1000);
  midnight.setHours(0, 0, 0, 0);
  return Array.from({ length: 7 }, (_, index) => {
    const start = new Date(midnight);
    start.setDate(start.getDate() + index - 6);
    const end = new Date(start);
    end.setDate(start.getDate() + 1);
    const known = start.getTime() <= machine.capturedAt * 1000;
    const total = machine.hours.reduce((n, [hour, tokens]) =>
      hour * 1000 >= start && hour * 1000 < end ? n + tokens : n, 0);
    return { day: dayName.format(start), total: known ? total : null };
  });
}

export function usageCard(machine) {
  if (!machine?.capturedAt) return '';
  const today = week(machine).at(-1).total;
  const elapsed = now() - machine.capturedAt;
  return '<button class="callout usage" data-tab="usage"><span class="grow"><strong>' +
    (today == null ? 'No upload today' : number.format(today) + ' tokens today') +
    '</strong><small class="' + (elapsed > 900 ? 'warning' : '') + '">Synced ' +
    ago(elapsed).toLowerCase() + '</small></span>' + icon('right') + '</button>';
}

export function usagePage(machines) {
  const rows = machines.map(machine => {
    const title = '<h2>' + escape(machine.name) + '</h2>';
    if (!machine.capturedAt) return title + '<p>Waiting for the first upload.</p>';
    const days = week(machine);
    const max = Math.max(...days.map(d => d.total ?? 0), 1);
    const bars = days.map(({ day, total }, i) =>
      '<div><span>' + (i === 6 ? 'Today' : escape(day)) + '</span>' +
      '<progress aria-hidden="true" max="' + max + '" value="' + (total ?? 0) + '"></progress>' +
      '<strong>' + (total == null ? '—' : total.toLocaleString()) + '</strong></div>').join('');
    return title + '<div class="group inset activity"><small>Through ' + escape(date(machine.capturedAt, true)) +
      '</small>' + bars + '</div>';
  }).join('');
  return '<h1>Token usage</h1><p class="hint">Seven days in your time zone, including cached tokens. Each machine reports its own totals. A dash means no upload yet for that day.</p>' +
    (rows || '<p>Waiting for the server.</p>');
}

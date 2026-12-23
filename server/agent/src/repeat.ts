import { addDays, dateOnly } from './db.ts';

/**
 * When a repeating event happens, the way Ember itself works it out (lib/core/repeat.dart): the plain repeats, a
 * calendar rule of its own ("custom"), an end by date or by count, and the dates taken out of the series.
 */
type Rule = {
  freq: string;
  interval: number;
  count?: number;
  until?: Date;
  days: [nth: number, weekday: number][];
  monthDays: number[];
  months: number[];
  positions: number[];
};

const NAMES = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
const DAY_MS = 86_400_000;

/** Calendar days from [a] to [b], also across a clock change. */
export const daysBetween = (a: Date, b: Date) =>
  Math.round(
    (Date.UTC(b.getFullYear(), b.getMonth(), b.getDate()) - Date.UTC(a.getFullYear(), a.getMonth(), a.getDate())) /
      DAY_MS,
  );

/** The same day some months on, or that month's last day when it is shorter. */
export function addMonths(d: Date, n: number): Date {
  const last = new Date(d.getFullYear(), d.getMonth() + n + 1, 0).getDate();
  return new Date(
    d.getFullYear(),
    d.getMonth() + n,
    Math.min(d.getDate(), last),
    d.getHours(),
    d.getMinutes(),
  );
}

function parseUntil(s: string | undefined): Date | undefined {
  const m = /^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$/.exec(s ?? '');
  if (!m) return undefined;
  const g = (i: number) => Number(m[i] ?? 0);
  if (m[4] == null) return new Date(g(1), g(2) - 1, g(3), 23, 59, 59);
  return m[7] == null
    ? new Date(g(1), g(2) - 1, g(3), g(4), g(5), g(6))
    : new Date(Date.UTC(g(1), g(2) - 1, g(3), g(4), g(5), g(6)));
}

export function parseRule(text: string): Rule | null {
  if (text.trim() === '') return null;
  const parts = new Map<string, string>();
  for (const kv of text.trim().replace(/^RRULE:/i, '').split(';')) {
    const [k, v] = kv.split('=');
    if (v != null) parts.set(k!.trim().toUpperCase(), v.trim().toUpperCase());
  }
  const freq = parts.get('FREQ') ?? 'DAILY';
  if (!['DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'].includes(freq)) return null;
  const numbers = (key: string) =>
    (parts.get(key) ?? '')
      .split(',')
      .filter((s) => /^[+-]?\d+$/.test(s))
      .map(Number);
  const count = numbers('COUNT')[0];
  const until = parseUntil(parts.get('UNTIL'));
  return {
    freq,
    interval: Math.max(1, numbers('INTERVAL')[0] ?? 1),
    ...(count != null ? { count } : {}),
    ...(until ? { until } : {}),
    days: (parts.get('BYDAY') ?? '').split(',').flatMap((s): [number, number][] => {
      const m = /^([+-]?\d+)?([A-Z]{2})$/.exec(s);
      return m && NAMES.includes(m[2]!) ? [[Number(m[1] ?? 0), NAMES.indexOf(m[2]!) + 1]] : [];
    }),
    monthDays: numbers('BYMONTHDAY'),
    months: numbers('BYMONTH'),
    positions: numbers('BYSETPOS'),
  };
}

const weekday = (d: Date) => ((d.getDay() + 6) % 7) + 1;

function inMonth(r: Rule, year: number, month: number, ownDay: number): Date[] {
  const size = new Date(year, month + 1, 0).getDate();
  let picked = Array.from({ length: size }, (_, i) => i + 1);
  if (!r.days.length && !r.monthDays.length) picked = picked.filter((d) => d === ownDay);
  if (r.monthDays.length) picked = picked.filter((d) => r.monthDays.includes(d) || r.monthDays.includes(d - size - 1));
  if (r.days.length) {
    picked = picked.filter((d) => {
      const wd = weekday(new Date(year, month, d));
      return r.days.some(
        ([n, day]) =>
          day === wd &&
          (n === 0 || n === Math.floor((d - 1) / 7) + 1 || n === -(Math.floor((size - d) / 7) + 1)),
      );
    });
  }
  const all = picked.map((d) => new Date(year, month, d));
  if (!r.positions.length) return all;
  return all.filter((_, i) => r.positions.includes(i + 1) || r.positions.includes(i - all.length));
}

function ruleStarts(r: Rule, start: Date, to: Date): Date[] {
  const out: Date[] = [];
  const day0 = dateOnly(start);
  const [y, mo, d] = [day0.getFullYear(), day0.getMonth(), day0.getDate()];
  let made = 0;
  for (let i = 0; i < 20_000; i++) {
    let period: Date;
    let batch: Date[];
    if (r.freq === 'WEEKLY') {
      period = new Date(y, mo, d - (weekday(day0) - 1) + 7 * r.interval * i);
      const week = r.days.length ? [...new Set(r.days.map((x) => x[1]))].sort((a, b) => a - b) : [weekday(day0)];
      batch = week.map((w) => addDays(period, w - 1));
    } else if (r.freq === 'MONTHLY') {
      period = new Date(y, mo + r.interval * i, 1);
      batch = inMonth(r, period.getFullYear(), period.getMonth(), d);
    } else if (r.freq === 'YEARLY') {
      period = new Date(y + r.interval * i, 0, 1);
      const months = r.months.length ? [...r.months].sort((a, b) => a - b) : [mo + 1];
      batch = months.flatMap((m) => inMonth(r, period.getFullYear(), m - 1, d));
    } else {
      period = new Date(y, mo, d + r.interval * i);
      batch = !r.days.length || r.days.some((x) => x[1] === weekday(period)) ? [period] : [];
    }
    if (period >= to || (r.until && period > r.until)) return out;
    for (const b of batch) {
      if (r.freq !== 'YEARLY' && r.months.length && !r.months.includes(b.getMonth() + 1)) continue;
      const s = new Date(b.getFullYear(), b.getMonth(), b.getDate(), start.getHours(), start.getMinutes());
      if (s < start) continue;
      if (s >= to || (r.until && s > r.until)) return out;
      if (r.count != null && made >= r.count) return out;
      made++;
      out.push(s);
    }
  }
  return out;
}

const pad = (n: number) => String(n).padStart(2, '0');

/** A start as Ember keeps it in an event's skips. */
export const skipKey = (d: Date) =>
  `${d.getFullYear()}${pad(d.getMonth() + 1)}${pad(d.getDate())}T${pad(d.getHours())}${pad(d.getMinutes())}`;

/** Starts of an event that shows between [from] and [to], following its repeat. */
export function occurrences(
  start: Date,
  end: Date,
  repeat: string,
  from: Date,
  to: Date,
  extra: { rule?: string; skips?: string } = {},
): Date[] {
  const length = end.getTime() - start.getTime();
  const shows = (s: Date) => s < to && (s.getTime() + length > from.getTime() || (length === 0 && s >= from));
  const rule = parseRule(extra.rule ?? '');
  if (repeat === 'none' || (repeat === 'custom' && !rule)) return shows(start) ? [start] : [];
  const skips = new Set((extra.skips ?? '').split(','));
  const keep = (s: Date) => shows(s) && !skips.has(skipKey(s));
  if (repeat === 'custom') return ruleStarts(rule!, start, to).filter(keep);
  const on = (n: number) =>
    new Date(start.getFullYear(), start.getMonth(), start.getDate() + n, start.getHours(), start.getMinutes());
  const nth = (n: number): Date | null => {
    switch (repeat) {
      case 'daily':
        return on(n);
      case 'weekly':
        return on(7 * n);
      case 'biweekly':
        return on(14 * n);
      case 'monthly':
        return addMonths(start, n);
      case 'yearly':
        return addMonths(start, 12 * n);
      default:
        return n === 0 ? start : null;
    }
  };
  const out: Date[] = [];
  for (let i = 0; i < 20_000; i++) {
    const s = nth(i);
    if (!s || s >= to) break;
    if (rule?.count != null && i >= rule.count) break;
    if (rule?.until && s > rule.until) break;
    if (keep(s)) out.push(s);
  }
  return out;
}

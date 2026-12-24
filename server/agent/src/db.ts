import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import Database from 'better-sqlite3';

/** Ember's SQLite file. Read-only: the app owns every write. */
export type Db = Database.Database;

export function openDb(path: string): Db {
  const db = new Database(path, { readonly: true, fileMustExist: true });
  db.pragma('busy_timeout = 4000');
  return db;
}

/**
 * Where Ember keeps its database, from EMBER_DB_PATH or the usual places on this
 * system, the same list `bin/ember_mcp.dart` uses. Null when nothing is found.
 */
export function resolveDbPath(explicit?: string): string | null {
  const given = explicit ?? process.env.EMBER_DB_PATH ?? '';
  if (given.trim() !== '') return existsSync(given.trim()) ? given.trim() : null;

  const home = process.env.HOME ?? process.env.USERPROFILE ?? homedir();
  const appData = process.env.APPDATA ?? '';
  const localAppData = process.env.LOCALAPPDATA ?? '';
  // The app keeps its database in Documents, which Windows may have moved into OneDrive.
  const candidates: string[] = [join(home, 'Documents', 'hub.sqlite')];
  for (const drive of [process.env.OneDrive, process.env.OneDriveConsumer, join(home, 'OneDrive')]) {
    if (drive) candidates.push(join(drive, 'Documents', 'hub.sqlite'));
  }

  if (process.platform === 'win32') {
    for (const base of [appData, localAppData]) {
      if (base === '') continue;
      candidates.push(
        join(base, 'com.example', 'hub', 'hub.sqlite'),
        join(base, 'com.example', 'hub', 'hub.db'),
        join(base, 'Ember', 'hub.sqlite'),
        join(base, 'hub', 'hub.sqlite'),
      );
    }
  } else if (process.platform === 'darwin') {
    candidates.push(
      join(home, 'Library', 'Application Support', 'com.example.hub', 'hub.sqlite'),
      join(home, 'Library', 'Application Support', 'hub', 'hub.sqlite'),
      join(home, 'Library', 'Containers', 'com.example.hub', 'Data', 'Library', 'Application Support', 'hub.sqlite'),
    );
  } else {
    candidates.push(
      join(home, '.local', 'share', 'com.example.hub', 'hub.sqlite'),
      join(home, '.local', 'share', 'hub', 'hub.sqlite'),
      join(home, '.local', 'share', 'ember', 'hub.sqlite'),
    );
  }

  return candidates.find((p) => existsSync(p)) ?? null;
}

/**
 * Drift keeps a DateTime as unix seconds in UTC; older files may hold ISO text.
 * Anything unreadable is null rather than a wrong date.
 */
export function toDate(v: unknown): Date | null {
  if (v == null) return null;
  if (typeof v === 'number') return Number.isFinite(v) ? new Date(v > 1e11 ? v : v * 1000) : null;
  if (typeof v === 'string') {
    const s = v.trim();
    if (s === '') return null;
    if (/^-?\d+$/.test(s)) {
      const n = Number(s);
      return new Date(n > 1e11 ? n : n * 1000);
    }
    const d = new Date(s);
    return Number.isNaN(d.getTime()) ? null : d;
  }
  return null;
}

const WEEKDAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const WEEKDAY_LONG = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const MONTHS_LONG = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

const pad = (n: number) => String(n).padStart(2, '0');

/** yyyy-mm-dd, in this computer's time zone, like the app's own dates. */
export function day(d: Date): string {
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}

/** "Tue 10 Nov, 14:00" */
export function dayTime(d: Date): string {
  return `${WEEKDAYS[(d.getDay() + 6) % 7]} ${d.getDate()} ${MONTHS[d.getMonth()]}, ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** "Tue 10 Nov" */
export function dayShort(d: Date): string {
  return `${WEEKDAYS[(d.getDay() + 6) % 7]} ${d.getDate()} ${MONTHS[d.getMonth()]}`;
}

/** "Tuesday 10 November 2026, 14:30" */
export function dayLong(d: Date): string {
  return `${WEEKDAY_LONG[(d.getDay() + 6) % 7]} ${d.getDate()} ${MONTHS_LONG[d.getMonth()]} ${d.getFullYear()}, ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

export function dateOnly(d: Date): Date {
  return new Date(d.getFullYear(), d.getMonth(), d.getDate());
}

export function addDays(d: Date, n: number): Date {
  const c = new Date(d);
  c.setDate(c.getDate() + n);
  return c;
}

export function startOfMonth(d: Date): Date {
  return new Date(d.getFullYear(), d.getMonth(), 1);
}

/** Money as the app writes it: cents in, "€12.34" out. */
export function money(cents: number, currency = 'EUR'): string {
  return new Intl.NumberFormat('en-IE', { style: 'currency', currency, maximumFractionDigits: 2 }).format(
    Math.round(cents) / 100,
  );
}

/** A day "yyyy-mm-dd" typed by the model, or null. */
export function parseDay(v: string | undefined | null): Date | null {
  if (!v) return null;
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(v.trim());
  if (!m) return null;
  const d = new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]));
  return Number.isNaN(d.getTime()) ? null : d;
}

import type { Db } from './db.ts';

/**
 * What the owner lets the AI read and change, per part of Ember. The app sends it with each question; see
 * lib/core/ai_access.dart, which has the same names.
 */
export type Level = 'off' | 'read' | 'change';
export type Access = Record<string, Level>;

const titles: Record<string, string> = {
  mail: 'Mail',
  money: 'Wallet',
  calendar: 'Calendar',
  tasks: 'Tasks and habits',
  notes: 'Notes',
  shopping: 'Shopping',
  spaces: 'Spaces',
  weather: 'Weather and place',
  clock: 'Alarms and timers',
  airpods: 'AirPods',
  apps: 'Your apps',
  connected: 'Connected apps',
};

/** The part each table belongs to. A table that is not here is closed. */
const tables: Record<string, string> = {
  calendars: 'calendar',
  events: 'calendar',
  todos: 'tasks',
  habits: 'tasks',
  habit_checks: 'tasks',
  entries: 'money',
  subscriptions: 'money',
  budgets: 'money',
  accounts: 'money',
  savings_goals: 'money',
  savings_moves: 'money',
  holdings: 'money',
  notes: 'notes',
  shopping_items: 'shopping',
  spaces: 'spaces',
  space_items: 'spaces',
  work_days: 'spaces',
  applications: 'spaces',
  made_apps: 'apps',
  made_data: 'apps',
};

/** The only settings the tools need. The table also holds chats, addresses and keys. */
const openSettings = ['money.ownTransfers', 'wallet.target'];

/** The part each read tool looks in. One that is not here looks in several, or in none of the owner's data. */
const readTools: Record<string, string> = {
  get_calendar: 'calendar',
  get_tasks: 'tasks',
  get_transactions: 'money',
  get_money_summary: 'money',
  get_recurring: 'money',
  get_accounts: 'money',
  get_savings: 'money',
  get_investments: 'money',
  search_notes: 'notes',
  get_habits: 'tasks',
  get_shopping_list: 'shopping',
  get_apps: 'apps',
  get_app_data: 'apps',
  get_spaces: 'spaces',
  get_work_log: 'spaces',
  get_applications: 'spaces',
};

const everywhere = new Set(['render', 'web_search', 'search_hub']);

const writeTools: Record<string, string> = {
  propose_expense: 'money',
  propose_income: 'money',
  propose_edit_entry: 'money',
  propose_delete_entry: 'money',
  propose_recurring: 'money',
  propose_edit_recurring: 'money',
  propose_savings_deposit: 'money',
  propose_purchase_goal: 'money',
  propose_budget_target: 'money',
  propose_note: 'notes',
  propose_edit_note: 'notes',
  propose_task: 'tasks',
  propose_edit_task: 'tasks',
  propose_complete_task: 'tasks',
  propose_delete_task: 'tasks',
  propose_habit_done: 'tasks',
  propose_event: 'calendar',
  propose_edit_event: 'calendar',
  propose_delete_event: 'calendar',
  propose_shopping: 'shopping',
  propose_work_hours: 'spaces',
  propose_space_date: 'spaces',
  propose_timer: 'clock',
  propose_alarm: 'clock',
  propose_app: 'apps',
  propose_edit_app: 'apps',
  propose_app_record: 'apps',
};

/** Reads what the app sent. Null when it sent nothing: an Ember from before the switches. Anything odd in it is off. */
export function parseAccess(v: unknown): Access | null {
  if (v === undefined) return null;
  const given = (v !== null && typeof v === 'object' ? v : {}) as Record<string, unknown>;
  return Object.fromEntries(
    Object.keys(titles).map((id) => {
      const l = Object.hasOwn(given, id) ? given[id] : 'off';
      return [id, l === 'read' || l === 'change' ? l : 'off'];
    }),
  );
}

const reads = (a: Access, area: string) => (a[area] ?? 'off') !== 'off';

/** The parts that are closed for reading, by name. */
export const closed = (a: Access): string[] =>
  Object.keys(titles)
    .filter((id) => !reads(a, id))
    .map((id) => `${titles[id]} (${id})`);

/**
 * Empties every table of a part that is closed, for this one connection: a temporary view of the same name goes before
 * the table. So a tool that forgets to ask, now or later, still finds nothing. The file itself is never touched.
 */
export function restrict(db: Db, access: Access): void {
  const all = db.prepare("SELECT name FROM main.sqlite_master WHERE type IN ('table', 'view')").all() as { name: string }[];
  for (const { name } of all) {
    if (name.startsWith('sqlite_')) continue;
    const area = Object.hasOwn(tables, name) ? tables[name]! : null;
    if (area != null && reads(access, area)) continue;
    const quoted = `"${name.replaceAll('"', '""')}"`;
    const rows = name === 'settings' ? `key IN (${openSettings.map((k) => `'${k}'`).join(', ')})` : '0';
    db.exec(`CREATE TEMP VIEW ${quoted} AS SELECT * FROM main.${quoted} WHERE ${rows}`);
  }
}

/** Only the tools for what is open. One this file does not know is left out. */
export function openTools<T extends Record<string, unknown>>(tools: T, access: Access): Partial<T> {
  return Object.fromEntries(
    Object.entries(tools).filter(([name]) => {
      if (everywhere.has(name)) return true;
      const read = readTools[name];
      if (read) return reads(access, read);
      const write = writeTools[name];
      return write != null && access[write] === 'change';
    }),
  ) as Partial<T>;
}

/** What the model is told about the switches; empty when nothing is closed. The same words as in the app. */
export function accessNote(access: Access): string {
  const off = Object.keys(titles).filter((id) => access[id] === 'off');
  const looking = Object.keys(titles).filter((id) => access[id] === 'read' && id !== 'weather');
  if (off.length === 0 && looking.length === 0) return '';
  const names = (l: string[]) => l.map((id) => `${titles[id]} (${id})`).join(', ');
  return (
    'The user chooses which parts of Ember you may use.' +
    (off.length ? ` Switched off for you: ${names(off)}. You get nothing from those.` : '') +
    (looking.length ? ` Only to read: ${names(looking)}. You cannot propose changes there.` : '') +
    ' When a request needs something you may not use, say plainly in one sentence that it is switched off for you, ' +
    'never guess and never say there is nothing, and end your answer with [switch: id], with the id from the ' +
    'brackets. The app turns that into a button. Do not write it for anything else.'
  );
}

import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import Database from 'better-sqlite3';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { emberTools, occurrences, type Block, type Proposal } from '../src/tools.ts';

/** Ember's tables, as drift makes them, with a few rows in them. */
const schema = `
CREATE TABLE calendars (id INTEGER PRIMARY KEY, name TEXT NOT NULL, color INTEGER, visible INTEGER NOT NULL DEFAULT 1, ics_url TEXT, synced_at INTEGER);
CREATE TABLE events (id INTEGER PRIMARY KEY, calendar_id INTEGER, title TEXT NOT NULL, location TEXT DEFAULT '', notes TEXT DEFAULT '', start INTEGER NOT NULL, end INTEGER NOT NULL, all_day INTEGER DEFAULT 0, repeat TEXT DEFAULT 'none', remind_minutes INTEGER, uid TEXT);
CREATE TABLE todos (id INTEGER PRIMARY KEY, title TEXT NOT NULL, details TEXT DEFAULT '', due INTEGER, done INTEGER DEFAULT 0, important INTEGER DEFAULT 0, remind_at INTEGER, created_at INTEGER, completed_at INTEGER, repeat TEXT DEFAULT 'none', space_id INTEGER, repeat_day INTEGER);
CREATE TABLE spaces (id INTEGER PRIMARY KEY, name TEXT NOT NULL, icon TEXT DEFAULT 'folder', color INTEGER, calendar_id INTEGER, position INTEGER DEFAULT 0);
CREATE TABLE space_items (id INTEGER PRIMARY KEY, space_id INTEGER, kind TEXT, title TEXT DEFAULT '', body TEXT DEFAULT '', url TEXT DEFAULT '', pinned INTEGER DEFAULT 0, created_at INTEGER, updated_at INTEGER);
CREATE TABLE entries (id INTEGER PRIMARY KEY, amount_cents INTEGER, kind TEXT, category TEXT, note TEXT DEFAULT '', account TEXT DEFAULT '', date INTEGER, subscription_id INTEGER, import_key TEXT, currency TEXT DEFAULT 'EUR', original_cents INTEGER, counterparty TEXT DEFAULT '', source TEXT DEFAULT 'manual', category_locked INTEGER DEFAULT 0);
CREATE TABLE subscriptions (id INTEGER PRIMARY KEY, name TEXT, amount_cents INTEGER, kind TEXT, category TEXT, account TEXT DEFAULT '', period_months INTEGER DEFAULT 1, next_date INTEGER, active INTEGER DEFAULT 1);
CREATE TABLE budgets (category TEXT PRIMARY KEY, monthly_cents INTEGER);
CREATE TABLE accounts (id INTEGER PRIMARY KEY, name TEXT, color INTEGER, balance_cents INTEGER DEFAULT 0, balance_at INTEGER, number TEXT DEFAULT '', position INTEGER DEFAULT 0, provider TEXT DEFAULT '', external_id TEXT, currency TEXT DEFAULT 'EUR', kind TEXT DEFAULT 'current', connection_id INTEGER, synced_at INTEGER);
CREATE TABLE savings_goals (id INTEGER PRIMARY KEY, name TEXT, target_cents INTEGER, deadline INTEGER, color INTEGER, archived INTEGER DEFAULT 0, created_at INTEGER, purpose TEXT DEFAULT 'savings', icon TEXT DEFAULT '', link TEXT DEFAULT '', note TEXT DEFAULT '', done_at INTEGER);
CREATE TABLE savings_moves (id INTEGER PRIMARY KEY, goal_id INTEGER, amount_cents INTEGER, date INTEGER, note TEXT DEFAULT '');
CREATE TABLE holdings (id INTEGER PRIMARY KEY, name TEXT, symbol TEXT DEFAULT '', kind TEXT DEFAULT 'etf', units REAL, invested_cents INTEGER, price REAL, price_at INTEGER, account TEXT DEFAULT '');
CREATE TABLE notes (id INTEGER PRIMARY KEY, title TEXT DEFAULT '', body TEXT DEFAULT '', pinned INTEGER DEFAULT 0, created_at INTEGER, updated_at INTEGER, color INTEGER DEFAULT 0);
CREATE TABLE habits (id INTEGER PRIMARY KEY, name TEXT, icon TEXT DEFAULT 'check', color INTEGER, days TEXT DEFAULT '1111111', remind_at TEXT DEFAULT '', archived INTEGER DEFAULT 0, position INTEGER DEFAULT 0, created_at INTEGER);
CREATE TABLE habit_checks (id INTEGER PRIMARY KEY, habit_id INTEGER, day TEXT);
CREATE TABLE shopping_items (id INTEGER PRIMARY KEY, name TEXT, quantity TEXT DEFAULT '', store TEXT DEFAULT '', category TEXT DEFAULT '', done INTEGER DEFAULT 0, created_at INTEGER);
CREATE TABLE work_days (day TEXT PRIMARY KEY, status TEXT, hours REAL, note TEXT DEFAULT '');
CREATE TABLE applications (id INTEGER PRIMARY KEY, company TEXT, role TEXT DEFAULT '', location TEXT DEFAULT '', url TEXT DEFAULT '', status TEXT DEFAULT 'wishlist', deadline INTEGER, remind_at INTEGER, applied_at INTEGER, notes TEXT DEFAULT '', favourite INTEGER DEFAULT 0, created_at INTEGER, updated_at INTEGER);
CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE made_apps (uid TEXT PRIMARY KEY, name TEXT, description TEXT DEFAULT '', html TEXT DEFAULT '', position INTEGER DEFAULT 0);
CREATE TABLE made_data (path TEXT PRIMARY KEY, app TEXT, key TEXT, value TEXT);
`;

const seconds = (y: number, m: number, d: number, h = 12, min = 0) =>
  Math.round(new Date(y, m - 1, d, h, min).getTime() / 1000);

let dir: string;
let db: Database.Database;
let proposals: Proposal[];
let blocks: Block[];
/** Both kinds of tool, whatever shape the framework's generics take. */
type AnyTool = { execute?: (input: never, context: never) => Promise<unknown> };
let tools: Record<string, AnyTool>;

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'ember-agent-'));
  const file = join(dir, 'hub.sqlite');
  db = new Database(file);
  db.exec(schema);

  const now = new Date();
  const today = seconds(now.getFullYear(), now.getMonth() + 1, now.getDate(), 0, 5);
  const tomorrow = today + 36_000;

  db.prepare('INSERT INTO calendars (id, name, color) VALUES (1, ?, 1)').run('Personal');
  db.prepare('INSERT INTO calendars (id, name, color, ics_url) VALUES (2, ?, 1, ?)').run('University', 'https://x/y.ics');
  db.prepare(
    'INSERT INTO events (id, calendar_id, title, start, end, all_day) VALUES (1, 1, ?, ?, ?, 0)',
  ).run('Dentist', today, today + 3600);
  db.prepare(
    'INSERT INTO events (id, calendar_id, title, start, end, all_day, repeat) VALUES (2, 2, ?, ?, ?, 0, ?)',
  ).run('Lecture', seconds(now.getFullYear(), 1, 10, 9), seconds(now.getFullYear(), 1, 10, 11), 'weekly');

  db.prepare('INSERT INTO spaces (id, name, color) VALUES (1, ?, 1)').run('University');
  db.prepare(
    'INSERT INTO todos (id, title, due, important, space_id) VALUES (1, ?, ?, 1, 1)',
  ).run('Statistics exam', seconds(now.getFullYear(), now.getMonth() + 1, Math.max(1, now.getDate() - 3)));
  db.prepare('INSERT INTO todos (id, title, done, completed_at) VALUES (2, ?, 1, ?)').run('Hand in essay', today);

  db.prepare(
    'INSERT INTO entries (id, amount_cents, kind, category, note, date) VALUES (1, 1250, ?, ?, ?, ?)',
  ).run('expense', 'Eating out', 'lunch', today);
  db.prepare(
    'INSERT INTO entries (id, amount_cents, kind, category, note, date) VALUES (2, 250000, ?, ?, ?, ?)',
  ).run('income', 'Salary', 'march', today);
  db.prepare(
    'INSERT INTO subscriptions (id, name, amount_cents, kind, category, period_months, next_date) VALUES (1, ?, 1399, ?, ?, 1, ?)',
  ).run('Netflix', 'subscription', 'Streaming', tomorrow);
  db.prepare('INSERT INTO budgets (category, monthly_cents) VALUES (?, 40000)').run('Eating out');
  db.prepare('INSERT INTO settings (key, value) VALUES (?, ?)').run('wallet.target', '120000');
  db.prepare('INSERT INTO accounts (id, name, color, balance_cents, balance_at) VALUES (1, ?, 1, 150000, ?)').run('Current', today);
  db.prepare('INSERT INTO savings_goals (id, name, target_cents, color) VALUES (1, ?, ?, 1)').run('Holiday', 100000);
  db.prepare('INSERT INTO savings_moves (goal_id, amount_cents, date) VALUES (1, ?, ?)').run(25000, today);
  db.prepare(
    'INSERT INTO holdings (id, name, kind, units, invested_cents, price) VALUES (1, ?, ?, 10, 50000, 60)',
  ).run('VWRL', 'etf');
  db.prepare('INSERT INTO notes (id, title, body, pinned, updated_at) VALUES (1, ?, ?, 1, ?)').run(
    'Landlord',
    'Call about the boiler',
    today,
  );
  db.prepare('INSERT INTO habits (id, name, color, days) VALUES (1, ?, 1, ?)').run('Gym', '1111100');
  db.prepare('INSERT INTO habit_checks (habit_id, day) VALUES (1, ?)').run(
    `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`,
  );
  db.prepare('INSERT INTO shopping_items (id, name, quantity) VALUES (1, ?, ?)').run('milk', '2');
  db.prepare('INSERT INTO work_days (day, status, hours) VALUES (?, ?, 8)').run(
    `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-01`,
    'work',
  );
  db.prepare('INSERT INTO applications (id, company, role, status) VALUES (1, ?, ?, ?)').run(
    'ASML',
    'Intern',
    'applied',
  );

  proposals = [];
  blocks = [];
  tools = emberTools(db, proposals, blocks, 'EUR') as unknown as Record<string, AnyTool>;
});

afterEach(() => {
  db.close();
  rmSync(dir, { recursive: true, force: true });
});

const run = async (name: string, args: Record<string, unknown> = {}) =>
  (await tools[name].execute?.(args as never, {} as never)) as Record<string, unknown>;

describe('reads', () => {
  it('finds the events between two days', async () => {
    const now = new Date();
    const d = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
    const out = await run('get_calendar', { from: d, to: d });
    const titles = (out.events as Record<string, unknown>[]).map((e) => e.title);
    expect(titles).toContain('Dentist');
    expect(out.calendars).toEqual(
      expect.arrayContaining([
        expect.objectContaining({ name: 'Personal' }),
        expect.objectContaining({ name: 'University', imported: true }),
      ]),
    );
  });

  it('marks an overdue open task and lists its space', async () => {
    const out = await run('get_tasks', {});
    const exam = (out.tasks as Record<string, unknown>[]).find((t) => t.title === 'Statistics exam');
    expect(exam).toMatchObject({ overdue: true, important: true, space: 'University' });
    expect((out.tasks as Record<string, unknown>[]).map((t) => t.title)).not.toContain('Hand in essay');
  });

  it('adds up the month and lists budgets and what is still to come', async () => {
    const out = await run('get_money_summary', {});
    expect(out.income).toBe('€2,500.00');
    expect(out.spent).toBe('€12.50');
    expect(out.monthlySpendingTarget).toBe('€1,200.00');
    expect(out.byCategory).toEqual({ 'Eating out': '€12.50' });
    expect((out.budgets as Record<string, unknown>[])[0]).toMatchObject({ category: 'Eating out' });
  });

  it('lists recurring payments with their monthly cost', async () => {
    const out = await run('get_recurring', {});
    expect(out.monthlyOut).toBe('€13.99');
    expect((out.items as Record<string, unknown>[])[0]).toMatchObject({ name: 'Netflix', every: 'month' });
  });

  it('reads accounts, savings, investments, notes, habits, shopping and spaces', async () => {
    expect((await run('get_accounts', {})).total).toBe('€1,500.00');
    const savings = await run('get_savings', {});
    expect((savings.goals as Record<string, unknown>[])[0]).toMatchObject({ saved: '€250.00', percent: 25 });
    expect((await run('get_investments', {})).worth).toBe('€600.00');
    expect((await run('search_notes', { query: 'boiler' })).count).toBe(1);
    expect(((await run('get_habits', {})).habits as Record<string, unknown>[])[0]).toMatchObject({ doneToday: true });
    expect((await run('get_shopping_list', {})).count).toBe(1);
    expect((await run('get_spaces', {})).spaces).toEqual([
      expect.objectContaining({ name: 'University', openTasks: 1 }),
    ]);
    expect((await run('get_work_log', { from: '2000-01-01', to: '2999-01-01' })).hours).toBe(8);
    expect((await run('get_applications', {})).count).toBe(1);
  });

  it('finds a word across the app', async () => {
    const out = await run('search_hub', { query: 'statistics' });
    expect(out.hits).toEqual([expect.objectContaining({ where: 'task', what: 'Statistics exam' })]);
  });
});

describe('proposals', () => {
  it('collects a card instead of writing anything', async () => {
    const out = await run('propose_expense', { amount: 7.5, category: 'Groceries' });
    expect(out.proposed).toBe(true);
    expect(proposals).toEqual([
      expect.objectContaining({ type: 'expense', amount: 7.5, category: 'Groceries' }),
    ]);
    const rows = db.prepare('SELECT COUNT(*) AS n FROM entries').get() as { n: number };
    expect(rows.n).toBe(2);
  });

  it('refuses to edit a task that is not there', async () => {
    const out = await run('propose_edit_task', { id: 99, title: 'x' });
    expect(out.proposed).toBe(false);
    expect(proposals).toEqual([]);
  });

  it('turns "remind me" into a timer, a reminder or an alarm, never an event', async () => {
    expect((await run('propose_timer', { minutes: 2, label: 'Check the weather' })).proposed).toBe(true);
    expect((await run('propose_task', { title: 'Call mum', remind: '2026-12-10T17:00' })).proposed).toBe(true);
    expect((await run('propose_alarm', { time: '07:00', days: 'weekdays' })).proposed).toBe(true);
    expect((await run('propose_timer', {})).proposed).toBe(false);
    expect(proposals).toEqual([
      { type: 'timer', minutes: 2, label: 'Check the weather' },
      { type: 'task', title: 'Call mum', remind: '2026-12-10T17:00' },
      { type: 'alarm', time: '07:00', days: 'weekdays' },
    ]);
  });

  it('proposes ticking off a real task', async () => {
    const out = await run('propose_complete_task', { id: 1 });
    expect(out.proposed).toBe(true);
    expect(proposals[0]).toMatchObject({ type: 'complete', id: 1 });
  });
});

describe('layouts', () => {
  it('collects an agenda the app can draw', async () => {
    const out = await run('render', {
      kind: 'agenda',
      title: 'This week',
      days: [{ date: 'Wed 9 Dec', items: [{ time: '08:45', title: 'Lecture', place: 'Auditorium 4' }] }],
    });
    expect(out.shown).toBe(true);
    expect(blocks).toEqual([
      expect.objectContaining({ kind: 'agenda', title: 'This week' }),
    ]);
  });

  it('refuses a block with nothing in it', async () => {
    const out = await run('render', { kind: 'rows', title: 'Nothing' });
    expect(out.shown).toBe(false);
    expect(blocks).toEqual([]);
  });
});

describe('web search', () => {
  const real = globalThis.fetch;
  afterEach(() => {
    globalThis.fetch = real;
    delete process.env.TINYFISH_API_KEY;
    delete process.env.CONTEXT_DEV_API_KEY;
  });

  it('uses TinyFish when its key is set', async () => {
    process.env.TINYFISH_API_KEY = 'tf-key';
    let seen: URL | null = null;
    globalThis.fetch = (async (url: URL, init: RequestInit) => {
      seen = url;
      expect((init.headers as Record<string, string>)['X-API-Key']).toBe('tf-key');
      return {
        ok: true,
        status: 200,
        json: async () => ({ results: [{ title: 'Bike <b>shop</b>', url: 'https://example.org/a', snippet: 'Open <b>9-18</b>' }] }),
      };
    }) as unknown as typeof fetch;
    const out = await run('web_search', { query: 'bike shop' });
    expect(seen!.hostname).toBe('api.search.tinyfish.ai');
    expect(out.via).toBe('TinyFish');
    expect((out.results as Record<string, unknown>[])[0]).toMatchObject({
      title: 'Bike shop',
      snippet: 'Open 9-18',
    });
  });

  it('falls back to Context.dev, keyless, for anyone with no key at all', async () => {
    let body: Record<string, unknown> | null = null;
    let headers: Record<string, string> = {};
    globalThis.fetch = (async (_url: string, init: RequestInit) => {
      body = JSON.parse(String(init.body));
      headers = init.headers as Record<string, string>;
      return {
        ok: true,
        status: 200,
        json: async () => ({ results: [{ title: 'Stratum bikes', url: 'https://example.org/b', description: 'Opens 9:00' }] }),
      };
    }) as unknown as typeof fetch;
    const out = await run('web_search', { query: 'bike shop Stratum', count: 3 });
    expect(body).toEqual({ query: 'bike shop Stratum', numResults: 3 });
    expect(headers.authorization).toBeUndefined();
    expect(out.via).toBe('Context.dev (no key)');
    expect((out.results as Record<string, unknown>[])[0]).toMatchObject({ snippet: 'Opens 9:00' });
  });

  it('says what failed rather than inventing results', async () => {
    globalThis.fetch = (async () => ({ ok: false, status: 503, json: async () => ({}) })) as unknown as typeof fetch;
    const out = await run('web_search', { query: 'anything' });
    expect(String(out.error)).toContain('503');
  });
});

describe('apps Ember made', () => {
  it('reads their lists and proposes only what fits', async () => {
    db.prepare("INSERT INTO made_apps VALUES ('u1', 'Gym log', 'Sets', '<p>', 0)").run();
    const add = db.prepare('INSERT INTO made_data VALUES (?, ?, ?, ?)');
    add.run('d:u1/sets/a', 'u1', 'sets/a', '{"id":"a","createdAt":1,"name":"Squat","kg":60}');
    add.run('d:u1/goal', 'u1', 'goal', '5');
    expect(await run('get_apps')).toEqual({
      apps: [{ id: 'u1', name: 'Gym log', about: 'Sets', lists: { sets: { records: 1, example: { name: 'Squat', kg: 60 } } } }],
    });
    expect((await run('get_app_data', { app: 'gym', list: 'sets' })).total).toBe(1);
    expect((await run('propose_edit_app', { app: 'Recipes', change: 'Blue' })).proposed).toBe(false);
    expect((await run('propose_app_record', { app: 'Gym log', list: 'sets', values: { kg: 5 } })).proposed).toBe(false);
    await run('propose_app', { name: 'Trips', what: 'A packing list' });
    await run('propose_app_record', { app: 'Gym log', list: 'sets', values: { name: 'Bench', kg: 50 } });
    expect(proposals).toEqual([
      { type: 'app', name: 'Trips', what: 'A packing list' },
      { type: 'app_record', app: 'u1', target: 'Gym log', list: 'sets', values: { name: 'Bench', kg: 50 } },
    ]);
  });

  it('is empty on a database from before they existed', async () => {
    db.exec('DROP TABLE made_apps');
    expect(await run('get_apps')).toEqual({ apps: [] });
  });
});

describe('repeats', () => {
  it('walks a weekly event through the range', () => {
    const start = new Date(2026, 0, 5, 9);
    const end = new Date(2026, 0, 5, 11);
    const from = new Date(2026, 0, 19);
    const to = new Date(2026, 1, 2);
    expect(occurrences(start, end, 'weekly', from, to).map((d) => d.getDate())).toEqual([19, 26]);
  });

  it('leaves an event that does not meet the range out', () => {
    const start = new Date(2026, 0, 5, 9);
    const end = new Date(2026, 0, 5, 11);
    expect(occurrences(start, end, 'none', new Date(2026, 0, 10), new Date(2026, 0, 20))).toEqual([]);
  });
});

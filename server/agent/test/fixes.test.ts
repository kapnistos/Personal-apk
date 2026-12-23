import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import Database from 'better-sqlite3';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { setup } from '../src/agent.ts';
import { addDays, dateOnly, day, startOfMonth } from '../src/db.ts';
import { occurrences } from '../src/repeat.ts';
import { emberTools, type Proposal } from '../src/tools.ts';
import { Turns } from '../src/turns.ts';

// The tables from the other test, with the columns the sync adds.
const schema =
  /const schema = `([^`]+)`/.exec(readFileSync(new URL('./tools.test.ts', import.meta.url), 'utf8'))![1]! +
  ['todos', 'events', 'notes', 'entries', 'subscriptions', 'habits']
    .map((t) => `ALTER TABLE ${t} ADD COLUMN gid TEXT;`)
    .join('\n') +
  'ALTER TABLE events ADD COLUMN rule TEXT; ALTER TABLE events ADD COLUMN skips TEXT;' +
  'ALTER TABLE entries ADD COLUMN transfer_mark TEXT;';

const secs = (d: Date) => Math.round(d.getTime() / 1000);
const now = new Date();
const today = dateOnly(now);

let dir: string;
let db: Database.Database;
let proposals: Proposal[];

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'ember-agent-'));
  db = new Database(join(dir, 'hub.sqlite'));
  db.exec(schema);
  proposals = [];
});
afterEach(() => {
  db.close();
  rmSync(dir, { recursive: true, force: true });
});

type Row = Record<string, unknown>;
const toolbox = (opts = {}) =>
  emberTools(db, proposals, [], 'EUR', opts) as unknown as Record<string, { execute: (a: unknown, c: unknown) => Promise<Row> }>;
let tools: ReturnType<typeof toolbox>;
beforeEach(() => (tools = toolbox()));
const run = (name: string, args: Row = {}) => tools[name]!.execute(args, {});

const entry = (cents: number, kind: string, date: Date, more: Row = {}) => {
  const row: Row = { amount_cents: cents, kind, category: 'Other', date: secs(date), ...more };
  const keys = Object.keys(row);
  return Number(
    db.prepare(`INSERT INTO entries (${keys.join(',')}) VALUES (${keys.map(() => '?').join(',')})`).run(...(Object.values(row) as never[]))
      .lastInsertRowid,
  );
};

describe('cards name their row for every device', () => {
  beforeEach(() => {
    db.prepare("INSERT INTO todos (id, title, gid) VALUES (5, 'Call Alex', 'g-task')").run();
  });

  it('carries the gid', async () => {
    await run('propose_delete_task', { id: 5 });
    expect(proposals).toEqual([{ type: 'delete_task', id: 5, gid: 'g-task' }]);
  });

  it('refuses for an app that does not read gids', async () => {
    tools = toolbox({ gids: false });
    const out = await run('propose_delete_task', { id: 5 });
    expect(out.proposed).toBe(false);
    expect(out.error).toContain('update Ember');
    expect(proposals).toEqual([]);
    await run('propose_task', { title: 'New one' });
    expect(proposals).toHaveLength(1);
  });

  it('corrects and deletes wallet entries, but not the bank\'s', async () => {
    const mine = entry(1500, 'expense', now, { gid: 'g-1' });
    const bank = entry(900, 'expense', now, { gid: 'g-2', source: 'enablebanking' });
    expect(((await run('get_transactions')).entries as Row[]).map((e) => e.id)).toContain(mine);
    await run('propose_edit_entry', { id: mine, amount: 12 });
    await run('propose_delete_entry', { id: mine });
    expect((await run('propose_delete_entry', { id: bank })).error).toContain('bank');
    expect(proposals).toEqual([
      { type: 'edit_entry', id: mine, gid: 'g-1', amount: 12 },
      { type: 'delete_entry', id: mine, gid: 'g-1' },
    ]);
  });
});

describe('modes', () => {
  const opts = { currency: 'EUR', now, gids: true };
  it('plain has no tools and only its own instructions', () => {
    expect(setup(db, 'plain', [], [], { ...opts, system: 'Only words.' })).toEqual({ instructions: 'Only words.' });
  });
  it('chat reads but cannot propose', () => {
    const names = Object.keys(setup(db, 'chat', [], [], opts).tools!);
    expect(names).toContain('get_tasks');
    expect(names.filter((n) => n.startsWith('propose_'))).toEqual([]);
  });
});

describe('notes', () => {
  it('replaces only a note that was read in full, line breaks and all', async () => {
    const body = `one\n\n${'x'.repeat(2000)}`;
    db.prepare("INSERT INTO notes (id, title, body, gid) VALUES (1, 'Long', ?, 'n1')").run(body);
    expect(((await run('search_notes')).notes as Row[])[0]).toMatchObject({ cut: true });
    expect((await run('propose_edit_note', { id: 1, body: 'new' })).proposed).toBe(false);
    expect(((await run('search_notes', { id: 1 })).notes as Row[])[0]!.body).toBe(body);
    expect((await run('propose_edit_note', { id: 1, body: 'new' })).proposed).toBe(true);
    expect(proposals[0]!.seen).toMatch(/^[0-9a-f]{16}$/);
  });
});

describe('calendar', () => {
  const at = (y: number, m: number, d: number, h = 9) => new Date(y, m - 1, d, h);
  const days = (l: Date[]) => l.map(day);

  it('follows biweekly, rules, their end and the dates taken out', () => {
    const s = at(2026, 1, 5);
    const e = at(2026, 1, 5, 10);
    const all = [at(2026, 1, 1, 0), at(2026, 3, 1, 0)] as const;
    expect(days(occurrences(s, e, 'biweekly', ...all))).toEqual(['2026-01-05', '2026-01-19', '2026-02-02', '2026-02-16']);
    expect(days(occurrences(s, e, 'weekly', ...all, { rule: 'COUNT=3', skips: '20260112T0900' }))).toEqual([
      '2026-01-05',
      '2026-01-19',
    ]);
    expect(
      days(occurrences(s, e, 'custom', ...all, { rule: 'FREQ=WEEKLY;BYDAY=MO,TH;UNTIL=20260115' })),
    ).toEqual(['2026-01-05', '2026-01-08', '2026-01-12', '2026-01-15']);
    expect(days(occurrences(s, e, 'custom', ...all, { rule: 'FREQ=MONTHLY;BYDAY=-1FR' }))).toEqual(['2026-01-30', '2026-02-27']);
    // The 31st stays the 31st after a short month.
    expect(days(occurrences(at(2026, 1, 31), at(2026, 1, 31, 10), 'monthly', at(2026, 1, 1), at(2026, 4, 1)))).toEqual([
      '2026-01-31',
      '2026-02-28',
      '2026-03-31',
    ]);
  });

  it('asks which dates of a series are meant', async () => {
    const start = new Date(today.getFullYear(), today.getMonth(), today.getDate(), 9);
    db.prepare("INSERT INTO events (id, calendar_id, title, start, end, repeat, gid) VALUES (1, 1, 'Gym', ?, ?, 'weekly', 'e1')").run(
      secs(start),
      secs(start) + 3600,
    );
    expect((await run('propose_delete_event', { id: 1 })).error).toContain('repeats');
    expect((await run('propose_delete_event', { id: 1, which: 'one', occurrence: day(addDays(today, 1)) })).proposed).toBe(false);
    expect((await run('propose_delete_event', { id: 1, which: 'one', occurrence: day(addDays(today, 7)) })).proposed).toBe(true);
  });

  it('finds the next event of a long series, not only old ones', async () => {
    const start = addDays(today, -800);
    db.prepare("INSERT INTO events (id, calendar_id, title, start, end, repeat) VALUES (1, 1, 'Standup', ?, ?, 'daily')").run(
      secs(start),
      secs(start) + 3600,
    );
    const hits = (await run('search_hub', { query: 'standup' })).hits as Row[];
    expect(hits).toHaveLength(20);
    expect(hits[0]!.what).toContain(` ${today.getDate()} `);
  });
});

describe('money', () => {
  it('compares with one month, and closes a past month at its end', async () => {
    const month = startOfMonth(now);
    const back = (n: number) => new Date(month.getFullYear(), month.getMonth() - n, 10);
    entry(1000, 'expense', back(1));
    entry(2000, 'expense', back(2));
    entry(4000, 'expense', back(3));
    const cur = await run('get_money_summary');
    expect(cur.monthBefore).toMatchObject({ spent: '€10.00' });
    const past = await run('get_money_summary', { month: day(back(2)) });
    expect(past.spent).toBe('€20.00');
    expect(past.monthBefore).toMatchObject({ spent: '€40.00' });
  });

  it('leaves out money between own accounts', async () => {
    entry(5000, 'expense', now, { account: 'Bank A' });
    entry(5000, 'income', now, { account: 'Bank B' });
    entry(700, 'expense', now, { transfer_mark: 'own' });
    entry(300, 'transfer', now);
    entry(1200, 'expense', now, { account: 'Bank A' });
    const out = await run('get_transactions');
    expect(out).toMatchObject({ income: '€0.00', spent: '€12.00', betweenOwnAccounts: '€60.00' });
  });

  it('moves a balance by what came after it was set', async () => {
    db.prepare("INSERT INTO accounts (name, balance_cents, balance_at) VALUES ('Bank A', 10000, ?)").run(secs(addDays(today, -2)));
    db.prepare("INSERT INTO accounts (name, balance_cents) VALUES ('Bank B', 0)").run();
    entry(2500, 'expense', addDays(today, -1), { account: 'Bank A' });
    entry(900, 'expense', addDays(today, -5), { account: 'Bank A' });
    const out = await run('get_accounts');
    expect((out.accounts as Row[]).map((a) => a.balance)).toEqual(['€75.00', 'not set']);
    expect(out.total).toBe('€75.00');
  });

  it('counts the last day of a range of tasks', async () => {
    db.prepare("INSERT INTO todos (title, due) VALUES ('Essay', ?)").run(secs(new Date(today.getTime() + 3600_000)));
    expect((await run('get_tasks', { from: day(today), to: day(today) })).count).toBe(1);
  });
});

describe('turns', () => {
  it('stops a question by its name and lets the next one in', async () => {
    const turns = new Turns(500);
    const first = turns.take('a', (signal) => new Promise((_, no) => signal.addEventListener('abort', () => no(new Error('Stopped.')))));
    const failed = expect(first).rejects.toThrow('Stopped.');
    const next = turns.take('b', async () => 'answer');
    turns.stop('something else');
    turns.stop('a');
    await failed;
    expect(await next).toBe('answer');
  });
  it('says when it is still busy', async () => {
    const turns = new Turns(10);
    void turns.take('a', () => new Promise(() => {}));
    expect(await turns.take('b', async () => 1)).toBeNull();
  });
});

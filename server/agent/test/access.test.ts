// What the owner switched off never reaches the model, whichever tool it calls.
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import Database from 'better-sqlite3';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { parseAccess, restrict, type Access } from '../src/access.ts';
import { setup } from '../src/agent.ts';
import { openDb } from '../src/db.ts';
import { emberTools } from '../src/tools.ts';

const schema = `
CREATE TABLE mailbox_accounts (id INTEGER PRIMARY KEY, name TEXT);
CREATE TABLE deleted_items (id INTEGER PRIMARY KEY, label TEXT);
CREATE TABLE cities (id INTEGER PRIMARY KEY, name TEXT);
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

/** One word per part of Ember, put in every text column of its tables. */
const marks: Record<string, string> = {
  calendar: 'zqcalendar',
  tasks: 'zqtasks',
  money: 'zqmoney',
  notes: 'zqnotes',
  shopping: 'zqshopping',
  spaces: 'zqspaces',
  apps: 'zqapps',
};
const everyArea = [...Object.keys(marks), 'mail', 'weather', 'clock', 'airpods', 'connected'];

let dir: string;
let file: string;

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'ember-access-'));
  file = join(dir, 'hub.sqlite');
  const db = new Database(file);
  db.exec(schema);
  const now = Math.round(Date.now() / 1000);
  const d = new Date();
  const day = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
  const m = marks;
  db.exec(`
    INSERT INTO calendars (id, name) VALUES (1, 'x ${m.calendar}');
    INSERT INTO events (id, calendar_id, title, location, notes, start, end) VALUES (1, 1, 'findme ${m.calendar}', '${m.calendar}', '${m.calendar}', ${now}, ${now + 3600});
    INSERT INTO spaces (id, name, calendar_id) VALUES (1, 'x ${m.spaces}', 1);
    INSERT INTO space_items (id, space_id, kind, title, body) VALUES (1, 1, 'note', 'findme ${m.spaces}', '${m.spaces}');
    INSERT INTO work_days (day, status, hours, note) VALUES ('${day}', 'work', 8, '${m.spaces}');
    INSERT INTO applications (id, company, role, notes) VALUES (1, '${m.spaces}', '${m.spaces}', '${m.spaces}');
    INSERT INTO todos (id, title, details, space_id) VALUES (1, 'findme ${m.tasks}', '${m.tasks}', 1);
    INSERT INTO habits (id, name) VALUES (1, '${m.tasks}');
    INSERT INTO entries (id, amount_cents, kind, category, note, account, date) VALUES (1, 100, 'expense', '${m.money}', 'findme ${m.money}', '${m.money}', ${now - 5});
    INSERT INTO subscriptions (id, name, amount_cents, kind, category, next_date) VALUES (1, '${m.money}', 100, 'subscription', '${m.money}', ${now + 60});
    INSERT INTO budgets (category, monthly_cents) VALUES ('${m.money}', 100);
    INSERT INTO accounts (id, name) VALUES (1, '${m.money}');
    INSERT INTO savings_goals (id, name, target_cents, archived) VALUES (1, '${m.money}', 100, 0);
    INSERT INTO holdings (id, name, units, price) VALUES (1, '${m.money}', 1, 1);
    INSERT INTO notes (id, title, body, updated_at) VALUES (1, 'findme ${m.notes}', '${m.notes}', ${now});
    INSERT INTO shopping_items (id, name, store) VALUES (1, 'findme ${m.shopping}', '${m.shopping}');
    INSERT INTO made_apps (uid, name, description, html) VALUES ('u1', '${m.apps}', '${m.apps}', 'x');
    INSERT INTO made_data (path, app, key, value) VALUES ('u1/sets/a', 'u1', 'sets/a', '{"what":"${m.apps}"}');
    INSERT INTO settings (key, value) VALUES ('ai.chat.1', 'zqsettings'), ('syncToken', 'zqsettings');
  `);
  db.close();
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

const levels = (off: string[], rest: 'read' | 'change' = 'change'): Access =>
  parseAccess(Object.fromEntries(everyArea.map((a) => [a, off.includes(a) ? 'off' : rest])))!;

type AnyTool = { description?: string; execute?: (i: never, c: never) => Promise<unknown> };

/** Everything the model could get: its instructions, the tools and what each of them answers. */
async function all(access: Access, everyTool = false): Promise<string> {
  const db = openDb(file);
  restrict(db, access);
  const s = setup(db, 'agent', [], [], { currency: 'EUR', now: new Date(), gids: true, access });
  const tools = (everyTool ? emberTools(db, [], [], 'EUR', { gids: true, access }) : s.tools) as Record<string, AnyTool>;
  let out = s.instructions;
  for (const [name, tool] of Object.entries(tools)) {
    if (name === 'web_search') continue;
    out += name + (tool.description ?? '');
    const args = { query: 'findme', app: 'u1', list: 'sets', id: 1, name: 'zq', kind: 'rows', title: 't', change: 'x', values: {}, which: 'all' };
    const usual = name.startsWith('get_') && name !== 'get_app_data' ? {} : args;
    try {
      out += JSON.stringify(await tool.execute?.(usual as never, {} as never));
    } catch (e) {
      out += String(e);
    }
  }
  db.close();
  return out;
}

describe('switches', () => {
  it('with everything on every mark can be read, so the tests below mean something', async () => {
    const text = await all(levels([]));
    for (const mark of Object.values(marks)) expect(text, mark).toContain(mark);
  });

  for (const [area, mark] of Object.entries(marks)) {
    it(`${area} off: nothing of it comes out, not even through a tool that was not offered`, async () => {
      for (const everyTool of [false, true]) {
        const text = await all(levels([area]), everyTool);
        expect(text).not.toContain(mark);
        for (const [other, m] of Object.entries(marks)) if (other !== area) expect(text, other).toContain(m);
      }
    });
  }

  it('chats, keys and tables this service does not know never come out', async () => {
    const db = openDb(file);
    restrict(db, levels([]));
    expect(JSON.stringify(db.prepare('SELECT * FROM settings').all())).not.toContain('zqsettings');
    expect(db.prepare('SELECT count(*) AS n FROM mailbox_accounts').get()).toEqual({ n: 0 });
    db.close();
    // Only for that one connection: the file is as it was.
    const after = openDb(file);
    expect(after.prepare('SELECT count(*) AS n FROM settings').get()).toEqual({ n: 2 });
    after.close();
  });

  it('read only offers no changes, and everything off no reading', () => {
    const db = openDb(file);
    const names = (a: Access) => Object.keys(setup(db, 'agent', [], [], { currency: 'EUR', now: new Date(), access: a }).tools!);
    expect(names(levels([], 'read')).filter((n) => n.startsWith('propose_'))).toEqual([]);
    expect(names(levels([], 'read'))).toContain('get_tasks');
    expect(names(levels(everyArea)).sort()).toEqual(['render', 'search_hub', 'web_search']);
    // Every tool has a part: a new one that nobody sorted would be missing here.
    expect(names(levels([])).sort()).toEqual(Object.keys(emberTools(db, [], [])).sort());
    db.close();
  });

  it('anything odd counts as off, and only an old Ember sends nothing', () => {
    expect(parseAccess(undefined)).toBeNull();
    expect(new Set(Object.values(parseAccess(null)!))).toEqual(new Set(['off']));
    expect(parseAccess({ money: 'yes', notes: 'read' })).toMatchObject({ money: 'off', notes: 'read', tasks: 'off' });
  });

  it('mail comes along only when it is on', () => {
    const db = openDb(file);
    const text = (a: Access) =>
      setup(db, 'chat', [], [], { currency: 'EUR', now: new Date(), access: a, mail: 'zqmail' }).instructions;
    expect(text(levels([]))).toContain('zqmail');
    expect(text(levels(['mail']))).not.toContain('zqmail');
    db.close();
  });
});

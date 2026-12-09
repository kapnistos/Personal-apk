/**
 * A demo database, so the agent can be tried without your own data.
 *
 *   node scripts/mock-db.mjs /tmp/hub.sqlite
 *
 * It writes the tables Ember's agent reads, with a believable week in them: classes,
 * a trip, deadlines, money, bills, a savings goal, habits, a shopping list and work
 * days. Dates are counted from today, so the week is always current.
 */
import Database from 'better-sqlite3';

const file = process.argv[2];
if (!file) {
  console.error('Give a path for the database, e.g. node scripts/mock-db.mjs ./mock.sqlite');
  process.exit(2);
}

const db = new Database(file);
db.pragma('journal_mode = WAL');

const now = new Date();
const day = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const at = (d, h, m = 0) => Math.round(new Date(d.getFullYear(), d.getMonth(), d.getDate(), h, m).getTime() / 1000);
const shift = (n) => {
  const d = new Date(now);
  d.setDate(d.getDate() + n);
  return d;
};
const today = day(now);
const monthStart = new Date(now.getFullYear(), now.getMonth(), 1);

db.exec(`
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
`);

const ins = (sql, ...args) => db.prepare(sql).run(...args);

// Calendars and the week
ins("INSERT INTO calendars (id, name, color) VALUES (1, 'Personal', 1)");
ins("INSERT INTO calendars (id, name, color) VALUES (2, 'Study', 4)");
ins("INSERT INTO calendars (id, name, color) VALUES (3, 'Work', 2)");
ins("INSERT INTO calendars (id, name, color, ics_url) VALUES (4, 'TU/e timetable', 6, 'https://example.org/tue.ics')");

ins("INSERT INTO events (calendar_id, title, location, start, end) VALUES (2, 'Software design lecture', 'Auditorium 4', ?, ?)",
  at(shift(0), 8, 45), at(shift(0), 10, 30));
ins("INSERT INTO events (calendar_id, title, start, end) VALUES (2, 'Statistics tutorial', ?, ?)", at(shift(0), 13, 30), at(shift(0), 15, 15));
ins("INSERT INTO events (calendar_id, title, location, start, end) VALUES (1, 'Dentist', 'Stratum', ?, ?)", at(shift(1), 11), at(shift(1), 11, 30));
ins("INSERT INTO events (calendar_id, title, start, end, repeat) VALUES (3, 'Shift at the lab', ?, ?, 'weekly')", at(shift(2), 17), at(shift(2), 21));
ins("INSERT INTO events (calendar_id, title, start, end, all_day) VALUES (1, 'Weekend in Antwerp', ?, ?, 1)", at(shift(5), 0), at(shift(7), 0));
ins("INSERT INTO events (calendar_id, title, start, end, notes) VALUES (1, 'Flight to Athens', ?, ?, 'Gate closes 20 minutes before.')", at(shift(12), 6, 30), at(shift(12), 11));

// Spaces
ins("INSERT INTO spaces (id, name, color) VALUES (1, 'University', 4)");
ins("INSERT INTO spaces (id, name, color) VALUES (2, 'Job', 2)");
ins("INSERT INTO space_items (space_id, kind, title, body, url, pinned) VALUES (1, 'note', 'Exam dates', 'Statistics 22 Jan, Signals 27 Jan.', '', 1)");
ins("INSERT INTO space_items (space_id, kind, title, url) VALUES (2, 'link', 'Roster', 'https://example.org/roster')");

// Tasks
ins("INSERT INTO todos (title, details, due, important, space_id) VALUES ('Statistics exam prep', 'Chapters 5-7', ?, 1, 1)", at(shift(4), 9));
ins("INSERT INTO todos (title, due, important) VALUES ('Pay the energy bill', ?, 0)", at(shift(2), 9));
ins("INSERT INTO todos (title, due) VALUES ('Hand in software design report', ?)", at(shift(6), 9));
ins("INSERT INTO todos (title, due, repeat) VALUES ('Water the plants', ?, 'weekly')", at(shift(1), 9));
ins("INSERT INTO todos (title, done, completed_at) VALUES ('Renew gym membership', 1, ?)", at(shift(-2), 18));

// Money this month
ins("INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (120000, 'income', 'Salary', 'Assistant salary', 'Current', ?)", at(monthStart, 9));
ins("INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (85000, 'expense', 'Housing', 'Rent', 'Current', ?)", at(monthStart, 9));
ins("INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (4380, 'expense', 'Groceries', 'Albert Heijn', 'Current', ?)", at(shift(-4), 18));
ins("INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (1890, 'expense', 'Eating out', 'Lunch on campus', 'Current', ?)", at(shift(-2), 12));
ins("INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (2650, 'expense', 'Eating out', 'Dinner with Sofia', 'Current', ?)", at(shift(-1), 20));
ins("INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (1540, 'expense', 'Transport', 'Train to Eindhoven', 'Current', ?)", at(shift(-3), 8));
ins("INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (8999, 'expense', 'Shopping', 'Winter coat', 'Current', ?)", at(shift(-6), 15));
ins("INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (1399, 'subscription', 'Streaming', 'Netflix', 'Current', ?)", at(shift(-5), 9));

ins("INSERT INTO budgets (category, monthly_cents) VALUES ('Groceries', 35000)");
ins("INSERT INTO budgets (category, monthly_cents) VALUES ('Eating out', 12000)");
ins("INSERT INTO settings (key, value) VALUES ('wallet.target', '120000')");

ins("INSERT INTO accounts (name, color, balance_cents, currency, kind) VALUES ('Current', 1, 187450, 'EUR', 'current')");
ins("INSERT INTO accounts (name, color, balance_cents, currency, kind) VALUES ('Savings', 3, 312000, 'EUR', 'savings')");

ins("INSERT INTO subscriptions (name, amount_cents, kind, category, period_months, next_date) VALUES ('Netflix', 1399, 'subscription', 'Streaming', 1, ?)", at(shift(9), 9));
ins("INSERT INTO subscriptions (name, amount_cents, kind, category, period_months, next_date) VALUES ('Spotify', 1199, 'subscription', 'Streaming', 1, ?)", at(shift(3), 9));
ins("INSERT INTO subscriptions (name, amount_cents, kind, category, period_months, next_date) VALUES ('Gym', 2999, 'subscription', 'Gym', 1, ?)", at(shift(1), 9));
ins("INSERT INTO subscriptions (name, amount_cents, kind, category, period_months, next_date) VALUES ('Rent', 85000, 'subscription', 'Rent', 1, ?)", at(shift(20), 9));

ins("INSERT INTO savings_goals (name, target_cents, deadline, color, purpose) VALUES ('Holiday to Greece', 150000, ?, 3, 'savings')", at(shift(90), 9));
ins("INSERT INTO savings_moves (goal_id, amount_cents, date) VALUES (1, 45000, ?)", at(shift(-20), 12));
ins("INSERT INTO savings_goals (name, target_cents, deadline, color, purpose, note) VALUES ('Noise-cancelling headphones', 28000, ?, 5, 'purchase', 'Sony or Bose')", at(shift(45), 9));

ins("INSERT INTO holdings (name, symbol, kind, units, invested_cents, price) VALUES ('VWRL', 'VWRL.AS', 'etf', 12, 135000, 118.4)");
ins("INSERT INTO holdings (name, symbol, kind, units, invested_cents, price) VALUES ('Bitcoin', 'BTC-EUR', 'crypto', 0.05, 25000, 61000)");

// Notes, habits, shopping, work, applications
ins("INSERT INTO notes (title, body, pinned, created_at, updated_at) VALUES ('Landlord', 'Ask about the boiler service before Friday.', 1, ?, ?)", at(shift(-2), 10), at(shift(-2), 10));
ins("INSERT INTO notes (title, body, created_at, updated_at) VALUES ('Thesis ideas', 'Something with scheduling and calendar data. Talk to Joost.', ?, ?)", at(shift(-5), 10), at(shift(-5), 10));
ins("INSERT INTO notes (title, body, created_at, updated_at) VALUES ('Grocery list', 'Oats, coffee, tomatoes, rice', ?, ?)", at(shift(-1), 10), at(shift(-1), 10));

ins("INSERT INTO habits (id, name, color, days) VALUES (1, 'Gym', 2, '1111100')");
ins("INSERT INTO habits (id, name, color, days) VALUES (2, 'Read 20 minutes', 3, '1111111')");
ins("INSERT INTO habit_checks (habit_id, day) VALUES (1, ?)", today);
ins("INSERT INTO habit_checks (habit_id, day) VALUES (2, ?)", today);

ins("INSERT INTO shopping_items (name, quantity, store) VALUES ('milk', '2', 'Jumbo')");
ins("INSERT INTO shopping_items (name, store) VALUES ('rice', 'Lidl')");
ins("INSERT INTO shopping_items (name, quantity) VALUES ('coffee beans', '1')");

ins("INSERT INTO work_days (day, status, hours) VALUES (?, 'work', 6)", day(shift(-3)));
ins("INSERT INTO work_days (day, status, hours) VALUES (?, 'remote', 4)", day(shift(-2)));
ins("INSERT INTO work_days (day, status, hours) VALUES (?, 'sick', NULL)", day(shift(-1)));

ins("INSERT INTO applications (company, role, status, deadline, favourite) VALUES ('ASML', 'Software intern', 'interview', ?, 1)", at(shift(8), 9));
ins("INSERT INTO applications (company, role, status) VALUES ('NXP', 'Embedded intern', 'applied')");

db.close();
console.log(`Mock Ember database written to ${file}`);
console.log(`Around ${day(shift(-6))} to ${day(shift(12))}.`);

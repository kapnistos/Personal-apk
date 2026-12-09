/**
 * A demo database, so the agent can be tried without your own data.
 *
 *   node scripts/mock-db.mjs /tmp/hub.sqlite
 *
 * It writes a believable life: three months of money, a university timetable, a job
 * with a work log, routines with streaks, three spaces, deadlines, a trip, notes, a
 * shopping list and internship applications. Dates count from today, so the week is
 * always current and the agent has something real to reason about.
 */
import Database from 'better-sqlite3';

const file = process.argv[2];
if (!file) {
  console.error('Give a path for the database, e.g. node scripts/mock-db.mjs ./demo/hub.sqlite');
  process.exit(2);
}

const db = new Database(file);
db.pragma('journal_mode = WAL');

// A demo file is rebuilt, never appended to: drop what an earlier run wrote. When the
// file already carries the app's own schema (`test/demo_db_build_test.dart` writes one),
// its tables are emptied instead and that schema is kept, so the file the app opens is
// the real one.
const tables = [
  'calendars', 'events', 'todos', 'spaces', 'space_items', 'entries', 'subscriptions', 'budgets',
  'accounts', 'savings_goals', 'savings_moves', 'holdings', 'notes', 'habits', 'habit_checks',
  'shopping_items', 'work_days', 'applications', 'settings',
];
const appSchema =
  db.prepare("SELECT count(*) AS n FROM sqlite_master WHERE type = 'table' AND name = 'research_items'").get().n > 0;
for (const t of tables) {
  db.exec(appSchema ? `DELETE FROM ${t}` : `DROP TABLE IF EXISTS ${t}`);
}

const now = new Date();
const day = (d) =>
  `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const at = (d, h, m = 0) => Math.round(new Date(d.getFullYear(), d.getMonth(), d.getDate(), h, m).getTime() / 1000);
const shift = (n) => {
  const d = new Date(now);
  d.setDate(d.getDate() + n);
  return d;
};
const today = day(now);

if (!appSchema) db.exec(`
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

// Calendars
ins("INSERT INTO calendars (id, name, color) VALUES (1, 'Personal', 1)");
ins("INSERT INTO calendars (id, name, color) VALUES (2, 'Study', 4)");
ins("INSERT INTO calendars (id, name, color) VALUES (3, 'Work', 2)");
ins(
  "INSERT INTO calendars (id, name, color, ics_url) VALUES (4, 'TU/e timetable', 6, 'https://example.org/tue.ics')",
);

// Three weeks around today: a timetable, a rhythm, and the odd plan.
for (let n = -7; n <= 21; n++) {
  const d = shift(n);
  const wd = d.getDay();
  if ((wd === 1 || wd === 3) && n <= 14) {
    ins(
      "INSERT INTO events (calendar_id, title, location, start, end) VALUES (2, 'Software design lecture', 'Auditorium 4', ?, ?)",
      at(d, 8, 45),
      at(d, 10, 30),
    );
    ins(
      "INSERT INTO events (calendar_id, title, start, end) VALUES (2, 'Statistics tutorial', ?, ?)",
      at(d, 13, 30),
      at(d, 15, 15),
    );
  }
  if (wd === 5) {
    ins(
      "INSERT INTO events (calendar_id, title, start, end) VALUES (3, 'Shift at the lab', ?, ?)",
      at(d, 17),
      at(d, 21),
    );
  }
  if (wd === 2) {
    ins(
      "INSERT INTO events (calendar_id, title, start, end) VALUES (1, 'Bouldering with Sofia', ?, ?)",
      at(d, 19),
      at(d, 21),
    );
  }
  if (wd === 4 && n > 0) {
    ins("INSERT INTO events (calendar_id, title, start, end) VALUES (3, 'Team stand-up', ?, ?)", at(d, 10), at(d, 10, 30));
  }
}
ins(
  "INSERT INTO events (calendar_id, title, location, start, end) VALUES (1, 'Dentist', 'Stratum', ?, ?)",
  at(shift(1), 11),
  at(shift(1), 11, 30),
);
ins(
  "INSERT INTO events (calendar_id, title, start, end, all_day) VALUES (1, 'Weekend in Antwerp', ?, ?, 1)",
  at(shift(5), 0),
  at(shift(7), 0),
);
ins(
  "INSERT INTO events (calendar_id, title, start, end, notes) VALUES (1, 'Flight to Athens', ?, ?, 'Gate closes 20 minutes before.')",
  at(shift(12), 6, 30),
  at(shift(12), 11),
);
ins(
  "INSERT INTO events (calendar_id, title, location, start, end) VALUES (1, 'Dinner at mum''s', 'Eindhoven', ?, ?)",
  at(shift(9), 18),
  at(shift(9), 21),
);
ins("INSERT INTO events (calendar_id, title, start, end) VALUES (2, 'Study group', ?, ?)", at(shift(3), 16), at(shift(3), 18));

// Spaces: the parts of life
ins("INSERT INTO spaces (id, name, color) VALUES (1, 'University', 4)");
ins("INSERT INTO spaces (id, name, color) VALUES (2, 'Job', 2)");
ins("INSERT INTO spaces (id, name, color) VALUES (3, 'Lab research', 5)");
ins(
  "INSERT INTO space_items (space_id, kind, title, body, pinned) VALUES (1, 'note', 'Exam dates', 'Statistics 22 Jan, Signals 27 Jan, Software design 30 Jan.', 1)",
);
ins("INSERT INTO space_items (space_id, kind, title, url) VALUES (2, 'link', 'Roster', 'https://example.org/roster')");
ins(
  "INSERT INTO space_items (space_id, kind, title, body) VALUES (3, 'note', 'Supervisor', 'Joost wants the scheduling idea by the end of the month.')",
);

// Tasks: overdue, today, this week, repeating, done
const task = (title, dueIn, opts = {}) =>
  ins(
    "INSERT INTO todos (title, details, due, important, space_id, repeat, remind_at, completed_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
    title,
    opts.details ?? '',
    dueIn == null ? null : at(shift(dueIn), 9),
    opts.important ? 1 : 0,
    opts.space ?? null,
    opts.repeat ?? 'none',
    opts.remind ? at(shift(dueIn), 8, 30) : null,
    opts.done ? at(shift(dueIn ?? 0), 18) : null,
  );
task('Statistics exam prep', 4, { important: true, space: 1, details: 'Chapters 5-7' });
task('Pay the energy bill', 2, { remind: true });
task('Hand in software design report', 6, { important: true, space: 1 });
task('Water the plants', 1, { repeat: 'weekly' });
task('Renew gym membership', -2, { done: true });
task('Reply to Joost about the schedule', 1, { space: 3 });
task('Book train to Antwerp', 3, { details: 'Before Friday' });
task('Read chapter 6', 2, { space: 1 });
task('Dentist form', 0, { remind: true });
task('Buy a present for mum', 8, { important: true });
task('Update CV for ASML', 5, { space: 2 });
task('Cancel the old Spotify family plan', -1);
task('Weekly review', 2, { repeat: 'weekly', important: true });
task('Clean the kitchen', -1, { repeat: 'weekly' });
task('Hand in lab notebook', 9, { space: 3 });
task('Ask about the boiler service', 2);
task('Pick up parcel', 0);
task('Back up the laptop', 12, { repeat: 'monthly' });
task('Plan March budget', 14);
task('Send internship follow-up', 4, { space: 2, important: true });
task('Fix the bike light', -4);
task('Call grandma', 1);
task('Submit expenses', 7, { space: 2 });
task('Print flight tickets', 10);

// Routines, with a month of history so streaks mean something
ins("INSERT INTO habits (id, name, color, days) VALUES (1, 'Gym', 2, '1111100')");
ins("INSERT INTO habits (id, name, color, days) VALUES (2, 'Read 20 minutes', 3, '1111111')");
ins("INSERT INTO habits (id, name, color, days) VALUES (3, 'Meditate', 4, '1111111')");
for (let n = -30; n <= 0; n++) {
  const d = shift(n);
  const key = day(d);
  if (d.getDay() >= 1 && d.getDay() <= 5 && n % 7 !== 3) {
    ins("INSERT INTO habit_checks (habit_id, day) VALUES (1, ?)", key);
  }
  if (n % 6 !== 0) ins("INSERT INTO habit_checks (habit_id, day) VALUES (2, ?)", key);
  if (n > -4 && n !== -2) ins("INSERT INTO habit_checks (habit_id, day) VALUES (3, ?)", key);
}

// Money: three months of life, not just a week
const spend = (cents, category, note, daysAgo, account = 'Current') =>
  ins(
    "INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (?, 'expense', ?, ?, ?, ?)",
    cents,
    category,
    note,
    account,
    at(shift(-daysAgo), 12),
  );
const earn = (cents, category, note, daysAgo) =>
  ins(
    "INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (?, 'income', ?, ?, 'Current', ?)",
    cents,
    category,
    note,
    at(shift(-daysAgo), 9),
  );

for (let m = 0; m < 3; m++) {
  const monthStart = new Date(now.getFullYear(), now.getMonth() - m, 1);
  ins(
    "INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (120000, 'income', 'Salary', 'Assistant salary', 'Current', ?)",
    at(monthStart, 9),
  );
  ins(
    "INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (85000, 'expense', 'Housing', 'Rent', 'Current', ?)",
    at(new Date(now.getFullYear(), now.getMonth() - m, 2), 9),
  );
}
earn(45000, 'Freelance', 'Small website job', 18);
earn(2000, 'Refund', 'Returned headphones', 40);
earn(15000, 'Gift', 'Birthday', 55);
spend(4380, 'Groceries', 'Albert Heijn', 4);
spend(2850, 'Groceries', 'Lidl', 9);
spend(5230, 'Groceries', 'Jumbo', 16);
spend(1890, 'Eating out', 'Lunch on campus', 2);
spend(2650, 'Eating out', 'Dinner with Sofia', 1);
spend(1450, 'Eating out', 'Coffee and cake', 6);
spend(3150, 'Eating out', 'Pizza night', 13);
spend(1540, 'Transport', 'Train to Eindhoven', 3);
spend(890, 'Transport', 'Bus card top-up', 11);
spend(8999, 'Shopping', 'Winter coat', 6);
spend(2499, 'Shopping', 'Book on data-intensive systems', 15);
spend(1999, 'Entertainment', 'Concert ticket', 21);
spend(1299, 'Entertainment', 'Cinema', 8);
spend(6000, 'Health', 'Physio', 12);
spend(2495, 'Health', 'Pharmacy', 26);
spend(1350, 'Education', 'Course reader', 10);
spend(4500, 'Travel', 'Train to Antwerp', 5);
spend(3900, 'Utilities', 'Phone bill', 7);
ins(
  "INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (1399, 'subscription', 'Streaming', 'Netflix', 'Current', ?)",
  at(shift(-5), 9),
);
ins(
  "INSERT INTO entries (amount_cents, kind, category, note, account, date) VALUES (2999, 'subscription', 'Gym', 'Gym', 'Current', ?)",
  at(shift(-9), 9),
);

ins("INSERT INTO budgets (category, monthly_cents) VALUES ('Groceries', 35000)");
ins("INSERT INTO budgets (category, monthly_cents) VALUES ('Eating out', 12000)");
ins("INSERT INTO budgets (category, monthly_cents) VALUES ('Shopping', 15000)");
ins("INSERT INTO budgets (category, monthly_cents) VALUES ('Transport', 8000)");
ins("INSERT INTO settings (key, value) VALUES ('wallet.target', '120000')");

ins("INSERT INTO accounts (name, color, balance_cents, currency, kind) VALUES ('Current', 1, 187450, 'EUR', 'current')");
ins("INSERT INTO accounts (name, color, balance_cents, currency, kind) VALUES ('Savings', 3, 312000, 'EUR', 'savings')");
ins("INSERT INTO accounts (name, color, balance_cents, currency, kind) VALUES ('Broker', 5, 160000, 'EUR', 'broker')");

ins(
  "INSERT INTO subscriptions (name, amount_cents, kind, category, period_months, next_date) VALUES ('Netflix', 1399, 'subscription', 'Streaming', 1, ?)",
  at(shift(9), 9),
);
ins(
  "INSERT INTO subscriptions (name, amount_cents, kind, category, period_months, next_date) VALUES ('Spotify', 1199, 'subscription', 'Streaming', 1, ?)",
  at(shift(3), 9),
);
ins(
  "INSERT INTO subscriptions (name, amount_cents, kind, category, period_months, next_date) VALUES ('Gym', 2999, 'subscription', 'Gym', 1, ?)",
  at(shift(1), 9),
);
ins(
  "INSERT INTO subscriptions (name, amount_cents, kind, category, period_months, next_date) VALUES ('Rent', 85000, 'subscription', 'Rent', 1, ?)",
  at(shift(20), 9),
);
ins(
  "INSERT INTO subscriptions (name, amount_cents, kind, category, period_months, next_date) VALUES ('Phone', 3900, 'subscription', 'Phone & internet', 1, ?)",
  at(shift(12), 9),
);
ins(
  "INSERT INTO subscriptions (name, amount_cents, kind, category, period_months, next_date) VALUES ('Insurance', 12500, 'subscription', 'Insurance', 12, ?)",
  at(shift(45), 9),
);
ins(
  "INSERT INTO subscriptions (name, amount_cents, kind, category, period_months, next_date) VALUES ('Tutoring', 20000, 'income', 'Freelance', 1, ?)",
  at(shift(6), 9),
);

ins(
  "INSERT INTO savings_goals (name, target_cents, deadline, color, purpose) VALUES ('Holiday to Greece', 150000, ?, 3, 'savings')",
  at(shift(90), 9),
);
ins("INSERT INTO savings_moves (goal_id, amount_cents, date) VALUES (1, 25000, ?)", at(shift(-60), 12));
ins("INSERT INTO savings_moves (goal_id, amount_cents, date) VALUES (1, 20000, ?)", at(shift(-20), 12));
ins(
  "INSERT INTO savings_goals (name, target_cents, deadline, color, purpose) VALUES ('New laptop fund', 90000, ?, 4, 'savings')",
  at(shift(120), 9),
);
ins("INSERT INTO savings_moves (goal_id, amount_cents, date) VALUES (2, 15000, ?)", at(shift(-30), 12));
ins(
  "INSERT INTO savings_goals (name, target_cents, deadline, color, purpose, note) VALUES ('Noise-cancelling headphones', 28000, ?, 5, 'purchase', 'Sony or Bose')",
  at(shift(45), 9),
);

ins(
  "INSERT INTO holdings (name, symbol, kind, units, invested_cents, price) VALUES ('VWRL', 'VWRL.AS', 'etf', 12, 135000, 118.4)",
);
ins(
  "INSERT INTO holdings (name, symbol, kind, units, invested_cents, price) VALUES ('Bitcoin', 'BTC-EUR', 'crypto', 0.05, 25000, 61000)",
);
ins(
  "INSERT INTO holdings (name, symbol, kind, units, invested_cents, price) VALUES ('ASML', 'ASML.AS', 'stock', 2, 120000, 645.2)",
);
ins(
  "INSERT INTO holdings (name, symbol, kind, units, invested_cents, price) VALUES ('iShares Core MSCI World', 'IWDA.AS', 'etf', 6, 48000, 92.1)",
);

// Notes
const note = (title, bodyText, pinned, daysAgo) =>
  ins(
    "INSERT INTO notes (title, body, pinned, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
    title,
    bodyText,
    pinned ? 1 : 0,
    at(shift(-daysAgo), 10),
    at(shift(-daysAgo), 10),
  );
note('Landlord', 'Ask about the boiler service before Friday.', true, 2);
note('Thesis ideas', 'Something with scheduling and calendar data. Talk to Joost.', false, 5);
note('Grocery list', 'Oats, coffee, tomatoes, rice', false, 1);
note('Greek trip', 'Look at ferries Athens to Naxos. Book before April.', true, 8);
note('Interview notes ASML', 'They asked about C++ and testing. Follow up in a week.', false, 12);
note('Stats formulas', 'Bayes, variance of the mean, confidence intervals.', false, 4);
note('Wishlist', 'Standing desk, a good keyboard, new backpack.', false, 20);
note('Joost meeting', 'Show the schedule idea, ask about the dataset.', false, 7);
note('Recipe: lentil soup', 'Onion, carrot, lentils, cumin, lemon at the end.', false, 30);
note('Bike', 'Rear light broken; shop on Stratum opens 9-18.', false, 3);

// Shopping
for (const [name, quantity, store] of [
  ['milk', '2', 'Jumbo'],
  ['rice', '', 'Lidl'],
  ['coffee beans', '1', ''],
  ['oats', '1', 'Jumbo'],
  ['tomatoes', '4', ''],
  ['olive oil', '', ''],
  ['batteries AAA', '4', ''],
  ['toothpaste', '', 'Etos'],
]) {
  ins("INSERT INTO shopping_items (name, quantity, store) VALUES (?, ?, ?)", name, quantity, store);
}

// Work log: the last few weeks
for (let n = -25; n <= 0; n++) {
  const d = shift(n);
  if (d.getDay() === 0 || d.getDay() === 6) continue;
  const status = n === -1 ? 'sick' : d.getDay() === 3 ? 'remote' : 'work';
  ins("INSERT INTO work_days (day, status, hours) VALUES (?, ?, ?)", day(d), status, status === 'sick' ? null : 6);
}

ins(
  "INSERT INTO applications (company, role, status, deadline, favourite) VALUES ('ASML', 'Software intern', 'interview', ?, 1)",
  at(shift(8), 9),
);
ins("INSERT INTO applications (company, role, status) VALUES ('NXP', 'Embedded intern', 'applied')");
ins("INSERT INTO applications (company, role, status) VALUES ('Booking.com', 'Backend intern', 'rejected')");
ins(
  "INSERT INTO applications (company, role, status, deadline) VALUES ('Adyen', 'Platform intern', 'preparing', ?)",
  at(shift(15), 9),
);
ins("INSERT INTO applications (company, role, status) VALUES ('TomTom', 'Data intern', 'wishlist')");

// Everything in one file: a demo database may be copied or shipped as an asset.
db.pragma('wal_checkpoint(TRUNCATE)');
db.pragma('journal_mode = delete');
db.close();
console.log(`Mock Ember database written to ${file}`);
console.log(`Today is ${today}; the week runs ${day(shift(-7))} to ${day(shift(21))}.`);

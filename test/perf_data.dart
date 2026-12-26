import 'dart:math';

import 'package:hub/core/db/database.dart';

/// Years of made-up data for the speed tests, the same on every run.

const _shops = ['Market', 'Marktplaats', 'Pizza place', 'Book shop', 'Tram', 'Pharmacy', 'Café Zoë', 'Αγορά', 'Cinema'];
const _spend = ['Groceries', 'Eating out', 'Transport', 'Health', 'Fun'];
const _cards = ['ABN AMRO', 'Revolut', 'Cash', ''];
const _words = ['call', 'mark', 'report', 'exam', 'buy', 'ticket', 'room', 'week', 'draft', 'lab', 'read', 'plan'];

int _secs(DateTime d) => d.millisecondsSinceEpoch ~/ 1000;

List<Object?> _entry(Random r, DateTime now, int days) {
  final date = DateTime(now.year, now.month, now.day - r.nextInt(days) + 5, r.nextInt(24), r.nextInt(60));
  final roll = r.nextInt(100);
  final kind = roll < 78
      ? 'expense'
      : roll < 90
      ? 'income'
      : roll < 94
      ? 'subscription'
      : roll < 97
      ? 'tax'
      : 'transfer';
  return [
    kind,
    kind == 'income' ? (r.nextBool() ? 'Salary' : 'Other') : _spend[r.nextInt(_spend.length)],
    // Few enough amounts that some pair up as transfers and some are duplicates.
    100 + r.nextInt(9000),
    _secs(date),
    _cards[r.nextInt(_cards.length)],
    r.nextInt(3) == 0 ? _shops[r.nextInt(_shops.length)] : '',
    r.nextInt(5) == 0 ? '' : '${_shops[r.nextInt(_shops.length)]} ${r.nextInt(40)}',
    r.nextInt(3) == 0 ? 'manual' : 'enablebanking',
    switch (r.nextInt(60)) {
      0 => 'own',
      1 => 'not',
      2 => 'iban',
      _ => null,
    },
  ];
}

const _insertEntry =
    'INSERT INTO entries (kind, category, amount_cents, date, account, counterparty, note, source, transfer_mark) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)';

/// [entries] transactions over five years, plus to-dos, events and notes, accounts, goals and holdings.
Future<void> seedLots(
  AppDatabase db, {
  int entries = 20000,
  int todos = 2000,
  int events = 2000,
  int notes = 400,
  int seed = 7,
  DateTime? now,
}) async {
  final r = Random(seed);
  now ??= DateTime.now();
  String words(int n) => [for (var i = 0; i < n; i++) _words[r.nextInt(_words.length)]].join(' ');
  final calendar = (await db.allCalendars().get()).first.id;
  await db.transaction(() async {
    for (final (i, name) in _cards.take(3).indexed) {
      await db.customStatement('INSERT INTO accounts (name, color, balance_cents, balance_at) VALUES (?, ?, ?, ?)', [
        name,
        0xFF3A78C9 + i,
        100000 + i,
        _secs(DateTime(now!.year, now.month - 5)),
      ]);
    }
    for (var i = 0; i < entries; i++) {
      await db.customStatement(_insertEntry, _entry(r, now!, 5 * 365));
    }
    for (var i = 0; i < todos; i++) {
      final due = r.nextInt(3) == 0 ? null : _secs(DateTime(now!.year, now.month, now.day + r.nextInt(400) - 340));
      await db.customStatement('INSERT INTO todos (title, details, done, due) VALUES (?, ?, ?, ?)', [
        words(3),
        words(6),
        r.nextInt(10) < 9 ? 1 : 0,
        due,
      ]);
    }
    for (var i = 0; i < events; i++) {
      final start = DateTime(now!.year, now.month, now.day + r.nextInt(1400) - 1000, 8 + r.nextInt(10));
      await db.customStatement(
        'INSERT INTO events (calendar_id, title, start, "end", all_day, repeat) VALUES (?, ?, ?, ?, 0, ?)',
        [
          calendar,
          words(2),
          _secs(start),
          _secs(start.add(const Duration(hours: 1))),
          i % 100 == 0 ? 'weekly' : 'none',
        ],
      );
    }
    for (var i = 0; i < notes; i++) {
      await db.customStatement('INSERT INTO notes (title, body, pinned) VALUES (?, ?, ?)', [
        words(3),
        [for (var l = 0; l < 12; l++) l.isEven ? '- [ ] ${words(4)}' : words(12)].join('\n'),
        i < 3 ? 1 : 0,
      ]);
    }
  });
}

/// One more of each, without telling anyone: the caller sends one notifyUpdates.
Future<void> addOne(AppDatabase db, int i) async {
  final now = DateTime.now();
  final calendar = (await db.allCalendars().get()).first.id;
  await db.customStatement(_insertEntry, _entry(Random(900 + i), now, 20));
  await db.customStatement('INSERT INTO todos (title, done, due) VALUES (?, 0, ?)', ['Extra $i', _secs(now)]);
  await db.customStatement('INSERT INTO events (calendar_id, title, start, "end") VALUES (?, ?, ?, ?)', [
    calendar,
    'Extra $i',
    _secs(now),
    _secs(now.add(const Duration(hours: 1))),
  ]);
  await db.customStatement('INSERT INTO notes (title, body) VALUES (?, ?)', ['Extra $i', 'mark']);
}

/// Repeating events as an imported calendar has them: rules, dates left out, whole days.
Future<void> seedRules(AppDatabase db, {int count = 60, int seed = 11, DateTime? now}) async {
  final r = Random(seed);
  now ??= DateTime.now();
  final calendar = (await db.allCalendars().get()).first.id;
  const rules = [
    'FREQ=WEEKLY;BYDAY=TU,TH',
    'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR',
    'FREQ=WEEKLY;INTERVAL=2;BYDAY=FR',
    'FREQ=MONTHLY;BYDAY=-1FR',
    'FREQ=MONTHLY;BYMONTHDAY=15',
    'FREQ=DAILY;INTERVAL=3',
    'FREQ=WEEKLY;BYDAY=WE;COUNT=200',
    'FREQ=YEARLY',
  ];
  for (var i = 0; i < count; i++) {
    final whole = i % 7 == 0;
    final start = DateTime(now.year, now.month, now.day - r.nextInt(1000), whole ? 0 : 8 + r.nextInt(10));
    final end = whole
        ? DateTime(start.year, start.month, start.day + 1 + r.nextInt(3))
        : DateTime(start.year, start.month, start.day, start.hour + 1);
    await db.customStatement(
      'INSERT INTO events (calendar_id, title, start, "end", all_day, repeat, rule, skips) '
      "VALUES (?, ?, ?, ?, ?, 'custom', ?, ?)",
      [
        calendar,
        'Series $i',
        _secs(start),
        _secs(end),
        whole ? 1 : 0,
        rules[i % rules.length],
        i % 5 == 0
            ? [for (var k = 0; k < 10; k++) '${now.year}${'${1 + r.nextInt(12)}'.padLeft(2, '0')}15T0900'].join(',')
            : null,
      ],
    );
  }
}

/// [count] habits ticked off on most days of the last [years] years.
Future<void> seedHabits(AppDatabase db, {int count = 12, int years = 4, int seed = 5, DateTime? now}) async {
  final r = Random(seed);
  now ??= DateTime.now();
  for (var h = 0; h < count; h++) {
    await db.customStatement('INSERT INTO habits (name, color, days) VALUES (?, ?, ?)', [
      'Habit $h',
      0xFF3A78C9,
      h % 3 == 0 ? '1111100' : '1111111',
    ]);
    final id = (await db.customSelect('SELECT max(id) AS id FROM habits').getSingle()).read<int>('id');
    for (var d = 0; d < years * 365; d++) {
      if (h > 3 && r.nextInt(12) == 0) continue;
      final day = AppDatabase.dayKey(DateTime(now.year, now.month, now.day - d));
      await db.customStatement('INSERT INTO habit_checks (habit_id, day) VALUES (?, ?)', [id, day]);
    }
  }
}

/// [count] spaces with links and notes, and a part of the to-dos.
Future<void> seedSpaces(AppDatabase db, {int count = 12, int items = 1200, int seed = 9}) async {
  final r = Random(seed);
  String words(int n) => [for (var i = 0; i < n; i++) _words[r.nextInt(_words.length)]].join(' ');
  for (var s = 0; s < count; s++) {
    await db.customStatement('INSERT INTO spaces (name, color) VALUES (?, ?)', ['Space $s', 0xFF3A78C9]);
  }
  for (var i = 0; i < items; i++) {
    final link = i.isEven;
    // Half of them in the first space.
    await db.customStatement('INSERT INTO space_items (space_id, kind, title, body, url) VALUES (?, ?, ?, ?, ?)', [
      i % 4 < 2 ? 1 : 1 + r.nextInt(count),
      link ? 'link' : 'note',
      words(3),
      link ? '' : words(20),
      link ? 'https://example.com/$i' : '',
    ]);
  }
  await db.customStatement('UPDATE todos SET space_id = 1 + id % ? WHERE id % 3 = 0', [count]);
}

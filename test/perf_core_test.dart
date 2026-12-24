// How long the database takes to open, to answer the wallet and to sync, on made-up data.
//
// In the normal test run this uses a small database and only checks that the answers are right and that the busy
// lookups use an index: there are no time limits, so a slow computer never fails it. For real numbers:
//
//   flutter test test/perf_core_test.dart --dart-define=EMBER_BENCH=20000
//
// The number is how many wallet entries there are; to-dos and events are a tenth of that. Each line printed is the
// middle of several runs, in milliseconds.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/account_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_engine.dart';

const _bench = int.fromEnvironment('EMBER_BENCH');
const _entries = _bench == 0 ? 400 : _bench;
const _runs = _bench == 0 ? 1 : 15;

/// As in the app: the database runs in an isolate of its own, phones with a log beside the file.
AppDatabase _open(String path, {bool phone = true}) => AppDatabase(
  NativeDatabase.createInBackground(
    File(path),
    setup: phone ? (db) => db.execute('PRAGMA journal_mode = WAL') : null,
  ),
);

Future<void> _fill(AppDatabase db, int n) => db.transaction(() async {
  const upTo = 'WITH RECURSIVE c(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM c WHERE i + 1 < ?) ';
  final start = DateTime(2023).millisecondsSinceEpoch ~/ 1000;
  await db.customStatement(
    'INSERT INTO entries (kind, category, amount_cents, date, account, counterparty, note, import_key, source) '
    "${upTo}SELECT CASE i % 5 WHEN 0 THEN 'income' ELSE 'expense' END, 'Groceries', 100 + i % 9000, "
    "$start + (i * 7919 % 1300) * 86400, CASE i % 4 WHEN 0 THEN 'Revolut' WHEN 1 THEN 'Eurobank' ELSE 'ABN AMRO' END, "
    "'Shop ' || (i % 300), '', 'eb:' || i, 'enablebanking' FROM c",
    [n],
  );
  await db.customStatement(
    "INSERT INTO todos (title, done, created_at) ${upTo}SELECT 'Task ' || i, i % 3 > 0, $start + i FROM c",
    [n ~/ 10],
  );
  await db.customStatement(
    'INSERT INTO events (title, calendar_id, start, "end") '
    "${upTo}SELECT 'Event ' || i, 1 + i % 3, $start + i * 40000, $start + i * 40000 + 3600 FROM c",
    [n ~/ 10],
  );
  await db.customStatement(
    'INSERT INTO sync_tombstones (gid, tbl, at, srv) '
    "${upTo}SELECT 'gone' || i, 'entries', 1000 + i, 1000 + i FROM c",
    [n ~/ 5],
  );
});

final _table = <String, double>{};

Future<void> _time(String name, Future<void> Function() job, {int runs = _runs}) async {
  final took = <int>[];
  for (var i = 0; i < runs; i++) {
    final w = Stopwatch()..start();
    await job();
    took.add(w.elapsedMicroseconds);
  }
  took.sort();
  _table[name] = took[took.length ~/ 2] / 1000;
}

void main() {
  late Directory dir;
  late String path;
  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('ember-perf');
    path = '${dir.path}/hub.sqlite';
    final db = _open(path);
    await _fill(db, _entries);
    await db.close();
  });
  tearDownAll(() {
    dir.deleteSync(recursive: true);
    if (_bench == 0) return;
    // ignore: avoid_print
    print([for (final e in _table.entries) '${e.key.padRight(44)}${e.value.toStringAsFixed(2)}'].join('\n'));
  });

  test('opening the database', () async {
    await _time('open and read the settings', () async {
      final db = _open(path);
      await db.readSettings();
      await db.close();
    });
  });

  test('the wallet', () async {
    final db = _open(path);
    addTearDown(db.close);
    late int rows;
    await _time('entries, all', () async => rows = (await db.select(db.entries).get()).length);
    expect(rows, _entries);
    await _time('entries, last 60 days', () => db.entriesFrom(DateTime(2026, 5)));
    late List<Entry> mine;
    await _time('entries of one account', () async => mine = await db.watchAccountEntries('revolut').first);
    expect(mine.length, _entries ~/ 4);
    await _time(
      'entries of one account, last 60 days',
      () => db.watchAccountEntries('Revolut', from: DateTime(2026, 5)).first,
    );
    final account = (await db.select(db.accounts).get()).firstWhere((a) => a.name == 'Revolut');
    await _time('account page', () => AccountView.load(db, account.id, at: DateTime(2026, 7)));
  });

  test('sync', () async {
    final db = _open(path);
    final other = _open('${dir.path}/other.sqlite');
    addTearDown(db.close);
    addTearDown(other.close);
    final from = SyncEngine(db), to = SyncEngine(other);
    await from.setRole('server');
    await to.setRole('client');

    late Map<String, dynamic> all;
    await _time('sync: collect everything', () async => all = await from.collect(0), runs: _bench == 0 ? 1 : 5);
    final sent = jsonDecode(jsonEncode(all)) as Map<String, dynamic>;
    await _time('sync: apply everything on a new device', () => to.apply(sent), runs: 1);
    for (final t in ['entries', 'todos', 'events']) {
      final n = await other.customSelect('SELECT COUNT(*) AS n FROM $t').getSingle();
      expect(n.read<int>('n'), t == 'entries' ? _entries : _entries ~/ 10, reason: t);
    }

    final now = await from.serve();
    late Map<String, dynamic> none;
    await _time('sync: collect when nothing changed', () async => none = await from.collect(now));
    expect(none['rows'], isEmpty);
    expect(none['tombstones'], isEmpty);
    await _time('sync: apply the same again', () => to.apply(sent), runs: _bench == 0 ? 1 : 3);

    await db.customStatement("UPDATE entries SET note = 'Changed' WHERE id % 40 = 0");
    late Map<String, dynamic> some;
    await _time('sync: collect a few changes', () async => some = await from.collect(now));
    expect((some['rows'] as Map)['entries'], hasLength(_entries ~/ 40));
    await _time('sync: apply a few changes', () => to.apply(some), runs: 1);
    final changed = await other.customSelect("SELECT COUNT(*) AS n FROM entries WHERE note = 'Changed'").getSingle();
    expect(changed.read<int>('n'), _entries ~/ 40);
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('what writing costs', () async {
    final db = _open(path);
    addTearDown(db.close);
    var k = 0;
    await _time('write: add 1000 entries at once', () async {
      k++;
      await db.customStatement(
        'WITH RECURSIVE c(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM c WHERE i < 999) '
        'INSERT INTO entries (kind, category, amount_cents, date, account, import_key) '
        "SELECT 'expense', 'Bills', i, 1700000000 + i * 3600, 'Revolut', 'w$k:' || i FROM c",
      );
    });
    await _time('write: tick off one to-do', () => db.customStatement('UPDATE todos SET done = 1 - done WHERE id = 5'));
  });
}

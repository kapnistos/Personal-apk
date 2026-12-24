// Screens nobody sees rest, and reading less must show the same.
import 'dart:async';

import 'package:drift/drift.dart' show TableUpdate;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/notes/notes_page.dart';
import 'package:hub/apps/wallet/insights.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/transfers.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/watch_builder.dart';

import 'flows_test.dart' show done, pumpPage, settle;
import 'perf_data.dart';

/// How duplicates were found before, written the plain way.
Set<int> _duplicatesPlain(List<Entry> all) {
  final unique = <Entry>[];
  final out = <int>{};
  String ref(Entry e) => normalizeEntryDescription(e.note.trim().isNotEmpty ? e.note : e.counterparty);
  String way(Entry e) => switch (e.kind) {
    EntryKind.transfer => 'moved',
    EntryKind.income => 'in',
    _ => 'out',
  };
  int rank(Entry e) =>
      (e.categoryLocked ? 4 : 0) + (e.source == 'enablebanking' ? 2 : 0) + (e.importKey != null ? 1 : 0);
  for (final e in all) {
    final i = unique.indexWhere(
      (k) =>
          k.account.trim().toLowerCase() == e.account.trim().toLowerCase() &&
          k.amountCents == e.amountCents &&
          way(k) == way(e) &&
          daysBetween(dateOnly(k.date), dateOnly(e.date)).abs() <= 1 &&
          (e.importKey != null && e.importKey == k.importKey || ref(e).isNotEmpty && ref(e) == ref(k)),
    );
    if (i < 0) {
      unique.add(e);
    } else if (rank(e) > rank(unique[i])) {
      out.add(unique[i].id);
      unique[i] = e;
    } else {
      out.add(e.id);
    }
  }
  return out;
}

void main() {
  group('WatchBuilder', () {
    late StreamController<List<int>> rows;
    late List<String> built;
    final shown = ValueNotifier(true);
    setUp(() {
      rows = StreamController();
      built = [];
      shown.value = true;
    });
    tearDown(() => rows.close());

    Widget page(Stream<List<int>> stream) => ValueListenableBuilder(
      valueListenable: shown,
      child: WatchBuilder<List<int>>(
        watch: () => stream,
        builder: (_, snap) {
          built.add(snap.hasError ? 'error' : '${snap.data}');
          return const SizedBox();
        },
      ),
      builder: (_, on, child) => TickerMode(enabled: on, child: child!),
    );

    testWidgets('rests out of sight and catches up when seen again', (t) async {
      await t.pumpWidget(page(rows.stream));
      rows.add([1]);
      await t.pump();
      await t.pump();
      expect(built.last, '[1]');

      shown.value = false;
      await t.pump();
      expect(rows.isPaused, true);
      final before = built.length;
      rows.add([1, 2]);
      await t.pump();
      expect(built.length, before);

      shown.value = true;
      await t.pump();
      await t.pump();
      expect(rows.isPaused, false);
      await t.pump();
      expect(built.last, '[1, 2]');
      await t.pumpWidget(const SizedBox());
      expect(rows.hasListener, false);
    });

    testWidgets('the same answer again draws nothing, another one and an error do', (t) async {
      await t.pumpWidget(page(rows.stream));
      rows.add([1]);
      await t.pump();
      await t.pump();
      final before = built.length;
      rows.add([1]);
      await t.pump();
      await t.pump();
      expect(built.length, before);
      rows.add([3]);
      await t.pump();
      await t.pump();
      expect(built.last, '[3]');
      rows.addError('no');
      await t.pump();
      await t.pump();
      expect(built.last, 'error');
      // After an error the old rows are news again.
      rows.add([3]);
      await t.pump();
      await t.pump();
      expect(built.last, '[3]');
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('whileShown rests and catches up as well', (t) async {
      final got = <List<int>>[];
      StreamSubscription<List<int>>? sub;
      await t.pumpWidget(
        ValueListenableBuilder(
          valueListenable: shown,
          child: Builder(
            builder: (context) {
              sub ??= whileShown(context, rows.stream).listen(got.add);
              return const SizedBox();
            },
          ),
          builder: (_, on, child) => TickerMode(enabled: on, child: child!),
        ),
      );
      rows.add([1]);
      await t.pump();
      expect(got, [
        [1],
      ]);
      shown.value = false;
      await t.pump();
      rows.add([2]);
      await t.pump();
      expect(got, hasLength(1));
      shown.value = true;
      await t.pump();
      await t.pump();
      expect(got.last, [2]);
      await t.runAsync(() async => sub!.cancel());
      expect(rows.hasListener, false);
    });
  });

  test('a paused question to the database is asked again, once, only when something changed', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final got = <int>[];
    final sub = db.watchNotes().listen((n) => got.add(n.length));
    addTearDown(sub.cancel);
    Future<void> rest() => Future<void>.delayed(const Duration(milliseconds: 30));
    await rest();
    expect(got, [0]);
    sub.pause();
    await db.saveNote(title: 'A', body: '');
    await rest();
    await db.saveNote(title: 'B', body: '');
    await rest();
    expect(got, [0]);
    sub.resume();
    await rest();
    expect(got.last, 2);
  });

  test('daysOf gives what dateOnly gives, for every hour of two years', () {
    final dayOf = daysOf();
    for (var h = 0; h < 2 * 366 * 24; h++) {
      final d = DateTime.fromMillisecondsSinceEpoch(1735689600000 + h * 3600000);
      expect(dayOf(d), dateOnly(d));
    }
  });

  test('duplicates are the same ones as before', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seedLots(db, entries: 1500, todos: 0, events: 0, notes: 0);
    // Close together and with few amounts, so there is something to find.
    await db.customStatement(
      "UPDATE entries SET amount_cents = amount_cents % 7, note = 'Shop ' || (id % 3), date = date - date % 200000",
    );
    final all = await db.watchAllEntries().first;
    final was = _duplicatesPlain(all);
    expect(was, isNotEmpty);
    expect(dedupEntries(all).duplicateIds, was);
  });

  test('net worth from the entries since the oldest balance is the same as from all of them', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seedLots(db, entries: 3000, todos: 0, events: 0, notes: 0);
    Future<(int, int, int)> worth(Future<List<Entry>> Function() entries) async {
      final n = netWorthOf(
        accounts: await db.select(db.accounts).get(),
        entries: await entries(),
        subs: const [],
        moves: const [],
        holdings: const [],
      );
      return (n.cards, n.savings, n.investments);
    }

    Future<List<Entry>> some() async => watchSinceBalances(db, await db.select(db.accounts).get()).first;
    Future<List<Entry>> all() => db.select(db.entries).get();
    expect((await some()).length, inExclusiveRange(0, 1000));
    expect(await worth(some), await worth(all));
    // Balances set on different days, and one never.
    await db.customStatement('UPDATE accounts SET balance_at = balance_at - id * 5000000');
    await db.customStatement('UPDATE accounts SET balance_at = NULL WHERE id = (SELECT min(id) FROM accounts)');
    expect(await worth(some), await worth(all));
    await db.customStatement('UPDATE accounts SET balance_at = NULL');
    expect(await some(), isEmpty);
    expect(await worth(some), await worth(all));
  });

  testWidgets('the notes grid starts with a part and grows on the way down until every note is there', (t) async {
    final db = await pumpPage(t, const (Size(412, 915), false, 1.0), () => const NotesPage(), demo: false);
    await t.runAsync(() => seedLots(db, entries: 0, todos: 0, events: 0, notes: 130));
    await t.runAsync(() async {
      await db.customStatement(
        "INSERT INTO notes (title, body, updated_at) VALUES ('The last one', '', 5), ('Newest', '', 9000000000)",
      );
    });
    db.notifyUpdates({const TableUpdate('notes')});
    await settle(t);
    expect(find.text('Newest'), findsOneWidget);
    final first = find.byType(NoteCard, skipOffstage: false).evaluate().length;
    expect(first, lessThan(131));
    for (var i = 0; i < 60 && find.text('The last one').evaluate().isEmpty; i++) {
      await t.drag(find.byType(CustomScrollView), const Offset(0, -700));
      await settle(t);
    }
    expect(find.text('The last one'), findsOneWidget);
    expect(find.byType(NoteCard, skipOffstage: false).evaluate().length, 132);
    // A search looks through all of them, also those not drawn yet.
    await t.enterText(find.byType(TextField), 'the last one');
    await settle(t);
    expect(find.text('The last one'), findsWidgets);
    expect(find.byType(NoteCard, skipOffstage: false), findsOneWidget);
    await done(t, db);
  });
}

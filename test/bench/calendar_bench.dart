// What the Calendar costs in each view, with 2,000 made-up events, 60 of them repeating by a rule as imported ones do.
// Not part of the suite: flutter test test/bench/calendar_bench.dart
// The times are from a debug build on a PC; compare them with each other, not with a phone.
import 'package:drift/drift.dart' hide Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/calendar_model.dart';
import 'package:hub/apps/calendar/calendar_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

import '../perf_data.dart';

int _mid(List<int> l) => (l..sort())[l.length ~/ 2];

void main() {
  test('working out what happens when', () async {
    final db = AppDatabase(NativeDatabase.memory());
    await seedLots(db, entries: 0, todos: 0, notes: 0);
    await seedRules(db);
    final cals = {for (final c in await db.allCalendars().get()) c.id: c};
    final now = dateOnly(DateTime.now());
    for (final (name, from, to) in [
      ('day', now, addDays(now, 1)),
      ('week', weekStart(now), addDays(weekStart(now), 7)),
      ('month', monthGridStart(now), addDays(monthGridStart(now), 42)),
      ('year', DateTime(now.year), DateTime(now.year + 1)),
      ('agenda', now, addDays(now, 120)),
    ]) {
      final read = <int>[], work = <int>[];
      var n = 0, rows = 0;
      for (var i = 0; i < 9; i++) {
        final w = Stopwatch()..start();
        final events = await db.eventsBetween(from, to).get();
        read.add(w.elapsedMicroseconds);
        w.reset();
        n = expand(events, cals, from, to).length;
        work.add(w.elapsedMicroseconds);
        rows = events.length;
      }
      // ignore: avoid_print
      print('BENCH | $name | read ${_mid(read)} µs ($rows rows) | expand ${_mid(work)} µs ($n times)');
    }
    await db.close();
  });

  for (final (view, wide) in [
    ('Month', false),
    ('Week', false),
    ('3 days', false),
    ('Day', false),
    ('Year', false),
    ('Agenda', false),
    ('Week', true),
    ('Month', true),
  ]) {
    testWidgets('$view ${wide ? 'wide' : 'phone'}', (tester) async {
      tester.view.physicalSize = wide ? const Size(1400, 900) : const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final settings = AppSettings(db);
      await tester.runAsync(() async {
        await settings.load();
        await seedLots(db, entries: 0, notes: 0);
        await seedRules(db);
      });
      final opened = ValueNotifier(true);
      await tester.pumpWidget(
        Hub(
          db: db,
          settings: settings,
          child: MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ValueListenableBuilder(
              valueListenable: opened,
              builder: (_, open, _) => open ? const CalendarPage() : const SizedBox(),
            ),
          ),
        ),
      );
      Future<void> settle(int frames) async {
        for (var i = 0; i < frames; i++) {
          await tester.pump(const Duration(milliseconds: 60));
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        }
      }

      await settle(20);
      Future<void> pick(String view) async {
        if (wide) {
          await tester.tap(find.text(view).first);
        } else {
          await tester.tap(find.byTooltip('View'));
          await settle(6);
          await tester.tap(find.text(view).last, warnIfMissed: false);
        }
      }

      final open = <int>[], to = <int>[], next = <int>[], pickDay = <int>[0], write = <int>[];
      final other = view == 'Day' ? 'Agenda' : 'Day';
      for (var i = 0; i < 6; i++) {
        opened.value = false;
        await settle(2);
        final w = Stopwatch()..start();
        opened.value = true;
        await settle(12);
        if (i > 0) open.add(w.elapsedMilliseconds);
      }
      for (var i = 0; i < 6; i++) {
        await pick(other);
        await settle(12);
        final w = Stopwatch()..start();
        await pick(view);
        await settle(12);
        if (i > 0) to.add(w.elapsedMilliseconds);
      }
      for (var i = 0; i < 6; i++) {
        final w = Stopwatch()..start();
        await tester.tap(find.byTooltip('Next'));
        await settle(10);
        if (i > 0) next.add(w.elapsedMilliseconds);
      }
      if (view == 'Month') {
        for (var i = 0; i < 6; i++) {
          final w = Stopwatch()..start();
          await tester.tap(find.text('${11 + i}').first, warnIfMissed: false);
          await settle(6);
          if (i > 0) pickDay.add(w.elapsedMilliseconds);
        }
      }
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => addOne(db, i));
        final w = Stopwatch()..start();
        db.notifyUpdates({const TableUpdate('events'), const TableUpdate('todos')});
        await settle(6);
        if (i > 0) write.add(w.elapsedMilliseconds);
      }
      // ignore: avoid_print
      print(
        'BENCH | $view ${wide ? 'wide' : 'phone'} | open page ${_mid(open)} ms | to this view ${_mid(to)} ms | '
        'next ${_mid(next)} ms | pick a day ${_mid(pickDay)} ms | write ${_mid(write)} ms',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(db.close);
      await tester.pump(const Duration(seconds: 1));
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}

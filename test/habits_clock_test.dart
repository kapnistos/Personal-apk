// Habit numbers and order, and alarms and the timer after Undo.
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/clock/alarms.dart';
import 'package:hub/apps/clock/clock_page.dart';
import 'package:hub/apps/habits/habit_stats.dart';
import 'package:hub/apps/habits/habits_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';

import 'tasks_test.dart' show pumpWithDb, settle;

Habit habit({DateTime? created}) => Habit(
  id: 1,
  name: 'Read',
  icon: 'book',
  color: 0xFF1F7A5A,
  days: '1111111',
  remindAt: '',
  archived: false,
  position: 0,
  createdAt: created ?? DateTime(2024),
);

Widget Function(AppDatabase, AppSettings) app(Widget home) =>
    (db, s) => Hub(
      db: db,
      settings: s,
      child: MaterialApp(home: home),
    );

void main() {
  final today = DateTime(2026, 12, 9);
  Set<String> last(int n) => {for (var i = 0; i < n; i++) AppDatabase.dayKey(addDays(today, -i))};

  test('a habit started three days ago and never missed is at 100%', () {
    final h = habit(created: DateTime(2026, 12, 7, 18));
    expect(habitConsistency(h, last(3), today), (completed: 3, due: 3));
    expect(computeHabitOverview([h], {for (final d in last(3)) (1, d)}, today).percent, 100);
    // Older days ticked by hand count from there.
    expect(habitConsistency(h, {AppDatabase.dayKey(DateTime(2026, 11, 30))}, today), (completed: 1, due: 10));
    expect(habitConsistency(habit(), last(15), today), (completed: 15, due: 30));
  });

  test('a streak of more than 400 days keeps counting', () {
    expect(habitStreak(habit(), last(500), now: today), 500);
    expect(habitStreak(habit(), {}, now: today), 0);
  });

  test('habits keep the order they were dragged into', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final ids = [
      for (final n in ['a', 'b', 'c']) await db.saveHabit(HabitsCompanion.insert(name: n, color: 1)),
    ];
    await saveHabitOrder(db, [ids[2], ids[0], ids[1]]);
    expect((await db.watchHabits().first).map((h) => h.name), ['c', 'a', 'b']);
  });

  testWidgets('a new habit comes last, and a day without habits is not "All done"', (tester) async {
    await pumpWithDb(tester, app(const HabitsPage()), (db) async {
      final other = DateTime.now().weekday % 7; // The weekday after today, from 0.
      // In one go: a second write would wait for the page's own query, which only runs on a pump.
      await tester.runAsync(
        () => db.batch(
          (b) => b.insertAll(db.habits, [
            for (final (n, at) in [('Read', 1), ('Swim', 0)])
              HabitsCompanion.insert(
                name: n,
                color: 0xFF1F7A5A,
                position: Value(at),
                days: Value([for (var i = 0; i < 7; i++) i == other ? '1' : '0'].join()),
              ),
          ]),
        ),
      );
      await settle(tester);
      expect(find.text('Nothing planned today'), findsOneWidget);
      await tester.tap(find.text('Reorder'));
      await settle(tester);
      expect(find.byIcon(Icons.drag_indicator_rounded), findsNWidgets(2));
      Navigator.of(tester.element(find.byType(HabitOrder))).pop();
      await settle(tester);
      await tester.tap(find.text('New habit'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'Walk');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await settle(tester);
      final all = (await tester.runAsync(() => db.select(db.habits).get()))!
        ..sort((a, b) => a.position.compareTo(b.position));
      expect(all.map((h) => h.name), ['Swim', 'Read', 'Walk']);
    });
  });

  test('Undo of a deleted alarm leaves the others alone, also when its number is taken', () {
    const gone = Alarm(id: 1, minutes: 420, label: 'Gym');
    const other = Alarm(id: 2, minutes: 480, on: false);
    expect(withAlarmBack(const [other], gone).map((a) => (a.id, a.on)), [(2, false), (1, true)]);
    final back = withAlarmBack(const [Alarm(id: 1, minutes: 500), other], gone);
    expect(back.map((a) => a.id).toSet(), {1, 2, 3});
    expect(back.last.label, 'Gym');
  });

  testWidgets('delete an alarm from its sheet, change another, undo', (tester) async {
    late AppSettings settings;
    await pumpWithDb(
      tester,
      (db, s) {
        settings = s;
        s.setRaw(
          alarmsKey,
          writeAlarms(const [Alarm(id: 1, minutes: 420, days: 0x7f), Alarm(id: 2, minutes: 480, days: 0x7f)]),
        );
        return app(const ClockPage())(db, s);
      },
      (db) async {
        await settle(tester);
        await tester.tap(find.text('07:00'));
        await settle(tester);
        await tester.ensureVisible(find.text('Delete alarm'));
        await tester.tap(find.text('Delete alarm'));
        await settle(tester);
        await settle(tester); // The sheet has gone too.
        expect(find.text('07:00'), findsNothing);
        await tester.tap(find.byType(Switch).last);
        await settle(tester);
        await tester.tap(find.text('Undo'));
        await settle(tester);
        expect(readAlarms(settings.raw(alarmsKey)).map((a) => (a.id, a.on)), [(1, true), (2, false)]);
      },
    );
  });

  testWidgets('a cancelled timer comes back with Undo', (tester) async {
    late AppSettings settings;
    final raw = jsonEncode(const ClockTimer(endsAt: 0, total: 600000, pausedLeft: 300000).toJson());
    await pumpWithDb(
      tester,
      (db, s) {
        settings = s;
        s.setRaw(timerKey, raw);
        return app(const ClockPage(initial: ClockView.timer))(db, s);
      },
      (db) async {
        await settle(tester);
        expect(find.text('05:00'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await settle(tester);
        expect(settings.raw(timerKey), '');
        await tester.tap(find.text('Undo'));
        await settle(tester);
        expect(settings.raw(timerKey), raw);
      },
    );
  });

  testWidgets('"Done" makes room for a new timer after a minute', (tester) async {
    await pumpWithDb(
      tester,
      (db, s) {
        // Ran out 59.5 seconds ago.
        final end = DateTime.now().millisecondsSinceEpoch - 59500;
        s.setRaw(timerKey, jsonEncode(ClockTimer(endsAt: end, total: 60000).toJson()));
        return app(const ClockPage(initial: ClockView.timer))(db, s);
      },
      (db) async {
        expect(find.text('Done'), findsOneWidget);
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 700)));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        expect(find.text('Start'), findsOneWidget);
      },
    );
  });

  testWidgets('a long stopwatch fits a small phone', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpWithDb(
      tester,
      (db, s) {
        s.setRaw(stopwatchKey, jsonEncode({'before': 36309000, 'laps': <int>[]}));
        return app(const ClockPage(initial: ClockView.stopwatch))(db, s);
      },
      (db) async {
        await settle(tester);
        final text = find.text('10:05:09.0');
        final box = tester.getSize(find.ancestor(of: text, matching: find.byType(FittedBox)).first);
        expect(box.width, lessThanOrEqualTo(280));
        expect(tester.getSize(text).height, lessThan(120), reason: 'one line');
      },
    );
  });
}

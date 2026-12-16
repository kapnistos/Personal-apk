import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/automations.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/notification_ids.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/core/weekly_review.dart';
import 'package:hub/shell/automations_page.dart';
import 'package:hub/shell/week_review_page.dart';

void main() {
  final week = (start: DateTime(2026, 12, 14), end: DateTime(2026, 12, 21));
  // The review on Sunday evening; "now" is that Sunday at noon.
  final at = DateTime(2026, 12, 20, 19);
  final now = DateTime(2026, 12, 20, 12);

  group('the line', () {
    const gym = [(name: 'Gym', done: 3, target: 4)];
    String text({
      int done = 14,
      int? spent = 21200,
      int? usual = 26000,
      List<HabitWeek> habits = gym,
      int events = 5,
      int tasks = 0,
      bool hide = false,
    }) => reviewText(
      done: done,
      spentCents: spent,
      usualCents: usual,
      habits: habits,
      nextEvents: events,
      nextTasks: tasks,
      hideAmounts: hide,
    );

    test('every piece, in order', () {
      expect(text(), '14 tasks done · €212 spent (usual €260) · Gym 3 of 4 · 5 events next week');
      expect(
        text(done: 1, events: 1, tasks: 2),
        '1 task done · €212 spent (usual €260) · Gym 3 of 4 · 1 event next week · 2 tasks due next week',
      );
    });

    test('no usual week yet, nothing spent, and many habits', () {
      expect(text(usual: null), '14 tasks done · €212 spent · Gym 3 of 4 · 5 events next week');
      expect(text(done: 0, spent: 0), startsWith('Nothing spent (usual €260) · '));
      expect(
        text(
          habits: const [
            (name: 'Gym', done: 3, target: 4),
            (name: 'Read', done: 5, target: 7),
            (name: 'Walk', done: 2, target: 2),
          ],
        ),
        contains(' · habits 10 of 13 · '),
      );
    });

    test('hidden amounts and no money leave the money out', () {
      expect(text(hide: true), '14 tasks done · Gym 3 of 4 · 5 events next week');
      expect(text(spent: null), '14 tasks done · Gym 3 of 4 · 5 events next week');
    });

    test('a review days away, or no money ever recorded, says nothing about money', () {
      final r = WeekReview(start: week.start, end: week.end, spentCents: 21200, usualCents: 26000, hasMoney: true);
      expect(reviewLine(r), '€212 spent (usual €260)');
      expect(reviewLine(r, money: false), 'A quiet week');
      expect(reviewLine(WeekReview(start: week.start, end: week.end)), 'A quiet week');
    });

    test('a week with nothing in it', () {
      expect(text(done: 0, spent: null, habits: const [], events: 0), 'A quiet week');
    });
  });

  group('the week', () {
    test('Monday, Saturday and Sunday weeks', () {
      final sunday = DateTime(2026, 12, 20);
      expect(reviewWeek(sunday), (DateTime(2026, 12, 14), DateTime(2026, 12, 21)));
      expect(reviewWeek(sunday, firstDay: DateTime.sunday), (DateTime(2026, 12, 13), DateTime(2026, 12, 20)));
      expect(reviewWeek(sunday, firstDay: DateTime.saturday), (DateTime(2026, 12, 19), DateTime(2026, 12, 26)));
      // A review on the first day of a week looks back at the week that just ended.
      expect(reviewWeek(DateTime(2026, 12, 21, 9)), (DateTime(2026, 12, 14), DateTime(2026, 12, 21)));
      expect(reviewWeek(DateTime(2026, 12, 19), firstDay: DateTime.saturday).$1, DateTime(2026, 12, 12));
    });

    test('summer time starting or ending inside the week keeps whole days', () {
      for (final day in [DateTime(2027, 3, 28, 19), DateTime(2027, 10, 31, 19)]) {
        for (final first in [DateTime.monday, DateTime.saturday, DateTime.sunday]) {
          final (start, end) = reviewWeek(day, firstDay: first);
          expect((start.hour, end.hour), (0, 0));
          expect(start.weekday, first);
          expect(end.weekday, first);
          expect(end.difference(start).inDays, anyOf(6, 7)); // 7 days of wall clock, one hour short or long.
        }
      }
      final next = nextReviewTime(DateTime(2027, 3, 27, 12), DateTime.sunday, (19, 0), null);
      expect(next, DateTime(2027, 3, 28, 19));
    });

    test('the next review: later today, next week once passed, after quiet hours', () {
      expect(nextReviewTime(now, DateTime.sunday, (19, 0), null), at);
      expect(nextReviewTime(DateTime(2026, 12, 20, 20), DateTime.sunday, (19, 0), null), DateTime(2026, 12, 27, 19));
      expect(nextReviewTime(now, DateTime.wednesday, (9, 30), null), DateTime(2026, 12, 23, 9, 30));
      expect(nextReviewTime(now, DateTime.sunday, (23, 0), quietHours(defaultQuietHours)), DateTime(2026, 12, 21, 7));
    });

    test('settings: off by default, Sunday unless another day is picked', () {
      expect(ReviewSettings({}).time, isNull);
      expect(ReviewSettings({}).day, DateTime.sunday);
      expect(ReviewSettings({reviewKey: '19:00', reviewDayKey: '3'}).time, (19, 0));
      expect(ReviewSettings({reviewKey: '19:00', reviewDayKey: '3'}).day, DateTime.wednesday);
      expect(ReviewSettings({reviewKey: '25:00', reviewDayKey: '9'}).time, isNull);
      expect(ReviewSettings({reviewDayKey: '9'}).day, DateTime.sunday);
    });
  });

  /// A made-up week for Alex: two tasks done, spending, a gym habit and a little planned for next week.
  Future<AppDatabase> seeded() async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.delete(db.entries).go();
    await db.delete(db.habits).go();
    Future<void> done(String title, DateTime when) async {
      final id = await db.addTodo(title);
      await (db.update(
        db.todos,
      )..where((t) => t.id.equals(id))).write(TodosCompanion(done: const Value(true), completedAt: Value(when)));
    }

    await done('Hand in lab report', DateTime(2026, 12, 15, 16));
    await done('Call the dentist', DateTime(2026, 12, 18, 10));
    await done('Last week thing', DateTime(2026, 12, 10, 10));
    await db.addTodo('Essay draft', due: DateTime(2026, 12, 23));
    Future<void> spend(int cents, DateTime d) => db.addEntry(
      EntriesCompanion.insert(amountCents: cents, kind: EntryKind.expense, category: 'Groceries', date: d),
    );
    await spend(12000, DateTime(2026, 12, 15, 12));
    await spend(9200, DateTime(2026, 12, 19, 12));
    await spend(50000, DateTime(2026, 12, 20, 18)); // Dated after now: not booked yet.
    await spend(4000, DateTime(2026, 12, 22, 9)); // Next week.
    await spend(26000, DateTime(2026, 12, 8, 12));
    await spend(30000, DateTime(2026, 12, 1, 12));
    await spend(22000, DateTime(2026, 11, 24, 12));
    // 16-22 November has nothing recorded, so it does not pull the usual week down.
    final gym = await db.saveHabit(
      HabitsCompanion.insert(name: 'Gym', color: 0xFFC96442, days: const Value('1010101')),
    );
    for (final d in [14, 16, 18]) {
      await db.setHabitDone(gym, DateTime(2026, 12, d), true);
    }
    final cal = (await db.watchCalendars().first).first.id;
    await db.saveEvent(
      EventsCompanion.insert(
        calendarId: cal,
        title: 'Dentist',
        start: DateTime(2026, 12, 22, 10),
        end: DateTime(2026, 12, 22, 11),
      ),
    );
    await db.saveEvent(
      EventsCompanion.insert(
        calendarId: cal,
        title: 'Holiday',
        start: DateTime(2026, 12, 24),
        end: DateTime(2026, 12, 25),
        allDay: const Value(true),
      ),
    );
    return db;
  }

  group('from the database', () {
    test('the week in numbers, spending compared without future-dated payments', () async {
      final db = await seeded();
      final r = await loadWeekReview(db, at: at, now: now);
      expect((r.start, r.end), (week.start, week.end));
      expect(r.done.map((t) => t.title), ['Call the dentist', 'Hand in lab report']);
      expect(r.spentCents, 21200);
      expect(r.usualCents, 26000);
      expect(r.habits.single, (name: 'Gym', done: 3, target: 4));
      expect(r.nextEvents.map((o) => o.event.title), ['Dentist', 'Holiday']);
      expect(r.nextTasks.single.title, 'Essay draft');
      expect(
        reviewLine(r),
        '2 tasks done · €212 spent (usual €260) · Gym 3 of 4 · 2 events next week · 1 task due next week',
      );
      // Once the late payment is booked, it counts.
      final later = await loadWeekReview(db, at: at, now: DateTime(2026, 12, 20, 18, 30));
      expect(later.spentCents, 71200);
      await db.close();
    });

    test('off by default; when on it takes the place of the week ahead and names money only within a day', () async {
      final db = await seeded();
      var plan = await planAutomations(db, now: now);
      expect(plan.where((p) => p.id == weeklyReviewId), isEmpty);
      expect(plan.where((p) => p.title == 'Your week ahead'), hasLength(1));

      await db.writeSetting(reviewKey, '19:00');
      plan = await planAutomations(db, now: now);
      final n = plan.singleWhere((p) => p.id == weeklyReviewId);
      expect((n.at, n.title, n.payload), (at, 'Your week', 'review'));
      expect(n.body, contains('€212 spent (usual €260)'));
      expect(plan.where((p) => p.title == 'Your week ahead'), isEmpty);

      // Planned on Monday for the next Sunday: the spending could be stale by then.
      final early = (await planAutomations(
        db,
        now: DateTime(2026, 12, 14, 9),
      )).singleWhere((p) => p.id == weeklyReviewId);
      expect(early.body, isNot(contains('€')));
      expect(early.body, contains('Gym'));

      await db.writeSetting(hideAmountsKey, 'on');
      final hidden = (await planAutomations(db, now: now)).singleWhere((p) => p.id == weeklyReviewId);
      expect(hidden.body, isNot(contains('€')));
      await db.close();
    });
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('the Your week page shows the week, and hides amounts when asked', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = (await tester.runAsync(seeded))!;
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);
    Widget page() => Hub(
      db: db,
      settings: settings,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: WeekReviewPage(key: UniqueKey(), now: now),
      ),
    );
    await tester.pumpWidget(page());
    await settle(tester);
    expect(find.text('14 – 20 December'), findsOneWidget);
    expect(find.text('Hand in lab report'), findsOneWidget);
    expect(find.text('Last week thing'), findsNothing);
    expect(find.text('€212.00'), findsOneWidget);
    expect(find.textContaining('Usual week €260.00'), findsOneWidget);
    expect(find.textContaining('18% less than usual'), findsOneWidget);
    expect(find.text('3 of 4'), findsOneWidget);
    expect(find.text('Dentist'), findsOneWidget);
    expect(find.text('Essay draft'), findsOneWidget);

    await tester.runAsync(() => settings.setRaw(hideAmountsKey, 'on'));
    await tester.pumpWidget(page());
    await settle(tester);
    expect(find.text('€212.00'), findsNothing);
    expect(find.textContaining('less than usual'), findsNothing);
    expect(find.text('Hand in lab report'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });

  testWidgets('Notifications: the weekly review row, its day and time, and the way in without it', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(theme: buildTheme(Brightness.light), home: const NotificationsPage()),
      ),
    );
    await settle(tester);
    expect(find.text('Weekly review'), findsOneWidget);
    expect(
      tester
          .widget<SwitchListTile>(
            find.byWidgetPredicate((w) => w is SwitchListTile && w.key == const ValueKey(reviewKey)),
          )
          .value,
      isFalse,
    );
    expect(find.byKey(const ValueKey('$reviewDayKey.set')), findsNothing);
    expect(find.text('Week ahead'), findsOneWidget);
    expect(find.text("Open this week's review"), findsOneWidget);

    await tester.runAsync(() => settings.setRaw(reviewKey, reviewSuggestedTime));
    await tester.pump();
    expect(find.byKey(const ValueKey('$reviewDayKey.set')).first, findsOneWidget);
    expect(find.text('Sunday'), findsOneWidget);
    expect(find.text('19:00'), findsOneWidget);
    expect(find.text('Off while the weekly review is on'), findsOneWidget);

    await tester.runAsync(() => settings.setRaw(reviewDayKey, '${DateTime.friday}'));
    await tester.runAsync(() => settings.setRaw(reviewKey, '23:30'));
    await tester.pump();
    expect(find.text('Friday'), findsOneWidget);
    expect(find.byKey(const ValueKey('$reviewKey.quiet')).first, findsOneWidget);

    await tester.tap(find.text("Open this week's review"));
    await settle(tester);
    expect(find.byType(WeekReviewPage), findsOneWidget);
    expect(find.text('Nothing ticked off this week'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });
}

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/clock/alarms.dart';
import 'package:hub/apps/clock/clock_page.dart';
import 'package:hub/apps/clock/first_event.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/reminders.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

void main() {
  late AppDatabase db;
  late int study, work;
  // Thursday 10 December 2026, 22:00.
  final now = DateTime(2026, 12, 10, 22);
  const w = WakeSettings(on: true);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    study = await db.saveCalendar(CalendarsCompanion.insert(name: 'Lectures', color: 1));
    work = await db.saveCalendar(CalendarsCompanion.insert(name: 'Shop', color: 2));
  });
  tearDown(() => db.close());

  Future<int> event(String title, DateTime start, {int? cal, bool allDay = false, String repeat = 'none'}) =>
      db.saveEvent(
        EventsCompanion.insert(
          calendarId: cal ?? study,
          title: title,
          start: start,
          end: start.add(const Duration(hours: 1)),
          allDay: Value(allDay),
          repeat: Value(repeat),
        ),
      );
  Future<List<PlannedRing>> plan(WakeSettings w, [DateTime? at]) => planWake(db, {wakeKey: w.write()}, at ?? now);
  Future<({String title, String why})> says(WakeSettings w, [DateTime? at]) async =>
      describeWake(await wakeDays(db, w, at ?? now), w, at ?? now);

  test('rings the chosen time before the first timed event, and moves or stops with it', () async {
    await event('Holiday', DateTime(2026, 12, 11), allDay: true);
    final id = await event('Algebra', DateTime(2026, 12, 11, 9));
    final second = await event('Physics', DateTime(2026, 12, 11, 11));
    expect((await plan(w)).single.at, DateTime(2026, 12, 11, 7, 30));
    expect((await says(w)).title, 'Tomorrow at 07:30');
    expect((await says(w)).why, '1 h 30 min before Algebra at 09:00.');

    await db.updateEvent((await db.eventById(id))!.copyWith(start: DateTime(2026, 12, 11, 10)));
    expect((await plan(w)).single.at, DateTime(2026, 12, 11, 8, 30));

    await db.deleteEvent(id);
    expect((await plan(w)).single.at, DateTime(2026, 12, 11, 9, 30));
    await db.deleteEvent(second);
    expect(await plan(w), isEmpty);
    final said = await says(w);
    expect(said.title, 'Nothing to ring for');
    expect(said.why, contains('Nothing rings tomorrow'));
  });

  test('stays between the earliest and latest time and says so', () async {
    await event('Swim', DateTime(2026, 12, 11, 7));
    await event('Seminar', DateTime(2026, 12, 12, 15));
    final rings = await plan(w);
    expect(rings.map((r) => r.at), [DateTime(2026, 12, 11, 6), DateTime(2026, 12, 12, 10)]);
    expect((await says(w)).why, contains('earliest time'));
    expect((await says(w, DateTime(2026, 12, 11, 12))).why, contains('Your latest time'));
  });

  test('an event before the earliest time is not used, and the page names it', () async {
    await event('Flight', DateTime(2026, 12, 11, 5));
    expect(await plan(w), isEmpty);
    expect((await says(w)).why, contains('Flight at 05:00 is not counted'));
  });

  test('only the chosen weekdays and calendars count, also a calendar that is hidden', () async {
    await event('Lecture', DateTime(2026, 12, 7, 9), repeat: 'daily');
    await event('Shift', DateTime(2026, 12, 11, 8), cal: work);
    final weekdays = await plan(const WakeSettings(on: true, days: 0x1f));
    expect(weekdays.map((r) => r.at.weekday).toSet(), {1, 2, 3, 4, 5});
    expect(weekdays.first.at, DateTime(2026, 12, 11, 6, 30));
    final only = WakeSettings(on: true, calendars: {study});
    expect((await plan(only)).first.at, DateTime(2026, 12, 11, 7, 30));
    final cal = (await db.allCalendars().get()).firstWhere((c) => c.id == study);
    await db.updateCalendar(cal.copyWith(visible: false));
    expect((await plan(only)).first.at, DateTime(2026, 12, 11, 7, 30));
    expect((await plan(w)).map((r) => r.title), ['08:00 Shift']);
  });

  test('off by default, survives broken settings, keeps its lead over the clock change', () async {
    await event('Lecture', DateTime(2027, 3, 28, 9));
    final before = DateTime(2027, 3, 27, 20);
    expect(await planWake(db, const {}, before), isEmpty);
    expect(await planWake(db, const {wakeKey: '['}, before), isEmpty);
    expect((await plan(w, before)).single.at, DateTime(2027, 3, 28, 7, 30));
  });

  test('is in the reminder plan as an alarm, and one that rings is not taken away as finished', () async {
    await event('Lecture', DateTime(2026, 12, 1, 9), repeat: 'daily');
    await db.writeSetting(wakeKey, w.write());
    final rings = (await planReminders(db, now)).where((r) => r.alarm).toList();
    expect(rings.length, greaterThan(10));
    expect(rings.map((r) => r.id).toSet().length, rings.length);
    // The next morning, while it rings: the day after has another id.
    final ringing = rings.first;
    final later = await planReminders(db, ringing.at.add(const Duration(minutes: 1)));
    expect(later.map((r) => r.id), isNot(contains(ringing.id)));
    expect(await finishedNotifications(db, {ringing.id}, ringing.at), isEmpty);
    // Snoozed, it rings again although it is none of the listed alarms.
    final z = {
      snoozeKey: writeSnoozes([Snooze(now.add(const Duration(minutes: 9)), 'Alarm', alarm: wakeAlarmId)]),
    };
    expect(planAlarms(z, now), hasLength(1));
  });

  testWidgets('the Clock page says when and why, and can be set up from the switch', (t) async {
    final settings = AppSettings(db);
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    final start = DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 9);
    await t.runAsync(() async {
      await event('Algebra', start);
      await settings.load();
    });
    await t.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(theme: buildTheme(Brightness.light), home: const ClockPage()),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump(const Duration(milliseconds: 80));
      }
    }

    await settle();
    expect(find.textContaining('Off. An alarm'), findsOneWidget);
    await t.tap(find.byType(Switch));
    await settle();
    await t.ensureVisible(find.text('Switch on'));
    await t.tap(find.text('Switch on'));
    await settle();
    expect(find.text('Tomorrow at 07:30'), findsOneWidget);
    expect(find.textContaining('before Algebra at 09:00'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  });
}

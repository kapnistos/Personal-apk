import 'dart:async';

// The calendar under a finger: moving and drawing events, pulling the month open, one date of a series.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/calendar_model.dart';
import 'package:hub/apps/calendar/calendar_page.dart';
import 'package:hub/apps/calendar/event_editor.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/format.dart';
import 'package:intl/intl.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);

void main() {
  personalEdition = false;
  final today = dateOnly(DateTime.now());

  Future<void> add(
    WidgetTester t,
    AppDatabase db,
    DateTime start, {
    Duration length = const Duration(hours: 1),
    String repeat = 'none',
  }) async {
    await t.runAsync(() async {
      final cal = (await db.allCalendars().get()).first;
      await db.saveEvent(
        EventsCompanion.insert(
          calendarId: cal.id,
          title: 'Gym',
          start: start,
          end: start.add(length),
          repeat: Value(repeat),
        ),
      );
    });
    await settle(t);
  }

  Future<List<Event>> all(WidgetTester t, AppDatabase db) async =>
      (await t.runAsync(() => db.select(db.events).get()))!;

  Future<void> view(WidgetTester t, String name) async {
    await t.tap(find.byTooltip('View'));
    await settle(t);
    await t.tap(find.text(name).last);
    await settle(t);
  }

  /// Holds [at], moves by [by] in small steps, and lets go.
  Future<void> holdAndDrag(WidgetTester t, Offset at, Offset by) async {
    final g = await t.startGesture(at);
    await t.pump(const Duration(milliseconds: 600));
    for (var i = 0; i < 10; i++) {
      await g.moveBy(by / 10);
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await settle(t);
  }

  /// An hour that is on the screen when the day view opens at the current time.
  final hour = (DateTime.now().hour + 1).clamp(2, 17);
  final ten = DateTime(today.year, today.month, today.day, hour);

  testWidgets('holding an event moves it, in quarters, and undo puts it back', (t) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await add(t, db, ten);
    await view(t, 'Day');
    // An hour is 52 high: 80 down is an hour and a half.
    await holdAndDrag(t, t.getCenter(find.text('Gym')), const Offset(0, 80));
    var e = (await all(t, db)).single;
    expect(e.start, ten.add(const Duration(minutes: 90)));
    expect(e.end.difference(e.start), const Duration(hours: 1));
    await t.tap(find.text('Undo'));
    await settle(t);
    e = (await all(t, db)).single;
    expect(e.start, ten);
    await done(t, db);
  });

  testWidgets('holding the lower edge makes it longer', (t) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await add(t, db, ten);
    await view(t, 'Day');
    final block = t.getRect(find.ancestor(of: find.text('Gym'), matching: find.byType(InkWell)).first);
    await holdAndDrag(t, block.bottomCenter - const Offset(0, 4), const Offset(0, 52));
    final e = (await all(t, db)).single;
    expect(e.start, ten);
    expect(e.end, ten.add(const Duration(hours: 2)));
    await done(t, db);
  });

  testWidgets('an event from the evening before moves and grows by its part after midnight', (t) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    final start = DateTime(today.year, today.month, today.day - 1, 22);
    await add(t, db, start, length: ten.add(const Duration(hours: 1)).difference(start));
    await view(t, 'Day');
    Offset lowerEdge() =>
        t.getRect(find.ancestor(of: find.text('Gym'), matching: find.byType(InkWell)).first).bottomCenter;
    await holdAndDrag(t, lowerEdge() - const Offset(0, 40), const Offset(0, 52));
    var e = (await all(t, db)).single;
    expect(e.start, start.add(const Duration(hours: 1)));
    expect(e.end, ten.add(const Duration(hours: 2)));
    await t.pump(const Duration(seconds: 1));
    await holdAndDrag(t, lowerEdge() - const Offset(0, 4), const Offset(0, -52));
    e = (await all(t, db)).single;
    expect(e.start, start.add(const Duration(hours: 1)));
    expect(e.end, ten.add(const Duration(hours: 1)));
    await done(t, db);
  });

  testWidgets('the agenda lists what began yesterday and still goes on under today', (t) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await t.runAsync(() async {
      final cal = (await db.allCalendars().get()).first;
      await db.saveEvent(
        EventsCompanion.insert(
          calendarId: cal.id,
          title: 'Fair',
          start: addDays(today, -1),
          end: addDays(today, 2),
          allDay: const Value(true),
        ),
      );
    });
    await view(t, 'Agenda');
    await t.tap(find.text('Show earlier'));
    await settle(t);
    expect(find.text('Day 1 of 3'), findsOneWidget);
    expect(find.text('Day 2 of 3'), findsOneWidget);
    expect(find.text('Nothing planned today'), findsNothing);
    await done(t, db);
  });

  testWidgets('a clash offers the next free time that day', (t) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await add(t, db, ten);
    await add(t, db, ten.add(const Duration(minutes: 90)));
    unawaited(openEventEditor(t.element(find.byType(CalendarPage)), start: ten, title: 'Read'));
    await settle(t);
    final free = DateFormat.Hm().format(ten.add(const Duration(minutes: 150)));
    await t.tap(find.text('Free at $free'));
    await settle(t);
    expect(find.textContaining('At the same time'), findsNothing);
    await t.tap(find.text('Save'));
    await settle(t);
    final e = (await all(t, db)).firstWhere((e) => e.title == 'Read');
    expect(e.start, ten.add(const Duration(minutes: 150)));
    expect(e.end.difference(e.start), const Duration(hours: 1));
    await done(t, db);
  });

  testWidgets('a day in the month says what is on it to a screen reader', (t) async {
    final handle = t.ensureSemantics();
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await add(t, db, ten);
    expect(find.bySemanticsLabel('${DateFormat('EEEE d MMMM').format(today)}, today, 1 event'), findsOneWidget);
    handle.dispose();
    await done(t, db);
  });

  testWidgets('the details of an event can be copied', (t) async {
    final copied = <Object?>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text']);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final db = await pumpPage(t, (const Size(320, 640), false, 2.0), () => const CalendarPage(), demo: false);
    await add(t, db, ten);
    final e = (await all(t, db)).single;
    final o = Occurrence(e, e.start, e.end, const Color(0xFF3A78C9));
    unawaited(showEventDetails(t.element(find.byType(CalendarPage)), o));
    await settle(t);
    await t.ensureVisible(find.byTooltip('Copy details'));
    await t.tap(find.byTooltip('Copy details'));
    await settle(t);
    expect(copied, [eventText(o)]);
    expect(copied.single, startsWith('Gym\n${DateFormat('EEEE d MMMM').format(today)}, '));
    await done(t, db);
  });

  testWidgets('holding an empty place draws a new event', (t) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await add(t, db, ten);
    await view(t, 'Day');
    final block = t.getRect(find.ancestor(of: find.text('Gym'), matching: find.byType(InkWell)).first);
    await holdAndDrag(t, block.bottomCenter + const Offset(0, 30), const Offset(0, 104));
    expect(find.text('New event'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, 'Read');
    await settle(t);
    await t.tap(find.text('Save'));
    await settle(t);
    final e = (await all(t, db)).firstWhere((e) => e.title == 'Read');
    expect(e.start, ten.add(const Duration(minutes: 90)));
    expect(e.end.difference(e.start).inMinutes, greaterThanOrEqualTo(105));
    await done(t, db);
  });

  testWidgets('moving one date of a series asks which, and leaves the others', (t) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await add(t, db, ten, repeat: 'daily');
    await view(t, 'Day');
    await holdAndDrag(t, t.getCenter(find.text('Gym')), const Offset(0, 52));
    expect(find.text('Move which ones?'), findsOneWidget);
    await t.tap(find.text('Only this one'));
    await settle(t, 8);
    final events = await all(t, db);
    expect(events, hasLength(2));
    expect(events.last.start, ten.add(const Duration(hours: 1)));
    expect(events.last.repeat, 'none');
    expect(events.first.skips, isNotEmpty);
    await done(t, db);
  });

  testWidgets('editing a later date of a series shows that date and asks which to change', (t) async {
    final later = ten.add(const Duration(days: 7));
    final db = await pumpPage(
      t,
      _phone,
      () => Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            final e = (await db0!.select(db0!.events).get()).first;
            if (context.mounted) await openEventEditor(context, event: e, at: addDays(e.start, 7));
          },
          child: const Text('open'),
        ),
      ),
      demo: false,
    );
    db0 = db;
    await add(t, db, ten, repeat: 'weekly');
    await t.tap(find.text('open'));
    await settle(t, 8);
    expect(
      find.text(DateFormat(later.year == today.year ? 'EEE d MMM' : 'EEE d MMM y').format(later)),
      findsNWidgets(later.hour == 23 ? 1 : 2),
    );
    await t.enterText(find.byType(TextField).first, 'Swim');
    await settle(t);
    await t.tap(find.text('Save'));
    await settle(t, 6);
    expect(find.text('Change which ones?'), findsOneWidget);
    await t.tap(find.text('This and the ones after'));
    await settle(t, 8);
    final events = await all(t, db);
    expect(events.map((e) => e.title), ['Gym', 'Swim']);
    expect(events.last.start, later);
    expect(events.last.repeat, 'weekly');
    expect(describeRepeat('weekly', events.first.rule), contains('until'));
    await done(t, db);
  });

  testWidgets('pulling the month down shows the names, and it follows the finger', (t) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await add(t, db, ten);
    final handle = find.bySemanticsLabel('Show the whole month');
    final closed = t.getCenter(handle).dy;
    final g = await t.startGesture(t.getCenter(handle));
    await g.moveBy(const Offset(0, 30));
    await g.moveBy(const Offset(0, 60));
    await t.pump();
    expect(t.getCenter(handle).dy, greaterThan(closed + 40));
    await g.moveBy(const Offset(0, 200));
    await g.up();
    await t.pumpAndSettle();
    expect(find.bySemanticsLabel('Show the chosen day'), findsOneWidget);
    // A tap on the name opens its day.
    final name = t.getCenter(find.text('Gym').last);
    expect(name.dy, lessThan(t.getCenter(find.bySemanticsLabel('Show the chosen day')).dy));
    await t.tapAt(name);
    await settle(t, 6);
    expect(find.text('All day'), findsNothing);
    expect(find.text(DateFormat('EEE d MMMM').format(today)), findsOneWidget);
    await done(t, db);
  });

  testWidgets('a month in the year opens', (t) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await view(t, 'Year');
    expect(find.text('${today.year}'), findsOneWidget);
    await t.tap(find.text('March'));
    await settle(t, 6);
    expect(find.text('March'), findsOneWidget);
    expect(find.text('Nothing planned'), findsOneWidget);
    await done(t, db);
  });

  testWidgets('a task due today shows under its day and can be ticked off', (t) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await t.runAsync(() => db.into(db.todos).insert(TodosCompanion.insert(title: 'Pay rent', due: Value(today))));
    await settle(t);
    expect(find.text('Pay rent').hitTestable(), findsOneWidget);
    await t.tap(find.byTooltip('Done'));
    await settle(t);
    expect((await t.runAsync(() => db.select(db.todos).get()))!.single.done, isTrue);
    await done(t, db);
  });

  test('weeks and their numbers', () {
    expect(weekNumber(DateTime(2026, 12, 31)), 53);
    expect(weekNumber(DateTime(2027, 1, 3)), 53);
    expect(weekNumber(DateTime(2027, 1, 4)), 1);
    expect(weekStart(DateTime(2026, 12, 10), firstDay: DateTime.sunday), DateTime(2026, 12, 6));
    expect(weeksIn(DateTime(2027, 2)), 4);
    expect(weeksIn(DateTime(2026, 12)), 5);
    expect(weeksIn(DateTime(2027, 5)), 6);
  });

  test('a time in the title', () {
    final now = DateTime(2026, 12, 10, 9); // a Thursday
    final lunch = whenInTitle('Lunch with Sam friday 13:00-14:30', now: now)!;
    expect(lunch.title, 'Lunch with Sam');
    expect(lunch.start, DateTime(2026, 12, 11, 13));
    expect(lunch.end, DateTime(2026, 12, 11, 14, 30));
    final call = whenInTitle('Call tomorrow from 1 to 3pm', now: now)!;
    expect((call.title, call.start, call.end), ('Call', DateTime(2026, 12, 11, 13), DateTime(2026, 12, 11, 15)));
    expect(whenInTitle('Holiday tomorrow', now: now)!.allDay, isTrue);
    expect(whenInTitle('Read chapters 3-5', now: now), isNull);
    expect(whenInTitle('Dentist', now: now), isNull);
    // A time alone is on the day that was picked.
    final picked = DateTime(2026, 12, 25, 9);
    expect(whenInTitle('Dinner 19:30', now: now, on: picked)!.start, DateTime(2026, 12, 25, 19, 30));
    expect(whenInTitle('Dinner tomorrow 19:30', now: now, on: picked)!.start, DateTime(2026, 12, 11, 19, 30));
    expect(whenInTitle('Early run 7:00', now: now, on: now)!.start, DateTime(2026, 12, 11, 7));
  });

  test('the link of an online meeting', () {
    Event e(String location, [String notes = '']) => Event(
      id: 1,
      calendarId: 1,
      title: 'x',
      location: location,
      notes: notes,
      start: today,
      end: today,
      allDay: false,
      repeat: 'none',
    );
    expect(meetingLink(e('https://tue-nl.zoom.us/j/123'))?.host, 'tue-nl.zoom.us');
    expect(meetingLink(e('Room 4', 'Join: https://meet.google.com/abc-defg.'))?.host, 'meet.google.com');
    expect(meetingLink(e('https://example.com/zoom.us')), isNull);
  });
}

AppDatabase? db0;

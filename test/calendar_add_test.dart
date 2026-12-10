// Adding events must always work: by hand and from the AI, even when no calendar of your own is left
// (deleted, or removed by a sync or an import). Also repeats every two weeks and all-day switching.
import 'package:drift/drift.dart' show TableUpdate, Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/apps/calendar/calendar_model.dart';
import 'package:hub/apps/calendar/calendar_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/reminders.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);

/// What a phone looked like after its own calendars went: only a subscribed one is left.
Future<void> _loseOwnCalendars(AppDatabase db, {bool keepFeed = true}) async {
  // Raw statements only, with one notice at the end: on a pumped page a drift write would start the page's
  // queries in the test's fake time, and the next write would wait for them.
  if (keepFeed) {
    await db.customStatement(
      "INSERT INTO calendars (name, color, visible, ics_url) VALUES ('Proton', ${0xFF6650AE}, 1, 'https://example.com/a.ics')",
    );
  }
  // As a sync tombstone does it: a plain delete, the events stay behind.
  await db.customStatement('DELETE FROM calendars WHERE ics_url IS NULL');
  db.notifyUpdates({TableUpdate.onTable(db.calendars)});
}

Event _event(String repeat, DateTime start, {Duration length = const Duration(hours: 1)}) => Event(
  id: 1,
  calendarId: 1,
  title: 'x',
  location: '',
  notes: '',
  start: start,
  end: start.add(length),
  allDay: false,
  repeat: repeat,
  remindMinutes: null,
);

void main() {
  personalEdition = false;

  group('ownCalendar', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('picks the preferred calendar, else the first visible one', () async {
      final cals = await db.watchCalendars().first;
      expect((await db.ownCalendar(cals[1].id)).id, cals[1].id);
      await db.saveCalendar(cals[0].toCompanion(false).copyWith(visible: const Value(false)));
      expect((await db.ownCalendar()).id, cals[1].id, reason: 'a hidden calendar is not the default');
      expect((await db.ownCalendar(999)).id, cals[1].id, reason: 'a missing calendar falls back');
      expect((await db.watchCalendars().first).length, 3, reason: 'nothing new is made');
    });

    test('brings Personal back when none is left, and its events with it', () async {
      final personal = (await db.watchCalendars().first).first;
      await db.saveEvent(
        EventsCompanion.insert(
          calendarId: personal.id,
          title: 'Dentist',
          start: DateTime(2026, 12, 11, 9),
          end: DateTime(2026, 12, 11, 10),
        ),
      );
      await _loseOwnCalendars(db);
      final tomb = await db.customSelect("SELECT 1 FROM sync_tombstones WHERE gid = 'seed-personal'").get();
      expect(tomb, isNotEmpty, reason: 'the delete left a tombstone, as on the phone');
      expect(await db.watchEventsBetween(DateTime(2026, 12, 11), DateTime(2026, 12, 12)).first, isEmpty);

      final cal = await db.ownCalendar();
      expect((cal.name, cal.icsUrl), ('Personal', null));
      final gid = await db
          .customSelect('SELECT gid FROM calendars WHERE id = ?', variables: [Variable(cal.id)])
          .getSingle();
      expect(gid.read<String>('gid'), 'seed-personal', reason: 'merges with Personal on the other devices');
      expect(await db.customSelect("SELECT 1 FROM sync_tombstones WHERE gid = 'seed-personal'").get(), isEmpty);
      final back = await db.watchEventsBetween(DateTime(2026, 12, 11), DateTime(2026, 12, 12)).first;
      expect(back.map((e) => e.title), ['Dentist'], reason: 'the hidden event shows again');

      expect((await db.ownCalendar()).id, cal.id, reason: 'made once');
    });

    test('reminders skip events whose calendar is gone', () async {
      final personal = (await db.watchCalendars().first).first;
      await db.saveEvent(
        EventsCompanion.insert(
          calendarId: personal.id,
          title: 'Ghost',
          start: DateTime(2026, 12, 11, 9),
          end: DateTime(2026, 12, 11, 10),
          remindMinutes: const Value(15),
        ),
      );
      expect(await db.eventsWithReminders(), hasLength(1));
      await _loseOwnCalendars(db, keepFeed: false);
      expect(await db.eventsWithReminders(), isEmpty);
    });
  });

  group('AI event card', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('Allow works with no calendar of your own', () async {
      await _loseOwnCalendars(db);
      final a = AgentAction.fromJson({'type': 'event', 'title': 'Lunch', 'start': '2026-12-11T12:00'})!;
      expect(await a.resolve(db), isNull);
      final undo = await a.apply(db);
      final e = (await db.select(db.events).get()).single;
      final cal = (await db.watchCalendars().first).firstWhere((c) => c.id == e.calendarId);
      expect((e.title, cal.name, cal.icsUrl), ('Lunch', 'Personal', null));
      await undo();
      expect(await db.select(db.events).get(), isEmpty);
    });

    test('a time with an offset lands at the right local time', () async {
      final a = AgentAction.fromJson({'type': 'event', 'title': 'Call', 'start': '2026-12-11T11:00:00Z'})!;
      await a.apply(db);
      final e = (await db.select(db.events).get()).single;
      expect(e.start, DateTime.utc(2026, 12, 11, 11).toLocal());
      expect(e.start.isUtc, isFalse);
    });

    test('every two weeks repeats every two weeks', () async {
      final a = AgentAction.fromJson({
        'type': 'event',
        'title': 'Cleaning',
        'start': '2026-12-07T18:00',
        'repeat': 'biweekly',
      })!;
      await a.apply(db);
      final e = (await db.select(db.events).get()).single;
      expect(e.repeat, 'biweekly');
      expect(occurrences(e, DateTime(2026, 12, 1), DateTime(2027, 1, 10)), [
        DateTime(2026, 12, 7, 18),
        DateTime(2026, 12, 21, 18),
        DateTime(2027, 1, 4, 18),
      ]);
    });
  });

  group('repeats', () {
    test('biweekly jumps ahead from an old start', () {
      final e = _event('biweekly', DateTime(2020, 1, 6, 9));
      final got = occurrences(e, DateTime(2026, 12, 1), DateTime(2026, 12, 31));
      expect(got, isNotEmpty);
      for (final d in got) {
        expect(daysBetween(DateTime(2020, 1, 6), dateOnly(d)) % 14, 0);
        expect(d.hour, 9);
      }
      expect(got.length, 2);
    });

    test('every repeat has a name in the editor', () {
      for (final r in ['none', 'daily', 'weekly', 'biweekly', 'monthly', 'yearly']) {
        expect(repeatLabels.containsKey(r), isTrue, reason: r);
      }
    });
  });

  group('all day off', () {
    final now = DateTime(2026, 12, 10, 10, 20);
    test('an all-day event gets real times', () {
      expect(timesAfterAllDayOff(DateTime(2026, 12, 12), DateTime(2026, 12, 12), now), (
        DateTime(2026, 12, 12, 9),
        DateTime(2026, 12, 12, 10),
      ));
      expect(timesAfterAllDayOff(DateTime(2026, 12, 10), DateTime(2026, 12, 10), now), (
        DateTime(2026, 12, 10, 11),
        DateTime(2026, 12, 10, 12),
      ));
    });

    test('times picked before stay', () {
      final s = DateTime(2026, 12, 12, 14), e = DateTime(2026, 12, 12, 15, 30);
      expect(timesAfterAllDayOff(s, e, now), (s, e));
    });
  });

  testWidgets('Save works on a phone with no calendar of its own', (t) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await t.runAsync(() => _loseOwnCalendars(db));
    await settle(t);
    await t.tap(find.byTooltip('New event'));
    await settle(t);
    await t.enterText(find.widgetWithText(TextField, 'Add title'), 'test');
    await t.pump();
    final save = t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'));
    expect(save.onPressed, isNotNull, reason: 'the Save button is not grey');
    await t.tap(find.text('Save'));
    await settle(t, 10);
    expect(find.text('New event'), findsNothing, reason: 'the editor closed');
    final e = (await t.runAsync(() => db.select(db.events).getSingle()))!;
    final cal = (await t.runAsync(() => db.watchCalendars().first))!.firstWhere((c) => c.id == e.calendarId);
    expect((e.title, cal.name), ('test', 'Personal'));
    expect(find.text('test'), findsWidgets, reason: 'shows in the calendar');
    await done(t, db);
  });

  testWidgets('the last calendar of your own cannot be deleted', (t) async {
    final db = await pumpPage(t, _phone, () => const CalendarPage(), demo: false);
    await t.runAsync(() async {
      await db.customStatement('DELETE FROM calendars WHERE id > (SELECT min(id) FROM calendars)');
      db.notifyUpdates({TableUpdate.onTable(db.calendars)});
    });
    await settle(t);
    await t.tap(find.byTooltip('Calendars'));
    await settle(t);
    await t.tap(find.byIcon(Icons.more_horiz_rounded).first);
    await settle(t);
    await t.tap(find.text('Delete'));
    await settle(t);
    expect(find.text('Keep one calendar'), findsOneWidget);
    await t.tap(find.text('OK'));
    await settle(t);
    expect((await t.runAsync(() => db.watchCalendars().first))!, hasLength(1));
    await done(t, db);
  });
}

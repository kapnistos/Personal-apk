import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/calendar_model.dart';
import 'package:hub/apps/calendar/event_series.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/reminders.dart';
import 'package:hub/core/repeat.dart';

/// Travelling, clock changes and series that move past their end.
void main() {
  Event event(
    DateTime start,
    DateTime end, {
    bool allDay = false,
    String repeat = 'none',
    String? rule,
    String? skips,
  }) => Event(
    id: 1,
    calendarId: 1,
    title: 'Trip',
    location: '',
    notes: '',
    start: start,
    end: end,
    allDay: allDay,
    repeat: repeat,
    rule: rule,
    skips: skips,
  );
  const cals = {1: Calendar(id: 1, name: 'Personal', color: 0xFF3A78C9, visible: true)};

  group('an all-day event in another time zone', () {
    // Midnight where it was made is 23:00 the evening before, 08:00, or noon in New Zealand, on this clock.
    for (final (name, start) in [
      ('west', DateTime(2026, 12, 11, 23)),
      ('east', DateTime(2026, 12, 12, 8)),
      ('east, half the world away', DateTime(2026, 12, 12, 12)),
    ]) {
      test('stays on its own day, further $name', () {
        final e = event(start, addDays(start, 1), allDay: true);
        List<Occurrence> on(int day) => expand([e], cals, DateTime(2026, 12, day), DateTime(2026, 12, day + 1));
        expect(on(11), isEmpty);
        expect(on(13), isEmpty);
        expect(on(12).single.start, DateTime(2026, 12, 12));
        expect(on(12).single.end, DateTime(2026, 12, 13));
      });
    }
    test('changing a series there does not move it a day', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final cal = (await db.allCalendars().get()).first.id;
      final start = DateTime(2026, 12, 11, 23);
      final id = await db.saveEvent(
        EventsCompanion.insert(
          calendarId: cal,
          title: 'Bins',
          start: start,
          end: addDays(start, 1),
          allDay: const Value(true),
          repeat: const Value('weekly'),
        ),
      );
      final e = (await db.eventById(id))!;
      final at = DateTime(2026, 12, 19);
      await changeOccurrence(db, e, at, movedTo(e, at, addDays(at, 1)).copyWith(title: const Value('Paper')));
      final now = (await db.eventById(id))!;
      expect((now.title, now.start, now.end), ('Paper', DateTime(2026, 12, 12), DateTime(2026, 12, 13)));
    });
    test('dates taken out of a timed series stay out', () {
      final start = DateTime(2026, 12, 1, 9);
      final e = event(start, DateTime(2026, 12, 1, 10), repeat: 'daily', skips: '20261202T1000');
      expect([for (final s in occurrences(e, start, DateTime(2026, 12, 4))) s.day], [1, 3]);
    });
  });

  group('alerts', () {
    test('of a whole day keep to the clock when it changes', () {
      // In any zone, every day of a year: 9:00 is 9:00.
      for (var i = 0; i < 366; i++) {
        final day = DateTime(2026, 1, 1 + i);
        final e = event(day, addDays(day, 1), allDay: true);
        expect(eventAlertAt(e, day, -540, null), DateTime(day.year, day.month, day.day, 9));
        final at = DateTime(day.year, day.month, day.day, 14);
        expect(eventAlertAt(event(at, at), at, 1440, null), addDays(at, -1));
      }
    });
    test('a week before rings also when the event is more than a month away', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime(2026, 12, 1, 12), day = DateTime(2027, 1, 4);
      await db.saveEvent(
        EventsCompanion.insert(
          calendarId: (await db.allCalendars().get()).first.id,
          title: 'Birthday',
          start: day,
          end: addDays(day, 1),
          allDay: const Value(true),
          remindMinutes: const Value(9540),
        ),
      );
      final plan = (await planReminders(db, now)).where((r) => r.title == 'Birthday');
      expect(plan.single.at, DateTime(2026, 12, 28, 9));
    });
  });

  group('a series with an end', () {
    late AppDatabase db;
    late int id;
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      id = await db.saveEvent(
        EventsCompanion.insert(
          calendarId: (await db.allCalendars().get()).first.id,
          title: 'Course',
          start: DateTime(2026, 12, 1, 10),
          end: DateTime(2026, 12, 1, 11),
          repeat: const Value('weekly'),
          rule: const Value('UNTIL=20261215T235959'),
        ),
      );
    });
    tearDown(() => db.close());
    Future<List<int>> days() async => [
      for (final e in await db.select(db.events).get())
        for (final s in occurrences(e, DateTime(2026, 12), DateTime(2027))) s.day,
    ];
    Future<void> move(DateTime at, DateTime to, SeriesPart part) async {
      final e = (await db.eventById(id))!;
      await changeOccurrence(db, e, at, movedTo(e, to, to.add(const Duration(hours: 1))), part: part);
    }

    test('keeps its last date when it moves a day on', () async {
      await move(DateTime(2026, 12, 8, 10), DateTime(2026, 12, 9, 10), SeriesPart.all);
      expect(await days(), [2, 9, 16]);
    });
    test('does not vanish when its last date moves past the end', () async {
      await move(DateTime(2026, 12, 15, 10), DateTime(2026, 12, 17, 10), SeriesPart.following);
      expect(await days(), [1, 8, 17]);
    });
    test('never ends before it starts', () {
      expect(ruleReaching('UNTIL=20261215T235959', DateTime(2026, 12, 20, 9)), 'UNTIL=20261220T235959');
      expect(ruleReaching('COUNT=3', DateTime(2026, 12, 20, 9)), 'COUNT=3');
    });
  });
}

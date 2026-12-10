import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/event_series.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/repeat.dart';

void main() {
  List<String> days(String rule, DateTime start, DateTime to, {DateTime? from}) => [
    for (final d in RepeatRule.parse(rule)!.starts(start, from ?? start, to)) '${d.month}/${d.day}',
  ];

  group('rules', () {
    final start = DateTime(2026, 12, 1, 10); // a Tuesday
    test('days of the week, every other week, with an end', () {
      expect(days('FREQ=WEEKLY;BYDAY=TU,TH', start, DateTime(2026, 12, 16)), [
        '12/1',
        '12/3',
        '12/8',
        '12/10',
        '12/15',
      ]);
      expect(days('FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TU', start, DateTime(2027, 1, 1)), [
        '12/1', '12/14', '12/15', '12/28', '12/29', //
      ]);
      expect(days('FREQ=WEEKLY;BYDAY=TU,TH;UNTIL=20261210', start, DateTime(2028)).last, '12/10');
      expect(days('FREQ=WEEKLY;BYDAY=TU,TH;COUNT=3', start, DateTime(2028)), ['12/1', '12/3', '12/8']);
    });
    test('days of the month', () {
      expect(days('FREQ=MONTHLY;BYDAY=1MO', start, DateTime(2027, 4)), ['12/7', '1/4', '2/1', '3/1']);
      expect(days('FREQ=MONTHLY;BYDAY=-1FR', start, DateTime(2027, 3)), ['12/25', '1/29', '2/26']);
      expect(days('FREQ=MONTHLY;BYMONTHDAY=-1', start, DateTime(2027, 3, 2)), ['12/31', '1/31', '2/28']);
      expect(days('FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1', start, DateTime(2027, 2)), ['12/31', '1/29']);
      expect(days('FREQ=MONTHLY', DateTime(2027, 1, 31), DateTime(2027, 6)), ['1/31', '3/31', '5/31']);
      expect(days('FREQ=YEARLY;BYMONTH=11;BYDAY=4TH', start, DateTime(2029)), ['11/25', '11/23']);
    });
    test('looking far ahead gives the same dates as counting up to it', () {
      for (final r in [
        'FREQ=DAILY;INTERVAL=3',
        'FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SA',
        'FREQ=MONTHLY;INTERVAL=5',
        'FREQ=YEARLY',
      ]) {
        final from = DateTime(2033, 5, 4), to = DateTime(2036);
        final all = RepeatRule.parse(r)!.starts(start, start, to).where((d) => !d.isBefore(from)).toList();
        expect(RepeatRule.parse(r)!.starts(start, from, to).toList(), all, reason: r);
      }
    });
    test('reads back what it wrote, in words too', () {
      const rule = 'FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH;COUNT=8';
      expect('${RepeatRule.parse(rule)}', rule);
      expect(describeRepeat('custom', rule), 'Every 2 weeks on Tue and Thu, 8 times');
      expect(describeRepeat('custom', 'FREQ=MONTHLY;BYDAY=-1FR'), 'Every month on the last Friday');
      expect(describeRepeat('custom', 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR'), 'Every weekday');
      expect(describeRepeat('weekly', 'UNTIL=20270630T000000'), 'Every week, until 30 Jun 2027');
      expect(RepeatRule.parse('hello'), isNotNull);
      expect(RepeatRule.parse('FREQ=HOURLY'), isNull);
    });
  });

  group('one date of a series', () {
    late AppDatabase db;
    late int id;
    final first = DateTime(2026, 12, 1, 10);

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      final cal = (await db.allCalendars().get()).first;
      id = await db.saveEvent(
        EventsCompanion.insert(
          calendarId: cal.id,
          title: 'Lecture',
          start: first,
          end: DateTime(2026, 12, 1, 12),
          repeat: const Value('custom'),
          rule: const Value('FREQ=WEEKLY;BYDAY=TU,TH'),
        ),
      );
    });
    tearDown(() => db.close());

    Future<Event> series() => (db.select(db.events)..where((e) => e.id.equals(id))).getSingle();
    Future<List<String>> shown() async {
      final out = <(DateTime, String)>[];
      for (final e in await db.select(db.events).get()) {
        for (final s in occurrences(e, DateTime(2026, 12), DateTime(2026, 12, 18))) {
          out.add((s, '${s.day}@${s.hour} ${e.title}'));
        }
      }
      out.sort((a, b) => a.$1.compareTo(b.$1));
      return [for (final o in out) o.$2];
    }

    final at = DateTime(2026, 12, 8, 10);
    EventsCompanion to(Event e, DateTime start, {String title = 'Lecture'}) =>
        movedTo(e, start, start.add(const Duration(hours: 2))).copyWith(title: Value(title));

    test('only this one', () async {
      final undo = await changeOccurrence(
        db,
        await series(),
        at,
        to(await series(), DateTime(2026, 12, 9, 14), title: 'Moved'),
        part: SeriesPart.one,
      );
      expect(await shown(), [
        '1@10 Lecture',
        '3@10 Lecture',
        '9@14 Moved',
        '10@10 Lecture',
        '15@10 Lecture',
        '17@10 Lecture',
      ]);
      await undo();
      expect((await shown()).length, 6);
      expect(await shown(), isNot(contains('9@14 Moved')));
    });
    test('this and the ones after', () async {
      final undo = await changeOccurrence(
        db,
        await series(),
        at,
        to(await series(), DateTime(2026, 12, 9, 14), title: 'New'),
        part: SeriesPart.following,
      );
      expect(await shown(), ['1@10 Lecture', '3@10 Lecture', '9@14 New', '11@14 New', '16@14 New']);
      await undo();
      expect((await shown()).length, 6);
    });
    test('all of them, also the dates taken out', () async {
      await removeOccurrence(db, await series(), DateTime(2026, 12, 3, 10), part: SeriesPart.one);
      expect(await shown(), isNot(contains('3@10 Lecture')));
      await changeOccurrence(db, await series(), at, to(await series(), DateTime(2026, 12, 8, 9)));
      expect(await shown(), ['1@9 Lecture', '8@9 Lecture', '10@9 Lecture', '15@9 Lecture', '17@9 Lecture']);
    });
    test('deleting from one date on, and a count that goes on', () async {
      await removeOccurrence(db, await series(), at, part: SeriesPart.following);
      expect(await shown(), ['1@10 Lecture', '3@10 Lecture']);
      await db.updateEvent((await series()).copyWith(rule: const Value('FREQ=WEEKLY;BYDAY=TU,TH;COUNT=4')));
      await changeOccurrence(db, await series(), at, to(await series(), at, title: 'Rest'), part: SeriesPart.following);
      expect(await shown(), ['1@10 Lecture', '3@10 Lecture', '8@10 Rest', '10@10 Rest']);
    });
    test('a plain weekly event can end', () async {
      await db.updateEvent((await series()).copyWith(repeat: 'weekly', rule: const Value(null)));
      final undo = await removeOccurrence(db, await series(), at, part: SeriesPart.following);
      expect(await shown(), ['1@10 Lecture']);
      expect(describeRepeat('weekly', (await series()).rule), 'Every week, until 7 Dec 2026');
      await undo();
      expect((await shown()).length, 3);
      expect(dateOnly(at), DateTime(2026, 12, 8));
    });
  });
}

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/calendar/feed_sync.dart';
import 'package:hub/apps/calendar/ics.dart';
import 'package:hub/core/db/database.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

String feed(List<String> events) =>
    'BEGIN:VCALENDAR\r\n${[for (final e in events) 'BEGIN:VEVENT\r\n$e\r\nEND:VEVENT\r\n'].join()}END:VCALENDAR\r\n';

void main() {
  setUpAll(tzdata.initializeTimeZones);
  List<IcsEvent> parse(List<String> events) =>
      parseIcs(feed(events), from: DateTime(2026), to: DateTime(2027, 6));
  DateTime utc(int m, int d, int h) => DateTime.utc(2026, m, d, h).toLocal();

  group('a series in another time zone', () {
    test('keeps its own hour through both clock changes', () {
      final nine = parse([
        'UID:a\r\nSUMMARY:Call\r\nDTSTART;TZID=America/New_York:20260302T090000\r\nDURATION:PT1H\r\n'
            'RRULE:FREQ=WEEKLY;UNTIL=20260406T130000Z',
      ]);
      // New York changes on the 8th of March, Europe on the 29th.
      expect(nine.map((e) => e.start), [
        utc(3, 2, 14),
        for (final d in [9, 16, 23, 30]) utc(3, d, 13),
        utc(4, 6, 13),
      ]);
    });
    test('has the weekdays of that zone', () {
      // Monday evening in New York is Tuesday in Europe.
      final late = parse([
        'UID:a\r\nDTSTART;TZID=America/New_York:20260105T210000\r\nRRULE:FREQ=WEEKLY;BYDAY=MO;COUNT=3',
      ]);
      expect(late.map((e) => e.start), [for (final d in [6, 13, 20]) utc(1, d, 2)]);
    });
    test('in UTC stays there', () {
      final e = parse(['UID:a\r\nDTSTART:20260301T080000Z\r\nRRULE:FREQ=MONTHLY;COUNT=3']);
      expect(e.map((e) => e.start), [for (final m in [3, 4, 5]) utc(m, 1, 8)]);
    });
    test('with a path in front of its name', () {
      final e = parse(['UID:a\r\nDTSTART;TZID=/example.org/2005/America/New_York:20260105T090000']);
      expect(e.single.start, utc(1, 5, 14));
    });
  });

  test('whole days stay whole when the clock changes', () {
    final e = parse([
      'UID:a\r\nDTSTART;VALUE=DATE:20260301\r\nDTEND;VALUE=DATE:20260302\r\nRRULE:FREQ=DAILY;COUNT=300',
    ]);
    expect(e.length, 300);
    for (final x in e) {
      expect(x.end, DateTime(x.start.year, x.start.month, x.start.day + 1));
    }
  });

  test('dates left out and added, however they are written', () {
    final e = parse([
      'UID:a\r\nDTSTART:20260105T090000\r\nRRULE:FREQ=DAILY;COUNT=4\r\nEXDATE;VALUE=DATE:20260106\r\n'
          'EXDATE:20260107T090000\r\nRDATE:20260120T100000',
      'UID:b\r\nSUMMARY:Days\r\nDTSTART;VALUE=DATE:20260201\r\nRRULE:FREQ=DAILY;COUNT=3\r\n'
          'EXDATE;TZID=Asia/Tokyo:20260202T000000',
    ]);
    expect(e.where((x) => !x.allDay).map((x) => x.start.day), [5, 8, 20]);
    expect(e.where((x) => x.allDay).map((x) => x.start.day), [1, 3]);
  });

  test('one unreadable event does not cost the others', () {
    final e = parse([
      'UID:a\r\nSUMMARY:Broken\r\nDTSTART:2026',
      'UID:b\r\nSUMMARY:Worse\r\nDTSTART:not a date at all',
      'UID:c\r\nSUMMARY:Fine\r\nDTSTART:20260105T090000',
    ]);
    expect(e.map((x) => x.title), ['Fine']);
  });

  test('a backslash before an n is no new line', () {
    final e = parse([r'UID:a' '\r\n' r'DTSTART:20260105T090000' '\r\n' r'DESCRIPTION:C:\\new\, and\nthen']);
    expect(e.single.notes, 'C:\\new, and\nthen');
  });

  group('updating', () {
    late AppDatabase db;
    late String body;
    late Future<void> Function() during;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      during = () async {};
      FeedSync.instance.client = MockClient((_) async {
        await during();
        return http.Response(body, 200);
      });
    });
    tearDown(() {
      FeedSync.instance.client = http.Client();
      return db.close();
    });
    Future<Calendar> subscribe() async {
      final id = await db.saveCalendar(
        CalendarsCompanion.insert(name: 'Work', color: 0, icsUrl: const Value('https://example.com/a.ics')),
      );
      return (await db.feedCalendars()).singleWhere((c) => c.id == id);
    }

    String on(String uid, DateTime d) {
      String two(int n) => '$n'.padLeft(2, '0');
      return 'UID:$uid\r\nSUMMARY:$uid\r\nDTSTART:${d.year}${two(d.month)}${two(d.day)}T090000\r\nDURATION:PT1H';
    }

    test('leaves what did not change alone', () async {
      final day = DateTime.now().add(const Duration(days: 3));
      final cal = await subscribe();
      body = feed([on('a', day), on('b', day)]);
      expect(await FeedSync.instance.sync(db, cal), 2);
      final before = {for (final e in await db.eventsOf(cal.id)) e.title: e.id};
      await FeedSync.instance.sync(db, cal);
      expect({for (final e in await db.eventsOf(cal.id)) e.title: e.id}, before);
      body = feed([on('b', day), on('c', day)]);
      await FeedSync.instance.sync(db, cal);
      final after = {for (final e in await db.eventsOf(cal.id)) e.title: e.id};
      expect(after.keys.toSet(), {'b', 'c'});
      expect(after['b'], before['b']);
      expect((await db.feedCalendars()).single.syncedAt, isNotNull);
    });
    test('a calendar removed while it loads leaves nothing behind', () async {
      final cal = await subscribe();
      body = feed([on('a', DateTime.now())]);
      during = () => db.deleteCalendar(cal.id);
      await FeedSync.instance.sync(db, cal);
      expect(await db.select(db.events).get(), isEmpty);
    });
  });
}

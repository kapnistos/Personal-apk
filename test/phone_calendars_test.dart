import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/event_series.dart';
import 'package:hub/apps/calendar/phone_calendars.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/repeat.dart';
import 'package:hub/core/sync/sync_engine.dart';

/// A phone's calendar storage in memory, with the habits of Android's that matter here.
class FakePhone extends PhoneCalendarStore {
  final rows = <int, Map<String, Object?>>{};
  var all = const [PhoneCalendar(id: 5, name: 'Home', account: 'me@example.com', color: 0xFF112233, write: true)];
  var next = 100;
  var writes = 0;

  @override
  Future<bool> access() async => true;
  @override
  Future<List<PhoneCalendar>> calendars() async => all;
  @override
  Future<List<Map<String, Object?>>> events(int calendar, DateTime since) async => [
    for (final r in rows.values)
      if (r['calendar'] == calendar) {...r},
  ];
  @override
  Future<List<Map<String, Object?>>> instances(int event, DateTime from, DateTime to) async {
    final at = DateTime(2026, 12, 14, 9);
    return [
      for (var i = 0; i < 3; i++)
        {
          'start': at.add(Duration(days: i)).millisecondsSinceEpoch,
          'end': at.add(Duration(days: i, hours: 1)).millisecondsSinceEpoch,
        },
    ];
  }

  @override
  Future<int> insert(Map<String, Object?> values, List<int> alerts) async {
    writes++;
    expect(values['rule'] == null, values['duration'] == null);
    expect(values['rule'] == null, values['end'] != null);
    rows[next] = {'id': next, 'organizer': 1, ...values, 'alerts': alerts};
    return next++;
  }

  @override
  Future<void> update(int id, Map<String, Object?> values, List<int>? alerts) async {
    writes++;
    rows[id]!
      ..addAll(values)
      ..addAll({'alerts': ?alerts});
  }

  @override
  Future<void> skip(int id, int at) async {
    writes++;
    const hour = 3600000;
    rows[next] = {
      ...rows[id]!,
      ...{'id': next, 'original': id, 'originalStart': at, 'status': 2, 'rule': null, 'duration': null},
      ...{'start': at, 'end': at + hour},
    };
    next++;
  }

  @override
  Future<void> remove(int id) async {
    writes++;
    rows.remove(id);
  }

  int put(Map<String, Object?> r) {
    rows[next] = {'id': next, 'calendar': 5, 'allDay': 0, 'organizer': 1, 'alerts': const <int>[], ...r};
    return next++;
  }
}

int ms(int day, [int hour = 0, int minute = 0]) => DateTime(2026, 12, day, hour, minute).millisecondsSinceEpoch;

void main() {
  late AppDatabase db;
  late FakePhone phone;
  late PhoneCalendars sync;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    phone = FakePhone();
    sync = PhoneCalendars(db, store: phone, clock: () => DateTime(2026, 12, 10, 12));
  });
  tearDown(() => db.close());

  Future<Calendar> cal() async => (await db.allCalendars().get()).singleWhere((c) => c.onPhone);
  Future<List<Event>> events() async =>
      (await db.eventsOf((await cal()).id))..sort((a, b) => a.start.compareTo(b.start));
  Future<Event> event(String title) async => (await events()).singleWhere((e) => e.title == title);
  Map<String, Object?> row(String title) => phone.rows.values.singleWhere((r) => r['title'] == title);

  /// Nothing more to do: another round writes nothing on either side.
  Future<void> quiet() async {
    final before = phone.writes, rows = '${await events()}';
    await sync.sync();
    expect(phone.writes, before);
    expect('${await events()}', rows);
  }

  test('what is on the phone shows in Ember, as it is there', () async {
    phone
      ..put({
        'title': 'Dentist',
        'start': ms(11, 10),
        'end': ms(11, 11),
        'alerts': [30, 10],
        'color': 0xAABBCC,
      })
      ..put({
        'title': 'Holiday',
        'start': DateTime.utc(2026, 12, 24).millisecondsSinceEpoch,
        'end': DateTime.utc(2026, 12, 27).millisecondsSinceEpoch,
        'allDay': 1,
      })
      ..put({
        'title': 'Gym',
        'start': ms(11, 18),
        'duration': 'P5400S',
        'rule': 'FREQ=WEEKLY;WKST=MO;BYDAY=FR',
        'notes': 'Bring<br>shoes &amp; water',
      })
      ..put({'title': 'Run', 'start': ms(8, 7), 'duration': 'PT45M', 'rule': 'FREQ=WEEKLY;BYDAY=TU,TH'})
      ..put({'title': 'Gone', 'start': ms(12, 7), 'end': ms(12, 8), 'status': 2});
    await sync.add(phone.all.single);

    expect((await events()).map((e) => e.title), ['Run', 'Dentist', 'Gym', 'Holiday']);
    final dentist = await event('Dentist');
    expect((dentist.remindMinutes, dentist.remindAgain, dentist.color), (10, 30, 0xFFAABBCC));
    expect(dentist.fixed, isFalse);
    final holiday = await event('Holiday');
    expect((holiday.start, holiday.end, holiday.allDay), (DateTime(2026, 12, 24), DateTime(2026, 12, 27), true));
    final gym = await event('Gym');
    expect((gym.repeat, gym.rule, gym.notes), ('weekly', null, 'Bring\nshoes & water'));
    expect(gym.end, DateTime(2026, 12, 11, 19, 30));
    expect((await event('Run')).rule, 'FREQ=WEEKLY;BYDAY=TU,TH');
    expect(phone.writes, 0);
    await quiet();
    // The phone rings for these.
    expect(await db.eventsWithReminders(), isEmpty);
  });

  test('changes go both ways, and only what changed is sent', () async {
    final id = phone.put({
      'title': 'Lunch',
      'start': ms(11, 12),
      'end': ms(11, 13),
      'notes': '<b>Bold</b>',
      'zone': 'Asia/Tokyo',
    });
    await sync.add(phone.all.single);

    // There.
    phone.rows[id]!.addAll({'title': 'Late lunch', 'start': ms(11, 13), 'end': ms(11, 14)});
    await sync.sync();
    final e = await event('Late lunch');
    expect(e.start, DateTime(2026, 12, 11, 13));

    // Here.
    await db.updateEvent(e.copyWith(title: 'Early lunch', remindMinutes: const Value(5)));
    await sync.sync();
    expect(phone.rows[id]!['title'], 'Early lunch');
    expect(phone.rows[id]!['alerts'], [5]);
    expect(phone.rows[id]!['notes'], '<b>Bold</b>', reason: 'not touched, so not sent');
    expect(phone.rows[id]!['zone'], 'Asia/Tokyo');
    await quiet();

    // New here.
    await db.saveEvent(
      EventsCompanion.insert(
        calendarId: (await cal()).id,
        title: 'Standup',
        start: DateTime(2026, 12, 14, 9),
        end: DateTime(2026, 12, 14, 9, 15),
        repeat: const Value('custom'),
        rule: const Value('FREQ=WEEKLY;BYDAY=MO,WE;UNTIL=20270101T120000'),
        skips: const Value('20261216T0900'),
      ),
    );
    await sync.sync();
    final made = phone.rows.values.firstWhere((r) => r['title'] == 'Standup' && r['original'] == null);
    expect(made['duration'], 'PT900S');
    final until = DateTime(2027, 1, 1, 12).toUtc().toIso8601String().replaceAll(RegExp(r'[-:]|\.000'), '');
    expect(made['rule'], 'FREQ=WEEKLY;BYDAY=MO,WE;UNTIL=$until');
    expect(phone.rows.values.singleWhere((r) => r['original'] == made['id'])['originalStart'], ms(16, 9));
    await quiet();

    // Deleted there, and deleted here.
    phone.rows.remove(id);
    await db.deleteEvent((await event('Standup')).id);
    await sync.sync();
    expect(await events(), isEmpty);
    expect(phone.rows.containsKey(made['id']), isFalse);
  });

  test('another time zone changes nothing on the phone', () async {
    int day(int d) => DateTime.utc(2026, 12, d).millisecondsSinceEpoch;
    phone.put({'title': 'Birthday', 'start': day(12), 'end': day(13), 'allDay': 1, 'zone': 'UTC'});
    phone.put({'title': 'Lunch', 'start': ms(14, 12), 'end': ms(14, 13)});
    await sync.add(phone.all.single);
    await sync.sync();
    // An hour further west its midnight is 23:00 the evening before.
    final e = await event('Birthday');
    await db.replaceEvent(e.copyWith(start: DateTime(2026, 12, 11, 23), end: DateTime(2026, 12, 12, 23)));
    phone.writes = 0;
    await sync.sync();
    expect(phone.writes, 0);
    expect(row('Birthday')['start'], day(12));
    // A moment is kept as a moment, not as what the clock said.
    final lunch = await event('Lunch');
    expect(lunch.phoneBase, contains(lunch.start.toUtc().toIso8601String()));
  });

  test('what an older version remembered still counts as agreed', () async {
    phone.put({'title': 'Lunch', 'start': ms(14, 12), 'end': ms(14, 13)});
    await sync.add(phone.all.single);
    final e = await event('Lunch');
    String old(DateTime d) => d.toIso8601String();
    await db.replaceEvent(
      e.copyWith(
        phoneBase: Value(
          e.phoneBase!.replaceAll(old(e.start.toUtc()), old(e.start)).replaceAll(old(e.end.toUtc()), old(e.end)),
        ),
      ),
    );
    phone.writes = 0;
    phone.rows.values.single['title'] = 'Late lunch';
    await sync.sync();
    expect(phone.writes, 0);
    expect((await events()).single.title, 'Late lunch');
    await quiet();
  });

  /// What December 2026's update finds: everything agreed, remembered as an older version wrote it. [shift] is how far
  /// this phone's clock was from today's when it did.
  Future<void> asBefore([Duration shift = Duration.zero]) async {
    for (final e in await events()) {
      if (e.allDay) continue;
      String old(DateTime d) => d.add(shift).toIso8601String();
      await db.replaceEvent(
        e.copyWith(
          phoneBase: Value(
            e.phoneBase!
                .replaceAll(e.start.toUtc().toIso8601String(), old(e.start))
                .replaceAll(e.end.toUtc().toIso8601String(), old(e.end)),
          ),
        ),
      );
    }
    phone.writes = 0;
  }

  void every() {
    int day(int d) => DateTime.utc(2026, 12, d).millisecondsSinceEpoch;
    phone
      ..put({'title': 'Lunch', 'start': ms(14, 12), 'end': ms(14, 13)})
      // Made by an app that did not round its times.
      ..put({'title': 'Call', 'start': ms(14, 15) + 123, 'end': ms(14, 16) + 456})
      ..put({
        'title': 'Tokyo',
        'start': ms(14, 1),
        'end': ms(14, 2),
        'zone': 'Asia/Tokyo',
        'alerts': const [30, 10, 5],
      })
      ..put({'title': 'Trip', 'start': day(12), 'end': day(15), 'allDay': 1, 'zone': 'UTC'})
      ..put({
        'title': 'Bins',
        'start': day(9),
        'duration': 'P1D',
        'allDay': 1,
        'zone': 'UTC',
        'rule': 'FREQ=WEEKLY;WKST=MO;UNTIL=20270131;BYDAY=WE',
      });
    final gym = phone.put({
      'title': 'Gym',
      'start': ms(7, 18),
      'duration': 'P5400S',
      'zone': 'America/New_York',
      'rule': 'FREQ=WEEKLY;UNTIL=20270201T170000Z;BYDAY=MO,TH;WKST=MO',
      'exdate': '20261214T170000Z',
    });
    phone.put({
      'title': 'Gym, late',
      'start': ms(17, 20),
      'end': ms(17, 21),
      'original': gym,
      'originalStart': ms(17, 18),
    });
  }

  for (final (where, shift) in [
    ('at home', Duration.zero),
    ('after a trip east', const Duration(hours: -6)),
    ('after a trip west', const Duration(hours: 9)),
  ]) {
    test('the first sync after the update sends nothing, $where', () async {
      every();
      await sync.add(phone.all.single);
      await asBefore(shift);
      final rows = '${phone.rows}';
      await sync.sync();
      expect(phone.writes, 0);
      expect('${phone.rows}', rows);
      await quiet();
    });
  }

  test('a whole day keeps its date on the phone and in Ember, however far away', () async {
    int day(int d) => DateTime.utc(2026, 12, d).millisecondsSinceEpoch;
    phone.put({'title': 'Birthday', 'start': day(12), 'end': day(13), 'allDay': 1, 'zone': 'UTC'});
    await sync.add(phone.all.single);
    // As if it was read in Amsterdam, Auckland, Los Angeles, Tokyo, Baker Island and Kiribati, and is seen here.
    for (final hours in [1, 13, -8, 9, -12, 14]) {
      DateTime midnight(int d) => DateTime.utc(2026, 12, d).subtract(Duration(hours: hours)).toLocal();
      final e = await event('Birthday');
      await db.replaceEvent(e.copyWith(start: midnight(12), end: midnight(13)));
      phone.writes = 0;
      await sync.sync();
      expect(phone.writes, 0, reason: '$hours');
      expect(row('Birthday')['start'], day(12), reason: '$hours');
      final now = atHome(await event('Birthday'));
      expect((now.start, now.end), (DateTime(2026, 12, 12), DateTime(2026, 12, 13)), reason: '$hours');
    }
    // Moved by hand it does go over.
    await db.updateEvent(
      (await event('Birthday')).copyWith(start: DateTime(2026, 12, 20), end: DateTime(2026, 12, 21)),
    );
    await sync.sync();
    expect(row('Birthday')['start'], day(20));
    await quiet();
  });

  test('one date of a series, and taking it back', () async {
    phone.put({'title': 'Gym', 'start': ms(11, 18), 'duration': 'PT1H', 'rule': 'FREQ=WEEKLY'});
    await sync.add(phone.all.single);
    final gym = await event('Gym');
    final second = DateTime(2026, 12, 18, 18);

    final undo = await changeOccurrence(
      db,
      gym,
      second,
      movedTo(gym, DateTime(2026, 12, 19, 10), DateTime(2026, 12, 19, 11)),
      part: SeriesPart.one,
    );
    await sync.sync();
    expect(phone.rows.values.where((r) => r['original'] != null).single['originalStart'], ms(18, 18));
    expect(phone.rows.values.where((r) => r['original'] == null).length, 2);
    await quiet();

    await undo();
    await sync.sync();
    // The phone cannot forget that this date was taken out; it keeps it as an event of its own, at the same time.
    expect((await events()).map((e) => (e.title, e.start, e.repeat)), [
      ('Gym', DateTime(2026, 12, 11, 18), 'weekly'),
      ('Gym', second, 'none'),
    ]);
    expect(phone.rows.values.where((r) => r['status'] == 2), isEmpty);
  });

  test('a deleted date that is put back shows once', () async {
    phone.put({'title': 'Gym', 'start': ms(11, 18), 'duration': 'PT1H', 'rule': 'FREQ=WEEKLY'});
    await sync.add(phone.all.single);
    for (final day in [18, 25]) {
      await removeOccurrence(db, await event('Gym'), DateTime(2026, 12, day, 18), part: SeriesPart.one);
      await sync.sync();
    }
    await db.updateEvent((await event('Gym')).copyWith(skips: const Value('20261218T1800')));
    await sync.sync();
    final from = DateTime(2026, 12, 11), to = DateTime(2027, 1, 2);
    final days = [for (final e in await events()) ...occurrences(e, from, to)].map((d) => d.day);
    expect(days, unorderedEquals([11, 25, 1]));
    await quiet();
  });

  test(
    'a date that was changed on the phone stands by itself, and deleting it does not bring the old one back',
    () async {
      final id = phone.put({'title': 'Gym', 'start': ms(11, 18), 'duration': 'PT1H', 'rule': 'FREQ=WEEKLY'});
      final moved = phone.put({
        'title': 'Gym, later',
        'start': ms(18, 20),
        'end': ms(18, 21),
        'original': id,
        'originalStart': ms(18, 18),
      });
      await sync.add(phone.all.single);
      final gym = await event('Gym');
      expect(occurrences(gym, DateTime(2026, 12, 11), DateTime(2026, 12, 27)).map((d) => d.day), [11, 25]);
      await db.deleteEvent((await event('Gym, later')).id);
      await sync.sync();
      expect(phone.rows[moved]!['status'], 2);
      expect((await events()).length, 1);
      await quiet();
    },
  );

  test('Undo after a delete went over puts it back on the phone', () async {
    phone.put({'title': 'Lunch', 'start': ms(11, 12), 'end': ms(11, 13)});
    await sync.add(phone.all.single);
    final e = await event('Lunch');
    await db.deleteEvent(e.id);
    await sync.sync();
    expect(phone.rows, isEmpty);
    await db.restoreEvent(e);
    await sync.sync();
    expect(row('Lunch')['start'], ms(11, 12));
    expect((await events()).length, 1);
    await quiet();
  });

  test('moving an event out of the phone calendar takes it off the phone', () async {
    phone.put({'title': 'Lunch', 'start': ms(11, 12), 'end': ms(11, 13)});
    await sync.add(phone.all.single);
    final own = (await db.allCalendars().get()).firstWhere((c) => !c.onPhone);
    await db.updateEvent((await event('Lunch')).copyWith(calendarId: own.id));
    await sync.sync();
    expect(phone.rows, isEmpty);
    final e = (await db.eventsOf(own.id)).single;
    expect((e.title, e.uid, e.phoneBase), ('Lunch', null, null));
  });

  test('an emptied database never empties the phone', () async {
    for (var d = 1; d < 20; d++) {
      phone.put({'title': 'Day $d', 'start': ms(d, 12), 'end': ms(d, 13)});
    }
    await sync.add(phone.all.single);
    expect((await events()).length, 19);
    await db.delete(db.events).go();
    await sync.sync();
    expect(phone.rows.length, 19);
    expect((await events()).length, 19);
    // Taking the calendar out of Ember leaves the phone alone too.
    await db.deleteCalendar((await cal()).id);
    await sync.sync();
    expect(phone.rows.length, 19);
  });

  test('what may only be looked at stays as it is there', () async {
    phone.all = const [PhoneCalendar(id: 5, name: 'Holidays', account: 'me@example.com', color: 1, write: false)];
    phone.put({'title': 'Christmas', 'start': ms(25, 1), 'end': ms(25, 2)});
    await sync.add(phone.all.single);
    final e = await event('Christmas');
    expect(e.fixed, isTrue);
    expect((await cal()).fixed, isTrue);
    expect((await db.ownCalendar((await cal()).id)).onPhone, isFalse);

    // A rule Ember cannot follow shows as its dates.
    phone
      ..rows.clear()
      ..all = const [PhoneCalendar(id: 5, name: 'Holidays', account: 'me@example.com', color: 1, write: true)]
      ..put({'title': 'Odd', 'start': ms(14, 9), 'duration': 'PT1H', 'rule': 'FREQ=DAILY;BYHOUR=9;COUNT=3'});
    await sync.sync();
    expect((await events()).map((e) => (e.title, e.start.day, e.fixed)), [
      ('Odd', 14, true),
      ('Odd', 15, true),
      ('Odd', 16, true),
    ]);
    expect(phone.writes, 0);
    await quiet();
  });

  test('phone calendars stay off other devices and out of backups', () async {
    phone.put({'title': 'Lunch', 'start': ms(11, 12), 'end': ms(11, 13)});
    await sync.add(phone.all.single);
    final own = (await db.allCalendars().get()).firstWhere((c) => !c.onPhone);
    await db.saveEvent(
      EventsCompanion.insert(
        calendarId: own.id,
        title: 'Mine',
        start: DateTime(2026, 12, 11),
        end: DateTime(2026, 12, 12),
      ),
    );
    final sent = (await SyncEngine(db).collect(0))['rows'] as Map;
    expect((sent['events'] as List).map((e) => e['title']), ['Mine']);
    expect((sent['calendars'] as List).map((c) => c['name']), isNot(contains('Home')));
    final kept = (await exportBackup(db))['tables'] as Map;
    expect((kept['events'] as List).map((e) => e['title']), ['Mine']);
    expect((kept['calendars'] as List).map((c) => c['name']), isNot(contains('Home')));

    // Putting it back leaves the phone as it was.
    await restoreBackup(db, await backupJson(db), replace: true);
    await sync.sync();
    expect(phone.rows.values.map((r) => r['title']), ['Lunch']);
  });
}

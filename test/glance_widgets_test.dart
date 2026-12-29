// The "Left to spend", "Upcoming payments", "Pinned note", "Agenda" and "Quick add" widgets on the Android home screen:
// what they are sent, and what a tap opens. Made-up data only.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/insights.dart' show spendTargetKey;
import 'package:hub/core/db/database.dart';
import 'package:hub/core/launch_actions.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/shell/glance_widgets.dart';
import 'package:hub/shell/today_widget.dart';

String read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');

typedef Json = Map<String, Object?>;

void main() {
  final now = DateTime(2026, 12, 18, 12); // A Friday.
  late AppDatabase db;
  late int cal;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    cal = await db.saveCalendar(CalendarsCompanion.insert(name: 'Personal', color: 0xFF3A78C9));
  });
  tearDown(() => db.close());

  Future<Json> lines({Map<String, String> settings = const {'currency': 'EUR'}, bool locked = false}) async =>
      (await buildTodayWidget(db, settings: settings, locked: locked, now: now)).toJson();
  Future<Json> part(String key, {Map<String, String> settings = const {'currency': 'EUR'}}) async =>
      (await lines(settings: settings))[key]! as Json;
  Future<void> spent(int cents, DateTime day) =>
      db.addEntry(EntriesCompanion.insert(amountCents: cents, kind: EntryKind.expense, category: 'Food', date: day));
  Future<void> sub(String name, int cents, DateTime next, {EntryKind kind = EntryKind.subscription}) => db
      .into(db.subscriptions)
      .insert(
        SubscriptionsCompanion.insert(name: name, amountCents: cents, kind: kind, category: 'Fun', nextDate: next),
      );
  Future<void> event(String title, DateTime start, DateTime end, {bool allDay = false, String repeat = 'none'}) =>
      db.saveEvent(
        EventsCompanion.insert(
          calendarId: cal,
          title: title,
          start: start,
          end: end,
          allDay: Value(allDay),
          repeat: Value(repeat),
        ),
      );
  Future<List<Json>> agenda() async => ((await lines())['agenda']! as List).cast<Json>();

  group('Left to spend', () {
    test('of the target, with the bills still to come taken off, and per day', () async {
      await spent(20000, DateTime(2026, 12, 3));
      await spent(9900, DateTime(2026, 11, 30)); // last month
      await sub('Gym', 2000, DateTime(2026, 12, 28));
      final s = await part('spend', settings: const {'currency': 'EUR', spendTargetKey: '50000'});
      expect(s['big'], '€280');
      expect(s['sub'], 'left to spend');
      expect(s['today'], '€20 a day · 14 days');
      expect(s['used'], 44);
      expect(s['day'], '2026-12-18');
      expect(s['warn'], isFalse);
    });

    test('over the target', () async {
      await spent(56000, DateTime(2026, 12, 3));
      final s = await part('spend', settings: const {'currency': 'EUR', spendTargetKey: '50000'});
      expect(s['big'], '€60');
      expect(s['sub'], 'over your target');
      expect(s['today'], isNull);
      expect(s['warn'], isTrue);
      expect(s['used'], 100);
    });

    test('without a target it says what was spent, and has no bar', () async {
      await spent(31000, DateTime(2026, 12, 3));
      final s = await part('spend');
      expect(s['big'], '€310');
      expect(s['sub'], 'spent this month');
      expect(s.containsKey('used'), isFalse);
    });
  });

  group('Upcoming payments', () {
    test('what goes out in 30 days, soonest first, with the sum; no income', () async {
      await sub('Music', 1099, DateTime(2026, 12, 29));
      await sub('Phone', 1800, DateTime(2026, 12, 18));
      await sub('Later', 5000, DateTime(2027, 2, 18));
      await sub('Salary', 90000, DateTime(2026, 12, 24), kind: EntryKind.income);
      final b = await part('bills');
      expect(b['rows'], [
        {'t': 'Phone', 's': '€18.00', 'day': '2026-12-18'},
        {'t': 'Music', 's': '€10.99', 'day': '2026-12-29'},
      ]);
      expect(b['sum'], '€28.99 in $billDays days');
    });

    test('one found in the history is there too, and goes once it is kept as a recurring one', () async {
      Future<void> paid(DateTime day) => db.addEntry(
        EntriesCompanion.insert(
          amountCents: 1299,
          kind: EntryKind.expense,
          category: 'Fun',
          note: const Value('Filmbox'),
          date: day,
        ),
      );
      expect((await part('bills'))['rows'], isEmpty);
      for (final m in [8, 9, 10, 11]) {
        await paid(DateTime(2026, m, 22));
      }
      Future<List<Object?>> rows() async => [
        for (final r in ((await part('bills'))['rows']! as List).cast<Json>()) '${r['day']} ${r['s']}',
      ];
      expect(await rows(), ['2026-12-22 €12.99']);
      expect(await rows(), ['2026-12-22 €12.99'], reason: 'the second time from memory');
      await sub('Filmbox', 1299, DateTime(2026, 12, 23));
      expect(await rows(), ['2026-12-23 €12.99']);
    });

    test('nothing to pay', () async {
      final b = await part('bills');
      expect(b['rows'], isEmpty);
      expect(b['sum'], '');
    });
  });

  test('hidden amounts leave no amount in what is sent', () async {
    await spent(20000, DateTime(2026, 12, 3));
    await sub('Gym', 2345, DateTime(2026, 12, 28));
    final j = jsonEncode(
      await lines(settings: const {'currency': 'EUR', spendTargetKey: '50000', hideAmountsKey: 'on'}),
    );
    expect(j, contains('Gym'));
    expect(j, contains('••••'));
    expect(j, isNot(contains('€')));
    expect(j, isNot(contains('23.45')));
  });

  group('Pinned note', () {
    test('the pinned one that was edited last; archived and unpinned ones stay in Ember', () async {
      Future<int> note(String title, int day, {bool pinned = true, bool archived = false}) => db
          .into(db.notes)
          .insert(
            NotesCompanion.insert(
              title: Value(title),
              body: const Value('- [x] Charger\n- [ ] Rain jacket\n- Socks\nPlain'),
              pinned: Value(pinned),
              archived: Value(archived),
              updatedAt: Value(DateTime(2026, 12, day)),
            ),
          );
      await note('Older', 1);
      final id = await note('Packing', 2);
      await note('Not pinned', 3, pinned: false);
      await note('Archived', 4, archived: true);
      final n = await part('note');
      expect(n, {'id': id, 't': 'Packing', 'b': '☑ Charger\n☐ Rain jacket\n• Socks\nPlain'});
    });

    test('none pinned', () async {
      await db.saveNote(title: 'Private thought', body: 'x');
      expect(await part('note'), isEmpty);
    });

    test('a long one is cut, and never through an emoji', () {
      expect(noteForWidget('a' * maxNote), hasLength(maxNote));
      final cut = noteForWidget('${'a' * (maxNote - 1)}😀 more');
      expect(cut, '${'a' * (maxNote - 1)}…');
      expect(noteForWidget('line\n' * 5000).length, lessThanOrEqualTo(maxNote + 1));
    });
  });

  group('Agenda', () {
    test('in order, whole days first, with when each leaves the widget', () async {
      await event('Lecture', DateTime(2026, 12, 18, 16), DateTime(2026, 12, 18, 18));
      await event('Holiday', DateTime(2026, 12, 19), DateTime(2026, 12, 20), allDay: true);
      await event('Dentist', DateTime(2026, 12, 19, 9, 30), DateTime(2026, 12, 19, 10));
      await event('Too far', DateTime(2027, 1, 20, 9), DateTime(2027, 1, 20, 10));
      expect(await agenda(), [
        {
          't': 'Lecture',
          's': '16:00',
          'day': '2026-12-18',
          'end': DateTime(2026, 12, 18, 18).millisecondsSinceEpoch,
          'c': 0xFF3A78C9,
        },
        {
          't': 'Holiday',
          's': 'All day',
          'day': '2026-12-19',
          'end': DateTime(2026, 12, 20).millisecondsSinceEpoch,
          'c': 0xFF3A78C9,
        },
        {
          't': 'Dentist',
          's': '09:30',
          'day': '2026-12-19',
          'end': DateTime(2026, 12, 19, 10).millisecondsSinceEpoch,
          'c': 0xFF3A78C9,
        },
      ]);
    });

    test('a title of more lines shows its first one, without dots for the rest', () async {
      await event(
        'Winter break\r\nView this schedule: https://example.com',
        DateTime(2026, 12, 18, 13),
        DateTime(2026, 12, 18, 14),
      );
      expect((await agenda()).single['t'], 'Winter break');
    });

    test('an event over three days is on each of them', () async {
      await event('Trip', DateTime(2026, 12, 18, 14), DateTime(2026, 12, 20, 11));
      expect(
        [for (final e in await agenda()) '${e['day']} ${e['s']}'],
        ['2026-12-18 14:00', '2026-12-19 All day', '2026-12-20 Until 11:00'],
      );
    });

    test('a repeating one is there each time, and a hidden calendar is not', () async {
      await event('Run', DateTime(2026, 12, 4, 7), DateTime(2026, 12, 4, 8), repeat: 'weekly');
      expect([for (final e in await agenda()) e['day']], ['2026-12-18', '2026-12-25']);
      await (db.update(
        db.calendars,
      )..where((c) => c.id.equals(cal))).write(const CalendarsCompanion(visible: Value(false)));
      expect(await agenda(), isEmpty);
    });
  });

  test('with the app lock on they get nothing at all', () async {
    await spent(31000, DateTime(2026, 12, 3));
    await sub('Gym', 2000, DateTime(2026, 12, 28));
    await event('Dentist', DateTime(2026, 12, 19, 9), DateTime(2026, 12, 19, 10));
    final id = await db.saveNote(title: 'Secret plan', body: 'x');
    await db.setNotePinned(id, true);
    final j = await lines(locked: true);
    for (final k in ['spend', 'bills', 'note', 'agenda']) {
      expect(j.containsKey(k), isFalse, reason: k);
    }
    expect(jsonEncode(j), isNot(anyOf(contains('Gym'), contains('Dentist'), contains('Secret'), contains('310'))));
  });

  test('Android: all five are there, sleep with the phone, and use the names Ember sends', () {
    final manifest = read('android/app/src/main/AndroidManifest.xml');
    final code = read('android/app/src/main/kotlin/app/hub/personal/GlanceWidgets.kt');
    for (final (name, provider) in [
      ('spend', 'SpendWidgetProvider'),
      ('bills', 'BillsWidgetProvider'),
      ('note', 'NoteWidgetProvider'),
      ('agenda', 'AgendaWidgetProvider'),
      ('quick', 'QuickAddWidgetProvider'),
    ]) {
      expect(manifest, contains('android:name=".$provider"'));
      expect(manifest, contains('@xml/${name}_widget_info'));
      expect(code, contains('class $provider'));
      expect(read('android/app/src/main/res/xml/${name}_widget_info.xml'), contains('updatePeriodMillis="0"'));
    }
    expect(code, isNot(contains('RTC_WAKEUP')));
    expect(read('android/app/src/main/kotlin/app/hub/personal/QuickPlugin.kt'), contains('EVENT = "event"'));
    expect(LaunchAction.fromId('event'), LaunchAction.newEvent);
  });
}

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/clock/alarms.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/notification_ids.dart';
import 'package:hub/core/reminders.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Records what Reminders asks of the system instead of scheduling anything.
class _FakePlugin implements FlutterLocalNotificationsPlugin {
  final calls = <String>[];

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #cancelAll) calls.add('cancelAll');
    if (i.memberName == #cancelAllPendingNotifications) calls.add('cancelPending');
    if (i.memberName == #getActiveNotifications) return Future.value(<ActiveNotification>[]);
    if (i.memberName == #zonedSchedule) calls.add('schedule ${i.namedArguments[#id]}');
    return Future<void>.value();
  }
}

void main() {
  final now = DateTime(2026, 12, 16, 8); // A Wednesday.

  /// The range [id] falls in, by name, or null.
  String? rangeOf(int id) => notificationRanges.where((r) => id >= r.$2 && id < r.$3).firstOrNull?.$1;

  test('the notification id ranges never overlap', () {
    final sorted = [...notificationRanges]..sort((a, b) => a.$2.compareTo(b.$2));
    for (final r in sorted) {
      expect(r.$3, greaterThan(r.$2), reason: r.$1);
    }
    for (var i = 1; i < sorted.length; i++) {
      expect(sorted[i].$2, greaterThanOrEqualTo(sorted[i - 1].$3), reason: '${sorted[i - 1].$1} and ${sorted[i].$1}');
    }
    // Ids stay in a 32-bit int, which Android and Windows need.
    expect(sorted.last.$3, lessThan(1 << 31));
  });

  test('alarm rings, even of the highest alarm id, stay in the alarm range', () {
    final s = {
      alarmsKey: writeAlarms([
        const Alarm(id: 1, minutes: 7 * 60, days: 0x7f),
        const Alarm(id: maxAlarmId, minutes: 8 * 60, days: 0x7f),
      ]),
    };
    final plan = planAlarms(s, now);
    expect(plan, hasLength(2 * alarmHorizonDays));
    for (final r in plan) {
      expect(rangeOf(r.id), 'alarms', reason: '${r.id}');
    }
  });

  test('an alarm never takes the id of a summary or alert', () async {
    final db = AppDatabase(NativeDatabase.memory());
    // Before the fix alarm 1500 rang under 530000, the id of the week ahead, which is on by default, and alarm 500
    // under the first bill reminder.
    await db.writeSetting(
      alarmsKey,
      writeAlarms([
        const Alarm(id: 1500, minutes: 19 * 60, days: 0x7f),
        const Alarm(id: 500, minutes: 6 * 60, days: 0x7f),
      ]),
    );
    await db.writeSetting('auto.evening', '21:00');
    await db.addTodo('Report', due: DateTime(2026, 12, 16), remindAt: DateTime(2026, 12, 16, 15));
    final plan = await planReminders(db, now);
    expect(plan.where((r) => r.alarm), isNotEmpty);
    expect(plan.where((r) => !r.alarm), isNotEmpty);
    expect(plan.map((r) => r.id).toSet().length, plan.length);
    for (final r in plan) {
      expect(rangeOf(r.id), isNotNull, reason: '${r.id} ${r.title}');
      if (r.alarm) expect(rangeOf(r.id), 'alarms');
    }
    await db.close();
  });

  test('a full plan gives every kind its own ids, also after a hundred thousand rows', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final later = DateTime(2026, 12, 17, 12);
    for (final id in [1, 99999, 100002, 200003]) {
      await db
          .into(db.todos)
          .insert(TodosCompanion.insert(id: Value(id), title: 'Task $id', remindAt: Value(later), due: Value(later)));
      await db
          .into(db.applications)
          .insert(
            ApplicationsCompanion.insert(
              id: Value(id),
              company: 'Firm $id',
              remindAt: Value(later),
              deadline: Value(DateTime(2026, 12, 24)),
            ),
          );
      await db
          .into(db.habits)
          .insert(HabitsCompanion.insert(id: Value(id), name: 'Habit $id', color: 0, remindAt: const Value('20:00')));
    }
    for (var i = 0; i < 40; i++) {
      await db
          .into(db.subscriptions)
          .insert(
            SubscriptionsCompanion.insert(
              name: 'Bill $i',
              amountCents: 100,
              kind: EntryKind.expense,
              category: '',
              nextDate: later,
            ),
          );
    }
    final calendar = (await db.allCalendars().get()).first.id;
    for (var i = 0; i < 12; i++) {
      await db.saveEvent(
        EventsCompanion.insert(
          calendarId: calendar,
          title: 'Event $i',
          start: DateTime(2026, 12, 17, 9, i),
          end: DateTime(2026, 12, 17, 10, i),
          repeat: const Value('daily'),
          remindMinutes: const Value(0),
        ),
      );
    }
    await db.writeSetting(
      alarmsKey,
      writeAlarms([
        for (final id in [1, maxAlarmId]) Alarm(id: id, minutes: 7 * 60, days: 0x7f),
      ]),
    );
    await db.writeSetting('auto.evening', '21:00');

    final plan = await planReminders(db, now);
    expect(plan.map((r) => r.id).toSet(), hasLength(plan.length));
    final kinds = <String, String>{for (final r in plan) rangeOf(r.id)!: r.payload.split(':').first};
    expect(kinds, {
      'to-dos': 'todo',
      'events': 'event',
      'applications': 'application',
      'deadlines': 'application',
      'habits': 'habit',
      'bills': 'wallet',
      'alarms': 'alarm',
      'keep alarms': 'alarm',
      'overdue': 'todo',
      'briefing': 'today',
      'end of day': 'today',
      'week ahead': 'today',
    });

    // On screen, each is matched with its own row.
    final task = todoIds + 100002 % rowIds;
    expect(await finishedNotifications(db, {task}, DateTime(2026, 12, 17, 13)), isEmpty);
    await db.setTodoDone(100002, true);
    expect(await finishedNotifications(db, {task}, DateTime(2026, 12, 17, 13)), [task]);
    await db.close();
  });

  test('the nudge about overdue tasks goes once they are done, on any day', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final id = await db.addTodo('Report', due: DateTime(2026, 12, 14));
    final shown = {
      for (final r in await planReminders(db, now))
        if (rangeOf(r.id) == 'overdue') r.id,
    };
    expect(shown, hasLength(overdueDays));
    expect(await finishedNotifications(db, shown, now), isEmpty);
    await db.setTodoDone(id, true);
    expect(await finishedNotifications(db, shown, now), unorderedEquals(shown));
    await db.close();
  });

  test(
    'the first schedule after starting clears everything that waits, so ids an older version used are cancelled',
    () async {
      tzdata.initializeTimeZones();
      tz.setLocalLocation(tz.getLocation('Europe/Amsterdam'));
      final db = AppDatabase(NativeDatabase.memory());
      await db.writeSetting(alarmsKey, writeAlarms([const Alarm(id: 1, minutes: 7 * 60, days: 0x7f)]));
      final plugin = _FakePlugin();
      final reminders = Reminders.test(plugin);
      await reminders.resync(db);
      expect(plugin.calls.first, 'cancelPending');
      expect(plugin.calls.where((c) => c.startsWith('schedule')), isNotEmpty);
      // Nothing scheduled under the old alarm ids.
      for (final c in plugin.calls.skip(1)) {
        final id = int.parse(c.split(' ').last);
        expect(rangeOf(id), isNotNull);
      }
      // The same plan again leaves the schedule alone.
      plugin.calls.clear();
      await reminders.resync(db);
      expect(plugin.calls, isEmpty);
      await db.close();
    },
  );
}

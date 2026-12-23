// Reminders and alarms of the December 2026 audit: what cancels, waits, snoozes and comes back.
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/clock/alarms.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/notification_ids.dart';
import 'package:hub/core/reminders.dart';
import 'package:hub/core/snoozes.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

/// Records what Reminders asks of the system. [active] is what shows, [pending] what waits.
class _FakePlugin implements FlutterLocalNotificationsPlugin {
  final calls = <String>[];
  final active = <int>{};
  final pending = <int>{};
  int? failOn;

  @override
  dynamic noSuchMethod(Invocation i) {
    final id = i.namedArguments[#id] as int?;
    switch (i.memberName) {
      case #cancelAll:
        calls.add('cancelAll');
        active.clear();
        pending.clear();
      case #cancelAllPendingNotifications:
        calls.add('cancelPending');
        pending.clear();
      case #cancel:
        calls.add('cancel $id');
        active.remove(id);
        pending.remove(id);
      case #zonedSchedule:
        if (id == failOn) return Future<void>.error(ArgumentError('Must be a date in the future'));
        calls.add('schedule $id');
        pending.add(id!);
      case #show:
        calls.add('show $id');
        active.add(id!);
      case #getActiveNotifications:
        return Future.value([for (final a in active) ActiveNotification(id: a)]);
      case #pendingNotificationRequests:
        return Future.value([for (final p in pending) PendingNotificationRequest(p, null, null, null)]);
    }
    return Future<void>.value();
  }
}

NotificationResponse _tap(String? action, String payload, {int? id}) => NotificationResponse(
  notificationResponseType: NotificationResponseType.selectedNotificationAction,
  id: id,
  actionId: action,
  payload: payload,
);

void main() {
  tzdata.initializeTimeZones();
  late AppDatabase db;
  late _FakePlugin plugin;
  late Reminders reminders;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    plugin = _FakePlugin();
    reminders = Reminders.test(plugin, db: db);
  });
  tearDown(() => db.close());

  Future<List<Todo>> open() => (db.select(db.todos)..where((t) => t.done.equals(false))).get();
  DateTime soon([int minutes = 60]) {
    final n = DateTime.now().add(Duration(minutes: minutes));
    return DateTime(n.year, n.month, n.day, n.hour, n.minute);
  }

  group('repeating tasks that share a title', () {
    test('ticking one leaves the other alone and still comes back', () async {
      final day = dateOnly(DateTime.now());
      final morning = await db.addTodo('Pills', due: day, remindAt: day.add(const Duration(hours: 8)), repeat: 'daily');
      await db.addTodo(
        'Pills',
        due: addDays(day, 1),
        remindAt: addDays(day, 1).add(const Duration(hours: 20)),
        repeat: 'daily',
      );
      await db.setTodoDone(morning, true);
      final left = await open();
      expect(left.map((t) => t.remindAt!.hour).toSet(), {8, 20});
      // And back: only the copy the tick made goes.
      await db.setTodoDone(morning, false);
      final again = await open();
      expect(again.map((t) => t.id), contains(morning));
      expect(again.where((t) => t.remindAt!.hour == 20), hasLength(1));
      expect(again, hasLength(2));
    });
  });

  group('what is on screen', () {
    test('stays when the schedule is made again, a ringing alarm too', () async {
      await db.writeSetting(alarmsKey, writeAlarms([const Alarm(id: 1, minutes: 7 * 60, days: 0x7f)]));
      final id = await db.addTodo('Call the bank', remindAt: soon(-5));
      final ringing = alarmIds + 1 * alarmSlots;
      plugin.active.addAll({ringing, todoIds + id});
      await reminders.resync(db);
      expect(plugin.active, {ringing, todoIds + id});
      expect(plugin.calls, isNot(contains('cancelAll')));
    });

    test('goes when its task is done, deleted or snoozed', () async {
      final done = await db.addTodo('Done', remindAt: soon(-5));
      final gone = await db.addTodo('Deleted', remindAt: soon(-5));
      final later = await db.addTodo('Snoozed', remindAt: soon(-5));
      final still = await db.addTodo('Open', remindAt: soon(-5));
      plugin.active.addAll([done, gone, later, still].map((i) => todoIds + i));
      await reminders.resync(db);
      expect(plugin.active, hasLength(4));
      await db.setTodoDone(done, true);
      await db.deleteTodo(gone);
      await snoozeTodo(db, later, soon());
      await reminders.resync(db);
      expect(plugin.active, {todoIds + still});
      expect(plugin.pending, contains(todoIds + later));
    });

    test('on Windows only what waits is cancelled, one by one', () async {
      final win = Reminders.test(plugin, db: db, windows: true);
      plugin.pending.add(530000);
      await db.addTodo('Report', remindAt: soon());
      await win.resync(db);
      expect(plugin.calls, contains('cancel 530000'));
      expect(plugin.calls, isNot(contains('cancelAll')));
    });

    test('on Windows a finished one goes only when nothing else shows', () async {
      final win = Reminders.test(plugin, db: db, windows: true);
      final a = await db.addTodo('A', remindAt: DateTime.now().add(const Duration(seconds: 4)));
      final b = await db.addTodo('B', remindAt: DateTime.now().add(const Duration(seconds: 4)));
      await win.resync(db);
      await Future<void>.delayed(const Duration(seconds: 5));
      await db.setTodoDone(a, true);
      await win.resync(db);
      expect(plugin.calls, isNot(contains('cancelAll')));
      await db.setTodoDone(b, true);
      await win.resync(db);
      expect(plugin.calls, contains('cancelAll'));
    }, timeout: const Timeout(Duration(seconds: 60)));
  });

  test('one reminder that cannot be scheduled does not cost the rest', () async {
    final bad = await db.addTodo('Bad', remindAt: soon());
    final good = await db.addTodo('Good', remindAt: soon(90));
    await db.writeSetting(alarmsKey, writeAlarms([const Alarm(id: 1, minutes: 7 * 60, days: 0x7f)]));
    plugin.failOn = todoIds + bad;
    await reminders.resync(db);
    expect(plugin.pending, contains(todoIds + good));
    final scheduled = plugin.calls.where((c) => c.startsWith('schedule')).toList();
    expect(scheduled.first, 'schedule ${alarmIds + alarmSlots}', reason: 'alarms go first');
  });

  group('quiet hours', () {
    test('an alert that has to wait is kept with the plan', () async {
      final now = DateTime.now();
      String hm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
      await db.writeSetting(
        'auto.quiet',
        '${hm(now.subtract(const Duration(hours: 1)))}-${hm(now.add(const Duration(hours: 2)))}',
      );
      await reminders.showNow(moneyAlertIds + 5, 'Unusual payment', 'Shop, 80 euro');
      expect(plugin.pending, contains(moneyAlertIds + 5));
      // Anything else that changes makes the whole schedule again.
      await db.addTodo('Report', remindAt: soon());
      await reminders.resync(db);
      expect(plugin.pending, contains(moneyAlertIds + 5));
    });

    test('an event alert never comes after the event started', () async {
      await db.writeSetting('auto.quiet', '22:00-08:00');
      final cal = (await db.watchCalendars().first).first.id;
      final now = DateTime(2026, 12, 16, 12);
      Future<void> add(String title, DateTime start, {bool allDay = false, int before = 30}) => db.saveEvent(
        EventsCompanion.insert(
          calendarId: cal,
          title: title,
          start: start,
          end: start.add(const Duration(hours: 1)),
          allDay: Value(allDay),
          remindMinutes: Value(before),
        ),
      );
      await add('Train', DateTime(2026, 12, 17, 7));
      await add('Lecture', DateTime(2026, 12, 17, 8, 45), before: 60);
      await add('Birthday', DateTime(2026, 12, 17), allDay: true, before: 0);
      final at = {for (final r in await planReminders(db, now)) r.title: r.at};
      expect(at['Train'], DateTime(2026, 12, 17, 6, 30));
      expect(at['Lecture'], DateTime(2026, 12, 17, 8), reason: 'the morning is early enough');
      expect(at['Birthday'], DateTime(2026, 12, 17, 8));
    });
  });

  group('snoozing a task', () {
    test('does not move the repeating reminder', () async {
      final at = soon(-5);
      final id = await db.addTodo('Pills', due: dateOnly(at), remindAt: at, repeat: 'daily');
      await reminders.handle(_tap('snooze', 'todo:$id'));
      expect((await db.todoById(id))!.remindAt, at);
      final ring = (await planReminders(db, DateTime.now())).firstWhere((r) => r.id == todoIds + id).at;
      expect(ring.difference(DateTime.now()).inMinutes, inInclusiveRange(9, 10));
      await db.setTodoDone(id, true);
      final next = (await open()).single.remindAt!;
      expect((next.hour, next.minute), (at.hour, at.minute));
    });

    test('a reminder changed afterwards wins', () async {
      final id = await db.addTodo('Pills', remindAt: soon(-5));
      await snoozeTodo(db, id, soon(30));
      final t = (await db.todoById(id))!;
      await db.updateTodo(t.copyWith(remindAt: Value(soon(120))));
      expect(ringsAt((await db.todoById(id))!, await db.readSettings()), soon(120));
    });

    test('Later opens the choices', () async {
      final opened = <String>[];
      reminders.onOpen = opened.add;
      final id = await db.addTodo('Pills', remindAt: soon(-5));
      await reminders.handle(_tap('later', 'todo:$id'));
      expect(opened, ['snooze:$id']);
      expect(snoozeChoices(DateTime(2026, 12, 16, 10)).map((c) => c.$2), [
        DateTime(2026, 12, 16, 11),
        DateTime(2026, 12, 16, 18),
        DateTime(2026, 12, 17, 9),
      ]);
      expect(snoozeChoices(DateTime(2026, 12, 16, 19)), hasLength(2), reason: 'the evening has begun');
    });

    test('a Windows button says which task it was on', () async {
      final win = Reminders.test(plugin, db: db, windows: true);
      final id = await db.addTodo('Pills', remindAt: soon(-5));
      await win.handle(_tap(null, 'done|todo:$id'));
      expect((await db.todoById(id))!.done, isTrue);
    });
  });

  group('snoozing alarms', () {
    test('two at once, each with its own name, also the second time', () async {
      await db.writeSetting(
        alarmsKey,
        writeAlarms([
          const Alarm(id: 1, minutes: 7 * 60, days: 0x7f, label: 'Gym'),
          const Alarm(id: 2, minutes: 7 * 60 + 5, days: 0x7f, label: 'Pills'),
        ]),
      );
      await reminders.handle(_tap('snooze', 'alarm:1'));
      await reminders.handle(_tap('snooze', 'alarm:2'));
      await reminders.handle(_tap('snooze', 'alarm:snooze:1'));
      final s = await db.readSettings();
      expect({for (final z in activeSnoozes(s, DateTime.now())) z.alarm: z.label}, {1: 'Gym', 2: 'Pills'});
      expect(plugin.pending, containsAll([snoozeIds + 1, snoozeIds + 2]));
      // Stop ends its own snooze only.
      await reminders.handle(_tap('stop', 'alarm:snooze:1'));
      expect(activeSnoozes(await db.readSettings(), DateTime.now()).single.alarm, 2);
      // An alarm switched off takes its snooze with it.
      await db.writeSetting(alarmsKey, writeAlarms([const Alarm(id: 2, minutes: 425, days: 0x7f, on: false)]));
      expect(activeSnoozes(await db.readSettings(), DateTime.now()), isEmpty);
    });

    test('the one snooze an older version kept still rings', () {
      final now = DateTime(2026, 12, 16, 7);
      final raw = jsonEncode({'at': now.add(const Duration(minutes: 9)).millisecondsSinceEpoch, 'l': 'Wake up'});
      expect(planAlarms({snoozeKey: raw}, now).single.title, 'Wake up');
    });

    test('answering an alarm keeps its next ring', () async {
      await db.writeSetting(alarmsKey, writeAlarms([const Alarm(id: 1, minutes: 7 * 60, days: 0x7f)]));
      await reminders.resync(db);
      final id = alarmIds + alarmSlots;
      expect(plugin.pending, contains(id));
      await reminders.handle(_tap('stop', 'alarm:1', id: id));
      expect(plugin.pending, contains(id));
    });
  });

  test('a one-off alarm follows the clock to another time zone', () {
    final now = DateTime(2026, 12, 16, 22);
    final a = armed(const Alarm(id: 1, minutes: 7 * 60), now);
    // Another zone: the same moment reads differently, 07:00 does not.
    final j = a.toJson()..['once'] = a.onceAt! + const Duration(hours: 1).inMilliseconds;
    expect(Alarm.fromJson(j)!.nextAfter(now), DateTime(2026, 12, 17, 7));
    // One set by an older version has only the moment.
    expect(Alarm.fromJson(j..remove('day'))!.nextAfter(now), DateTime(2026, 12, 17, 8));
  });

  group('alerts of a subscribed calendar', () {
    const link = 'https://example.com/lectures.ics';
    final now = DateTime(2026, 12, 16, 8);
    late int cal;
    Future<List<PlannedReminder>> alerts() async =>
        (await planReminders(db, now)).where((r) => r.payload == 'event').toList();
    Future<void> refresh() => db.replaceFeedEvents(cal, [
      EventsCompanion.insert(
        calendarId: cal,
        title: 'Lecture',
        start: DateTime(2026, 12, 16, 10, 45),
        end: DateTime(2026, 12, 16, 12, 30),
        location: const Value('Room 1'),
        uid: const Value('lecture-1'),
      ),
    ]);
    setUp(() async {
      cal = await db.saveCalendar(
        CalendarsCompanion.insert(name: 'Lectures', color: 0xFF6650AE, icsUrl: const Value(link)),
      );
      await refresh();
    });

    test('ring when set, and keep their id over a refresh', () async {
      expect(await alerts(), isEmpty);
      await db.writeSetting(feedAlertsKey, withFeedAlert(null, link, 15));
      final first = (await alerts()).single;
      expect(first.at, DateTime(2026, 12, 16, 10, 30));
      expect(first.body, contains('Room 1'));
      await refresh();
      expect((await alerts()).single.id, first.id);
      expect(await finishedNotifications(db, {first.id}, now), isEmpty);
      await db.writeSetting(feedAlertsKey, withFeedAlert((await db.readSettings())[feedAlertsKey], link, null));
      expect(await alerts(), isEmpty);
    });

    test('the link itself is not written down', () {
      expect(withFeedAlert(null, link, 15), isNot(contains('example')));
    });
  });
}

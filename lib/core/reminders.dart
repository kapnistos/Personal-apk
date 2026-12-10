import 'brand.dart' as brand;

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/timezone.dart' as tz;

import '../apps/clock/alarms.dart';
import 'automations.dart';
import 'db/database.dart';
import 'format.dart';

/// Schedules local notifications for to-do, calendar and internship reminders.
///
/// Every reminder is derived from the database, so [resync] can rebuild the
/// whole schedule at any time (app start, after edits).
class Reminders {
  Reminders._();
  static final instance = Reminders._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  bool _exact = false;
  AppDatabase? _db;

  /// Called when a notification is tapped, with its payload (for example "todo:12").
  void Function(String payload)? onOpen;

  static const _todoActions = [
    AndroidNotificationAction('done', 'Done', showsUserInterface: true),
    AndroidNotificationAction('snooze', 'Snooze 10 min', showsUserInterface: true),
  ];

  static NotificationDetails _details({bool todo = false}) => NotificationDetails(
    android: AndroidNotificationDetails(
      'reminders',
      'Reminders',
      channelDescription: 'To-do, calendar and internship reminders',
      importance: Importance.high,
      priority: Priority.high,
      category: AndroidNotificationCategory.reminder,
      icon: 'ic_stat_hub',
      color: const Color(0xFF1F6F54),
      actions: todo ? _todoActions : null,
    ),
    iOS: const DarwinNotificationDetails(),
    windows: WindowsNotificationDetails(
      actions: todo
          ? const [
              WindowsAction(content: 'Done', arguments: 'done'),
              WindowsAction(content: 'Snooze 10 min', arguments: 'snooze'),
            ]
          : const [],
    ),
  );

  static const _automationDetails = NotificationDetails(
    android: AndroidNotificationDetails(
      'automations',
      'Briefings and alerts',
      channelDescription: 'Morning briefing, bill reminders, low-balance alerts, weekly review and habits',
      importance: Importance.defaultImportance,
      icon: 'ic_stat_hub',
      color: Color(0xFF1F6F54),
      styleInformation: BigTextStyleInformation(''),
    ),
    iOS: DarwinNotificationDetails(presentSound: false),
    windows: WindowsNotificationDetails(),
  );

  static const _alarmActions = [
    AndroidNotificationAction('stop', 'Stop', showsUserInterface: true, cancelNotification: true),
    AndroidNotificationAction(
      'snooze',
      'Snooze $snoozeMinutes min',
      showsUserInterface: true,
      cancelNotification: true,
    ),
  ];

  /// Alarms and the timer: the alarm sound, on the alarm volume, ringing until Stop or Snooze.
  static final _alarmDetails = NotificationDetails(
    android: AndroidNotificationDetails(
      'alarms',
      'Alarms and timers',
      channelDescription: 'Your alarms and the timer. They ring on the alarm volume until you stop them.',
      importance: Importance.max,
      priority: Priority.max,
      category: AndroidNotificationCategory.alarm,
      audioAttributesUsage: AudioAttributesUsage.alarm,
      // FLAG_INSISTENT: the sound repeats until the notification is answered.
      additionalFlags: Int32List.fromList(const [4]),
      autoCancel: false,
      ongoing: true,
      // Stops on its own after ten minutes, like a clock app's alarm.
      timeoutAfter: 10 * 60 * 1000,
      icon: 'ic_stat_hub',
      color: const Color(0xFFC96442),
      actions: _alarmActions,
    ),
    iOS: const DarwinNotificationDetails(interruptionLevel: InterruptionLevel.timeSensitive),
    windows: const WindowsNotificationDetails(
      scenario: WindowsNotificationScenario.alarm,
      actions: [
        WindowsAction(content: 'Stop', arguments: 'stop'),
        WindowsAction(content: 'Snooze $snoozeMinutes min', arguments: 'snooze'),
      ],
    ),
  );

  bool get supported => !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isWindows);

  Future<void> init(AppDatabase db) async {
    _db = db;
    if (!supported || _ready) return;
    try {
      final local = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(local.identifier));
    } catch (_) {
      // Unknown zone name: fall back to UTC offsets, which is still correct
      // for scheduling because we convert from local DateTimes.
    }
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_stat_hub'),
          // Asked for the first time a reminder is set, not at launch.
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
          windows: WindowsInitializationSettings(
            appName: brand.appName,
            appUserModelId: 'Hub.App',
            guid: '6a1f4c9e-8b2d-4f3a-9c7e-2d5b8a1e0f43',
          ),
        ),
        onDidReceiveNotificationResponse: _handle,
      );
      _ready = true;
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp ?? false) {
        final r = launch!.notificationResponse;
        if (r != null) await _handle(r);
      }
      await _refreshExact();
    } catch (e) {
      debugPrint('Notifications unavailable: $e');
    }
  }

  Future<void> _handle(NotificationResponse r) async {
    final payload = r.payload ?? '';
    final db = _db;
    final todoId = payload.startsWith('todo:') ? int.tryParse(payload.substring(5)) : null;
    final action = r.actionId ?? '';
    if (db != null && todoId != null && action == 'done') {
      await db.setTodoDone(todoId, true);
      return;
    }
    if (db != null && todoId != null && action == 'snooze') {
      await db.snoozeTodo(todoId, const Duration(minutes: 10));
      return;
    }
    if (payload.startsWith('alarm') || payload == 'timer') {
      if (db != null) await _answerAlarm(db, payload, action, r.id);
      if (action == 'snooze' || action == 'stop') return;
    }
    if (payload.isNotEmpty) onOpen?.call(payload);
  }

  /// Stop or Snooze on a ringing alarm. A timer that rang is cleared, so it does not ring again.
  Future<void> _answerAlarm(AppDatabase db, String payload, String action, int? id) async {
    try {
      if (id != null) await _plugin.cancel(id: id);
      final s = await db.readSettings();
      if (payload == 'timer') await db.writeSetting(timerKey, '');
      if (action == 'snooze') {
        var label = 'Alarm';
        final alarmId = int.tryParse(payload.split(':').last);
        for (final a in readAlarms(s[alarmsKey])) {
          if (a.id == alarmId && a.label.isNotEmpty) label = a.label;
        }
        if (payload == 'timer') label = 'Timer';
        await db.writeSetting(snoozeKey, snoozeJson(DateTime.now().add(const Duration(minutes: snoozeMinutes)), label));
      } else if (payload == 'alarm:snooze') {
        await db.writeSetting(snoozeKey, '');
      }
      await resync(db);
    } catch (e) {
      debugPrint('Could not answer alarm: $e');
    }
  }

  Future<void> _refreshExact() async {
    if (!Platform.isAndroid) {
      _exact = true;
      return;
    }
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    _exact = await android?.canScheduleExactNotifications() ?? false;
  }

  /// Whether reminders can show. Null when unknown.
  Future<bool?> allowed() async {
    if (!_ready) return null;
    if (Platform.isIOS) {
      final ios = await _plugin
          .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
          ?.checkPermissions();
      return ios?.isEnabled;
    }
    if (Platform.isAndroid) {
      return _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.areNotificationsEnabled();
    }
    return true;
  }

  /// Asks Android 13+ for permission to post notifications and to ring on time.
  Future<void> requestPermission() async {
    if (!_ready) return;
    if (Platform.isIOS) {
      await _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()?.requestPermissions(
        alert: true,
        badge: true,
        sound: true,
      );
      return;
    }
    if (!Platform.isAndroid) return;
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await android?.requestNotificationsPermission();
    if (!(await android?.canScheduleExactNotifications() ?? true)) {
      await android?.requestExactAlarmsPermission();
    }
    await _refreshExact();
  }

  /// Asks to show notifications, and nothing else, when that was not decided yet.
  Future<void> askToNotify() async {
    if (!_ready || await allowed() != false) return;
    if (Platform.isIOS) return requestPermission();
    await _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
  }

  /// Asks once, the first time a reminder is set, so reminders don't silently never show.
  Future<void> ensurePermission() async {
    if (!_ready || !(Platform.isAndroid || Platform.isIOS)) return;
    if (await allowed() == true && _exact) return;
    await requestPermission();
    if (_db != null) await resync(_db!);
  }

  Future<void>? _running;
  bool _again = false;
  String? _lastPlan;

  /// Rebuilds all pending reminders for the next 30 days.
  ///
  /// Calls that arrive while one is running are folded into a single rerun,
  /// and nothing is touched when the plan is the same as last time.
  Future<void> resync(AppDatabase db) async {
    if (!_ready) return;
    if (_running != null) {
      _again = true;
      return _running;
    }
    final run = _resyncLoop(db);
    _running = run;
    try {
      await run;
    } finally {
      _running = null;
    }
  }

  Future<void> _resyncLoop(AppDatabase db) async {
    do {
      _again = false;
      try {
        var plan = await planReminders(db, DateTime.now());
        // iOS keeps at most 64 pending notifications, so it gets the soonest ones.
        if (!kIsWeb && Platform.isIOS && plan.length > 60) {
          plan = ([...plan]..sort((a, b) => a.at.compareTo(b.at))).take(60).toList();
        }
        final key = '$_exact\n${plan.join('\n')}';
        if (key == _lastPlan) continue;
        await _plugin.cancelAll();
        _lastPlan = null;
        for (final r in plan) {
          await _schedule(
            r.id,
            r.at,
            r.title,
            r.body,
            payload: r.payload,
            todo: r.todo,
            quiet: r.quiet,
            alarm: r.alarm,
          );
        }
        _lastPlan = key;
      } catch (e) {
        _lastPlan = null;
        debugPrint('Could not schedule reminders: $e');
      }
    } while (_again);
  }

  /// Shows an alert now, or at the end of quiet hours when it is inside them. Does nothing where
  /// notifications are not available.
  Future<void> showNow(int id, String title, String body, {String payload = 'wallet'}) async {
    if (!_ready) return;
    final db = _db;
    final quiet = db == null ? null : AutomationSettings(await db.readSettings()).quiet;
    final now = DateTime.now();
    final at = afterQuietHours(now, quiet);
    try {
      if (at.isAfter(now)) {
        await _schedule(id, at, title, body, payload: payload, quiet: true);
      } else {
        await _plugin.show(id: id, title: title, body: body, notificationDetails: _automationDetails, payload: payload);
      }
    } catch (e) {
      debugPrint('Could not show alert: $e');
    }
  }

  Future<void> _schedule(
    int id,
    DateTime at,
    String title,
    String body, {
    String? payload,
    bool todo = false,
    bool quiet = false,
    bool alarm = false,
  }) => _plugin.zonedSchedule(
    id: id,
    scheduledDate: tz.TZDateTime.from(at, tz.local),
    notificationDetails: alarm ? _alarmDetails : (quiet ? _automationDetails : _details(todo: todo)),
    // Alarms use the alarm clock slot: always on time, even in battery saver, with the alarm icon in the status bar.
    androidScheduleMode: alarm && _exact
        ? AndroidScheduleMode.alarmClock
        : (_exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle),
    title: title,
    body: body,
    payload: payload,
  );
}

/// One notification to schedule.
class PlannedReminder {
  const PlannedReminder(
    this.id,
    this.at,
    this.title,
    this.body,
    this.payload, {
    this.todo = false,
    this.quiet = false,
    this.alarm = false,
  });
  final int id;
  final DateTime at;
  final String title;
  final String body;
  final String payload;
  final bool todo;
  final bool quiet;

  /// Rings like an alarm clock (alarms and the timer).
  final bool alarm;

  @override
  String toString() => '$id $at $title $body $payload $todo $quiet $alarm';
}

String _hm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

/// Every reminder for the next 30 days, worked out from the database.
Future<List<PlannedReminder>> planReminders(AppDatabase db, DateTime now) async {
  final horizon = addDays(now, 30);
  final out = <PlannedReminder>[];

  for (final t in await db.todosWithReminders()) {
    final at = t.remindAt!;
    if (at.isBefore(now) || at.isAfter(horizon)) continue;
    out.add(
      PlannedReminder(
        100000 + t.id,
        at,
        t.title,
        t.due == null ? 'To-do' : 'Due ${friendlyDay(t.due!, now: now)}',
        'todo:${t.id}',
        todo: true,
      ),
    );
  }

  for (final a in await db.applicationsWithReminders()) {
    if (a.status == 'rejected' || a.status == 'offer') continue;
    final name = [a.company, if (a.role.isNotEmpty) a.role].join(' · ');
    if (a.remindAt != null && a.remindAt!.isAfter(now) && a.remindAt!.isBefore(horizon)) {
      out.add(
        PlannedReminder(
          300000 + a.id,
          a.remindAt!,
          'Internship: $name',
          a.deadline == null ? 'Time to work on this application' : 'Deadline ${friendlyDay(a.deadline!, now: now)}',
          'application:${a.id}',
        ),
      );
    }
    // Two days before an open deadline, at 9:00.
    final d = a.deadline;
    if (d != null && (a.status == 'wishlist' || a.status == 'preparing')) {
      final warn = DateTime(d.year, d.month, d.day - 2, 9);
      if (warn.isAfter(now) && warn.isBefore(horizon)) {
        out.add(
          PlannedReminder(
            400000 + a.id,
            warn,
            'Apply soon: $name',
            'Deadline ${friendlyDay(d, now: now)}',
            'application:${a.id}',
          ),
        );
      }
    }
  }

  // Briefings, bill reminders, low-balance warnings, weekly review, habits. Inside quiet hours they wait
  // until the morning, unless you picked that time yourself (a briefing at 06:30 still comes at 06:30).
  final settings = await db.readSettings();
  final quiet = AutomationSettings(settings).quiet;
  // Alarms ring when you set them, quiet hours or not.
  for (final r in planAlarms(settings, now)) {
    out.add(PlannedReminder(r.id, r.at, r.title, r.body, r.payload, alarm: true));
  }
  for (final p in await planAutomations(db, now: now)) {
    final own = p.payload == 'today' || p.payload == 'habit';
    out.add(PlannedReminder(p.id, own ? p.at : afterQuietHours(p.at, quiet), p.title, p.body, p.payload, quiet: true));
  }

  var n = 0;
  for (final e in await db.eventsWithReminders()) {
    for (final start in occurrences(e, now, horizon)) {
      // An all-day event's "at the start" reminder would ring at midnight; quiet hours move it to the morning.
      final at = afterQuietHours(start.subtract(Duration(minutes: e.remindMinutes!)), quiet);
      if (at.isBefore(now)) continue;
      final when = e.allDay ? friendlyDay(start, now: now) : '${friendlyDay(start, now: now)} ${_hm(start)}';
      out.add(
        PlannedReminder(
          200000 + n,
          at,
          e.title,
          [when, if (e.location.isNotEmpty) e.location].join(' · '),
          'event:${e.id}',
        ),
      );
      n++;
      // Android allows each app about 500 pending alarms; stay well below.
      if (out.length > 400) return out;
    }
  }
  return out;
}

/// When the occurrence of [e] starting at [start] ends. All-day events last whole
/// days, so one that spans a clock change still ends at midnight.
DateTime occurrenceEnd(Event e, DateTime start) =>
    e.allDay ? addDays(start, daysBetween(e.start, e.end)) : start.add(e.end.difference(e.start));

/// Start times of [e] that fall in [from, to), expanding repeats.
List<DateTime> occurrences(Event e, DateTime from, DateTime to) {
  final out = <DateTime>[];
  final length = e.end.difference(e.start);
  // Jump close to [from] so old daily or weekly events don't need thousands of steps.
  final gap = daysBetween(e.start, from) - length.inDays - 1;
  var i = switch (e.repeat) {
    'daily' when gap > 0 => gap,
    'weekly' when gap > 0 => gap ~/ 7,
    'biweekly' when gap > 0 => gap ~/ 14,
    'monthly' when gap > 31 => gap ~/ 31,
    'yearly' when gap > 366 => gap ~/ 366,
    _ => 0,
  };
  DateTime nth(int n) => switch (e.repeat) {
    'daily' => DateTime(e.start.year, e.start.month, e.start.day + n, e.start.hour, e.start.minute),
    'weekly' => DateTime(e.start.year, e.start.month, e.start.day + 7 * n, e.start.hour, e.start.minute),
    'biweekly' => DateTime(e.start.year, e.start.month, e.start.day + 14 * n, e.start.hour, e.start.minute),
    'monthly' => addMonths(e.start, n),
    'yearly' => addMonths(e.start, 12 * n),
    _ => n == 0 ? e.start : to,
  };
  var start = nth(i);
  var steps = 0;
  while (start.isBefore(to) && steps < 1000) {
    final end = occurrenceEnd(e, start);
    if (end.isAfter(from) || (length == Duration.zero && !start.isBefore(from))) {
      out.add(start);
    }
    i++;
    steps++;
    if (e.repeat == 'none') break;
    start = nth(i);
  }
  return out;
}

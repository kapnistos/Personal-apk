import 'brand.dart' as brand;

import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:timezone/timezone.dart' as tz;

import '../apps/clock/alarms.dart';
import '../apps/clock/first_event.dart';
import 'automations.dart';
import 'db/database.dart';
import 'format.dart';
import 'notification_ids.dart';
import 'reminder_queue.dart';
import 'repeat.dart';
import 'snoozes.dart';

/// Why reminders or alarms would not come, or not on time.
enum ReminderTrouble {
  off('Notifications are off', 'No alarm or reminder from Ember can ring or show on this device.', 'Allow'),
  alarmsOff('Alarms are switched off', 'Alarms and timers of Ember are off in the settings of your phone.', 'Settings'),
  remindersOff('Reminders are switched off', 'They are off for Ember in the settings of your phone.', 'Settings'),
  late('Alarms can be late', 'Your phone does not let Ember ring at an exact time.', 'Allow'),
  failed('Not every reminder is set', 'Your phone refused one or more alarms or reminders.', 'Try again');

  const ReminderTrouble(this.title, this.text, this.action);
  final String title;
  final String text;
  final String action;

  /// The worst first. [silenced]: the kinds of notification that are switched off in the phone's settings.
  static ReminderTrouble? of({
    required bool? allowed,
    Set<String> silenced = const {},
    bool exact = true,
    bool failed = false,
  }) {
    if (allowed == false) return off;
    if (silenced.contains('alarms')) return alarmsOff;
    if (silenced.contains('reminders')) return remindersOff;
    if (!exact) return late;
    return failed ? ReminderTrouble.failed : null;
  }
}

/// Schedules local notifications for to-do, calendar and internship reminders.
///
/// Every reminder is derived from the database, so [resync] can rebuild the
/// whole schedule at any time (app start, after edits).
class Reminders {
  Reminders._() : _plugin = FlutterLocalNotificationsPlugin(), _windows = !kIsWeb && Platform.isWindows;
  static final instance = Reminders._();

  /// A copy that hands its schedule to [plugin], for tests.
  @visibleForTesting
  Reminders.test(this._plugin, {this._db, this._windows = false, this._quietActions = false}) {
    _ready = true;
  }

  final FlutterLocalNotificationsPlugin _plugin;
  final bool _windows;
  bool _ready = false;
  bool _exact = false;

  /// Whether the last schedule could not be handed over whole, or notifications did not start at all.
  bool _failed = false;
  @visibleForTesting
  bool get failed => _failed;

  /// Whether Done and Snooze are answered without opening Ember (see reminder_queue.dart).
  bool _quietActions = false;
  AppDatabase? _db;

  /// Called when a notification is tapped, with its payload (for example "todo:12").
  void Function(String payload)? onOpen;

  List<AndroidNotificationAction> _actions({bool later = false}) => [
    AndroidNotificationAction('done', 'Done', showsUserInterface: !_quietActions),
    AndroidNotificationAction('snooze', 'Snooze 10 min', showsUserInterface: !_quietActions),
    // Asks until when, so it opens Ember.
    if (later) const AndroidNotificationAction('later', 'Later', showsUserInterface: true),
  ];

  /// Windows hands back only a button's own text, so that says which notification it was on: "done|todo:12".
  static WindowsAction _button(String label, String action, String? payload) =>
      WindowsAction(content: label, arguments: '$action|${payload ?? ''}');

  NotificationDetails _details({bool todo = false, String? payload}) => NotificationDetails(
    android: AndroidNotificationDetails(
      'reminders',
      'Reminders',
      channelDescription: _remindersText,
      importance: Importance.high,
      priority: Priority.high,
      category: AndroidNotificationCategory.reminder,
      icon: 'ic_stat_hub',
      color: const Color(0xFF1F6F54),
      actions: todo ? _actions(later: true) : null,
    ),
    iOS: const DarwinNotificationDetails(),
    windows: WindowsNotificationDetails(
      actions: todo
          ? [
              _button('Done', 'done', payload),
              _button('Snooze 10 min', 'snooze', payload),
              _button('Later', 'later', payload),
            ]
          : const [],
    ),
  );

  static final _automationDetails = _quietDetails();

  /// A habit's reminder, which can be answered on the notification itself.
  NotificationDetails _habitDetails(String payload) => _quietDetails(
    actions: _actions(),
    buttons: [_button('Done', 'done', payload), _button('Snooze 10 min', 'snooze', payload)],
  );

  static NotificationDetails _quietDetails({
    List<AndroidNotificationAction>? actions,
    List<WindowsAction> buttons = const [],
  }) => NotificationDetails(
    android: AndroidNotificationDetails(
      'automations',
      'Briefings and alerts',
      channelDescription: 'Morning briefing, bill reminders, low-balance alerts, weekly review and habits',
      importance: Importance.defaultImportance,
      icon: 'ic_stat_hub',
      color: const Color(0xFF1F6F54),
      styleInformation: const BigTextStyleInformation(''),
      actions: actions,
    ),
    iOS: const DarwinNotificationDetails(presentSound: false),
    windows: WindowsNotificationDetails(actions: buttons),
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
  static NotificationDetails _alarmDetails(String? payload) => NotificationDetails(
    android: AndroidNotificationDetails(
      'alarms',
      'Alarms and timers',
      channelDescription: _alarmsText,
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
    windows: WindowsNotificationDetails(
      scenario: WindowsNotificationScenario.alarm,
      actions: [_button('Stop', 'stop', payload), _button('Snooze $snoozeMinutes min', 'snooze', payload)],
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
      await _makeChannels();
      _quietActions = await answersWhileClosed();
      _ready = true;
      await _refreshExact();
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp ?? false) {
        final r = launch!.notificationResponse;
        if (r != null) await _handle(r);
      }
    } catch (e) {
      _failed = true;
      debugPrint('Notifications unavailable: $e');
    }
  }

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  /// The kinds of notification the phone may have to show by itself (PlanKeeper.kt), before Ember showed one: Android
  /// drops what belongs to a kind it does not know. The same as [_details] and [_alarmDetails] would make.
  Future<void> _makeChannels() async {
    if (!Platform.isAndroid) return;
    for (final c in const [
      AndroidNotificationChannel('reminders', 'Reminders', description: _remindersText, importance: Importance.high),
      AndroidNotificationChannel(
        'alarms',
        'Alarms and timers',
        description: _alarmsText,
        importance: Importance.max,
        audioAttributesUsage: AudioAttributesUsage.alarm,
      ),
    ]) {
      await _android?.createNotificationChannel(c);
    }
  }

  static const _remindersText = 'To-do, calendar and internship reminders';
  static const _alarmsText = 'Your alarms and the timer. They ring on the alarm volume until you stop them.';

  /// What keeps reminders or alarms from coming, or null when all is well (or not known).
  Future<ReminderTrouble?> trouble() async {
    if (!supported) return null;
    if (!_ready) return _failed ? ReminderTrouble.failed : null;
    var silenced = <String>{};
    if (Platform.isAndroid) {
      await _refreshExact();
      silenced = {
        for (final c in await _android?.getNotificationChannels() ?? const <AndroidNotificationChannel>[])
          if (c.importance == Importance.none) c.id,
      };
    }
    return ReminderTrouble.of(allowed: await allowed(), silenced: silenced, exact: _exact, failed: _failed);
  }

  /// Asks the phone to put [t] right, in its settings where it no longer asks. Then the schedule is made again.
  Future<void> fix(ReminderTrouble t, AppDatabase db) async {
    if (!_ready) await init(db);
    switch (t) {
      case ReminderTrouble.off:
        await askToNotify();
        if (await allowed() == false) await _openSettings();
      case ReminderTrouble.alarmsOff || ReminderTrouble.remindersOff:
        await _openSettings();
      case ReminderTrouble.late:
        await _android?.requestExactAlarmsPermission();
      case ReminderTrouble.failed:
        _lastPlan = null;
    }
    await resync(db);
  }

  Future<void> _openSettings() async {
    if (Platform.isAndroid) {
      await _android?.openAppNotificationSettings();
    } else if (Platform.isIOS) {
      await _plugin
          .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
          ?.openAppNotificationSettings();
    }
  }

  @visibleForTesting
  Future<void> handle(NotificationResponse r) => _handle(r);

  Future<void> _handle(NotificationResponse r) async {
    var payload = r.payload ?? '', action = r.actionId ?? '';
    final bar = payload.indexOf('|');
    if (_windows && const {'done', 'snooze', 'later', 'stop'}.contains(payload.split('|').first) && bar > 0) {
      action = payload.substring(0, bar);
      payload = payload.substring(bar + 1);
    }
    final db = _db;
    final todoId = payload.startsWith('todo:') ? int.tryParse(payload.substring(5)) : null;
    final habit = readHabitPayload(payload);
    if (db != null && (todoId != null || habit != null) && (action == 'done' || action == 'snooze')) {
      await doTick(db, {
        'todo': ?todoId,
        if (habit != null) ...{'habit': habit.habit, 'day': AppDatabase.dayKey(habit.day)},
        if (action == 'done') 'done': true else 'snooze': DateTime.now().add(reminderSnooze).millisecondsSinceEpoch,
      });
      await resync(db);
      return;
    }
    if (todoId != null && action == 'later') {
      onOpen?.call('snooze:$todoId');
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
      // Its next ring may wait under the same id, and is cancelled with it: the schedule has to be made again.
      _lastPlan = null;
      final s = await db.readSettings();
      if (payload == 'timer') await db.writeSetting(timerKey, '');
      final now = DateTime.now();
      final alarmId = payload == 'timer' ? 0 : int.tryParse(payload.split(':').last) ?? 0;
      final others = [
        for (final z in readSnoozes(s[snoozeKey]))
          if (z.alarm != alarmId && z.at.isAfter(now)) z,
      ];
      if (action == 'snooze') {
        final own = readAlarms(s[alarmsKey]).where((a) => a.id == alarmId).firstOrNull;
        final label = payload == 'timer'
            ? 'Timer'
            : (own?.label.isNotEmpty ?? false)
            ? own!.label
            : 'Alarm';
        final again = Snooze(now.add(const Duration(minutes: snoozeMinutes)), label, alarm: alarmId);
        await db.writeSetting(snoozeKey, writeSnoozes([...others, again]));
      } else if (payload.startsWith('alarm:snooze')) {
        await db.writeSetting(snoozeKey, writeSnoozes(others));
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

  /// Whether permission was asked since Ember was opened, so nothing asks a second time right after a "no".
  bool asked = false;

  /// Asks Android 13+ for permission to post notifications and to ring on time.
  Future<void> requestPermission() async {
    if (!_ready) return;
    asked = true;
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
  bool _gentle = false;
  String? _lastPlan;

  /// Rebuilds all pending reminders for the next 30 days.
  ///
  /// Calls that arrive while one is running are folded into a single rerun,
  /// and nothing is touched when the plan is the same as last time.
  ///
  /// With [gentle] nothing that still has to ring is ever taken off, not even for the moment it takes to put it back:
  /// for the background sync, which the phone can stop at any point with nobody there to open Ember again.
  Future<void> resync(AppDatabase db, {bool gentle = false}) async {
    if (!_ready) return;
    _gentle = gentle;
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
        // It can be given or taken back in the phone's settings at any time.
        if (Platform.isAndroid) await _refreshExact();
        var plan = await planReminders(db, DateTime.now());
        // iOS keeps at most 64 pending notifications, so it gets the soonest ones.
        if (!kIsWeb && Platform.isIOS && plan.length > 60) {
          plan = ([...plan]..sort((a, b) => a.at.compareTo(b.at))).take(60).toList();
        }
        await _clearFinished(db);
        // The offset is part of it: after a trip "07:00" is another moment, though the plan reads the same.
        final clock = DateTime.now();
        final key = '$_exact ${clock.timeZoneOffset} ${clock.timeZoneName}\n${plan.join('\n')}';
        if (key == _lastPlan) {
          await planMade();
          continue;
        }
        _lastPlan = null;
        await planStarts();
        // Everything that waits goes, not only what the plan replaces: the first run after an update also clears ids
        // an older version used (alarms moved out of the automation range in December 2026). What is on screen
        // stays, and an alarm that rings keeps ringing.
        final gentle = _gentle, before = DateTime.now();
        if (gentle) {
          final keep = {for (final r in plan) r.id};
          for (final p in await _plugin.pendingNotificationRequests()) {
            if (!keep.contains(p.id)) await _plugin.cancel(id: p.id);
          }
        } else {
          await _cancelWaiting();
        }
        final cleared = DateTime.now();
        _raised.removeWhere((r) => r.$2.isAfter(cleared));
        var all = true;
        // Alarms first, so nothing that goes wrong later can cost one.
        for (final r in [...plan.where((r) => r.alarm), ...plan.where((r) => !r.alarm)]) {
          // It showed just before everything was cleared. One that came due during that was taken off in time not to
          // ring, so it shows now; shown twice, it only takes its own place.
          if (!r.at.isAfter(gentle ? cleared : before)) continue;
          try {
            await _schedule(r);
          } catch (e) {
            all = false;
            debugPrint('Could not schedule ${r.id}: $e');
          }
        }
        // One that failed is tried again next time.
        _failed = !all;
        if (all) {
          _lastPlan = key;
          await planMade();
        }
      } catch (e) {
        _lastPlan = null;
        _failed = true;
        debugPrint('Could not schedule reminders: $e');
      }
    } while (_again);
  }

  /// Cancels what still has to come and leaves what is on screen.
  Future<void> _cancelWaiting() async {
    if (!_windows) return _plugin.cancelAllPendingNotifications();
    // The Windows side of the plugin has no such call.
    for (final p in await _plugin.pendingNotificationRequests()) {
      await _plugin.cancel(id: p.id);
    }
  }

  /// On Windows: what this run put on screen, or will, and when.
  final _raised = <(int, DateTime)>{};

  /// Takes notifications off the screen whose task, event, habit or alarm is done or gone.
  Future<void> _clearFinished(AppDatabase db) async {
    try {
      if (_windows) return await _clearFinishedOnWindows(db);
      final shown = {for (final n in await _plugin.getActiveNotifications()) ?n.id};
      if (shown.isEmpty) return;
      for (final id in await finishedNotifications(db, shown, DateTime.now())) {
        await _plugin.cancel(id: id);
        // The next one may wait under the same id.
        _lastPlan = null;
      }
    } catch (e) {
      debugPrint('Could not look at shown notifications: $e');
    }
  }

  /// Windows lets a desktop app without a package take away all of its notifications or none, and does not say which
  /// ones show. So they only go when everything that rang in this run is done: never a ringing alarm with them.
  Future<void> _clearFinishedOnWindows(AppDatabase db) async {
    final now = DateTime.now();
    _raised.removeWhere((r) => now.difference(r.$2) > const Duration(days: 3));
    final shown = {
      for (final (id, at) in _raised)
        if (!at.isAfter(now)) id,
    };
    if (shown.isEmpty || (await finishedNotifications(db, shown, now)).length < shown.length) return;
    await _plugin.cancelAll();
    _raised.clear();
    _lastPlan = null;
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
      if (at.isAfter(now) && db != null) {
        // Kept with the rest of the plan, so rebuilding the schedule does not lose it.
        await holdAlert(db, (id: id, at: at, title: title, body: body, payload: payload), now: now);
        await resync(db);
      } else {
        if (_windows) _raised.add((id, now));
        await _plugin.show(id: id, title: title, body: body, notificationDetails: _automationDetails, payload: payload);
      }
    } catch (e) {
      debugPrint('Could not show alert: $e');
    }
  }

  Future<void> _schedule(PlannedReminder r) async {
    final details = r.alarm
        ? _alarmDetails(r.payload)
        : r.quiet
        ? (readHabitPayload(r.payload) == null ? _automationDetails : _habitDetails(r.payload))
        : _details(todo: r.todo, payload: r.payload);
    if (_windows) _raised.add((r.id, r.at));
    // It came due while the schedule was being made: the plugin takes no time that has passed.
    if (!r.at.isAfter(DateTime.now().add(const Duration(seconds: 1)))) {
      return _plugin.show(id: r.id, title: r.title, body: r.body, notificationDetails: details, payload: r.payload);
    }
    await _plugin.zonedSchedule(
      id: r.id,
      scheduledDate: tz.TZDateTime.from(r.at, tz.local),
      notificationDetails: details,
      // Alarms use the alarm clock slot: always on time, even in battery saver, with the alarm icon in the status bar.
      androidScheduleMode: r.alarm && _exact
          ? AndroidScheduleMode.alarmClock
          : (_exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle),
      title: r.title,
      body: r.body,
      payload: r.payload,
    );
  }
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

  final settings = await db.readSettings();
  for (final t in await db.todosWithReminders()) {
    final at = ringsAt(t, settings)!;
    if (at.isBefore(now) || at.isAfter(horizon)) continue;
    out.add(
      PlannedReminder(
        todoIds + t.id % rowIds,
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
          applicationIds + a.id % rowIds,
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
            deadlineIds + a.id % rowIds,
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
  final quiet = AutomationSettings(settings).quiet;
  // Alarms ring when you set them, quiet hours or not.
  for (final r in [...planAlarms(settings, now), ...await planWake(db, settings, now)]) {
    out.add(PlannedReminder(r.id, r.at, r.title, r.body, r.payload, alarm: true));
  }
  // They are set two weeks ahead. Who does not open Ember for that long is told before the last one, not after it.
  if (WakeSettings.parse(settings[wakeKey]).on || readAlarms(settings[alarmsKey]).any((a) => a.on && a.repeats)) {
    final day = addDays(now, alarmHorizonDays - 2);
    out.add(
      PlannedReminder(
        keepAlarmsId,
        DateTime(day.year, day.month, day.day, 18),
        'Open Ember once',
        'Your alarms are set until ${DateFormat('EEEE d MMMM').format(addDays(now, alarmHorizonDays - 1))}. '
            'Opening Ember sets the next ones.',
        'alarm',
        quiet: true,
      ),
    );
  }
  for (final p in await planAutomations(db, now: now)) {
    final own = p.payload == 'today' || p.payload.startsWith('habit');
    out.add(PlannedReminder(p.id, own ? p.at : afterQuietHours(p.at, quiet), p.title, p.body, p.payload, quiet: true));
  }

  // Alerts that came up in quiet hours, and snoozed habits that are not done yet.
  final checks = {for (final c in await db.habitChecksSince(addDays(now, -2))) (c.habitId, c.day)};
  for (final a in readHeldAlerts(settings[heldAlertsKey])) {
    final h = readHabitPayload(a.payload);
    if (h != null && checks.contains((h.habit, AppDatabase.dayKey(h.day)))) continue;
    if (a.at.isAfter(now)) out.add(PlannedReminder(a.id, a.at, a.title, a.body, a.payload, quiet: true));
  }

  final used = <int>{};
  final events = <PlannedReminder>[];
  for (final (e, before, payload, until) in await _ringingEvents(db, settings, now)) {
    // An alert a week before belongs to an event that is still past the horizon.
    final ahead = before.fold(0, math.max) ~/ 1440 + 1;
    for (final start in occurrences(e, now, addDays(until, ahead))) {
      for (final minutes in before) {
        final at = eventAlertAt(e, start, minutes, quiet);
        if (at.isBefore(now) || at.isAfter(until)) continue;
        final when = e.allDay ? friendlyDay(start, now: now) : '${friendlyDay(start, now: now)} ${_hm(start)}';
        var id = eventNotificationId(e, start, minutes);
        while (!used.add(id)) {
          id = id + 1 < eventIds + rowIds ? id + 1 : eventIds;
        }
        events.add(
          PlannedReminder(id, at, e.title, [when, if (e.location.isNotEmpty) e.location].join(' · '), payload),
        );
      }
    }
  }
  // Android allows each app about 500 pending alarms; stay well below, and keep the soonest.
  events.sort((a, b) => a.at.compareTo(b.at));
  out.addAll(events.take(math.max(0, 400 - out.length)));
  return out;
}

/// When an event's alert comes. Quiet hours hold it until the morning only when that is still before the event.
DateTime eventAlertAt(Event e, DateTime start, int minutes, ((int, int), (int, int))? quiet) {
  // On the clock, not in elapsed time: "on the day at 9:00" is nine o'clock also on the day the clock changes.
  final at = e.allDay
      ? DateTime(start.year, start.month, start.day, 0, -minutes)
      : minutes > 0 && minutes % 1440 == 0
      ? addDays(start, -minutes ~/ 1440)
      : start.subtract(Duration(minutes: minutes));
  final held = afterQuietHours(at, quiet);
  // An all-day event starts at midnight, which nobody waits up for.
  return e.allDay || held.isBefore(start) ? held : at;
}

/// The same alert keeps its id however often the schedule is made, so a new one never takes the place of another
/// that still shows. A subscribed event gets a new row with every refresh, so its own uid counts there.
int eventNotificationId(Event e, DateTime start, int minutes) =>
    eventIds + stableHash('${e.fixed ? e.uid : e.id}|${start.millisecondsSinceEpoch}|$minutes') % rowIds;

/// Every event that rings: the event, how many minutes before, what a tap opens, and how far ahead to plan.
Future<List<(Event, Set<int>, String, DateTime)>> _ringingEvents(
  AppDatabase db,
  Map<String, String> settings,
  DateTime now,
) async {
  final out = <(Event, Set<int>, String, DateTime)>[
    for (final e in await db.eventsWithReminders())
      (e, {?e.remindMinutes, ?e.remindAgain}, 'event:${e.id}', addDays(now, 30)),
  ];
  final alerts = readFeedAlerts(settings[feedAlertsKey]);
  if (alerts.isEmpty) return out;
  for (final c in await db.feedCalendars()) {
    final minutes = alerts[feedKey(c.icsUrl!)];
    if (minutes == null || !c.visible) continue;
    for (final e in await db.eventsOf(c.id)) {
      // Two weeks: a full timetable must not push out everything else.
      if (!e.allDay) out.add((e, {minutes}, 'event', addDays(now, 14)));
    }
  }
  return out;
}

/// Which of the notifications on screen ([shown], their ids) are about something that is done, gone or moved.
Future<List<int>> finishedNotifications(AppDatabase db, Set<int> shown, DateTime now) async {
  final settings = await db.readSettings();
  bool within(int id, int base, int size) => id >= base && id < base + size;
  final out = <int>[];

  final todos = {for (final t in await db.todosWithReminders()) t.id % rowIds: t};
  final alarms = {for (final a in readAlarms(settings[alarmsKey])) a.id: a};
  final snoozed = {for (final z in readSnoozes(settings[snoozeKey])) z.alarm};
  Set<int>? events;
  Map<int, Application>? applications;
  Set<int>? habits;
  for (final id in shown) {
    var gone = false;
    if (within(id, todoIds, rowIds)) {
      final t = todos[id - todoIds];
      gone = t == null || ringsAt(t, settings)!.isAfter(now);
    } else if (within(id, eventIds, rowIds)) {
      events ??= {
        for (final (e, before, _, until) in await _ringingEvents(db, settings, now))
          for (final start in occurrences(e, addDays(now, -2), addDays(until, 8)))
            for (final m in before) eventNotificationId(e, start, m),
      };
      // Two that fell on the same number sit next to each other.
      gone = !events.contains(id) && !events.contains(id - 1);
    } else if (within(id, applicationIds, 2 * rowIds)) {
      applications ??= {for (final a in await db.applicationsWithReminders()) a.id % rowIds: a};
      final a = applications[(id - applicationIds) % rowIds];
      gone = a == null || a.status == 'rejected' || a.status == 'offer';
    } else if (within(id, habitIds, 10000)) {
      if (habits == null) {
        final done = {
          for (final c in await db.habitChecksSince(now))
            if (c.day == AppDatabase.dayKey(now)) c.habitId,
        };
        habits = {
          for (final h in await db.watchHabits().first)
            if (!done.contains(h.id)) habitNotificationId(h.id, now.weekday),
        };
      }
      gone = !habits.contains(id);
    } else if (within(id, alarmIds, (maxAlarmId + 1) * alarmSlots)) {
      gone = !(alarms[(id - alarmIds) ~/ alarmSlots]?.on ?? false);
    } else if (within(id, snoozeIds, maxAlarmId + 1)) {
      gone = !snoozed.contains(id - snoozeIds);
    } else if (within(id, wakeIds, wakeSlots)) {
      gone = !WakeSettings.parse(settings[wakeKey]).on;
    } else if (id == keepAlarmsId) {
      gone = true; // This looks at it because Ember runs, which is what it asked for.
    } else if (id == timerNotificationId) {
      gone = ClockTimer.parse(settings[timerKey]) == null;
    } else if (within(id, overdueId, overdueDays)) {
      final today = dateOnly(now);
      gone = !(await db.watchTodos().first).any((t) => !t.done && t.due != null && t.due!.isBefore(today));
    }
    if (gone) out.add(id);
  }
  return out;
}

// What keeps alarms and reminders right while Ember is closed, and what says so when the phone would not let them come.
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/notification_ids.dart';
import 'package:hub/core/reminders.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/reminder_trouble_card.dart';
import 'package:hub/shell/today_widget.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

/// Refuses every alarm while [refuses].
class _Plugin implements FlutterLocalNotificationsPlugin {
  bool refuses = false;
  final scheduled = <int>[];

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #zonedSchedule) {
      if (refuses) throw PlatformException(code: 'exact_alarms_not_permitted');
      scheduled.add(i.namedArguments[#id] as int);
    }
    if (i.memberName == #getActiveNotifications) return Future.value(<ActiveNotification>[]);
    return Future<void>.value();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tzdata.initializeTimeZones();

  test("the phone's side (PlanKeeper.kt) uses the same notification numbers", () {
    final kt = File('android/app/src/main/kotlin/app/hub/personal/PlanKeeper.kt').readAsStringSync();
    int number(String name) => int.parse(RegExp('const val $name = (\\d+)').firstMatch(kt)![1]!);
    expect(number('TIMER'), timerNotificationId);
    expect(number('SNOOZES'), snoozeIds);
    expect(number('SNOOZES_END'), snoozeIds + maxAlarmId + 1);
    expect(number('ALARMS'), alarmIds);

    // By kind: rings like an alarm clock; keeps its time on the clock in another time zone.
    bool rings(int id) =>
        id == number('TIMER') ||
        id >= number('SNOOZES') && id < number('SNOOZES_END') ||
        id >= number('WAKE') && id < number('WAKE_END') ||
        id >= number('ALARMS');
    bool onTheClock(int id) =>
        id >= number('AUTOMATIONS') && id < number('AUTOMATIONS_END') ||
        id >= number('DAILY') && id < number('DAILY_END') ||
        id >= number('ALARMS');
    const ringing = {'timer', 'snoozes', 'alarms', 'first event'};
    const moments = {
      'to-dos',
      'events',
      'applications',
      'deadlines',
      'timer',
      'made apps',
      'snoozes',
      'money alerts',
      'first event',
    };
    for (final (name, from, end) in notificationRanges) {
      for (final id in [from, end - 1]) {
        expect(rings(id), ringing.contains(name), reason: '$name $id rings');
        expect(onTheClock(id), !moments.contains(name), reason: '$name $id is on the clock');
      }
    }
  });

  test('the receivers that set alarms again are in the manifest, and the plugin does not run before them', () {
    final xml = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final receiver = RegExp(
      r'<receiver android:name="\.PlanReceiver".*?</receiver>',
      dotAll: true,
    ).firstMatch(xml)![0]!;
    for (final action in ['BOOT_COMPLETED', 'MY_PACKAGE_REPLACED', 'TIMEZONE_CHANGED', 'TIME_SET']) {
      expect(receiver, contains('android.intent.action.$action"'));
    }
    expect(
      xml,
      isNot(contains('android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver"')),
    );
  });

  test('says the worst thing first, and nothing when all is well or not known', () {
    expect(ReminderTrouble.of(allowed: true), isNull);
    expect(ReminderTrouble.of(allowed: null), isNull);
    expect(ReminderTrouble.of(allowed: false, silenced: {'alarms'}, exact: false), ReminderTrouble.off);
    expect(ReminderTrouble.of(allowed: true, silenced: {'alarms', 'reminders'}), ReminderTrouble.alarmsOff);
    expect(ReminderTrouble.of(allowed: true, silenced: {'automations'}), isNull);
    expect(ReminderTrouble.of(allowed: true, exact: false), ReminderTrouble.late);
    expect(ReminderTrouble.of(allowed: true, failed: true), ReminderTrouble.failed);
  });

  test('an alarm the phone refused is said, and tried again next time', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.addTodo('Call the bank', remindAt: DateTime.now().add(const Duration(hours: 2)));
    final plugin = _Plugin()..refuses = true;
    final r = Reminders.test(plugin, db: db);
    await r.resync(db);
    expect(r.failed, isTrue);
    plugin.refuses = false;
    await r.resync(db);
    expect(r.failed, isFalse);
    expect(plugin.scheduled, contains(todoIds + 1));
  });

  test('the phone can ask for a new schedule when its clock or time zone changed', () async {
    TodayWidget.debugOverrideAndroid = true;
    addTearDown(() => TodayWidget.debugOverrideAndroid = null);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(TodayWidget.channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(TodayWidget.channel, null));
    var asked = 0;
    TodayWidget.listenOpen((_) {}, onClock: () => asked++);
    await messenger.handlePlatformMessage(
      TodayWidget.channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('onClock')),
      (_) {},
    );
    expect(asked, 1);
  });

  testWidgets('the card names what is wrong and looks again when Ember comes back', (t) async {
    ReminderTrouble? now = ReminderTrouble.off;
    Widget page({bool alarms = false}) => MaterialApp(
      theme: buildTheme(Brightness.light),
      home: Scaffold(
        body: ReminderTroubleCard(key: ValueKey(alarms), alarms: alarms, check: () async => now),
      ),
    );
    await t.pumpWidget(page());
    await t.pump();
    expect(find.text('Notifications are off'), findsOneWidget);
    now = null;
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pump();
    await t.pump();
    expect(find.text('Notifications are off'), findsNothing);
    // On the Clock page, reminders that are off do not matter; alarms that are off do.
    now = ReminderTrouble.remindersOff;
    await t.pumpWidget(page(alarms: true));
    await t.pump();
    expect(find.byType(TextButton), findsNothing);
  });
}

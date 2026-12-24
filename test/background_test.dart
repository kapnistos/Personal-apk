import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/automations.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/notification_ids.dart';
import 'package:hub/core/reminder_queue.dart';
import 'package:hub/core/reminders.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/snoozes.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/background_sync.dart';
import 'package:hub/shell/sync_section.dart';
import 'package:hub/shell/today_widget.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

/// Remembers what waits and what was asked, like the notifications plugin.
class _Plugin implements FlutterLocalNotificationsPlugin {
  final calls = <String>[];
  final pending = <int>{};
  final details = <int, NotificationDetails>{};

  @override
  dynamic noSuchMethod(Invocation i) {
    final id = i.namedArguments[#id] as int?;
    switch (i.memberName) {
      case #cancelAllPendingNotifications:
        calls.add('cancelPending');
        pending.clear();
      case #cancel:
        calls.add('cancel $id');
        pending.remove(id);
      case #zonedSchedule:
        calls.add('schedule $id');
        pending.add(id!);
        details[id] = i.namedArguments[#notificationDetails] as NotificationDetails;
      case #getActiveNotifications:
        return Future.value(<ActiveNotification>[]);
      case #pendingNotificationRequests:
        return Future.value([for (final p in pending) PendingNotificationRequest(p, null, null, null)]);
    }
    return Future<void>.value();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tzdata.initializeTimeZones();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  DateTime soon([int minutes = 60]) {
    final n = DateTime.now().add(Duration(minutes: minutes));
    return DateTime(n.year, n.month, n.day, n.hour, n.minute);
  }

  group('a reminder answered while Ember was closed', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    Future<int> habit(String name) => db.saveHabit(
      HabitsCompanion.insert(name: name, color: 1, days: const Value('1111111'), remindAt: const Value('08:00')),
    );

    test('Done finishes the task', () async {
      final id = await db.addTodo('Call the bank', remindAt: soon(-5));
      await doTick(db, {'todo': id, 'done': true, 'at': 1});
      expect((await db.todoById(id))!.done, isTrue);
    });

    test('Snooze rings at the time the phone promised, once', () async {
      final id = await db.addTodo('Call the bank', remindAt: soon(-5));
      final until = soon(9);
      await doTick(db, {'todo': id, 'snooze': until.millisecondsSinceEpoch, 'at': 1});
      expect(ringsAt((await db.todoById(id))!, await db.readSettings()), until);
      final plan = await planReminders(db, DateTime.now());
      expect(plan.where((r) => r.id == todoIds + id).map((r) => r.at), [until]);
    });

    test('a snooze that already rang on the phone is not planned again', () async {
      final id = await db.addTodo('Call the bank', remindAt: soon(-30));
      await doTick(db, {'todo': id, 'snooze': soon(-20).millisecondsSinceEpoch, 'at': 1});
      expect((await db.readSettings())[todoSnoozeKey], isNull);
    });

    test('Done ticks the habit for the day the reminder was about, also a day later', () async {
      final id = await habit('Stretch');
      final yesterday = addDays(dateOnly(DateTime.now()), -1);
      await doTick(db, {'habit': id, 'day': AppDatabase.dayKey(yesterday), 'done': true, 'at': 1});
      expect((await db.habitChecksSince(addDays(yesterday, -1))).map((c) => c.day), [AppDatabase.dayKey(yesterday)]);
      // One that is gone since changes nothing.
      await doTick(db, {'habit': 999, 'day': AppDatabase.dayKey(yesterday), 'done': true, 'at': 1});
      expect(await db.habitChecksSince(addDays(yesterday, -1)), hasLength(1));
    });

    test('a snoozed habit rings again, unless it is done before that', () async {
      final id = await habit('Stretch');
      final today = dateOnly(DateTime.now()), until = soon(9);
      await doTick(db, {
        'habit': id,
        'day': AppDatabase.dayKey(today),
        'snooze': until.millisecondsSinceEpoch,
        'at': 1,
      });
      Future<int> again() async =>
          (await planReminders(db, DateTime.now())).where((r) => r.at == until && r.title == 'Stretch').length;
      expect(await again(), 1);
      await db.setHabitDone(id, today, true);
      expect(await again(), 0);
    });

    test('a habit reminder says which habit and day it is about', () async {
      final id = await habit('Stretch');
      final notes = (await planAutomations(db)).where((n) => n.title == 'Stretch').toList();
      expect(notes, isNotEmpty);
      for (final n in notes) {
        expect(readHabitPayload(n.payload), (habit: id, day: dateOnly(n.at)));
      }
    });

    test('the buttons only stay out of the app where the phone can answer them; Later always opens it', () async {
      final id = todoIds + await db.addTodo('Call the bank', remindAt: soon());
      await habit('Stretch');
      for (final quiet in [true, false]) {
        final plugin = _Plugin();
        await Reminders.test(plugin, db: db, quietActions: quiet).resync(db);
        Map<String, bool> opens(int id) => {
          for (final a in plugin.details[id]!.android!.actions!) a.id: a.showsUserInterface,
        };
        expect(opens(id), {'done': !quiet, 'snooze': !quiet, 'later': true});
        final h = plugin.details.keys.firstWhere((k) => k >= habitIds && k < habitIds + 10000);
        expect(opens(h), {'done': !quiet, 'snooze': !quiet});
        expect(plugin.details[id]!.android!.actions!.every((a) => a.cancelNotification), isTrue);
      }
    });

    test('the background never takes off a reminder that still has to ring', () async {
      final id = todoIds + await db.addTodo('Call the bank', remindAt: soon());
      final plugin = _Plugin()..pending.addAll({id, 123456});
      await Reminders.test(plugin, db: db).resync(db, gentle: true);
      expect(plugin.calls, isNot(contains('cancelPending')));
      expect(plugin.calls, isNot(contains('cancel $id')));
      expect(plugin.calls, contains('cancel 123456'), reason: 'no longer in the plan');
      expect(plugin.pending, contains(id));
    });
  });

  group('the background sync', () {
    late Directory dir;
    late File file;
    late List<(String, Object?)> calls;
    late bool begin;
    var ticks = '[]';

    AppDatabase open() => AppDatabase(NativeDatabase(file));

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('ember_bg');
      file = File('${dir.path}/hub.sqlite');
      calls = [];
      begin = true;
      ticks = '[]';
      TodayWidget.debugOverrideAndroid = true;
      BackgroundSync.debugOverrideAndroid = true;
      TodayWidget.debugReset();
      messenger.setMockMethodCallHandler(BackgroundSync.channel, (call) async {
        calls.add((call.method, call.arguments));
        return call.method == 'begin' ? begin : null;
      });
      messenger.setMockMethodCallHandler(TodayWidget.channel, (call) async {
        calls.add((call.method, call.arguments));
        return switch (call.method) {
          'ticks' => ticks,
          'locked' => true,
          _ => null,
        };
      });
      final db = open();
      await db.writeSetting('syncMode', 'client');
      await db.writeSetting('syncUrl', '127.0.0.1:1');
      await db.writeSetting('syncToken', 'made-up');
      await db.writeSetting(BackgroundSync.key, 'on');
      await db.close();
    });
    tearDown(() async {
      AppDatabase.mayUpgrade = true;
      TodayWidget.debugOverrideAndroid = null;
      BackgroundSync.debugOverrideAndroid = null;
      messenger.setMockMethodCallHandler(BackgroundSync.channel, null);
      messenger.setMockMethodCallHandler(TodayWidget.channel, null);
      await dir.delete(recursive: true);
    });

    Future<T> look<T>(Future<T> Function(AppDatabase db) read) async {
      AppDatabase.mayUpgrade = true;
      final db = open();
      try {
        return await read(db);
      } finally {
        await db.close();
      }
    }

    Future<void> stop() => messenger.handlePlatformMessage(
      BackgroundSync.channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('stop')),
      (_) {},
    );

    test('does what was tapped, syncs, makes the widget again and notes the time', () async {
      final id = await look((db) => db.addTodo('Call the bank'));
      ticks = jsonEncode([
        {'todo': id, 'done': true, 'at': 5},
      ]);
      bool? doneBefore;
      await BackgroundSync.runClosed(
        open: open,
        sync: (db, _) async {
          doneBefore = (await db.todoById(id))!.done;
          return true;
        },
      );
      expect(doneBefore, isTrue, reason: 'so the computer hears of it in the same sync');
      expect(calls.first.$1, 'begin');
      expect(calls.last, ('finished', true));
      final sent = calls.where((c) => c.$1 == 'update').map((c) => jsonDecode(c.$2! as String) as Map);
      expect(sent, isNotEmpty);
      expect(sent.every((m) => m['locked'] == true && !m.containsKey('todo')), isTrue);
      expect(await look(BackgroundSync.last), isNotNull);
    });

    test('a sync that failed is not called a sync', () async {
      await BackgroundSync.runClosed(open: open, sync: (_, _) async => false);
      expect(await look(BackgroundSync.last), isNull);
    });

    test('never opens the database when the app was there first', () async {
      begin = false;
      var opened = false;
      await BackgroundSync.runClosed(
        open: () {
          opened = true;
          return open();
        },
      );
      expect(opened, isFalse);
      expect(calls.last.$1, 'finished');
    });

    test('closes the database and goes when the app opens halfway, and says so only then', () async {
      late AppDatabase used;
      final syncing = Completer<void>();
      var closedFirst = false;
      messenger.setMockMethodCallHandler(BackgroundSync.channel, (call) async {
        calls.add((call.method, call.arguments));
        if (call.method == 'finished') {
          closedFirst = await used
              .customSelect('SELECT 1')
              .get()
              .then((_) => false, onError: (_) => true)
              .timeout(const Duration(seconds: 2), onTimeout: () => true);
        }
        return call.method == 'begin' ? true : null;
      });
      final run = BackgroundSync.runClosed(
        open: () => used = open(),
        sync: (_, _) {
          syncing.complete();
          return Completer<bool>().future; // A computer that never answers.
        },
      );
      await syncing.future;
      await stop();
      await run.timeout(const Duration(seconds: 5));
      expect(calls.last.$1, 'finished');
      expect(closedFirst, isTrue);
      expect(await look(BackgroundSync.last), isNull);
      expect(await look((db) async => (await db.readSettings())['syncMode']), 'client');
    });

    // The database as the app opens it, on a thread of its own, and stopped in the middle of writing.
    test('stopped halfway a write, it lets go at once and leaves the database whole', () async {
      final writing = Completer<void>();
      final run = BackgroundSync.runClosed(
        open: () => AppDatabase(NativeDatabase.createInBackground(file)),
        sync: (db, _) async {
          await db.transaction(() async {
            await db.addTodo('Half');
            writing.complete();
            await Future<void>.delayed(const Duration(seconds: 3));
            await db.addTodo('Other half');
          });
          return true;
        },
      );
      await writing.future;
      await stop();
      await run.timeout(const Duration(seconds: 2));
      expect(calls.last.$1, 'finished');
      final titles = await look((db) async => [for (final t in await db.watchTodos().first) t.title]);
      expect(titles, isEmpty);
      expect(
        await look((db) async => (await db.customSelect('PRAGMA integrity_check').getSingle()).data.values.single),
        'ok',
      );
    });

    test('leaves a database from before an update to the app', () async {
      await look((db) => db.customStatement('PRAGMA user_version = 15'));
      var synced = false;
      await BackgroundSync.runClosed(open: open, sync: (_, _) async => synced = true);
      expect(synced, isFalse);
      expect(calls.last.$1, 'finished');
      // Still the old version, for the app to change with its safety copy.
      final raw = await file.openRead(60, 64).expand((b) => b).toList();
      expect(raw, [0, 0, 0, 15]);
    });

    test('switched off, or no longer a phone that follows: Android is told to stop asking', () async {
      await look((db) => db.writeSetting(BackgroundSync.key, 'off'));
      await BackgroundSync.runClosed(open: open, sync: (_, _) async => true);
      expect(calls.last, ('finished', false));
    });

    test('is off by default and only asked for on a phone that follows the computer', () async {
      final db = open();
      addTearDown(db.close);
      final s = AppSettings(db);
      expect(BackgroundSync.wanted(s), isFalse);
      await s.load();
      BackgroundSync.follow(db, s);
      await pumpEventQueue();
      expect(calls.last, ('schedule', true));
      await s.setRaw(BackgroundSync.key, 'off');
      await pumpEventQueue();
      expect(calls.last, ('schedule', false));
    });

    test('the app opens after a while even when a background sync hangs', () async {
      messenger.setMockMethodCallHandler(BackgroundSync.channel, (_) => Completer<Object?>().future);
      await BackgroundSync.claim(limit: const Duration(milliseconds: 50)).timeout(const Duration(seconds: 5));
    });
  });

  testWidgets('Settings, Sync: the switch is there on a connected phone, off until tapped', (tester) async {
    BackgroundSync.debugOverrideAndroid = true;
    addTearDown(() => BackgroundSync.debugOverrideAndroid = null);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);
    settings.syncMode = 'client';
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: const Scaffold(body: SingleChildScrollView(child: SyncSection())),
        ),
      ),
    );
    final row = find.widgetWithText(SwitchListTile, 'Sync in the background');
    expect(tester.widget<SwitchListTile>(row).value, isFalse);
    await tester.tap(row);
    await tester.pump();
    expect(BackgroundSync.on(settings), isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });
}

// Ember as an app of its own: the Windows window, notifications that open the item itself, hiding in the list of
// recent apps, and coming back to the tab that was open.
import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/calendar_page.dart';
import 'package:hub/apps/lists/lists_page.dart';
import 'package:hub/apps/notes/notes_page.dart';
import 'package:hub/apps/wallet/planner_page.dart';
import 'package:hub/core/desk_window.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/hide_in_recents.dart';
import 'package:hub/core/last_place.dart';
import 'package:hub/core/lock/app_lock.dart';
import 'package:hub/core/lock/lock_screen.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/desk_window_rows.dart';
import 'package:hub/shell/open_payload.dart';
import 'package:hub/shell/shell.dart';

import 'ai_test.dart' show settle;
import 'widget_test.dart' show pumpWithDb;

class _NoDevice implements DeviceAuth {
  @override
  Future<bool> available() async => false;
  @override
  Future<bool> confirm(String reason, {bool biometricOnly = true}) async => false;
}

void main() {
  void size(WidgetTester tester, Size s) {
    tester.view.physicalSize = s;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('closing the window keeps the sync computer running, unless switched off', (tester) async {
    const channel = MethodChannel('app.hub.personal/window');
    final calls = <(String, Object?)>[];
    var startup = 1; // as the setup script made it: with a window
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      calls.add((c.method, c.arguments));
      if (c.method == 'startup') return startup;
      if (c.method == 'setStartup') {
        startup = c.arguments as int;
        return true;
      }
      return null;
    });
    final before = DeskWindow.instance;
    DeskWindow.instance = DeskWindow(here: true);
    addTearDown(() {
      DeskWindow.instance = before;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });
    size(tester, const Size(900, 900));
    late AppSettings settings;
    await pumpWithDb(
      tester,
      (db, s) {
        settings = s;
        return Hub(
          db: db,
          settings: s,
          child: const MaterialApp(
            home: Scaffold(body: SingleChildScrollView(child: DeskWindowRows())),
          ),
        );
      },
      (_) async {
        await settle(tester);
        DeskWindow.instance.follow(settings);
        await settle(tester);
        expect(calls.last, ('closeToTray', false));
        settings.syncMode = 'server';
        await tester.runAsync(() => settings.setRaw('made.up', '1'));
        await settle(tester);
        expect(calls.last, ('closeToTray', true));
        await tester.tap(find.text('Keep running when closed'));
        await settle(tester);
        expect(calls.last, ('closeToTray', false));

        // Started with a window until now; out of sight is one switch.
        await tester.tap(find.text('Start out of sight'));
        await settle(tester);
        expect(startup, WindowsStartup.hidden.index);
        await tester.tap(find.text('Start with Windows'));
        await settle(tester);
        expect(startup, WindowsStartup.off.index);
        expect(find.text('Start out of sight'), findsNothing);
      },
    );
  });

  testWidgets('what was picked in the taskbar menu while Ember was closed opens after the first page', (tester) async {
    const channel = MethodChannel('app.hub.personal/window');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c.method);
      return c.method == 'takeAction' ? 'note' : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      channel.setMethodCallHandler(null);
    });
    final got = <String>[];
    DeskWindow(here: true).onAction = got.add;
    // Nothing to open it on yet.
    await tester.idle();
    expect(calls, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.idle();
    expect(calls, ['takeAction']);
    expect(got, ['note']);

    // A later one comes straight in.
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('trayAction', 'task')),
      null,
    );
    expect(got, ['note', 'task']);
  });

  testWidgets('a notification opens the task or event itself', (tester) async {
    size(tester, const Size(412, 915));
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (db) async {
      await settle(tester);
      late int todo, event, note;
      // Written past the streams: a write that redraws the pages can hold up the next one here.
      final start = addDays(DateTime.now(), 40);
      await tester.runAsync(() async {
        todo = await db.customInsert("INSERT INTO todos (title) VALUES ('Water the plants')");
        note = await db.customInsert("INSERT INTO notes (title, body) VALUES ('Packing list', 'Socks')");
        final cal = (await db.customSelect('SELECT id FROM calendars LIMIT 1').getSingle()).read<int>('id');
        event = await db.customInsert(
          "INSERT INTO events (calendar_id, title, start, end) VALUES (?, 'Dentist', ?, ?)",
          variables: [
            Variable.withInt(cal),
            Variable.withDateTime(start),
            Variable.withDateTime(start.add(const Duration(hours: 1))),
          ],
        );
      });
      Future<void> open(String payload) async {
        await tester.runAsync(() => openPayload(navigatorKey.currentState!, db, payload));
        await settle(tester);
        await settle(tester);
      }

      final sheet = find.byType(BottomSheet);
      await open('todo:$todo');
      expect(find.byType(ListsPage), findsOneWidget);
      expect(sheet, findsOneWidget);
      expect(find.widgetWithText(TextField, 'Water the plants'), findsOneWidget);

      // The next one starts from Home again, and opens the calendar on the day of the event.
      await open('event:$event');
      expect(find.byType(ListsPage), findsNothing);
      expect(find.byType(CalendarPage), findsOneWidget);
      expect(find.descendant(of: sheet, matching: find.text('Dentist')), findsWidgets);

      // From the widgets: a day of the agenda, the upcoming payments and the pinned note.
      await open('day:2026-12-30');
      expect(tester.widget<CalendarPage>(find.byType(CalendarPage)).initialDay, DateTime(2026, 12, 30));
      expect(sheet, findsNothing);
      await open('bills');
      expect(find.byType(PlannerPage), findsOneWidget);
      await open('note:$note');
      expect(find.byType(NoteEditor), findsOneWidget);
      expect(find.text('Packing list'), findsWidgets);

      // Deleted since: only the page.
      await open('todo:99999');
      expect(find.byType(ListsPage), findsOneWidget);
      expect(sheet, findsNothing);

      await open('today');
      expect(find.byType(ListsPage), findsNothing);
      expect(Shell.openTab, ShellTab.home);
    });
  });

  testWidgets('with the lock on, the list of recent apps shows nothing', (tester) async {
    const channel = MethodChannel('app.hub.personal/recents');
    final calls = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c.arguments);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final lock = AppLock(store: MemoryLockStore(), device: _NoDevice());
    hideInRecents(lock);
    expect(calls, isEmpty);
    await tester.runAsync(() => lock.setPin('1234'));
    expect(calls, [true]);
  });

  testWidgets('iPhone covers the page while Ember is not in front', (tester) async {
    final lock = AppLock(store: MemoryLockStore(), device: _NoDevice());
    await tester.runAsync(() => lock.setPin('1234'));
    await tester.pumpWidget(
      MaterialApp(
        home: LockGate(lock: lock, child: const Text('Secret')),
      ),
    );
    final cover = find.descendant(of: find.byType(LockGate), matching: find.byType(ColoredBox));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(cover, findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(cover, findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(cover, findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Ember comes back on the tab that was open, for half an hour', (tester) async {
    size(tester, const Size(412, 915));
    final now = DateTime.now();
    late AppSettings s;
    await pumpWithDb(
      tester,
      (db, settings) {
        s = settings;
        return Hub(db: db, settings: settings, child: const SizedBox());
      },
      (db) async {
        await tester.runAsync(() => saveLastTab(s, tabSpec(ShellTab.wallet).id, now: now));
        await tester.pumpWidget(HubApp(db: db, settings: s));
        await settle(tester);
        expect(Shell.openTab, ShellTab.wallet);
        // The chosen start tab itself stays what it was.
        expect(startTab(s), ShellTab.home);
        expect(lastTab(s, now: now.add(const Duration(minutes: 29))), isNotNull);
        expect(lastTab(s, now: now.add(const Duration(minutes: 31))), isNull);
      },
    );
  });
}

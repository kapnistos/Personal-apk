import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/calendar_page.dart';
import 'package:hub/apps/spaces/space_page.dart';
import 'package:hub/core/automations.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/escape_to_close.dart';
import 'package:hub/core/diagnostics.dart';
import 'package:hub/core/lock/app_lock.dart';
import 'package:hub/core/lock/lock_screen.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/home_page.dart';
import 'package:hub/shell/search_page.dart';
import 'package:hub/shell/shell.dart';

import 'widget_test.dart' show pumpWithDb;

class FakeDevice implements DeviceAuth {
  FakeDevice({this.has = true, this.answer = true});
  bool has;
  bool answer;
  int asked = 0;
  @override
  Future<bool> available() async => has;
  @override
  Future<bool> confirm(String reason, {bool biometricOnly = true}) async {
    asked++;
    return answer;
  }
}

void main() {
  group('App lock', () {
    late DateTime now;
    late MemoryLockStore store;
    late FakeDevice device;
    AppLock make() => AppLock(store: store, device: device, clock: () => now);

    setUp(() {
      now = DateTime(2026, 12, 8, 12);
      store = MemoryLockStore();
      device = FakeDevice();
    });

    test('off until a PIN is set; the PIN is stored hashed', () async {
      final l = make();
      await l.load();
      expect(l.enabled, isFalse);
      expect(l.locked, isFalse);
      await l.setPin('2580');
      expect(l.enabled, isTrue);
      expect(store.values['lock.pin'], isNot(contains('2580')));
      expect(l.pinLength, 4);
    });

    test('opens locked after a restart, and the right PIN unlocks', () async {
      await make().setPin('123456');
      final l = make();
      await l.load();
      expect(l.locked, isTrue);
      expect(l.pinLength, 6);
      expect(l.tryPin('000000'), isFalse);
      expect(l.locked, isTrue);
      expect(l.tryPin('123456'), isTrue);
      expect(l.locked, isFalse);
    });

    test('too many wrong PINs pause the keypad, even for the right one', () async {
      final l = make();
      await l.load();
      await l.setPin('1111');
      l.lockNow();
      for (var i = 0; i < AppLock.freeTries; i++) {
        expect(l.tryPin('9999'), isFalse);
      }
      expect(l.waitUntil, isNotNull);
      expect(l.tryPin('1111'), isFalse);
      now = now.add(const Duration(seconds: 31));
      expect(l.waitUntil, isNull);
      expect(l.tryPin('1111'), isTrue);
    });

    test('locks again only after the chosen time in the background', () async {
      final l = make();
      await l.load();
      await l.setPin('1111');
      await l.setLockAfter(5);
      l.paused();
      now = now.add(const Duration(minutes: 2));
      l.resumed();
      expect(l.locked, isFalse);
      l.paused();
      now = now.add(const Duration(minutes: 6));
      l.resumed();
      expect(l.locked, isTrue);
    });

    test('biometrics unlock only when switched on and available', () async {
      final l = make();
      await l.load();
      await l.setPin('1111');
      l.lockNow();
      expect(await l.tryBiometrics(), isFalse);
      await l.setBiometrics(true);
      expect(await l.tryBiometrics(), isTrue);
      expect(l.locked, isFalse);
    });

    test('forgot PIN: the device\'s own screen lock switches the lock off', () async {
      final l = make();
      await l.load();
      await l.setPin('1111');
      device.answer = false;
      expect(await l.resetWithDevice(), isFalse);
      expect(l.enabled, isTrue);
      device.answer = true;
      expect(await l.resetWithDevice(), isTrue);
      expect(l.enabled, isFalse);
    });

    test('confirm passes straight through when the lock is off', () async {
      final l = make();
      await l.load();
      var asked = false;
      expect(await l.confirm(() async => asked = true), isTrue);
      expect(asked, isFalse);
    });

    testWidgets('the lock screen covers the app until the PIN is typed', (tester) async {
      final l = make();
      await tester.runAsync(() async {
        await l.load();
        await l.setPin('2468');
      });
      l.lockNow();
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => LockGate(lock: l, child: child!),
          home: const Scaffold(body: Text('secret page')),
        ),
      );
      await tester.pump();
      expect(find.text('Ember is locked'), findsOneWidget);
      expect(find.text('secret page'), findsNothing);
      for (final d in ['2', '4', '6', '8']) {
        await tester.tap(find.text(d));
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Ember is locked'), findsNothing);
      expect(find.text('secret page'), findsOneWidget);
    });
  });

  group('Quiet hours', () {
    final q = quietHours('22:00-07:00');

    test('reads the window and refuses nonsense', () {
      expect(q, ((22, 0), (7, 0)));
      expect(quietHours('off'), isNull);
      expect(quietHours('25:00-07:00'), isNull);
      expect(quietHours('07:00-07:00'), isNull);
    });

    test('moves alerts out of a window that crosses midnight', () {
      expect(afterQuietHours(DateTime(2026, 12, 8, 23, 30), q), DateTime(2026, 12, 9, 7));
      expect(afterQuietHours(DateTime(2026, 12, 9, 0, 0), q), DateTime(2026, 12, 9, 7));
      expect(afterQuietHours(DateTime(2026, 12, 9, 6, 59), q), DateTime(2026, 12, 9, 7));
      expect(afterQuietHours(DateTime(2026, 12, 9, 7, 0), q), DateTime(2026, 12, 9, 7));
      expect(afterQuietHours(DateTime(2026, 12, 9, 21, 59), q), DateTime(2026, 12, 9, 21, 59));
      expect(afterQuietHours(DateTime(2026, 12, 9, 23), null), DateTime(2026, 12, 9, 23));
    });

    test('a daytime window works too', () {
      final day = quietHours('13:00-14:30');
      expect(afterQuietHours(DateTime(2026, 12, 9, 13, 10), day), DateTime(2026, 12, 9, 14, 30));
      expect(afterQuietHours(DateTime(2026, 12, 9, 15), day), DateTime(2026, 12, 9, 15));
    });

    test('on by default, off when switched off', () {
      expect(AutomationSettings({}).quiet, isNotNull);
      expect(AutomationSettings({'auto.quiet': 'off'}).quiet, isNull);
    });
  });

  group('Usage and errors', () {
    test('keeps errors and counts on disk, and folds repeats', () async {
      final dir = await Directory.systemTemp.createTemp('diag');
      final file = File('${dir.path}/diagnostics.json');
      final d = Diagnostics(file: () async => file);
      await d.load();
      d.record(StateError('boom'), StackTrace.current);
      d.record(StateError('boom'), StackTrace.current);
      d.record(ArgumentError('other'), null, where: 'sync');
      d.opened('app:weather');
      d.opened('app:weather');
      d.opened('tab:wallet');
      d.startedIn(const Duration(milliseconds: 640));
      await d.flush();

      final again = Diagnostics(file: () async => file);
      await again.load();
      expect(again.errors, hasLength(2));
      expect(again.errors.last.count, 2);
      expect(again.errors.first.where, 'sync');
      expect(again.topOpens().first.key, 'app:weather');
      expect(again.typicalStartup, 640);
      await dir.delete(recursive: true);
    });

    test('an error caught while the log is still loading is kept', () async {
      final dir = await Directory.systemTemp.createTemp('diag');
      final file = File('${dir.path}/diagnostics.json');
      final first = Diagnostics(file: () async => file);
      first.record(StateError('old'), null);
      await first.load();
      await first.flush();

      // The app reads the log at the same time as the settings, so an error can arrive first.
      final d = Diagnostics(file: () async => file);
      final loading = d.load();
      d.record(StateError('early'), null);
      await loading;
      expect([for (final e in d.errors) e.message], ['Bad state: early', 'Bad state: old']);
      await dir.delete(recursive: true);
    });

    test('switching the counts off clears them', () async {
      final d = Diagnostics(file: () async => null);
      d.opened('app:news');
      await d.setCountUsage(false);
      d.opened('app:news');
      expect(d.opens, isEmpty);
    });
  });

  group('Search', () {
    test('go-to places match the start of words, settings by what they do', () {
      final places = goToPlaces(usage: Diagnostics(file: () async => null));
      List<String> find(String q) => [for (final g in places.where((g) => g.matches(q))) g.title];
      expect(find('wea'), contains('Weather'));
      expect(find('dark mode'), contains('Appearance'));
      expect(find('fingerprint'), contains('Privacy and app lock'));
      expect(find('zzz'), isEmpty);
    });

    test('places you open most come first', () {
      final d = Diagnostics(file: () async => null);
      for (var i = 0; i < 3; i++) {
        d.opened('app:news');
      }
      expect(goToPlaces(usage: d).first.id, 'app:news');
    });

    // Search on its own page, with Escape closing pages the way the app sets it up.
    Widget searchApp(AppDatabase db, AppSettings s) => Hub(
      db: db,
      settings: s,
      child: MaterialApp(
        builder: (context, child) => EscapeToClose(child: child!),
        home: const SearchPage(),
      ),
    );

    Future<void> search(WidgetTester tester, String q) async {
      await tester.enterText(find.byType(TextField), q);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('an event opens the Calendar on its day; Escape closes the details, then the Calendar', (tester) async {
      await pumpWithDb(tester, searchApp, (db) async {
        await tester.runAsync(() async {
          final cal = (await db.watchCalendars().first).first;
          await db.saveEvent(
            EventsCompanion.insert(
              calendarId: cal.id,
              title: 'Dentist checkup',
              start: DateTime(2025, 3, 14, 10),
              end: DateTime(2025, 3, 14, 11),
            ),
          );
        });
        await search(tester, 'dentist');
        await tester.tap(find.text('Dentist checkup'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(CalendarPage), findsOneWidget);
        // A phone-width calendar opens on the month of the event, not today's.
        expect(find.text('March 2025'), findsOneWidget);
        expect(find.byType(BottomSheet), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.byType(CalendarPage), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byType(CalendarPage), findsNothing);
        expect(find.byType(SearchPage), findsOneWidget);
      });
    });

    testWidgets('a saved item opens its space scrolled to it', (tester) async {
      // A short phone, so Saved starts below the fold.
      tester.view.physicalSize = const Size(400, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpWithDb(tester, searchApp, (db) async {
        final space = await tester.runAsync(() async {
          final space = (await db.watchSpaces().first).last;
          await db.saveSpaceItem(
            SpaceItemsCompanion.insert(spaceId: space.id, kind: 'note', title: const Value('Thesis outline')),
          );
          return space;
        });
        await search(tester, 'thesis');
        await tester.tap(find.text('Thesis outline'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byType(SpacePage), findsOneWidget);
        expect(find.text(space!.name), findsWidgets);
        await tester.pump(const Duration(milliseconds: 600));
        // Saved is the last section; the item is brought into view.
        expect(find.text('Thesis outline').hitTestable(), findsOneWidget);
        expect(tester.getCenter(find.text('Thesis outline')).dy, lessThan(500));
      });
    });
  });

  testWidgets('AI off: the AI tab leaves the bar and Home\'s bar adds tasks', (tester) async {
    addTearDown(() => aiFeaturesOn = true);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (db) async {
      await tester.runAsync(() => setBarTabs(
        tester.element(find.byType(Shell)).getInheritedWidgetOfExactType<Hub>()!.settings,
        [ShellTab.calendar, ShellTab.wallet, ShellTab.todo, ShellTab.ai],
      ));
      await tester.pump(const Duration(milliseconds: 300));
      Finder nav(String label) => find.descendant(of: find.byType(NavigationBar), matching: find.byTooltip(label));
      expect(nav('AI'), findsOneWidget);
      final settings = tester.element(find.byType(NavigationBar)).findAncestorWidgetOfExactType<HubApp>()!.settings;
      await tester.runAsync(() => settings.setRaw(aiEnabledKey, 'off'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(nav('AI'), findsNothing);
      expect(find.text('Claude'), findsNothing);

      // Push legacy HomePage quick-add bar to verify AI-off task creation directly.
      navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => HomePage(onOpenTab: (_) {})));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.enterText(find.byType(TextField).last, 'water plants tomorrow');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(milliseconds: 300));
      final todos = await tester.runAsync(() => db.watchTodos().first);
      expect(todos!.map((t) => t.title), contains('water plants'));

      navigatorKey.currentState!.pop();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(() => settings.setRaw(aiEnabledKey, 'on'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(nav('AI'), findsOneWidget);
    });
  });
}

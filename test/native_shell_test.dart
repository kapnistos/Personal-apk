// The shell as an app: Back, the keyboard, notifications that open Home, and shared files that could not be taken.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/lock/app_lock.dart';
import 'package:hub/core/lock/lock_screen.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/search_page.dart';
import 'package:hub/shell/share_in.dart';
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

  Finder nav(String label) => find.descendant(of: find.byType(NavigationBar), matching: find.byTooltip(label));
  int selected(WidgetTester tester) => tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex;

  Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
  }

  testWidgets('Back closes the open side menu and stays on the tab', (tester) async {
    size(tester, const Size(412, 915));
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(tester);
      await tester.tap(nav('Wallet'));
      await settle(tester);
      final at = selected(tester);
      final scaffold = tester.state<ScaffoldState>(
        find.ancestor(of: find.byType(NavigationBar), matching: find.byType(Scaffold)).first,
      );
      scaffold.openDrawer();
      await settle(tester);
      expect(scaffold.isDrawerOpen, isTrue);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await settle(tester);
      expect(scaffold.isDrawerOpen, isFalse);
      expect(selected(tester), at);
      // And the next one goes Home, as before.
      expect(await tester.binding.handlePopRoute(), isTrue);
      await settle(tester);
      expect(selected(tester), 0);
    });
  });

  testWidgets('Ctrl+K works again after Search was closed, and on a page', (tester) async {
    size(tester, const Size(1280, 800));
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(tester);
      for (var i = 0; i < 2; i++) {
        await ctrl(tester, LogicalKeyboardKey.keyK);
        expect(find.byType(SearchPage), findsOneWidget, reason: 'time ${i + 1}');
        // Pressed again it does not open a second one.
        await ctrl(tester, LogicalKeyboardKey.keyK);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settle(tester);
        expect(find.byType(SearchPage), findsNothing);
      }
      navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('A page'))));
      await settle(tester);
      await ctrl(tester, LogicalKeyboardKey.keyK);
      expect(find.byType(SearchPage), findsOneWidget);
      navigatorKey.currentState!.popUntil((r) => r.isFirst);
      await settle(tester);
      await ctrl(tester, LogicalKeyboardKey.digit2);
      expect(Shell.openTab, isNot(ShellTab.home));
      Shell.openHome();
      await settle(tester);
      expect(Shell.openTab, ShellTab.home);
    });
  });

  testWidgets('Back on the lock screen leaves Ember and keeps the page under it', (tester) async {
    final before = AppLock.instance;
    final lock = AppLock.instance = AppLock(store: MemoryLockStore(), device: _NoDevice());
    addTearDown(() => AppLock.instance = before);
    final calls = <(String, Object?)>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method.startsWith('SystemNavigator')) calls.add((c.method, c.arguments));
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    size(tester, const Size(412, 915));
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(tester);
      await tester.runAsync(() => lock.setPin('1234'));
      navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('A page'))));
      await settle(tester);
      lock.lockNow();
      await settle(tester);
      expect(find.byType(LockScreen), findsOneWidget);
      expect(calls.last, ('SystemNavigator.setFrameworkHandlesBack', false));
      expect(await tester.binding.handlePopRoute(), isTrue);
      expect(calls.last.$1, 'SystemNavigator.pop');
      lock.unlock();
      await settle(tester);
      expect(find.text('A page'), findsOneWidget);
      // Back is Ember's again, for the page that is open.
      expect(calls.last, ('SystemNavigator.setFrameworkHandlesBack', true));
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('A page'), findsNothing);
    });
  });

  testWidgets('files that could not be taken are named, not dropped', (tester) async {
    size(tester, const Size(412, 915));
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(tester);
      BuildContext on() => navigatorKey.currentState!.overlay!.context;
      showSharedSheet(on(), const SharedText('', skipped: 1));
      await settle(tester);
      expect(find.text('Nothing was saved'), findsOneWidget);
      expect(find.textContaining('1 file was left out'), findsOneWidget);
      navigatorKey.currentState!.pop();
      await settle(tester);
      showSharedSheet(on(), const SharedText('', files: ['/cache/a.pdf'], skipped: 2));
      await settle(tester);
      expect(find.textContaining('2 files were left out'), findsOneWidget);
      navigatorKey.currentState!.pop();
      await settle(tester);
      // The message after saving goes away by itself.
      showSharedSheet(on(), const SharedText('Buy stamps'));
      await settle(tester);
      await tester.tap(find.text('Note'));
      await settle(tester);
      expect(tester.widget<SnackBar>(find.byType(SnackBar)).persist, isFalse);
    });
  });
}

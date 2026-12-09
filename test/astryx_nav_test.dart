import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/astryx.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/nav_menu.dart';

import 'widget_test.dart' show pumpWithDb;

void main() {
  Future<void> settle(WidgetTester tester, [int ms = 400]) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(Duration(milliseconds: ms ~/ 4));
    }
  }

  testWidgets('pinned menu and sidebar collapse persist in AppSettings', (tester) async {
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (db) async {
      final s = AppSettings(db);
      await tester.runAsync(s.load);
      expect(pinnedMenuIds(s), defaultPinnedMenu);
      expect(isSidebarCollapsed(s), isFalse);

      await tester.runAsync(() => setPinnedMenuIds(s, ['app:wallet', 'app:research']));
      await tester.runAsync(() => setSidebarCollapsed(s, true));

      final reloaded = AppSettings(db);
      await tester.runAsync(reloaded.load);
      expect(pinnedMenuIds(reloaded), ['app:wallet', 'app:research']);
      expect(isSidebarCollapsed(reloaded), isTrue);

      await tester.runAsync(() => setPinnedMenuIds(s, const []));
      final emptyReloaded = AppSettings(db);
      await tester.runAsync(emptyReloaded.load);
      expect(pinnedMenuIds(emptyReloaded), isEmpty);
    });
  });

  testWidgets('AstryxSideNav collapses and expands cleanly on wide windows', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(tester);
      final sideNav = find.byType(AstryxSideNav);
      expect(sideNav, findsOneWidget);
      expect(find.descendant(of: sideNav, matching: find.text('Ember')), findsAtLeastNWidgets(1));
      expect(find.descendant(of: sideNav, matching: find.text('Apps & Spaces')), findsOneWidget);

      await tester.tap(find.byTooltip('Collapse menu'));
      await settle(tester);
      expect(find.descendant(of: sideNav, matching: find.text('Ember')), findsNothing);
      expect(find.byTooltip('Expand menu'), findsOneWidget);

      await tester.tap(find.byTooltip('Expand menu'));
      await settle(tester);
      expect(find.descendant(of: sideNav, matching: find.text('Ember')), findsAtLeastNWidgets(1));
      expect(tester.takeException(), isNull);
    });
  });

  for (final dark in [false, true]) {
    testWidgets('AstryxMobileDrawer opens from Menu button on phone (${dark ? 'dark' : 'light'})', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await pumpWithDb(tester, (db, s) {
        s.themeMode = dark ? ThemeMode.dark : ThemeMode.light;
        return HubApp(db: db, settings: s);
      }, (_) async {
        await settle(tester);
        expect(find.byType(AstryxSideNav), findsNothing);
        await tester.tap(find.byTooltip('Menu'));
        await settle(tester);

        final drawer = find.byType(AstryxMobileDrawer);
        expect(drawer, findsOneWidget);
        expect(find.descendant(of: drawer, matching: find.text('Ember')), findsAtLeastNWidgets(1));
        expect(find.descendant(of: drawer, matching: find.text('Apps & Spaces')), findsOneWidget);

        // Muse-style: Settings sits at the top of the menu, and tapping beside the menu closes it.
        expect(find.descendant(of: drawer, matching: find.byTooltip('Settings')), findsOneWidget);
        await tester.tapAt(const Offset(380, 420));
        await settle(tester);
        expect(find.byType(AstryxMobileDrawer), findsNothing);
        expect(tester.takeException(), isNull);
      });
    });
  }
}

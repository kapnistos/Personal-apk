import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/ember_sheet.dart';
import 'package:hub/shell/nav_menu.dart';

import 'widget_test.dart' show pumpWithDb;

void main() {
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('the side menu has Tabs, More and a bottom row with Settings, Search and New chat', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(tester);
      await tester.tap(find.byTooltip('Menu'));
      await settle(tester);
      final drawer = find.byType(AstryxMobileDrawer);
      for (final t in ['TABS', 'MORE', 'Connections', 'Create a space', 'Search']) {
        expect(
          find.descendant(of: drawer, matching: find.text(t)),
          findsOneWidget,
          reason: t,
        );
      }
      expect(find.descendant(of: drawer, matching: find.byTooltip('Settings')), findsOneWidget);
      expect(find.descendant(of: drawer, matching: find.byTooltip('New chat')), findsOneWidget);

      await tester.tap(find.descendant(of: drawer, matching: find.text('Connections')));
      await settle(tester);
      expect(find.text('Banks and broker'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('tapping the mascot opens Ember with Light and Dark and five tabs', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late AppSettings settings;
    await pumpWithDb(
      tester,
      (db, s) {
        settings = s;
        return HubApp(db: db, settings: s);
      },
      (_) async {
        await settle(tester);
        await tester.tap(find.descendant(of: find.byType(AiChatPage), matching: find.byType(CircleAvatar)).first);
        await settle(tester);
        expect(find.byType(EmberSheet), findsOneWidget);
        expect(find.text('On this device only'), findsOneWidget);

        await tester.tap(find.text('Dark'));
        await settle(tester);
        expect(settings.themeMode, ThemeMode.dark);

        for (final tab in ['Privacy and lock', 'Devices and sync', 'Routines', 'More settings', 'Recent activity']) {
          await tester.tap(find.byTooltip(tab));
          await settle(tester);
        }
        await tester.tap(find.byTooltip('More settings'));
        await settle(tester);
        expect(find.text('All settings'), findsOneWidget);

        await tester.tap(find.byTooltip('Close'));
        await settle(tester);
        expect(find.byType(EmberSheet), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });
}

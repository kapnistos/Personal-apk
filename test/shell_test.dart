import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/apps_page.dart';
import 'package:hub/shell/nav_menu.dart';

import 'widget_test.dart' show pumpWithDb;

/// The tabs: Wallet is one of them, Ctrl+1 to 5 reach each, back goes Home before it leaves the app, and
/// Home's shortcuts open the right tab.
void main() {
  Future<void> settle(WidgetTester tester, [int ms = 400]) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(Duration(milliseconds: ms ~/ 4));
    }
  }

  int selected(WidgetTester tester) => tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex;
  Finder nav(String label) => find.descendant(of: find.byType(NavigationBar), matching: find.byTooltip(label));

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2424);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
  }

  testWidgets('Wallet is a tab, without a back button, in the Muse 5-icon bar', (tester) async {
    phone(tester);
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(tester);
      final labels = [
        for (final d in tester.widget<NavigationBar>(find.byType(NavigationBar)).destinations)
          (d as NavigationDestination).label,
      ];
      expect(labels, ['Ember', 'Calendar', 'Research', 'Wallet', 'Apps & Spaces']);
      expect(find.byTooltip('Hide amounts'), findsOneWidget, reason: 'the start screen shows money');
      await tester.tap(find.byTooltip('Hide amounts'));
      await settle(tester);
      expect(find.textContaining('••••'), findsWidgets);
      await tester.tap(find.byTooltip('Show amounts'));
      await settle(tester);
      expect(find.byTooltip('Hide amounts'), findsOneWidget);
      await tester.tap(nav('Wallet'));
      await settle(tester, 800);
      expect(selected(tester), 3);
      expect(find.byType(WalletPage), findsOneWidget);
      expect(find.byTooltip('Back'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('back on another tab goes Ember home; back on Ember is left to the system', (tester) async {
    phone(tester);
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(tester);
      for (final tab in ['Calendar', 'Research', 'Wallet', 'Apps & Spaces']) {
        await tester.tap(nav(tab));
        await settle(tester);
        expect(selected(tester), isNot(0));
        // Android's back button.
        final handled = await tester.binding.handlePopRoute();
        await settle(tester);
        expect(handled, isTrue, reason: tab);
        expect(selected(tester), 0, reason: 'back from $tab');
      }
      expect(find.byType(AiChatPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Ctrl+1 to Ctrl+5 open the tabs, and the side rail lists Wallet on wide screens', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(tester);
      final rail = find.byType(AstryxSideNav);
      expect(rail, findsOneWidget);
      expect(find.descendant(of: rail, matching: find.text('Wallet')), findsOneWidget);
      const keys = [
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
        LogicalKeyboardKey.digit5,
      ];
      for (final i in [2, 4, 1, 3, 0]) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(keys[i]);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await settle(tester);
        expect(tester.widget<AstryxSideNav>(rail).selectedIndex, i);
      }
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets("the money line on the start screen opens the Wallet tab", (tester) async {
    phone(tester);
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(tester);
      final cell = find.descendant(
        of: find.byType(AiChatPage),
        matching: find.textContaining(RegExp('spent this month|to spend today')),
      );
      await tester.ensureVisible(cell.first);
      await tester.pump();
      await tester.tap(cell.first);
      await settle(tester);
      expect(selected(tester), 3);
      // A tab, not a page pushed over Home.
      expect(find.byTooltip('Back'), findsNothing);
    });
  });

  testWidgets('Menu button stays visible across mobile tabs and pushed pages have Back', (tester) async {
    phone(tester);
    await pumpWithDb(tester, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(tester);
      for (final tab in ['Ember', 'Calendar', 'Research', 'Wallet', 'Apps & Spaces']) {
        await tester.tap(nav(tab));
        await settle(tester);
        expect(find.byTooltip('Menu'), findsWidgets, reason: 'Menu missing on $tab');
      }

      navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AppsPage()));
      await settle(tester, 600);
      expect(find.byTooltip('Back'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await settle(tester, 600);

      navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AiPage()));
      await settle(tester, 600);
      expect(find.byTooltip('Back'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await settle(tester, 600);
      expect(tester.takeException(), isNull);
    });
  });
}

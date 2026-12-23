import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/registry.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/widgets.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/apps_page.dart';
import 'package:hub/shell/home_page.dart' show MuseSummaryCard;
import 'package:hub/shell/settings_page.dart';

import 'widget_test.dart' show pumpWithDb;

void main() {
  Future<void> settle(WidgetTester t, [int ms = 600]) async {
    for (var i = 0; i < ms ~/ 100; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  void phone(WidgetTester t, {double width = 390}) {
    t.view.physicalSize = Size(width, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  Finder nav(String label) => find.descendant(of: find.byType(NavigationBar), matching: find.byTooltip(label));

  testWidgets('picking the open tab again scrolls its page back to the top', (t) async {
    phone(t);
    late AppSettings settings;
    await pumpWithDb(
      t,
      (db, s) {
        settings = s;
        return HubApp(db: db, settings: s);
      },
      (_) async {
        await settle(t);
        await t.runAsync(() => settings.setRaw('apps.view', 'apps'));
        await t.tap(nav('Apps & Spaces'));
        await settle(t);
        final list = find.descendant(of: find.byType(AppsPage), matching: find.byType(ListView));
        await t.drag(list, const Offset(0, -300));
        await settle(t);
        final position = t
            .state<ScrollableState>(find.descendant(of: list, matching: find.byType(Scrollable)).first)
            .position;
        expect(position.pixels, greaterThan(50));
        await t.tap(nav('Apps & Spaces'));
        await settle(t);
        expect(position.pixels, 0);
        expect(t.takeException(), isNull);
      },
    );
  });

  for (final width in [320.0, 390.0]) {
    testWidgets('the Apps page shows every app as an icon with its whole name at $width px', (t) async {
      phone(t, width: width);
      late AppSettings settings;
      await pumpWithDb(
        t,
        (db, s) {
          settings = s;
          return Hub(
            db: db,
            settings: s,
            child: const MaterialApp(home: AppsPage()),
          );
        },
        (_) async {
          await t.runAsync(() => settings.setRaw('apps.view', 'apps'));
          await settle(t);
          final shown = t.widgetList<AppCircle>(find.byType(AppCircle)).map((c) => c.label).toList();
          expect(shown.toSet(), {for (final a in miniApps) a.title});
          expect(shown, hasLength(miniApps.length));
          expect(t.takeException(), isNull);
        },
      );
    });
  }

  testWidgets('the switches under Settings, Home decide what Home shows', (t) async {
    phone(t);
    await pumpWithDb(t, (db, s) => HubApp(db: db, settings: s), (_) async {
      await settle(t);
      expect(find.byType(MuseSummaryCard), findsOneWidget);
      navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const HomeSettingsPage()));
      await settle(t);
      await t.tap(find.widgetWithText(SwitchListTile, 'Today'));
      await settle(t);
      await t.tap(find.byTooltip('Back'));
      await settle(t);
      expect(find.byType(MuseSummaryCard), findsNothing);
      expect(t.takeException(), isNull);
    });
  });
}

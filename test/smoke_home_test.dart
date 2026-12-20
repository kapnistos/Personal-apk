import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_page.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/apps_page.dart';
import 'package:hub/shell/home_page.dart';
import 'package:hub/shell/settings_page.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/dashboard.dart';

import 'widget_test.dart' show pumpWithDb;

/// Walks the main phone flows at small sizes in both themes and fails on any
/// exception or layout overflow.
void main() {
  const sizes = [Size(360, 740), Size(320, 568)];
  for (final size in sizes) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('smoke ${size.width.toInt()}x${size.height.toInt()} ${mode.name}', (tester) async {
        tester.view.physicalSize = size * 3;
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.reset);

        var step = 'start';
        Future<void> settle([int ms = 400]) async {
          for (var i = 0; i < 4; i++) {
            await tester.pump(Duration(milliseconds: ms ~/ 4));
          }
          expect(tester.takeException(), isNull, reason: step);
        }

        Future<void> tap(Finder f) async {
          await tester.ensureVisible(f);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(f);
        }

        Finder nav(String label) => find.descendant(of: find.byType(NavigationBar), matching: find.byTooltip(label));
        Future<void> show(Finder f, Type page, [double step = 200]) async {
          await tester.scrollUntilVisible(
            f,
            step,
            scrollable: find.descendant(of: find.byType(page), matching: find.byType(Scrollable)).first,
          );
          await tester.ensureVisible(f);
          await tester.pump(const Duration(milliseconds: 100));
        }

        await pumpWithDb(
          tester,
          (db, s) {
            s.themeMode = mode;
            return HubApp(db: db, settings: s);
          },
          (db) async {
            await settle();

            // Every tab in the Muse 5-icon dock.
            for (final tab in ['Today', 'Research', 'Wallet', 'Apps & Spaces', 'Ember']) {
              step = 'tab $tab';
              await tap(nav(tab));
              await settle();
            }

            // AI settings & modes via AiPage.
            navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AiPage()));
            await settle(600);
            expect(find.text('Ask Ember'), findsOneWidget);
            await tap(find.byTooltip('AI settings'));
            await settle(800);
            await tap(find.text('Your own key'));
            await settle();
            // Windows has a second one, for the voice key.
            expect(find.text('Paste'), findsWidgets);
            await tap(find.text('Anthropic'));
            await settle();
            await tap(find.text('Claude Sonnet'));
            await settle();
            await tap(find.text('Claude Code (your plan)'));
            await settle();
            await tap(find.text('Opus'));
            await settle();
            await tap(find.text('Claude app (your plan)'));
            await settle();
            await tester.tapAt(const Offset(10, 10));
            await settle(800);
            expect(find.text('AI settings'), findsNothing);
            expect(find.byType(AiPage), findsOneWidget);
            navigatorKey.currentState!.pop();
            await settle(600);

            // Profile and settings apply at once.
            // The mascot opens Ember's page; All settings is under its last tab.
            await tap(find.descendant(of: find.byType(AiChatPage), matching: find.byType(CircleAvatar)).first);
            await settle(800);
            await tap(find.byTooltip('More settings'));
            await settle();
            await tap(find.text('All settings'));
            await settle(800);
            await tap(find.text('Appearance'));
            await settle(800);
            await tap(find.byTooltip('Plum'));
            await settle();
            final pink = accentById('plum').forBrightness(mode == ThemeMode.dark ? Brightness.dark : Brightness.light);
            expect(Palette.of(tester.element(find.byType(AppearancePage))).accent, pink);
            await show(find.text('True black'), AppearancePage);
            await tap(find.text('True black'));
            await settle();
            await tester.pageBack();
            await settle(800);
            await tap(find.descendant(of: find.byType(SettingsPage), matching: find.text('Home')));
            await settle(800);
            await show(find.text('Compact'), HomeSettingsPage);
            await tap(find.text('Compact'));
            await settle();
            await show(find.text('Greeting'), HomeSettingsPage);
            await tap(find.text('Greeting'));
            await settle();
            await tester.pageBack();
            await settle(800);
            await tester.pageBack();
            await settle(800);
            await tap(find.byTooltip('Close'));
            await settle(800);
            expect(find.textContaining('Good '), findsNothing);
            expect(Palette.of(tester.element(find.byType(NavigationBar))).accent, pink);

            // Edit home with the button, then with a long press on the Home page.
            navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => HomePage(onOpenTab: (_) {})));
            await settle(600);
            await tap(find.byTooltip('Edit home'));
            await settle();
            expect(find.text('Edit home'), findsOneWidget);
            await tap(find.text('Done'));
            await settle();
            await tester.longPress(find.descendant(of: find.byType(HomePage), matching: find.text('Search')).first);
            await settle();
            expect(find.text('Edit home'), findsOneWidget);

            // Add every kind from the gallery.
            for (final kind in dashKinds) {
              step = 'add ${kind.type}';
              await tap(find.byTooltip('Add a widget'));
              await settle(600);
              final tile = find.text(kind.description);
              await tester.scrollUntilVisible(
                tile,
                200,
                scrollable: find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable)).first,
              );
              await tester.pump(const Duration(milliseconds: 100));
              await tap(tile);
              await settle(600);
              if (kind.type == 'shortcuts') {
                await tap(find.text('X').last);
                await tap(find.text('Done').last);
                await settle(600);
              }
              if (kind.type == 'countdown' || kind.type == 'focus') {
                await tester.enterText(find.byType(TextField).last, 'Trip');
                await tap(find.text('Save'));
                await settle(600);
              }
            }

            // Customise each widget.
            await show(find.byTooltip('Add a widget'), HomePage, -500);
            final count = find.byTooltip('Customise').evaluate().length;
            expect(count, greaterThanOrEqualTo(dashKinds.length));
            for (var i = 0; i < count; i++) {
              step = 'customise $i';
              final badge = find.byTooltip('Customise').at(i);
              await tester.ensureVisible(badge);
              await settle(100);
              await tap(badge);
              await settle(600);
              await tap(find.text('Rounded').last);
              await settle(100);
              await tap(find.text('Done').last);
              await settle(600);
            }

            // Remove with undo.
            step = 'undo';
            await tester.ensureVisible(find.byTooltip('Remove').first);
            final before = find.byTooltip('Remove').evaluate().length;
            await tap(find.byTooltip('Remove').first);
            await settle();
            expect(find.byTooltip('Remove').evaluate().length, before - 1);
            tester.widget<SnackBarAction>(find.byType(SnackBarAction)).onPressed();
            await settle();
            expect(find.byTooltip('Remove').evaluate().length, before);
            await show(find.byTooltip('Add a widget'), HomePage, -500);
            await tap(find.text('Done').first);
            await settle();
            navigatorKey.currentState!.pop();
            await settle(600);

            // Spaces: open via Apps & Spaces and make one.
            step = 'spaces';
            await tap(nav('Apps & Spaces'));
            await settle();
            await tester.pump(const Duration(seconds: 5));
            await tap(find.byTooltip('New app or space'));
            await settle();
            await tap(find.text('New space'));
            await settle(600);
            await tester.enterText(find.byType(TextField).last, 'Gym');
            await tester.pump();
            await tester.tap(find.text('Save'));
            await settle(600);
            for (var i = 0; i < 20; i++) {
              await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
              await tester.pump(const Duration(milliseconds: 20));
            }
            expect(find.descendant(of: find.byType(AppsPage), matching: find.text('Gym')), findsOneWidget);
          },
        );
      });
    }
  }
}

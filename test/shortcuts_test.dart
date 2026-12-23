import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/app_keys.dart';
import 'package:hub/shell/shortcuts_sheet.dart';

void main() {
  void setSize(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  void expectAllShortcuts() {
    expect(find.text('Keyboard shortcuts'), findsNWidgets(2));
    expect(find.text('Navigation'), findsOneWidget);
    expect(find.text('Quick capture'), findsOneWidget);
    expect(find.text('Search & quick calculator'), findsOneWidget);
    expect(find.text('Ctrl+K'), findsOneWidget);
    expect(find.text('Switch tabs'), findsOneWidget);
    expect(find.text('Ctrl+1–5'), findsOneWidget);
    expect(find.text('Close sheet or page'), findsOneWidget);
    expect(find.text('Esc'), findsOneWidget);
    expect(find.text('Ctrl+/'), findsOneWidget);
    expect(find.text('New task'), findsOneWidget);
    expect(find.text('Ctrl+Shift+T'), findsOneWidget);
    expect(find.text('New note'), findsOneWidget);
    expect(find.text('Ctrl+Shift+N'), findsOneWidget);
    expect(find.text('Add expense'), findsOneWidget);
    expect(find.text('Ctrl+Shift+E'), findsOneWidget);
  }

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets('showShortcutsSheet renders all groups cleanly in ${brightness.name} mode', (tester) async {
      setSize(tester, const Size(412, 800));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(brightness),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(onPressed: () => showShortcutsSheet(context), child: const Text('Open')),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expectAllShortcuts();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('AppKeys opens the shortcuts sheet on Ctrl+/', (tester) async {
    setSize(tester, const Size(1280, 800));
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        theme: buildTheme(Brightness.light),
        builder: (context, child) => AppKeys(navigator: navKey, child: child!),
        home: const Focus(autofocus: true, child: Scaffold(body: Text('Home'))),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.slash);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expectAllShortcuts();
    expect(tester.takeException(), isNull);
  });
}

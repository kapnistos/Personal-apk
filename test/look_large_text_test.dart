// Clock day choice, timer, stopwatch and the wallet planner at 2x text on a 320x568 screen must not overflow.
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/clock/alarms.dart';
import 'package:hub/apps/clock/clock_page.dart';
import 'package:hub/apps/clock/wake_card.dart' show editWake;
import 'package:hub/apps/wallet/planner_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/finance/money_alerts.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

import '../screenshots/screenshots_test.dart' show loadFonts, seed;

void main() {
  personalEdition = false;
  setUpAll(loadFonts);

  void useSmallLargeText(WidgetTester tester) {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Widget wrap(AppDatabase db, AppSettings settings, Widget home) => Hub(
    db: db,
    settings: settings,
    child: MaterialApp(
      theme: buildTheme(Brightness.light),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en', 'GB')],
      locale: const Locale('en', 'GB'),
      home: home,
    ),
  );

  testWidgets('clock alarm day dots fit on one line and toggle at 2x text on 320x568', (tester) async {
    useSmallLargeText(tester);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);

    await tester.pumpWidget(wrap(db, settings, const ClockPage()));
    await tester.pump(const Duration(milliseconds: 200));

    await tester.tap(find.text('New alarm'));
    await tester.pump(const Duration(milliseconds: 400));

    // All 7 weekday dots sit inside the 320px sheet on one row.
    final ys = <double>{};
    for (final day in weekdayShort) {
      final dot = find.byTooltip(day);
      expect(dot, findsOneWidget);
      final rect = tester.getRect(dot);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
      ys.add(rect.center.dy.roundToDouble());
    }
    expect(ys.length, 1, reason: 'All 7 day dots should stay on one horizontal row');

    // Tapping Monday selects it without overflow.
    await tester.tap(find.byTooltip('Mon'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });

  testWidgets('the days of "wake me before my first event" stay on one row on a usual phone', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);
    await tester.pumpWidget(
      wrap(
        db,
        settings,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(onPressed: () => editWake(context), child: const Text('Open')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    final rows = {for (final day in weekdayShort) tester.getCenter(find.byTooltip(day)).dy.round()};
    expect(rows, hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });

  testWidgets('clock timer running and stopwatch laps do not overflow at 2x text on 320x568', (tester) async {
    useSmallLargeText(tester);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(() async {
      await settings.load();
      await settings.setRaw(
        timerKey,
        jsonEncode(
          ClockTimer(
            endsAt: DateTime.now().add(const Duration(minutes: 25)).millisecondsSinceEpoch,
            total: const Duration(minutes: 25).inMilliseconds,
            label: 'Focus done, take 5',
          ).toJson(),
        ),
      );
      await settings.setRaw(
        stopwatchKey,
        jsonEncode({
          'before': 125400,
          'laps': [125400, 61200, 15300],
        }),
      );
    });

    await tester.pumpWidget(wrap(db, settings, const ClockPage(key: ValueKey('timer'), initial: ClockView.timer)));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(
      wrap(db, settings, const ClockPage(key: ValueKey('stopwatch'), initial: ClockView.stopwatch)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Lap 3'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });

  testWidgets('planner page does not overflow at 2x text on 320x568', (tester) async {
    useSmallLargeText(tester);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(() async {
      await settings.load();
      await seed(db, settings);
      final alerts = [
        MoneyAlert(
          id: 'a1',
          kind: MoneyAlertKind.large,
          title: 'Large payment from landlord',
          text: '€1,250.00 left Main account earlier today.',
          time: DateTime.now().subtract(const Duration(hours: 2)),
        ),
        MoneyAlert(
          id: 'a2',
          kind: MoneyAlertKind.low,
          title: 'Low balance on Checking',
          text: 'Balance dropped below €200.00.',
          time: DateTime.now().subtract(const Duration(hours: 5)),
        ),
      ];
      await settings.setRaw(moneyAlertsLogKey, encodeAlertLog(alerts));
    });

    await tester.pumpWidget(wrap(db, settings, const PlannerPage()));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Safe to spend'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Scroll through the whole planner so upcoming tiles and alerts are laid out and checked too.
    await tester.scrollUntilVisible(find.text('Upcoming'), 250, scrollable: find.byType(Scrollable).first);
    expect(find.text('Upcoming'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.scrollUntilVisible(find.text('Mark all read'), 250, scrollable: find.byType(Scrollable).first);
    expect(find.text('Mark all read'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });
}

// The tour of what Ember can do: once as Ember opens, and from Help.
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/news/news_service.dart';
import 'package:hub/core/brand.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/first_start.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/first_start_page.dart';
import 'package:hub/shell/help_page.dart';
import 'package:hub/shell/shell.dart';
import 'package:hub/shell/tour_page.dart';

import '../screenshots/screenshots_test.dart' show loadFonts;

void main() {
  setUpAll(loadFonts);
  late AppDatabase db;
  late AppSettings settings;

  setUp(() {
    deviceZone = () async => 'Europe/Paris';
    findPlaces = (_) async => [];
    NewsService.instance
      ..items = []
      ..fetchedAt = DateTime.now();
  });

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> start(
    WidgetTester t, {
    bool firstStart = false,
    bool ai = true,
    Size size = const Size(390, 844),
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    settings = AppSettings(db);
    await t.runAsync(() async {
      await settings.load();
      if (!ai) await settings.setRaw(aiEnabledKey, 'off');
    });
    await t.pumpWidget(HubApp(db: db, settings: settings, firstStart: firstStart, tour: needsTour(settings)));
    await settle(t);
  }

  Future<void> stop(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 15));
    await t.runAsync(db.close);
  }

  Future<void> tap(WidgetTester t, String text) async {
    await t.ensureVisible(find.text(text));
    await t.pump();
    await t.tap(find.text(text));
    await settle(t);
  }

  testWidgets('goes through every page to Home, explains the volume buttons, and does not come back', (t) async {
    final asked = <String>[];
    const quick = MethodChannel('app.hub.personal/quick');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(quick, (c) async {
      asked.add(c.method);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(quick, null));
    await start(t);
    expect(find.byType(Shell), findsNothing);
    expect(find.text('What $appName does'), findsOneWidget);
    await tap(t, 'Next');
    expect(find.text('Hold both volume buttons'), findsOneWidget);
    await tap(t, 'Open Accessibility');
    expect(asked, contains('shortcutSettings'));
    // Back goes a page back; swiping goes on too.
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.text('What $appName does'), findsOneWidget);
    await t.fling(find.byType(PageView), const Offset(-300, 0), 1200);
    await settle(t);
    expect(find.text('Hold both volume buttons'), findsOneWidget);
    for (final title in ['Ask $appName', 'Money', 'And there is more']) {
      await tap(t, 'Next');
      expect(find.text(title), findsOneWidget);
    }
    expect(needsTour(settings), isTrue);
    await tap(t, 'Start');
    expect(find.byType(Shell), findsOneWidget);
    expect(find.byType(TourPage), findsNothing);
    expect(needsTour(settings), isFalse);
    await stop(t);
  });

  testWidgets('can be skipped at once', (t) async {
    await start(t);
    await tap(t, 'Skip');
    expect(find.byType(Shell), findsOneWidget);
    expect(needsTour(settings), isFalse);
    await stop(t);
  });

  testWidgets('says nothing of AI when it is off', (t) async {
    await start(t, ai: false);
    await tap(t, 'Next');
    expect(find.text('Money'), findsOneWidget);
    await stop(t);
  });

  testWidgets('the volume buttons are only there on Android', (t) async {
    await start(t);
    await tap(t, 'Next');
    expect(find.text('Ask $appName'), findsOneWidget);
    await stop(t);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows, TargetPlatform.iOS}));

  testWidgets('a new install answers the questions first, then sees it', (t) async {
    await start(t, firstStart: true);
    expect(find.byType(TourPage), findsNothing);
    await tap(t, 'Get started');
    for (var i = 0; i < 4; i++) {
      await tap(t, 'Skip');
    }
    expect(settings.raw(firstStartKey), 'done');
    expect(find.byType(TourPage), findsOneWidget);
    await tap(t, 'Skip');
    expect(find.byType(Shell), findsOneWidget);
    await stop(t);
  });

  testWidgets('opens again from Help, and closes back to it', (t) async {
    await start(t);
    await tap(t, 'Skip');
    navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => const HelpPage(contact: '')));
    await settle(t);
    await tap(t, 'Take the tour');
    expect(find.byType(TourPage), findsOneWidget);
    await tap(t, 'Skip');
    expect(find.byType(TourPage), findsNothing);
    expect(find.byType(HelpPage), findsOneWidget);
    await stop(t);
  });

  for (final dark in [false, true]) {
    testWidgets('fits the smallest phone at the largest text, with less motion, ${dark ? 'dark' : 'light'}', (t) async {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      t.platformDispatcher.platformBrightnessTestValue = dark ? Brightness.dark : Brightness.light;
      t.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAllTestValues);
      await start(t, size: const Size(320, 568));
      for (var i = 0; i < 5; i++) {
        expect(t.takeException(), isNull, reason: 'page $i');
        expect(t.getRect(find.byType(FilledButton)).bottom, lessThanOrEqualTo(568));
        await t.tap(find.byType(FilledButton));
        await settle(t);
      }
      expect(t.takeException(), isNull);
      expect(find.byType(Shell), findsOneWidget);
      await stop(t);
    });
  }
}

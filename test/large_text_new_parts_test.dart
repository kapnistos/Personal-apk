// The newest parts at the smallest phone with the largest text Android offers (2x) must not overflow.
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/voice_service.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/apps/weather/weather_page.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/share_in.dart';

import '../screenshots/screenshots_test.dart' show loadFonts, seed;

void main() {
  setUpAll(loadFonts);
  Future<(AppDatabase, AppSettings)> setUpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);
    return (db, settings);
  }

  Future<void> done(WidgetTester tester, AppDatabase db) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(db.close);
  }

  testWidgets('the share sheet with a long title', (tester) async {
    final (db, settings) = await setUpScreen(tester);
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showSharedSheet(
                  context,
                  const SharedText(
                    'https://a-very-long-domain-name-for-testing.example.com/some/long/path?with=query',
                    subject: 'A really rather long page title that goes on and on about student housing',
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Save to Ember'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await done(tester, db);
  });

  testWidgets('the message bar while recording a voice message', (tester) async {
    final (db, settings) = await setUpScreen(tester);
    VoiceService.debugOverrideAndroid = true;
    addTearDown(() => VoiceService.debugOverrideAndroid = null);
    const channel = MethodChannel('app.hub.personal/voice');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async => true);
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    await tester.runAsync(() => settings.setRaw(voiceModeKey, 'device'));
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(platform: TargetPlatform.android),
          home: const AiChatPage(inTab: true),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    final gesture = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('voice-mic-hold'))));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull, reason: 'holding');
    await gesture.moveBy(const Offset(0, -70)); // lock: Cancel and Send buttons in the bar
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byTooltip('Send voice message'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'locked');
    await tester.tap(find.byTooltip('Cancel voice message'));
    await tester.pump(const Duration(milliseconds: 100));
    await done(tester, db);
  });

  testWidgets('at normal text the weather temperature keeps its full size on a small phone', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(() async {
      await settings.load();
      await seed(db, settings);
    });
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(theme: buildTheme(Brightness.light), home: const WeatherPage()),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    final temp = find.byWidgetPredicate((w) => w is Text && w.style?.fontSize == 84);
    expect(temp, findsOneWidget);
    final box = find.ancestor(of: temp, matching: find.byType(FittedBox)).first;
    final shown = tester.getSize(box).width;
    final natural = tester.renderObject<RenderBox>(temp).size.width;
    expect(shown, greaterThanOrEqualTo(natural - 0.5), reason: 'not scaled down');
    await done(tester, db);
  });
}

// Swiping back in the talk panel over another app (Android's predictive back), also with a page open in Ember under it,
// and turning the phone meanwhile.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/core/launch_actions.dart';
import 'package:hub/main.dart';

import 'ai_tools_test.dart' show pumpSeeded, settle;

const _quick = MethodChannel('app.hub.personal/quick');

void main() {
  tearDown(() => talkOver.value = false);

  Future<void> back(WidgetTester t, String method, [double? progress]) async {
    final call = SystemChannels.backGesture.codec.encodeMethodCall(
      MethodCall(
        method,
        progress == null
            ? null
            : {
                'touchOffset': [2.0, 300.0],
                'progress': progress,
                'swipeEdge': 0,
              },
      ),
    );
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(SystemChannels.backGesture.name, call, (_) {});
    await t.pump();
  }

  final inPanel = find.byWidgetPredicate((w) => w is AiChatPage && w.talk);

  Future<void> over(WidgetTester t, Future<void> Function(List<String> quick) body) async {
    final quick = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_quick, (c) async {
      quick.add(c.method);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_quick, null));
    await pumpSeeded(t, (s) => s.setRaw(AiSettings.billing, 'mastra'), (db, settings) async {
      await t.runAsync(() => settings.setSync(mode: 'client', url: 'laptop:8787', token: 'key'));
      navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('A page'))));
      await settle(t, 40);
      talkOver.value = true;
      await settle(t);
      await body(quick);
      await t.pump(const Duration(seconds: 6));
    });
  }

  testWidgets('a swipe holds the panel, lets it come back, or closes it; the page in Ember stays', (t) async {
    await over(t, (quick) async {
      final top = t.getTopLeft(inPanel).dy;
      await back(t, 'startBackGesture', 0);
      await back(t, 'updateBackGestureProgress', 1);
      expect(t.getTopLeft(inPanel).dy, greaterThan(top));
      await back(t, 'cancelBackGesture');
      await settle(t, 40);
      expect(t.getTopLeft(inPanel).dy, top);
      expect(quick, isNot(contains('leave')));

      await back(t, 'startBackGesture', 0);
      await back(t, 'updateBackGestureProgress', 0.8);
      await back(t, 'commitBackGesture');
      await settle(t, 40);
      expect(quick.where((m) => m == 'leave'), hasLength(1));
      expect(find.text('A page', skipOffstage: false), findsOneWidget);
    });
  });

  testWidgets('closed and opened again with no frame in between: the panel is there each time, and Back closes it', (
    t,
  ) async {
    await over(t, (quick) async {
      for (var i = 1; i <= 3; i++) {
        expect(inPanel, findsOneWidget, reason: 'opening $i');
        await t.binding.handlePopRoute();
        await t.idle();
        expect(quick.where((m) => m == 'leave'), hasLength(i));
        // Without a window Ember draws nothing, so it does not see the panel go before the next one is asked for.
        talkOver.value = false;
        talkOver.value = true;
        await settle(t, 40);
        expect(t.takeException(), isNull);
      }
      expect(inPanel, findsOneWidget);
      expect(find.text('A page', skipOffstage: false), findsOneWidget);
    });
  });

  testWidgets('the phone on its side, with the keyboard open: the panel fits and stays', (t) async {
    await over(t, (_) async {
      t.view.physicalSize = Size(t.view.physicalSize.height, 412 * t.view.devicePixelRatio);
      t.view.viewInsets = FakeViewPadding(bottom: 200 * t.view.devicePixelRatio);
      addTearDown(t.view.reset);
      await settle(t, 20);
      expect(t.takeException(), isNull);
      expect(t.getTopLeft(inPanel).dy, greaterThanOrEqualTo(0));
      expect(inPanel, findsOneWidget);
      t.view.reset();
      await settle(t);
      expect(inPanel, findsOneWidget);
    });
  });
}

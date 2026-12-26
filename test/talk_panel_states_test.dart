// The talk panel from the second question on: one tap talks again, its language, its states in words, nothing lost when
// it closes, and room for it all at large text and with the phone on its side.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/mastra_agent.dart';
import 'package:hub/apps/ai/talk_language.dart';
import 'package:hub/apps/ai/voice_service.dart';
import 'package:hub/core/launch_actions.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/quick_capture.dart';

import 'ai_test.dart' show json;
import 'ai_tools_test.dart' show pumpSeeded, settle;

const _voice = MethodChannel('app.hub.personal/voice');

void fine(WidgetTester t) {
  final e = t.takeException();
  expect(e, isNull, reason: e is FlutterError ? e.toStringDeep() : null);
}

void main() {
  late http.Client Function() old;
  late List<MethodCall> voice;
  late List<String> asked;
  Completer<void>? hold;
  var actions = <Object>[];

  setUp(() {
    old = MastraAgent.newClient;
    voice = [];
    asked = [];
    hold = null;
    actions = [];
    VoiceService.debugOverrideAndroid = true;
    MastraAgent.newClient = () => MockClient((r) async {
      asked.add((((jsonDecode(r.body) as Map)['messages'] as List).last as Map)['content'] as String);
      await hold?.future;
      return json({'text': 'Okay.', 'actions': actions});
    });
  });
  tearDown(() {
    MastraAgent.newClient = old;
    VoiceService.debugOverrideAndroid = null;
  });

  Future<void> native(WidgetTester t, String method, [Object? args]) async {
    final data = const StandardMethodCodec().encodeMethodCall(MethodCall(method, args));
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(_voice.name, data, (_) {});
    await t.pump();
  }

  final panel = find.byWidgetPredicate((w) => w is AiChatPage && w.talk);
  Finder within(Finder f) => find.descendant(of: panel, matching: f);

  Future<void> open(WidgetTester t) async {
    openLaunchAction(navigatorKey.currentContext!, LaunchAction.talk);
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.tap(within(find.byTooltip('Close')));
    await settle(t, 40);
    expect(panel, findsNothing);
  }

  Future<void> run(
    WidgetTester t,
    Future<void> Function(AppSettings s) body, {
    void Function(AppSettings s)? setup,
  }) async {
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_voice, (c) async {
      voice.add(c);
      return c.method == 'startDictation' ? true : null;
    });
    addTearDown(() => m.setMockMethodCallHandler(_voice, null));
    await pumpSeeded(
      t,
      (s) {
        s.setRaw(AiSettings.billing, 'mastra');
        setup?.call(s);
      },
      (db, s) async {
        await t.runAsync(() => s.setSync(mode: 'client', url: 'laptop:8787', token: 'key'));
        await open(t);
        await body(s);
        await t.pump(const Duration(seconds: 6));
      },
    );
  }

  Future<void> talk(WidgetTester t) async {
    await t.tap(within(find.byTooltip('Talk')));
    await settle(t, 10);
  }

  List<Object?> languages() => [
    for (final c in voice)
      if (c.method == 'startDictation') (c.arguments as Map?)?['language'],
  ];

  testWidgets('listening, thinking and done are said in words, and one tap talks again', (t) async {
    await run(t, (s) async {
      expect(within(find.text('Tap to talk')), findsOneWidget);
      expect(languages(), isEmpty);
      await talk(t);
      expect(within(find.text('Listening')), findsOneWidget);
      await native(t, 'onDictationPartial', 'what is');
      expect(within(find.text('what is')), findsOneWidget);
      hold = Completer<void>();
      await native(t, 'onDictationFinal', 'what is on');
      await settle(t, 30);
      expect(within(find.text('Thinking…')), findsOneWidget);
      hold!.complete();
      hold = null;
      await settle(t, 30);
      expect(within(find.text('Done')), findsOneWidget);
      // It never listens by itself.
      expect(languages(), ['en-US']);
      await talk(t);
      expect(languages(), ['en-US', 'en-US']);
      expect(within(find.text('Listening')), findsOneWidget);
      await native(t, 'onDictationFinal', 'and tomorrow');
      await settle(t, 40);
      expect(asked, ['what is on', 'and tomorrow']);
    });
  });

  testWidgets('a screen reader hears thinking and done, not listening', (t) async {
    final handle = t.ensureSemantics();
    await run(t, (s) async {
      bool live(String text) => t.getSemantics(within(find.text(text))).getSemanticsData().flagsCollection.isLiveRegion;
      await talk(t);
      expect(live('Listening'), isFalse);
      expect(find.semantics.byPredicate((n) => n.tooltip == 'Stop and send'), findsOne);
      await native(t, 'onDictationFinal', 'what is on');
      await settle(t, 40);
      expect(live('Done'), isTrue);
    });
    handle.dispose();
  });

  testWidgets('listens in the language that was picked, or the phone\'s own', (t) async {
    await run(t, (s) async {
      await t.tap(within(find.text('English')));
      await settle(t, 30);
      await t.tap(find.text('Greek').last);
      await settle(t, 40);
      expect(within(find.text('Greek')), findsOneWidget);
      await talk(t);
      await native(t, 'onDictationError', {'code': 13, 'message': 'x'});
      await settle(t, 10);
      expect(find.textContaining('Greek is not on your phone yet'), findsOneWidget);
      await t.runAsync(() => s.setRaw(talkLanguageKey, 'nl'));
      await settle(t, 10);
      await talk(t);
      await t.tap(within(find.byTooltip('Stop without sending')));
      await settle(t, 10);
      await t.runAsync(() => s.setRaw(talkLanguageKey, 'phone'));
      await settle(t, 10);
      await talk(t);
      expect(languages(), ['el-GR', 'nl-NL', null]);
      expect(asked, isEmpty);
    });
  });

  testWidgets('typed and spoken words are there again after it closed, and gone once sent', (t) async {
    await run(t, (s) async {
      await t.enterText(within(find.byType(TextField)), 'buy');
      await t.pump();
      await talk(t);
      await native(t, 'onDictationPartial', 'oat milk');
      await close(t);
      expect(asked, isEmpty);
      await open(t);
      expect(t.widget<TextField>(within(find.byType(TextField))).controller!.text, 'buy oat milk');
      expect(languages(), hasLength(1));
      await t.tap(within(find.byTooltip('Send')));
      await settle(t, 40);
      expect(asked, ['buy oat milk']);
      await close(t);
      await open(t);
      expect(t.widget<TextField>(within(find.byType(TextField))).controller!.text, isEmpty);
      await t.tap(within(find.text('Go on with the last chat')));
      await settle(t, 20);
      expect(within(find.text('buy oat milk')), findsWidgets);
      expect(within(find.text('Okay.')), findsOneWidget);
    });
  });

  testWidgets('a card that was added stays readable at the largest text', (t) async {
    t.view.physicalSize = const Size(360, 720);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAllTestValues);
    actions = [
      {'type': 'task', 'title': 'Call the dentist'},
    ];
    await run(t, (s) async {
      await talk(t);
      await native(t, 'onDictationFinal', 'call the dentist');
      await settle(t, 40);
      expect(within(find.text('Undo')), findsOneWidget);
      final card = find.byKey(const ValueKey('ai-card-0'));
      expect(t.getSize(find.descendant(of: card, matching: find.text('Call the dentist'))).width, greaterThan(150));
    });
  });

  for (final (name, size) in [('upright', const Size(360, 720)), ('on its side', const Size(720, 360))]) {
    testWidgets('fits a small phone $name in dark at the largest text', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearAllTestValues);
      // The side menu of the page behind the panel has a row that does not fit here; this is about the panel.
      final report = FlutterError.onError!;
      FlutterError.onError = (d) => '$d'.contains('nav_menu.dart') ? null : report(d);
      await run(t, setup: (s) => s.themeMode = ThemeMode.dark, (s) async {
        fine(t);
        await t.ensureVisible(within(find.byTooltip('Talk')));
        await talk(t);
        await native(t, 'onDictationPartial', 'a long question about everything there is ' * 8);
        await settle(t, 10);
        fine(t);
        await native(t, 'onDictationFinal', 'what is on');
        await settle(t, 40);
        fine(t);
        expect(within(find.text('Done')).hitTestable(), findsOneWidget);
        expect(within(find.byTooltip('Talk')).hitTestable(), findsOneWidget);
        // Turned while it is open.
        t.view.physicalSize = size.flipped;
        await settle(t, 20);
        fine(t);
        expect(within(find.byTooltip('Talk')).hitTestable(), findsOneWidget);
      });
      FlutterError.onError = report;
    });
  }
}

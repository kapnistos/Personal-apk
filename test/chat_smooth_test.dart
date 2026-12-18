import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/chat_memory.dart';
import 'package:hub/apps/ai/voice_service.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';

import 'ai_test.dart' show json, openAiOk;
import 'ai_tools_test.dart' show pumpSeeded, settle;

/// The chat should feel like a messaging app: a failed message can be sent again, and scrolling up to read
/// shows a way back to the newest message.
void main() {
  setUpAll(() => AiClient.retryDelays = const [Duration.zero, Duration.zero]);

  late http.Client Function() oldClient;
  late AiKeyStore oldStore;
  late Future<bool> Function(String) oldReach;
  setUp(() {
    oldClient = AiSetup.newClient;
    oldStore = AiSetup.store;
    oldReach = AiClient.canReach;
    AiClient.canReach = (_) async => false;
  });
  tearDown(() {
    AiSetup.newClient = oldClient;
    AiSetup.store = oldStore;
    AiClient.canReach = oldReach;
  });

  void apiSetup(AppSettings s) {
    s.setRaw(AiSettings.billing, 'api');
    s.setRaw(AiSettings.model, 'openrouter');
    s.setRaw(AiSettings.openrouterModel, 'anthropic/claude-haiku-4.5');
  }

  Future<void> openChat(WidgetTester tester) async {
    navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AiChatPage()));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('"No connection" has Try again, which sends the same question once more', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
    var online = false;
    final asked = <String>[];
    AiSetup.newClient = () => MockClient((r) async {
      if (!online) throw http.ClientException('Network is unreachable');
      asked.add(r.body);
      return json(openAiOk('Here you go.'));
    });
    await pumpSeeded(tester, apiSetup, (db, settings) async {
      await openChat(tester);
      await tester.enterText(find.byType(TextField).last, 'what is on today');
      await tester.tap(find.byTooltip('Send').last);
      await settle(tester);
      expect(find.textContaining('No connection'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);

      online = true;
      await tester.tap(find.text('Try again'));
      await settle(tester);
      expect(find.text('Here you go.'), findsOneWidget);
      expect(find.textContaining('No connection'), findsNothing);
      expect(find.text('Try again'), findsNothing);
      // The question is shown once, not twice, and it went to the model.
      expect(find.text('what is on today'), findsOneWidget);
      expect(asked.single, contains('what is on today'));
    });
  });

  testWidgets('a message that could not go is sent by itself once the phone is back online', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
    var online = false;
    final checked = <String>[];
    AiClient.canReach = (host) async {
      checked.add(host);
      return online;
    };
    var asked = 0;
    AiSetup.newClient = () => MockClient((r) async {
      if (!online) throw http.ClientException('Network is unreachable');
      asked++;
      return json(openAiOk('Sent now.'));
    });
    await pumpSeeded(tester, apiSetup, (db, settings) async {
      await openChat(tester);
      await tester.enterText(find.byType(TextField).last, 'add milk');
      await tester.tap(find.byTooltip('Send').last);
      await settle(tester);
      expect(find.text("No connection. I'll send it as soon as you're back online."), findsOneWidget);
      // Only this page waits: what is saved (and shown after a restart) makes no promise.
      final memory = ChatMemory(settings);
      final saved = memory.current(false) ?? memory.current(true);
      expect(saved, isNotNull);
      expect(saved!.turns.last.text, AiClient.noConnection);

      // Still offline at the first check: it keeps waiting, quietly.
      await tester.pump(const Duration(seconds: 5));
      await settle(tester, 5);
      expect(checked, ['openrouter.ai']);
      expect(asked, 0);

      // Back online before the next check: the question goes by itself.
      online = true;
      await tester.pump(const Duration(seconds: 15));
      await settle(tester);
      expect(asked, 1);
      expect(find.text('Sent now.'), findsOneWidget);
      expect(find.textContaining('No connection'), findsNothing);
      expect(find.text('add milk'), findsOneWidget);
    });
  });

  testWidgets('a connection that looks up but carries nothing does not resend forever', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
    AiClient.canReach = (_) async => true; // a captive Wi-Fi: names resolve, requests fail
    var sent = 0;
    AiSetup.newClient = () => MockClient((r) async {
      sent++;
      throw http.ClientException('Connection reset');
    });
    await pumpSeeded(tester, apiSetup, (db, settings) async {
      await openChat(tester);
      await tester.enterText(find.byType(TextField).last, 'add milk');
      await tester.tap(find.byTooltip('Send').last);
      await settle(tester);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(seconds: 60));
        await settle(tester, 5);
      }
      // The first send and one resend per check, each tried twice by the client: bounded, not every few seconds.
      expect(sent, lessThanOrEqualTo(2 * (1 + 4)));
      expect(find.text('No connection. Check your internet and try again.'), findsOneWidget);
      expect(find.text('add milk'), findsOneWidget);
    });
  });

  testWidgets('after a few minutes offline it stops waiting and says so', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
    AiSetup.newClient = () => MockClient((r) async => throw http.ClientException('Network is unreachable'));
    await pumpSeeded(tester, apiSetup, (db, settings) async {
      await openChat(tester);
      await tester.enterText(find.byType(TextField).last, 'add milk');
      await tester.tap(find.byTooltip('Send').last);
      await settle(tester);
      for (final s in [5, 15, 30, 60]) {
        await tester.pump(Duration(seconds: s));
        await settle(tester, 5);
      }
      expect(find.text('No connection. Check your internet and try again.'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });
  });

  testWidgets('scrolling up shows a button back to the newest message', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
    final long = List.filled(40, 'A long line of answer text that fills the screen.').join('\n\n');
    AiSetup.newClient = () => MockClient((r) async => json(openAiOk(long)));
    await pumpSeeded(tester, apiSetup, (db, settings) async {
      await openChat(tester);
      await tester.enterText(find.byType(TextField).last, 'tell me a lot');
      await tester.tap(find.byTooltip('Send').last);
      await settle(tester);

      final button = find.byTooltip('Latest message');
      double opacity() => tester
          .widget<AnimatedOpacity>(find.ancestor(of: button, matching: find.byType(AnimatedOpacity)).first)
          .opacity;
      expect(opacity(), 0, reason: 'at the newest message there is nothing to jump to');

      await tester.drag(find.byType(ListView).last, const Offset(0, 1500));
      await tester.pump(const Duration(milliseconds: 400));
      expect(opacity(), 1);

      final pos = tester
          .state<ScrollableState>(
            find.descendant(of: find.byType(ListView).last, matching: find.byType(Scrollable)).first,
          )
          .position;
      expect(pos.pixels, lessThan(pos.maxScrollExtent - 300));
      await tester.tap(button);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(pos.pixels, pos.maxScrollExtent);
      expect(opacity(), 0);
    });
  });

  testWidgets('a half-typed message is kept when the app goes to the background and is back next time', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);
    Widget chat() => Hub(
      db: db,
      settings: settings,
      child: const MaterialApp(home: AiChatPage(inTab: true)),
    );
    await tester.pumpWidget(chat());
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(find.byType(TextField).last, 'remind me to call the dentist');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(settings.raw('draft.chat'), contains('call the dentist'));

    // The phone closes the app; next time the chat opens with the text still there.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await tester.pumpWidget(chat());
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.widgetWithText(TextField, 'remind me to call the dentist'), findsOneWidget);

    // Emptying the box forgets the draft.
    await tester.enterText(find.byType(TextField).last, '');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(settings.raw('draft.chat') ?? '', isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
    await tester.runAsync(db.close);
  });

  testWidgets('recording a voice message redraws only the message bar, not the messages above it', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    VoiceService.debugOverrideAndroid = true;
    addTearDown(() => VoiceService.debugOverrideAndroid = null);
    const channel = MethodChannel('app.hub.personal/voice');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async => true);
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
    AiSetup.newClient = () => MockClient((r) async => json(openAiOk('**Three** things today.')));
    await pumpSeeded(
      tester,
      (s) {
        apiSetup(s);
        s.setRaw(voiceModeKey, 'device');
      },
      (db, settings) async {
        await openChat(tester);
        await tester.enterText(find.byType(TextField).last, 'what is on today');
        await tester.tap(find.byTooltip('Send').last);
        await settle(tester);
        final answer = find.byType(SelectableText).last;
        final before = tester.widget(answer);

        final gesture = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('voice-mic-hold')).last));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('0:00'), findsOneWidget);
        final recording = tester.widget(answer);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('0:03'), findsOneWidget, reason: 'the clock still runs');
        expect(identical(tester.widget(answer), recording), isTrue, reason: 'the answer was not built again');
        expect(before, isNotNull);

        await gesture.moveBy(const Offset(-120, 0)); // slide to cancel
        await tester.pump(const Duration(milliseconds: 200));
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 200));
      },
    );
  });

  test('the online check looks up the server the model is really on', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final settings = AppSettings(db);
    await settings.load();
    await settings.setRaw(AiSettings.model, 'openrouter');
    expect(AiSetup(settings).endpointHost, 'openrouter.ai');
    final llama = aiModels.firstWhere((m) => m.provider == AiProvider.llama).id;
    await settings.setRaw(AiSettings.model, llama);
    await settings.setRaw(AiSettings.llamaUrl, 'http://my-box.local:8080/v1');
    expect(AiSetup(settings).endpointHost, 'my-box.local');
  });
}

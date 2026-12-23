import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/mastra_agent.dart';
import 'package:hub/main.dart';

import 'ai_test.dart' show json;
import 'ai_tools_test.dart' show pumpSeeded, settle;

Future<void> _open(WidgetTester tester) async {
  navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AiChatPage(agent: true)));
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 400));
  }
}

Future<void> _ask(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField).last, text);
  await tester.tap(find.byTooltip('Send').last);
  await settle(tester);
}

void main() {
  late http.Client Function() old;
  setUp(() => old = MastraAgent.newClient);
  tearDown(() => MastraAgent.newClient = old);

  testWidgets('a question is still there after leaving before its answer', (tester) async {
    MastraAgent.newClient = () => MockClient((r) => Completer<http.Response>().future);
    await pumpSeeded(tester, (s) => s.setRaw(AiSettings.billing, 'mastra'), (db, settings) async {
      await tester.runAsync(() => settings.setSync(mode: 'client', url: 'laptop:8787', token: 'key'));
      await _open(tester);
      await _ask(tester, 'When is the exam week?');
      navigatorKey.currentState!.pop();
      await settle(tester, 30);
      await _open(tester);
      // In the chat, and as its title.
      expect(find.text('When is the exam week?'), findsWidgets);
      expect(find.text('No answer came for this one.'), findsOneWidget);
      // Past the time a question may take.
      await tester.pump(const Duration(minutes: 3));
    });
  });

  testWidgets('a card from an older agent is refused with the reason, and the model hears what happened', (
    tester,
  ) async {
    final sent = <Map<String, dynamic>>[];
    MastraAgent.newClient = () => MockClient((r) async {
      sent.add(jsonDecode(r.body) as Map<String, dynamic>);
      return json({
        'text': 'Here it is.',
        'actions': [
          {'type': 'edit_task', 'id': 1, 'title': 'Something else'},
          {'type': 'task', 'title': 'Call Alex'},
        ],
      });
    });
    await pumpSeeded(tester, (s) => s.setRaw(AiSettings.billing, 'mastra'), (db, settings) async {
      await tester.runAsync(() => settings.setSync(mode: 'client', url: 'laptop:8787', token: 'key'));
      await _open(tester);
      await _ask(tester, 'Change my task');
      expect(find.textContaining('needs an update'), findsOneWidget);
      expect(find.text('Call Alex'), findsOneWidget);
      await _ask(tester, 'And?');
      expect(sent.last['gids'], isTrue);
      expect((sent.last['messages'] as List)[1]['content'], contains('[Not tapped yet: '));
      await tester.pump(const Duration(seconds: 5));
    });
  });

  testWidgets('an answer that got too long says it stopped', (tester) async {
    final oldAi = AiSetup.newClient;
    final oldStore = AiSetup.store;
    addTearDown(() {
      AiSetup.newClient = oldAi;
      AiSetup.store = oldStore;
    });
    AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
    AiSetup.newClient = () => MockClient(
      (r) async => json({
        'choices': [
          {
            'message': {'content': 'The first half'},
            'finish_reason': 'length',
          },
        ],
        'usage': {'prompt_tokens': 1, 'completion_tokens': 1},
      }),
    );
    await pumpSeeded(
      tester,
      (s) {
        s.setRaw(AiSettings.billing, 'api');
        s.setRaw(AiSettings.model, 'openrouter');
        s.setRaw(AiSettings.openrouterModel, 'some/model');
      },
      (db, settings) async {
        await _open(tester);
        await _ask(tester, 'Tell me everything');
        expect(find.textContaining('got too long and stopped here', findRichText: true), findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
      },
    );
  });
}

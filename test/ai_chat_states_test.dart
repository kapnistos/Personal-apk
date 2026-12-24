import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/ai_widgets.dart';
import 'package:hub/apps/ai/chat_history_page.dart';
import 'package:hub/apps/ai/chat_memory.dart';
import 'package:hub/apps/connect/connections.dart';
import 'package:hub/apps/connect/mcp_client.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';

import 'ai_test.dart' show json, openAiOk;
import 'ai_tools_test.dart' show pumpSeeded, settle;

Map<String, Object?> _call(String name, Map<String, Object?> args) => {
  'choices': [
    {
      'message': {
        'role': 'assistant',
        'content': null,
        'tool_calls': [
          {
            'id': 'c1',
            'type': 'function',
            'function': {'name': name, 'arguments': jsonEncode(args)},
          },
        ],
      },
    },
  ],
};

void _api(AppSettings s) {
  s.setRaw(AiSettings.billing, 'api');
  s.setRaw(AiSettings.model, 'openrouter');
  s.setRaw(AiSettings.openrouterModel, 'some/model');
}

Future<void> _open(WidgetTester tester) async {
  navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AiChatPage()));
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
  setUpAll(() => AiClient.retryDelays = const [Duration.zero, Duration.zero]);

  late http.Client Function() oldClient, oldApps;
  late AiKeyStore oldStore;
  setUp(() {
    oldClient = AiSetup.newClient;
    oldApps = Connections.newClient;
    oldStore = AiSetup.store;
    AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
  });
  tearDown(() {
    AiSetup.newClient = oldClient;
    Connections.newClient = oldApps;
    AiSetup.store = oldStore;
  });

  void answer(Future<http.Response> Function(http.Request r) f) => AiSetup.newClient = () => MockClient(f);

  testWidgets('a card carried out after its chat was left is not offered again', (tester) async {
    final slow = Completer<void>();
    var sent = 0;
    Connections.newClient = () => MockClient((r) async {
      final j = jsonDecode(r.body.isEmpty ? '{}' : r.body) as Map;
      if (j['id'] == null) return http.Response('', 202);
      if (j['method'] == 'tools/call') {
        sent++;
        await slow.future;
      }
      return json({
        'jsonrpc': '2.0',
        'id': j['id'],
        'result': j['method'] == 'tools/call'
            ? {
                'content': [
                  {'type': 'text', 'text': 'Sent.'},
                ],
              }
            : {'protocolVersion': '2025-06-18', 'capabilities': {}},
      });
    });
    var round = 0;
    answer(
      (r) async => json(
        round++ == 0
            ? _call(McpForAgent.use, {'app': 'mailer', 'action': 'send', 'input': {}})
            : openAiOk('Here it is.'),
      ),
    );
    await pumpSeeded(tester, _api, (db, settings) async {
      await tester.runAsync(
        () => putConnection(
          settings,
          Connection(
            id: 'mailer',
            name: 'Mailer',
            url: 'https://mailer.example.com/mcp',
            tools: [
              ?McpTool.read({'name': 'send', 'description': 'Sends it', 'inputSchema': {}}),
            ],
          ),
        ),
      );
      await _open(tester);
      await _ask(tester, 'send it');
      await tester.tap(find.text('Do it'));
      await settle(tester, 20);
      expect(sent, 1);
      navigatorKey.currentState!.pop();
      await settle(tester, 30);
      slow.complete();
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(ChatMemory(settings).current(true)!.turns.last.done, {0: 'added'});
      await _open(tester);
      expect(find.text('Do it'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  testWidgets('a chat renamed while it is open keeps its new name, and a deleted one stays deleted', (tester) async {
    answer((r) async => json(openAiOk('Fine.')));
    await pumpSeeded(tester, _api, (db, settings) async {
      await _open(tester);
      await _ask(tester, 'first');
      final memory = ChatMemory(settings);
      final id = memory.currentId(true)!;
      await tester.runAsync(() => memory.rename(id, 'My plan'));
      await _ask(tester, 'second');
      expect(memory.titleOf(id), 'My plan');

      final slow = Completer<void>();
      answer((r) async {
        await slow.future;
        return json(openAiOk('Late.'));
      });
      await _ask(tester, 'third');
      await tester.runAsync(() => memory.delete(id));
      slow.complete();
      await settle(tester);
      expect(memory.has(id), isFalse);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  testWidgets('an empty answer says so and offers Try again; a stopped question can be asked again', (tester) async {
    answer((r) async => json(openAiOk('')));
    await pumpSeeded(tester, _api, (db, settings) async {
      await _open(tester);
      await _ask(tester, 'hello');
      expect(find.textContaining('came back empty'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);

      answer((r) => Completer<http.Response>().future);
      await tester.tap(find.text('Try again'));
      await settle(tester);
      await tester.tap(find.byTooltip('Stop'));
      await settle(tester);
      answer((r) async => json(openAiOk('There you are.')));
      await tester.tap(find.text('Ask again'));
      await settle(tester);
      expect(find.text('There you are.'), findsOneWidget);
      expect(find.text('Stopped.'), findsNothing);
      await tester.pump(const Duration(minutes: 3));
    });
  });

  testWidgets('a chat too long for the model is asked again with the question alone', (tester) async {
    final sizes = <int>[];
    answer((r) async {
      final said = (jsonDecode(r.body) as Map)['messages'] as List;
      sizes.add(said.where((m) => (m as Map)['role'] != 'system').length);
      if (said.length > 2) {
        return json({
          'error': {'message': "This model's maximum context length is 8192 tokens."},
        }, 400);
      }
      return json(openAiOk('Short.'));
    });
    await pumpSeeded(tester, _api, (db, settings) async {
      await _open(tester);
      await _ask(tester, 'one');
      await _ask(tester, 'two');
      expect(sizes, [1, 3, 1]);
      expect(find.text('Short.'), findsNWidgets(2));
      await tester.pump(const Duration(seconds: 5));
    });
  });

  testWidgets('an answer is kept as a note, with Undo', (tester) async {
    answer((r) async => json(openAiOk('**Bold** plan')));
    await pumpSeeded(tester, _api, (db, settings) async {
      await _open(tester);
      await _ask(tester, 'plan my trip');
      await tester.tap(find.byTooltip('Save as note'));
      await settle(tester);
      Future<List<Note>> mine() async =>
          (await tester.runAsync(() => db.select(db.notes).get()))!.where((n) => n.title == 'Plan my trip').toList();
      expect((await mine()).single.body, 'Bold plan');
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(await mine(), isEmpty);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  testWidgets('History finds what was said inside a chat', (tester) async {
    await pumpSeeded(tester, _api, (db, settings) async {
      final memory = ChatMemory(settings);
      await tester.runAsync(() async {
        for (var i = 0; i < 7; i++) {
          final at = DateTime(2026, 12, 1, i);
          await memory.save(
            Conversation(
              id: 'c$i',
              agent: true,
              created: at,
              updated: at,
              turns: [
                SavedTurn('user', 'Question $i'),
                if (i == 2) const SavedTurn('assistant', 'The café by the harbour opens at nine'),
                const SavedTurn('assistant', 'Bye'),
              ],
            ),
          );
        }
      });
      navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const ChatHistoryPage()));
      await settle(tester, 30);
      await tester.enterText(find.byType(TextField).last, 'CAFE by');
      await settle(tester, 10);
      expect(find.byType(ChatRow), findsOneWidget);
      expect(find.textContaining('café by the harbour'), findsOneWidget);
    });
  });

  test('a pinned chat is never dropped to make room', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final settings = AppSettings(db);
    await settings.load();
    final memory = ChatMemory(settings);
    for (var i = 0; i <= ChatMemory.maxConversations + 1; i++) {
      final at = DateTime(2026, 1, 1).add(Duration(minutes: i));
      await memory.save(
        Conversation(id: 'c$i', agent: true, created: at, updated: at, turns: [SavedTurn('user', 'Question $i')]),
      );
      if (i == 0) await memory.setPinned('c0', true);
    }
    expect(memory.open('c0')!.turns, hasLength(1));
    expect(memory.has('c1'), isFalse);
  });

  group('AiClient', () {
    Future<AiReply> ask(Object body, {AiProvider provider = AiProvider.openai, List<AiTool> tools = const []}) =>
        AiClient(MockClient((_) async => json(body)))
            .chat(provider: provider, apiKey: 'k', model: 'm', messages: const [AiMessage('user', 'hi')]);

    test('an error with a word for its code still says what is wrong', () async {
      await expectLater(
        ask({
          'error': {'code': 'invalid_request', 'message': 'bad thing'},
        }),
        throwsA(isA<AiException>().having((e) => e.message, 'message', 'OpenAI: bad thing')),
      );
    });

    test('cached tokens count as used', () async {
      final r = await ask({
        'content': [
          {'type': 'text', 'text': 'ok'},
        ],
        'usage': {
          'input_tokens': 10,
          'cache_read_input_tokens': 900,
          'cache_creation_input_tokens': 90,
          'output_tokens': 1,
        },
      }, provider: AiProvider.anthropic);
      expect(r.inputTokens, 1000);
    });

    test('a huge tool answer is cut before it is sent back', () async {
      var round = 0;
      late int sent;
      await AiClient(
        MockClient((r) async {
          if (round++ == 0) return json(_call('t', {}));
          sent = r.body.length;
          return json(openAiOk('ok'));
        }),
      ).chat(
        provider: AiProvider.openai,
        apiKey: 'k',
        model: 'm',
        messages: const [AiMessage('user', 'hi')],
        tools: const [AiTool('t', 'd')],
        runTool: (_, _) async => 'x' * 500000,
      );
      expect(sent, lessThan(AiClient.maxToolAnswer + 5000));
    });
  });

  test('an answer kept as a note loses its marks and nothing else', () {
    expect(noteText('## Plan\n**Mon**: gym\n- `run` 5*3\n```\ncode\n```'), 'Plan\nMon: gym\n- run 5*3\ncode');
  });
}

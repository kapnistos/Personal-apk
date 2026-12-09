import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/ai_blocks.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/chat_memory.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/apps/ai/mastra_agent.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';

http.Response json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  late AppDatabase db;
  late AppSettings settings;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    settings = AppSettings(db);
    await settings.load();
    await settings.setSync(mode: 'client', url: 'laptop:8787', token: 'key');
  });

  tearDown(() => db.close());

  group('Ember agent on your computer', () {
    test('goes through the laptop and comes back with cards', () async {
      late http.Request sent;
      final answer = await MastraAgent.ask(
        settings,
        const [AiMessage('user', 'what is on this week?')],
        agent: true,
        client: MockClient((r) async {
          sent = r;
          return json({
            'text': 'Three things this week.',
            'actions': [
              {'type': 'task', 'title': 'Call the landlord', 'due': '2026-11-20'},
              {'type': 'nonsense'},
            ],
            'tools': ['get-calendar', 'propose-task'],
            'model': 'openrouter/anthropic/claude-haiku-4.5',
            'input_tokens': 1200,
            'output_tokens': 80,
          });
        }),
      );
      expect(sent.url.toString(), 'http://laptop:8787/agent');
      expect(sent.headers['authorization'], 'Bearer key');
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body['mode'], 'agent');
      expect(body['messages'], [
        {'role': 'user', 'content': 'what is on this week?'},
      ]);
      expect(answer.reply.text, 'Three things this week.');
      expect(answer.reply.inputTokens, 1200);
      expect(answer.reply.outputTokens, 80);
      expect(answer.reply.toolsUsed, ['get-calendar', 'propose-task']);
      expect(answer.actions, hasLength(1));
      expect(answer.actions.single, isA<AgentAction>().having((a) => a.type, 'type', 'task'));
    });

    test('brings the laid-out blocks back, and drops empty ones', () async {
      final answer = await MastraAgent.ask(
        settings,
        const [AiMessage('user', 'what is on this week?')],
        agent: true,
        client: MockClient((r) async {
          return json({
            'text': 'This week:',
            'ui': [
              {
                'kind': 'agenda',
                'title': 'This week',
                'days': [
                  {
                    'date': 'Wed 9 Dec',
                    'items': [
                      {'time': '08:45', 'title': 'Lecture', 'place': 'Auditorium 4'},
                    ],
                  },
                ],
              },
              {'kind': 'rows', 'title': 'Nothing in it', 'rows': []},
            ],
          });
        }),
      );
      expect(answer.blocks, hasLength(1));
      expect(answer.blocks.single.kind, 'agenda');
      expect(answer.blocks.single.days.single.items.single.title, 'Lecture');
    });

    test('a laid-out answer survives being saved and opened again', () async {
      final block = AgentBlock(
        'rows',
        'Eating out',
        rows: const [AgentRow('December', '€45.40')],
      );
      final turn = SavedTurn('assistant', 'Here:', blocks: [block.toJson()]);
      final back = SavedTurn.fromJson(jsonDecode(jsonEncode(turn.toJson())));
      expect(back, isNotNull);
      expect(AgentBlock.fromJson(back!.blocks.single)?.rows.single.value, '€45.40');
    });

    test('chat asks for chat mode', () async {
      late http.Request sent;
      await MastraAgent.ask(
        settings,
        const [AiMessage('user', 'hi')],
        agent: false,
        client: MockClient((r) async {
          sent = r;
          return json({'text': 'Hello.'});
        }),
      );
      expect((jsonDecode(sent.body) as Map)['mode'], 'chat');
    });

    test('setup is needed before anything is sent', () async {
      await settings.setSync(mode: 'off');
      expect(MastraAgent.ready(settings), isFalse);
      expect(
        () => MastraAgent.ask(settings, const [AiMessage('user', 'hi')], agent: true),
        throwsA(isA<MastraException>().having((e) => e.kind, 'kind', MastraFailure.notSetup)),
      );
    });

    test('a computer that is off says so', () async {
      final e = await MastraAgent.ask(
        settings,
        const [AiMessage('user', 'hi')],
        agent: true,
        client: MockClient((_) => throw http.ClientException('refused')),
      ).then<Object?>((a) => a, onError: (Object e) => e);
      expect(e, isA<MastraException>().having((x) => x.kind, 'kind', MastraFailure.unreachable));
    });

    test('the agent not running is its own message', () async {
      final e = await MastraAgent.ask(
        settings,
        const [AiMessage('user', 'hi')],
        agent: true,
        client: MockClient((_) async => json({'error': 'not running'}, 404)),
      ).then<Object?>((a) => a, onError: (Object e) => e);
      expect(e, isA<MastraException>().having((x) => x.kind, 'kind', MastraFailure.notSetup));
    });

    test('the chip says which agent answers', () async {
      await settings.setRaw(AiSettings.billing, AiSettings.mastra);
      final ai = AiSetup(settings);
      expect(ai.useMastra, isTrue);
      expect(ai.inApp, isTrue);
      expect(ai.billing, AiSettings.mastra);
      expect(ai.label, 'Ember agent · Mastra');
      expect(await ai.apiReady(), isTrue);
    });
  });
}

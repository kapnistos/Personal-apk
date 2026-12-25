import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/ai_stream.dart';
import 'package:hub/apps/ai/chat_memory.dart';
import 'package:hub/apps/ai/claude_code.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_service.dart';
import 'package:hub/main.dart';

import 'ai_test.dart' show json, openAiOk;
import 'ai_tools_test.dart' show pumpSeeded, settle;

/// Recorded shapes from the providers' documentation, never a real call.
String anthropicEvents(List<Object> events) =>
    events.map((e) => 'event: ${(e as Map)['type']}\ndata: ${jsonEncode(e)}\n\n').join();

List<Map<String, Object?>> anthropicText(String text, {int index = 0}) => [
  {
    'type': 'content_block_start',
    'index': index,
    'content_block': {'type': 'text', 'text': ''},
  },
  for (final w in text.split(RegExp('(?<= )')))
    {
      'type': 'content_block_delta',
      'index': index,
      'delta': {'type': 'text_delta', 'text': w},
    },
  {'type': 'content_block_stop', 'index': index},
];

const anthropicStart = {
  'type': 'message_start',
  'message': {
    'model': 'claude-haiku-5-5',
    'content': <Object>[],
    'usage': {'input_tokens': 25, 'output_tokens': 1},
  },
};
Map<String, Object?> anthropicEnd(String why, [int out = 15]) => {
  'type': 'message_delta',
  'delta': {'stop_reason': why, 'stop_sequence': null},
  'usage': {'output_tokens': out},
};
const anthropicStop = {'type': 'message_stop'};

String chunk(Map<String, Object?> delta, {String? finish}) =>
    'data: ${jsonEncode({
      'model': 'some/model',
      'choices': [
        {'index': 0, 'delta': delta, 'finish_reason': finish},
      ],
    })}\n\n';
const openAiEnd =
    'data: {"model":"some/model","choices":[],"usage":{"prompt_tokens":20,"completion_tokens":7}}\n\ndata: [DONE]\n\n';

http.StreamedResponse sse(Stream<List<int>> body) =>
    http.StreamedResponse(body, 200, headers: {'content-type': 'text/event-stream; charset=utf-8'});

/// [s] in small pieces that cut through lines and letters.
Stream<List<int>> pieces(String s, [int size = 7]) async* {
  final b = utf8.encode(s);
  for (var i = 0; i < b.length; i += size) {
    yield b.sublist(i, i + size > b.length ? b.length : i + size);
  }
}

void main() {
  setUpAll(() => AiClient.retryDelays = const [Duration.zero, Duration.zero]);

  Future<(AiReply, List<String>)> ask(
    AiProvider provider,
    List<Object> answers, {
    List<Map>? bodies,
    AiToolRunner? runTool,
    String model = 'm',
    Duration timeout = const Duration(seconds: 5),
    List<String>? heard,
  }) async {
    final seen = heard ?? <String>[];
    var i = 0;
    final client = MockClient.streaming((r, body) async {
      bodies?.add(jsonDecode(await body.bytesToString()) as Map);
      final a = answers[i++];
      if (a is http.StreamedResponse) return a;
      if (a is http.Response) {
        return http.StreamedResponse(Stream.value(a.bodyBytes), a.statusCode, headers: a.headers);
      }
      return sse(pieces(a as String));
    });
    final r = await AiClient(client, timeout: timeout).chat(
      provider: provider,
      apiKey: 'k',
      model: model,
      messages: const [AiMessage('user', 'hi')],
      tools: runTool == null ? const [] : const [AiTool('get_calendar', 'Events')],
      runTool: runTool,
      onText: seen.add,
    );
    return (r, seen);
  }

  group('streams', () {
    test('Anthropic: words as they come, tokens and a cut-off answer', () async {
      final bodies = <Map>[];
      final (r, seen) = await ask(AiProvider.anthropic, [
        anthropicEvents([
          anthropicStart,
          {'type': 'ping'},
          ...anthropicText('Café opens at nine '),
          {'type': 'something_new', 'x': 1},
          anthropicEnd('max_tokens'),
          anthropicStop,
        ]),
      ], bodies: bodies);
      expect(bodies.single['stream'], isTrue);
      expect(seen.first, 'Café ');
      expect(seen.last, 'Café opens at nine ');
      expect(seen, hasLength(4));
      expect((r.text, r.inputTokens, r.outputTokens, r.cutOff), ('Café opens at nine', 25, 15, true));
    });

    test('Anthropic: a tool call with its thinking goes back whole, and the arguments are joined', () async {
      final bodies = <Map>[], args = <Map>[];
      final (r, seen) = await ask(
        AiProvider.anthropic,
        [
          anthropicEvents([
            anthropicStart,
            {
              'type': 'content_block_start',
              'index': 0,
              'content_block': {'type': 'thinking', 'thinking': '', 'signature': ''},
            },
            {
              'type': 'content_block_delta',
              'index': 0,
              'delta': {'type': 'thinking_delta', 'thinking': 'Look first.'},
            },
            {
              'type': 'content_block_delta',
              'index': 0,
              'delta': {'type': 'signature_delta', 'signature': 'Eq'},
            },
            {'type': 'content_block_stop', 'index': 0},
            ...anthropicText('Let me look.', index: 1),
            {
              'type': 'content_block_start',
              'index': 2,
              'content_block': {'type': 'tool_use', 'id': 'tu1', 'name': 'get_calendar', 'input': <String, Object>{}},
            },
            for (final part in ['', '{"from":', ' "2026-11', '-01"}'])
              {
                'type': 'content_block_delta',
                'index': 2,
                'delta': {'type': 'input_json_delta', 'partial_json': part},
              },
            {'type': 'content_block_stop', 'index': 2},
            anthropicEnd('tool_use', 9),
            anthropicStop,
          ]),
          anthropicEvents([anthropicStart, ...anthropicText('Open day.'), anthropicEnd('end_turn'), anthropicStop]),
        ],
        bodies: bodies,
        runTool: (name, a) async {
          args.add(a);
          return '[]';
        },
      );
      expect(args.single, {'from': '2026-11-01'});
      expect((r.text, r.toolsUsed.single, r.inputTokens, r.outputTokens), ('Open day.', 'get_calendar', 50, 24));
      final back = (bodies.last['messages'] as List)[1]['content'] as List;
      expect(back[0], {'type': 'thinking', 'thinking': 'Look first.', 'signature': 'Eq'});
      expect(back[2], {
        'type': 'tool_use',
        'id': 'tu1',
        'name': 'get_calendar',
        'input': {'from': '2026-11-01'},
      });
      // What it said on the way is cleared before the answer starts.
      expect(seen, containsAllInOrder(['Let me look.', '', 'Open ', 'Open day.']));
    });

    test('OpenAI shape: two tool calls in pieces, then words, tokens and the limit', () async {
      final bodies = <Map>[], calls = <String>[];
      final (r, _) = await ask(
        AiProvider.openai,
        [
          chunk({'role': 'assistant', 'content': null}) +
              chunk({
                'tool_calls': [
                  {
                    'index': 0,
                    'id': 'a',
                    'type': 'function',
                    'function': {'name': 'get_calendar', 'arguments': ''},
                  },
                ],
              }) +
              chunk({
                'tool_calls': [
                  {
                    'index': 0,
                    'function': {'arguments': '{"q":'},
                  },
                ],
              }) +
              chunk({
                'tool_calls': [
                  {
                    'index': 0,
                    'function': {'arguments': '1}'},
                  },
                ],
              }) +
              // A server that numbers every call 0.
              chunk({
                'tool_calls': [
                  {
                    'index': 0,
                    'id': 'b',
                    'function': {'name': 'get_calendar', 'arguments': '{"q":2}'},
                  },
                ],
              }) +
              chunk({}, finish: 'tool_calls') +
              openAiEnd,
          ': OPENROUTER PROCESSING\n\n${chunk({'content': 'Two '})}${chunk({'content': 'things'}, finish: 'length')}$openAiEnd',
        ],
        bodies: bodies,
        runTool: (name, a) async {
          calls.add('$name $a');
          return 'ok';
        },
      );
      expect(calls, ['get_calendar {q: 1}', 'get_calendar {q: 2}']);
      expect(bodies.first['stream_options'], {'include_usage': true});
      final sent = bodies.last['messages'] as List;
      expect((sent[1]['tool_calls'] as List).map((c) => c['id']), ['a', 'b']);
      expect(sent.last['tool_call_id'], 'b');
      expect((r.text, r.inputTokens, r.outputTokens, r.cutOff), ('Two things', 40, 14, true));
    });

    test('a stream that breaks keeps the words and says so; without words it counts as no connection', () async {
      Stream<List<int>> broken(String s) async* {
        yield* pieces(s);
        throw const SocketException('gone');
      }

      final half = anthropicEvents([anthropicStart, ...anthropicText('First half ')]);
      for (final body in [broken(half), pieces(half)]) {
        await expectLater(
          ask(AiProvider.anthropic, [sse(body)]),
          throwsA(
            isA<AiInterrupted>().having((e) => e.message, 'message', AiInterrupted.dropped).having(
              (e) => (e.soFar.text, e.soFar.inputTokens),
              'so far',
              ('First half', 25),
            ),
          ),
        );
      }
      await expectLater(
        ask(AiProvider.openai, [sse(broken('')), sse(broken(''))]),
        throwsA(isA<AiException>().having((e) => e.message, 'message', AiClient.noConnection)),
      );
      final quiet = StreamController<List<int>>()..add(utf8.encode(chunk({'content': 'Hm'})));
      await expectLater(
        ask(AiProvider.openai, [sse(quiet.stream)], timeout: const Duration(milliseconds: 60)),
        throwsA(isA<AiInterrupted>().having((e) => e.message, 'message', contains('went quiet'))),
      );
    });

    test('an error inside the stream: asked again before any words, told plainly after', () async {
      const busy = {
        'type': 'error',
        'error': {'type': 'overloaded_error', 'message': 'Overloaded'},
      };
      final ok = anthropicEvents([anthropicStart, ...anthropicText('Fine'), anthropicEnd('end_turn'), anthropicStop]);
      final (r, _) = await ask(AiProvider.anthropic, [
        anthropicEvents([anthropicStart, busy]),
        ok,
      ]);
      expect(r.text, 'Fine');
      await expectLater(
        ask(AiProvider.anthropic, [
          anthropicEvents([anthropicStart, ...anthropicText('Half'), busy]),
        ]),
        throwsA(isA<AiInterrupted>().having((e) => e.message, 'message', contains('busy or down'))),
      );
      await expectLater(
        ask(AiProvider.openrouter, ['data: {"error":{"code":402,"message":"no credit"},"choices":[]}\n\n']),
        throwsA(isA<AiException>().having((e) => e.status, 'status', 402)),
      );
    });

    test('a model that may not stream, or a server that answers whole, still answers', () async {
      final bodies = <Map>[];
      final (r, _) = await ask(
        AiProvider.openai,
        [
          json({
            'error': {'message': 'Your organization must be verified to stream this model.'},
          }, 400),
          json(openAiOk('Whole')),
        ],
        bodies: bodies,
        model: 'gpt-shy',
      );
      expect(r.text, 'Whole');
      expect([for (final b in bodies) b['stream']], [true, null]);
      // Remembered, so the next question does not try again.
      final (r2, _) = await ask(AiProvider.openai, [json(openAiOk('Again'))], bodies: bodies, model: 'gpt-shy');
      expect((r2.text, bodies.last['stream']), ('Again', null));
      final (r3, _) = await ask(AiProvider.openai, [json(openAiOk('Whole too'))]);
      expect(r3.text, 'Whole too');
    });
  });

  group('words so far', () {
    test('no JSON, half drawings or stray stars', () {
      expect(wordsSoFar('You spent **€41'), 'You spent **€41**');
      expect(wordsSoFar('You spent **'), 'You spent');
      expect(wordsSoFar('Here.\n\n```ui\n{"kind":"cha'), 'Here.');
      expect(wordsSoFar('Here.\n``'), 'Here.');
      expect(wordsSoFar('{"rep'), '');
      expect(wordsSoFar(r'{"reply": "One\nTwo \"x'), 'One\nTwo "x');
      expect(wordsSoFar(r'{"reply": "caf\u00'), 'caf');
      expect(wordsSoFar('{"reply": "Done", "actions": [{"type"'), 'Done');
      expect(wordsSoFar('Sure: {"reply": "Done", "act'), 'Done');
      expect(wordsSoFar('```json\n{"reply":"Hi'), 'Hi');
      expect(wordsSoFar('{"actions": [], '), '');
      expect(wordsSoFar('Ok\n[Drawn: a ch'), 'Ok');
    });
  });

  group('Claude Code', () {
    String event(Map e) => jsonEncode({'type': 'stream_event', 'event': e, 'parent_tool_use_id': null});
    final result = jsonEncode({
      'type': 'result',
      'subtype': 'success',
      'is_error': false,
      'result': 'Hello there',
      'usage': {'input_tokens': 3, 'output_tokens': 2},
    });
    final lines = [
      jsonEncode({'type': 'system', 'subtype': 'init', 'apiKeySource': 'oauth'}),
      event(anthropicStart),
      for (final e in anthropicText('Hello there')) event(e),
      result,
    ];

    ClaudeCodeRunner runner({List<String>? out, List<List<String>>? asked, bool old = false, int code = 0}) =>
        ClaudeCodeRunner(
          locate: () async => '/fake/claude',
          run: (e, a, {required stdin, required workingDirectory, required environment, required timeout}) async {
            asked?.add(a);
            return ProcessResult(1, 0, result, '');
          },
          lines:
              (
                e,
                a, {
                required stdin,
                required workingDirectory,
                required environment,
                required timeout,
                required onLine,
              }) async {
                asked?.add(a);
                if (old) return ProcessResult(1, 1, '', "error: unknown option '--include-partial-messages'");
                (out ?? lines).forEach(onLine);
                return ProcessResult(1, code, (out ?? lines).join('\n'), '');
              },
        );

    test('streams with the documented flags; a build or test still gets one JSON answer', () async {
      final asked = <List<String>>[], seen = <String>[];
      final r = await runner(asked: asked).ask(const [AiMessage('user', 'hi')], onText: seen.add);
      expect((r.text, r.inputTokens), ('Hello there', 3));
      expect(seen, ['Hello ', 'Hello there']);
      expect(asked.single, containsAllInOrder(['stream-json', '--verbose', '--include-partial-messages']));
      expect(asked.single[asked.single.indexOf('--tools') + 1], '');
      await runner(asked: asked).ask(const [AiMessage('user', 'hi')]);
      expect(asked.last, isNot(contains('stream-json')));
    });

    test('an older Claude Code is asked for the whole answer', () async {
      final asked = <List<String>>[];
      final r = await runner(asked: asked, old: true).ask(const [AiMessage('user', 'hi')], onText: (_) {});
      expect(r.text, 'Hello there');
      expect(asked, hasLength(2));
    });

    test('ending without a result is not mistaken for being signed out', () async {
      await expectLater(
        runner(out: lines.sublist(0, 4), code: 1).ask(const [AiMessage('user', 'hi')], onText: (_) {}),
        throwsA(isA<ClaudeCodeException>().having((e) => e.kind, 'kind', ClaudeCodeFailure.other)),
      );
    });

    test('through the laptop: words line by line, errors with their kind, an older laptop whole', () async {
      HttpOverrides.global = null;
      final old = ClaudePlan.local;
      addTearDown(() => ClaudePlan.local = old);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) => SyncService.instance.handle(req, SyncEngine(db), 'secret'));
      final client = http.Client();
      addTearDown(client.close);
      Future<AiReply> remote(AiTextSoFar onText, [http.Client? c]) => ClaudePlan.askRemote(
        'http://127.0.0.1:${server.port}',
        'secret',
        const [AiMessage('user', 'hi')],
        client: c ?? client,
        onText: onText,
      );

      ClaudePlan.local = runner();
      final seen = <String>[];
      final r = await remote(seen.add);
      expect((r.text, r.outputTokens, seen.last), ('Hello there', 2, 'Hello there'));

      ClaudePlan.local = runner(
        out: [
          jsonEncode({'type': 'result', 'is_error': true, 'result': "You've hit your limit"}),
        ],
        code: 1,
      );
      await expectLater(
        remote((_) {}),
        throwsA(isA<ClaudeCodeException>().having((e) => e.kind, 'kind', ClaudeCodeFailure.limit)),
      );

      final whole = await remote((_) {}, MockClient((r) async => json({'text': 'Old laptop'})));
      expect(whole.text, 'Old laptop');
      await expectLater(
        remote(
          (_) {},
          MockClient.streaming(
            (r, b) async => http.StreamedResponse(
              Stream.value(utf8.encode('\n{"more":"Half of"}\n')),
              200,
              headers: {'content-type': 'application/x-ndjson'},
            ),
          ),
        ),
        throwsA(isA<AiInterrupted>()),
      );
    });
  });

  group('the chat', () {
    late http.Client Function() oldClient;
    late AiKeyStore oldStore;
    late StreamController<List<int>> body;
    setUp(() {
      oldClient = AiSetup.newClient;
      oldStore = AiSetup.store;
      AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
      body = StreamController<List<int>>();
    });
    tearDown(() {
      AiSetup.newClient = oldClient;
      AiSetup.store = oldStore;
    });

    void say(String text, {String? finish}) => body.add(utf8.encode(chunk({'content': text}, finish: finish)));

    Future<void> chat(WidgetTester tester, Future<void> Function(AppSettings s) then) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(tester.view.reset);
      var calls = 0;
      AiSetup.newClient = () => MockClient.streaming((r, b) async {
        if (calls++ == 0) return sse(body.stream);
        return sse(pieces(chunk({'content': 'Second try.'}, finish: 'stop') + openAiEnd));
      });
      await pumpSeeded(
        tester,
        (s) {
          s.setRaw(AiSettings.billing, 'api');
          s.setRaw(AiSettings.model, 'openrouter');
          s.setRaw(AiSettings.openrouterModel, 'anthropic/claude-haiku-4.5');
        },
        (db, s) async {
          navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AiChatPage()));
          for (var i = 0; i < 3; i++) {
            await tester.pump(const Duration(milliseconds: 400));
          }
          await tester.enterText(find.byType(TextField).last, 'what is on');
          await tester.tap(find.byTooltip('Send').last);
          await settle(tester);
          expect(find.text('Thinking…'), findsOneWidget);
          await then(s);
          await tester.pump(const Duration(seconds: 5));
        },
      );
    }

    testWidgets('words show while the answer is written, and only they redraw', (tester) async {
      await chat(tester, (s) async {
        say('Exam week ');
        await settle(tester, 3);
        expect(find.text('Exam week'), findsOneWidget);
        expect(find.text('Thinking…'), findsNothing);
        final question = tester.widget(find.text('what is on'));
        final built = <String>[];
        debugOnRebuildDirtyWidget = (e, _) => built.add('${e.widget.runtimeType}');
        say('starts on **Mon');
        await settle(tester, 3);
        debugOnRebuildDirtyWidget = null;
        expect(find.text('Exam week starts on Mon'), findsOneWidget);
        expect(built, isNot(contains('AiChatPage')));
        expect(built, isNot(contains('_Bubble')));
        expect(identical(tester.widget(find.text('what is on')), question), isTrue);
        say('day**.', finish: 'stop');
        body.add(utf8.encode(openAiEnd));
        await settle(tester);
        expect(find.text('Exam week starts on Monday.'), findsOneWidget);
        expect(find.byTooltip('Copy'), findsOneWidget);
      });
    });

    testWidgets('Stop keeps the words so far, and what comes later is dropped', (tester) async {
      await chat(tester, (s) async {
        say('Exam week starts');
        await settle(tester, 3);
        await tester.tap(find.byTooltip('Stop'));
        await settle(tester, 5);
        expect(find.text('Exam week starts'), findsOneWidget);
        expect(find.text('Stopped.'), findsOneWidget);
        say(' on Monday', finish: 'stop');
        body.add(utf8.encode(openAiEnd));
        await settle(tester, 5);
        expect(find.text('Exam week starts'), findsOneWidget);
        final m = ChatMemory(s);
        expect((m.current(true) ?? m.current(false))!.turns.map((t) => t.text), [
          'what is on',
          'Exam week starts',
          'Stopped.',
        ]);
      });
    });

    testWidgets('a broken stream keeps the text, says why, and Try again asks once more', (tester) async {
      await chat(tester, (s) async {
        say('Exam week starts');
        await settle(tester, 3);
        body.addError(const SocketException('gone'));
        await settle(tester);
        expect(find.text('Exam week starts'), findsOneWidget);
        expect(find.text(AiInterrupted.dropped), findsOneWidget);
        await tester.tap(find.text('Try again'));
        await settle(tester);
        expect(find.text('Second try.'), findsOneWidget);
        expect(find.text('Exam week starts'), findsNothing);
        expect(find.text(AiInterrupted.dropped), findsNothing);
        expect(find.text('what is on'), findsOneWidget);
      });
    });
  });
}

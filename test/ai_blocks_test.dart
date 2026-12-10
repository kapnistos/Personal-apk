// The drawn parts of an answer: reading what a model sends, drawing it, and what a tap on it does.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/ai_block_view.dart';
import 'package:hub/apps/ai/ai_blocks.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/chat_memory.dart';
import 'package:hub/apps/ai/claude_code.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/main.dart';

import '../screenshots/screenshots_test.dart' show loadFonts;
import 'ai_test.dart' show json, openAiOk;
import 'ai_tools_test.dart' show pumpSeeded, settle;

/// One of every kind, as a model would send it. [open] and [done] are task ids.
List<AgentBlock> samples([int open = 1, int done = 2]) => [
  for (final j in [
    {
      'kind': 'figures',
      'title': 'December so far',
      'rows': [
        {'label': 'Spent', 'value': '€412', 'change': '-8%', 'good': true},
        {'label': 'Still to come', 'value': '€96.50', 'change': '+€12', 'good': false},
        {'label': 'Per day', 'value': '€41'},
      ],
    },
    {
      'kind': 'chart',
      'type': 'bar',
      'title': 'Spent per month',
      'unit': 'EUR',
      'labels': ['Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'],
      'series': [
        {
          'name': 'Spent',
          'values': [980, 1240, 1105.5, 890, 1320, 412],
        },
      ],
    },
    {
      'kind': 'chart',
      'type': 'bar',
      'title': 'Where it went',
      'unit': 'EUR',
      'labels': ['Groceries', 'Eating out', 'Transport', 'Entertainment'],
      'series': [
        {
          'values': [180, 96, 74.5, 31],
        },
      ],
    },
    {
      'kind': 'chart',
      'type': 'line',
      'title': 'In and out',
      'unit': 'EUR',
      'labels': ['Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'],
      'series': [
        {
          'name': 'Income',
          'values': [2100, 2100, 2350, 2100, 2100, 2600],
        },
        {
          'name': 'Spent',
          'values': [980, 1240, null, 890, 1320, 1412],
        },
      ],
    },
    {
      'kind': 'chart',
      'type': 'line',
      'title': 'Squat',
      'unit': 'kg',
      'labels': ['1 Nov', '8 Nov', '15 Nov', '22 Nov', '29 Nov', '6 Dec'],
      'series': [
        {
          'values': [60, 62.5, 62.5, 67.5, 70, 72.5],
        },
      ],
    },
    {
      'kind': 'chart',
      'type': 'donut',
      'title': 'By category',
      'unit': 'EUR',
      'labels': ['Groceries', 'Eating out', 'Transport', 'Shopping', 'Health', 'Gifts', 'Cinema'],
      'series': [
        {
          'values': [180, 96, 74.5, 31, 22, 12, 9],
        },
      ],
    },
    {
      'kind': 'progress',
      'title': 'Budgets',
      'unit': 'EUR',
      'limit': true,
      'rows': [
        {'label': 'Groceries', 'value': 180, 'target': 250},
        {'label': 'Eating out', 'value': 96, 'target': 80},
      ],
    },
    {
      'kind': 'table',
      'title': 'Supermarkets',
      'columns': ['Shop', 'Visits', 'Average', 'Total', 'Last time'],
      'rows': [
        ['Lidl', '6', '€18.20', '€109.20', 'Mon 7 Dec'],
        ['Albert Heijn', '4', '€12.75', '€51.00', 'Wed 9 Dec'],
        ['Jumbo', 1, '€19.80', '€19.80', 'Tue 1 Dec'],
      ],
    },
    {
      'kind': 'agenda',
      'title': 'The next days',
      'days': [
        {
          'date': '2026-12-11',
          'items': [
            {'time': '09:00-10:30', 'title': 'Statistics lecture', 'place': 'Auditorium 4', 'ref': 'event:1'},
            {'time': '18:00', 'title': 'Gym'},
          ],
        },
        {
          'date': 'Saturday',
          'items': [
            {'title': 'Open day'},
          ],
        },
      ],
    },
    {
      'kind': 'rows',
      'title': 'Subscriptions',
      'rows': [
        {'label': 'Netflix', 'value': '€13.99', 'hint': 'on the 5th'},
        {'label': 'Gym notes', 'value': 'Open', 'ref': 'note:1'},
      ],
    },
    {
      'kind': 'checklist',
      'title': 'Due today',
      'items': [
        {'title': 'Call the landlord', 'detail': 'About the boiler', 'ref': 'task:$open'},
        {'title': 'Hand in the report', 'ref': 'task:$done'},
        {'title': 'Passport'},
      ],
    },
    {
      'kind': 'steps',
      'title': 'Pancakes',
      'items': [
        {'title': 'Mix 250 g flour, 2 eggs and half a litre of milk', 'detail': 'Let it rest for ten minutes'},
        {'title': 'Melt butter in the pan'},
        {'title': 'Bake each side for a minute'},
      ],
    },
    {
      'kind': 'steps',
      'title': 'To Utrecht',
      'items': [
        {'time': '09:12', 'title': 'Bus 401 from Strijp-S', 'done': true},
        {'time': '09:32', 'title': 'Intercity to Utrecht', 'place': 'Platform 3'},
        {'time': '10:22', 'title': 'Arrive'},
      ],
    },
    {
      'kind': 'compare',
      'title': 'Train or bus',
      'options': [
        {
          'name': 'Train',
          'value': '€24',
          'points': ['+ 50 minutes', '+ every 15 minutes', '- dearer'],
        },
        {
          'name': 'Bus',
          'value': '€9',
          'points': ['+ cheap', '- two hours', 'Leaves from the station'],
        },
      ],
    },
    {
      'kind': 'choices',
      'title': 'Which day suits you?',
      'options': ['Friday', 'Saturday', 'Sunday morning, before the open day'],
    },
    {
      'kind': 'form',
      'title': 'Your run',
      'fields': [
        {'label': 'Distance in km', 'type': 'number', 'value': '5'},
        {'label': 'When', 'type': 'date', 'value': '2026-12-12'},
        {
          'label': 'Shoes',
          'type': 'pick',
          'options': ['Old', 'New'],
        },
        {'label': 'With a warm-up', 'type': 'toggle', 'value': true},
      ],
    },
  ])
    AgentBlock.fromJson(j)!,
];

String fenced(Object json) => '```ui\n${jsonEncode(json)}\n```';

void main() {
  setUpAll(loadFonts);

  group('reading', () {
    test('every kind survives being saved and opened again', () {
      final all = samples();
      expect({for (final b in all) b.kind}, agentBlockKinds);
      for (final b in all) {
        final turn = SavedTurn('assistant', 'Here:', blocks: [b.toJson()]);
        final back = SavedTurn.fromJson(jsonDecode(jsonEncode(turn.toJson())))!;
        expect(AgentBlock.fromJson(back.blocks.single)?.toJson(), b.toJson(), reason: b.kind);
        expect(b.asText(), isNot(contains('null')), reason: b.kind);
      }
    });

    test('junk never throws: the bad part goes, the rest stays', () {
      final junk = <Object?>[
        null,
        'x',
        3,
        [],
        {},
        {'a': 1},
        [null, 'x', {}],
        -1.5,
        true,
        {'values': 'x'},
        [
          [null],
        ],
        double.infinity,
      ];
      const keys = [
        ...['title', 'rows', 'items', 'days', 'labels', 'series', 'columns', 'options', 'fields', 'unit', 'type'],
        ...['limit', 'values'],
      ];
      for (final kind in [...agentBlockKinds, 'rocket']) {
        for (final a in junk) {
          for (final k in keys) {
            AgentBlock.fromJson({'kind': kind, k: a});
            AgentBlock.fromJson({'kind': kind, for (final x in keys) x: a});
            AgentBlock.fromJson({
              'kind': kind,
              for (final x in keys) x: [for (var i = 0; i < 2; i++) a],
              k: [
                {'label': a, 'value': a, 'title': a, 'date': a, 'items': a, 'name': a, 'values': a, 'ref': a},
              ],
            });
          }
        }
      }
      expect(AgentBlock.fromJson({'kind': 'rocket', 'title': 'x', 'rows': []}), isNull);
      final b = AgentBlock.fromJson({
        'kind': 'rows',
        'rows': [
          {'label': 'Rent', 'value': 700},
          {'label': 'No value'},
          'junk',
          {'label': 'x' * 900, 'value': '1', 'ref': 'https://example.com'},
        ],
      })!;
      expect(b.rows.map((r) => r.value), ['700', '1']);
      expect(b.rows.last.label.length, 120);
      expect(b.rows.last.ref, isNull);
      expect(
        AgentBlock.fromJson({'kind': 'checklist', 'items': List.filled(500, 'a')})!.items.length,
        lessThanOrEqualTo(40),
      );
    });

    test('charts: numbers from text, uneven series, small parts folded', () {
      final c = AgentBlock.fromJson({
        'kind': 'chart',
        'labels': ['a', 'b'],
        'series': [
          {
            'values': ['€1.234,50', '12', 3],
          },
          {
            'values': ['x', null],
          },
        ],
      })!.chart!;
      expect(c.type, 'bar');
      expect(c.labels, ['a', 'b', '']);
      expect(c.series.single.values, [1234.5, 12, 3]);
      final ring = samples().firstWhere((b) => b.chart?.type == 'donut').chart!;
      expect(ring.labels, ['Groceries', 'Eating out', 'Transport', 'Shopping', 'Health', 'Other']);
      expect(ring.series.single.values.last, 21);
      expect(
        AgentBlock.fromJson({
          'kind': 'chart',
          'series': [
            {
              'values': ['••••'],
            },
          ],
        }),
        isNull,
      );
    });

    test('a block arriving in pieces never shows its JSON', () {
      final raw = 'You spent **€412**.\n\n${fenced([samples()[1].toJson(), samples().last.toJson()])}\nAnything else?';
      var sawPending = false;
      for (var i = 0; i <= raw.length; i++) {
        final s = splitAnswer(raw.substring(0, i), partial: true);
        expect(s.text, isNot(contains('{')), reason: raw.substring(0, i));
        expect(s.text, isNot(contains('`')), reason: raw.substring(0, i));
        expect(s.lost, isFalse);
        sawPending |= s.pending;
      }
      expect(sawPending, isTrue);
      final all = splitAnswer(raw);
      expect(all.text, 'You spent **€412**.\n\nAnything else?');
      expect(all.blocks.map((b) => b.kind), ['chart', 'form']);
      expect(all.pending, isFalse);
    });

    test('fences: slips are forgiven, code stays code, a broken block leaves the words', () {
      final choice = jsonEncode(samples().firstWhere((b) => b.kind == 'choices').toJson());
      for (final raw in [
        'Hi\n```ui\n$choice',
        'Hi\n```json\n$choice\n```',
        'Hi\n```\n[$choice,]\n```',
        'Hi\n```ui $choice```',
        'Hi\n```ui\n$choice\n$choice\n```',
      ]) {
        final s = splitAnswer(raw);
        expect(s.text, 'Hi', reason: raw);
        expect(s.blocks.first.kind, 'choices', reason: raw);
      }
      const code = 'Like this:\n```python\nprint({})\n```\nDone.';
      expect(splitAnswer(code).text, code);
      expect(splitAnswer('```json\n{"a": 1}\n```').text, contains('"a"'));
      final cut = splitAnswer('Hi\n```ui\n${choice.substring(0, 40)}');
      expect((cut.text, cut.lost, cut.blocks.length), ('Hi', true, 0));
      expect(splitAnswer('Hi\n${drawnNote(samples())}').text, 'Hi', reason: 'a copied note is not for the reader');
    });

    test('an answer in JSON carries its drawings under "ui"', () {
      final ui = samples().firstWhere((b) => b.kind == 'rows').toJson();
      final r = parseAgentReply(
        jsonEncode({
          'reply': 'Here.',
          'actions': [],
          'ui': [ui, 'junk'],
        }),
      );
      expect((r.reply, r.blocks.single.kind, r.lost), ('Here.', 'rows', false));
      final broken = parseAgentReply('{"reply": "You pay \\"two\\".", "ui": [{"kind": "rows", }}]}');
      expect((broken.reply, broken.lost), ('You pay "two".', true));
      expect(parseAgentReply('{"reply": "Hi", "ui": []}').lost, isFalse);
    });

    test('the model later reads a short line, with the ids', () {
      final note = drawnNote(samples(12));
      expect(note.split('\n'), hasLength(samples().length));
      expect(note.split('\n').every((l) => l.length < 290), isTrue);
      expect(note, contains('Call the landlord (task:12)'));
    });

    test('amounts are dots while they are hidden', () {
      addTearDown(() => hideMoneyAmounts = false);
      expect(unitText(1234.5, '€'), '€1,234.50');
      expect((unitText(80, '%'), unitText(12.5, 'km')), ('80%', '12.5 km'));
      hideMoneyAmounts = true;
      expect(unitText(1234.5, 'EUR'), '••••');
      expect(unitText(12.5, 'km'), '12.5 km');
      expect(shownText('Rent €1,234.50 on 5 Dec'), 'Rent •••• on 5 Dec');
      expect(shownText('-12 EUR and 3 eggs'), '•••• and 3 eggs');
    });
  });

  group('drawing', () {
    late AppDatabase db;
    late AppSettings settings;

    Widget host(Widget child, {bool dark = false, double width = 360}) => Hub(
      db: db,
      settings: settings,
      child: MaterialApp(
        theme: buildTheme(dark ? Brightness.dark : Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Center(
              child: SizedBox(width: width, child: child),
            ),
          ),
        ),
      ),
    );

    Future<void> with_(WidgetTester tester, Future<void> Function() body) async {
      db = AppDatabase(NativeDatabase.memory());
      settings = AppSettings(db);
      await tester.runAsync(() async {
        await settings.load();
        await db.delete(db.todos).go();
      });
      await body();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 15));
      await tester.runAsync(db.close);
    }

    for (final dark in [false, true]) {
      for (final scale in [1.0, 1.6]) {
        testWidgets('every kind fits a phone, ${dark ? 'dark' : 'light'}, text $scale', (tester) async {
          tester.view.physicalSize = const Size(800, 1600);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await with_(tester, () async {
            for (final b in samples()) {
              for (final width in [288.0, 358.0, 560.0]) {
                await tester.pumpWidget(
                  host(
                    AgentBlocks(key: ValueKey((b.kind, width)), blocks: [b], onAnswer: (_) {}),
                    dark: dark,
                    width: width,
                  ),
                );
                await tester.pump(const Duration(milliseconds: 100));
                expect(tester.takeException(), isNull, reason: '${b.kind} ${b.title} at $width');
              }
            }
          });
        });
      }
    }

    testWidgets('a tap on a chart reads that point, and a screen reader gets one sentence', (tester) async {
      await with_(tester, () async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(host(AgentBlocks(blocks: [samples()[1]])));
        expect(find.text('€412'), findsOneWidget, reason: 'the last one to start with');
        final plot = tester.getRect(find.byType(CustomPaint).last);
        await tester.tapAt(plot.topLeft + const Offset(8, 60));
        await tester.pump();
        expect(find.text('€980'), findsOneWidget);
        expect(find.text('Jul'), findsOneWidget);
        await tester.dragFrom(plot.topLeft + const Offset(30, 60), const Offset(44, 0));
        await tester.pump();
        expect(find.text('€1,240'), findsOneWidget);
        expect(
          find.bySemanticsLabel('Bar chart, Spent per month. Spent: lowest Dec €412, highest Nov €1,320.'),
          findsOneWidget,
        );
        handle.dispose();
      });
    });

    testWidgets('a circle ticks the real task off, with Undo, and follows it', (tester) async {
      await with_(tester, () async {
        final id = await tester.runAsync(() => db.addTodo('Call the landlord today'));
        final block = AgentBlock.fromJson({
          'kind': 'checklist',
          'items': [
            {'title': 'Call the landlord', 'ref': 'task:$id'},
            {'title': 'Old thing', 'ref': 'task:999'},
            {'title': 'Passport'},
          ],
        })!;
        await tester.pumpWidget(host(AgentBlocks(blocks: [block])));
        await settle(tester, 10);
        // The task's own name, and no circle for what is gone or never was a task.
        expect(find.text('Call the landlord today'), findsOneWidget);
        expect(find.text('Not in your tasks any more'), findsOneWidget);
        expect(find.byType(Checkbox), findsOneWidget);
        Future<bool> done() async => (await tester.runAsync(() => db.todoById(id!)))!.done;
        await tester.tap(find.byType(Checkbox));
        await settle(tester, 20);
        expect(await done(), isTrue);
        expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
        await tester.tap(find.text('Undo'));
        await settle(tester, 20);
        expect(await done(), isFalse);
        expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
        // Changed somewhere else: it follows.
        await tester.runAsync(() => db.setTodoDone(id!, true));
        await settle(tester, 20);
        expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
        // The words open the task.
        await tester.tap(find.text('Call the landlord today'));
        await settle(tester, 30);
        expect(find.byType(BottomSheet), findsOneWidget);
      });
    });

    testWidgets('something that is gone says so', (tester) async {
      await with_(tester, () async {
        final b = AgentBlock.fromJson({
          'kind': 'rows',
          'rows': [
            {'label': 'Boiler', 'value': 'Note', 'ref': 'note:999'},
          ],
        })!;
        await tester.pumpWidget(host(AgentBlocks(blocks: [b])));
        await tester.tap(find.text('Boiler'));
        await settle(tester, 10);
        expect(find.text('That is not there any more'), findsOneWidget);
      });
    });

    testWidgets('a form sends one readable message and shows it again later', (tester) async {
      await with_(tester, () async {
        final form = samples().last;
        String? sent;
        await tester.pumpWidget(host(AgentBlocks(blocks: [form], onAnswer: (v) => sent = v)));
        await tester.enterText(find.byType(TextField), '7,5 km');
        await tester.tap(find.text('New'));
        await tester.tap(find.byType(Switch));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Send'));
        expect(sent, 'Distance in km: 7,5\nWhen: Sat 12 Dec 2026\nShoes: New\nWith a warm-up: no');
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(host(AgentBlocks(blocks: [form], answer: sent, onAnswer: (_) => fail('closed'))));
        expect(find.text('Sent'), findsOneWidget);
        expect(find.text('7,5'), findsOneWidget);
        await tester.tap(find.text('Old'));
        expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
      });
    });

    testWidgets('parts rise in once, and only fade with less motion', (tester) async {
      await with_(tester, () async {
        for (final still in [false, true]) {
          tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(
            disableAnimations: still,
          );
          addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
          var shown = 0;
          Widget block(bool arriving) => host(
            AgentBlocks(
              key: ValueKey((still, arriving)),
              blocks: [samples().first],
              arriving: arriving,
              onShown: () => shown++,
            ),
          );
          double opacity() => tester
              .widget<Opacity>(find.ancestor(of: find.text('December so far'), matching: find.byType(Opacity)).first)
              .opacity;
          await tester.pumpWidget(block(true));
          await tester.pump(const Duration(milliseconds: 20));
          expect(opacity(), lessThan(1));
          final y = tester.getTopLeft(find.text('December so far')).dy;
          await tester.pump(const Duration(milliseconds: 600));
          expect(opacity(), 1);
          expect(tester.getTopLeft(find.text('December so far')).dy, still ? y : lessThan(y));
          expect(shown, 1);
          await tester.pumpWidget(block(false));
          expect(opacity(), 1);
        }
      });
    });

    testWidgets('a part still on its way is a calm empty card', (tester) async {
      await with_(tester, () async {
        await tester.pumpWidget(host(const AgentBlocks(blocks: [], pending: true)));
        expect(find.bySemanticsLabel('Drawing'), findsOneWidget);
        expect(find.byType(Text), findsNothing);
      });
    });
  });

  group('in the chat', () {
    late http.Client Function() oldClient;
    late AiKeyStore oldStore;
    late ClaudeCodeRunner oldRunner;
    setUp(() {
      oldClient = AiSetup.newClient;
      oldStore = AiSetup.store;
      oldRunner = ClaudePlan.local;
    });
    tearDown(() {
      AiSetup.newClient = oldClient;
      AiSetup.store = oldStore;
      ClaudePlan.local = oldRunner;
    });

    final choices = {
      'kind': 'choices',
      'title': 'Which day?',
      'options': ['Friday', 'Saturday'],
    };

    Future<void> open(WidgetTester tester) async {
      navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AiChatPage(agent: true)));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 50));
    }

    Future<void> ask(WidgetTester tester, String text) async {
      await tester.enterText(find.byType(TextField).last, text);
      await tester.tap(find.byTooltip('Send').last);
      await settle(tester);
    }

    void phone(WidgetTester tester) {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(tester.view.reset);
    }

    testWidgets('a choice is sent as the next message, then stays marked, also after reopening', (tester) async {
      phone(tester);
      AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
      final sent = <Map<String, dynamic>>[];
      final answers = ['I can plan the run.\n${fenced(choices)}', 'No connection', 'Saturday it is.'];
      AiSetup.newClient = () => MockClient((r) async {
        sent.add(jsonDecode(r.body) as Map<String, dynamic>);
        final a = answers.removeAt(0);
        return a == 'No connection' ? json({'error': 'x'}, 401) : json(openAiOk(a));
      });
      await pumpSeeded(
        tester,
        (s) {
          s.setRaw(AiSettings.billing, 'api');
          s.setRaw(AiSettings.model, 'openrouter');
        },
        (db, settings) async {
          await open(tester);
          await ask(tester, 'Plan a run');
          expect(find.text('I can plan the run.'), findsOneWidget);
          expect(find.textContaining('kind'), findsNothing);
          // It failed, so the answer can be given again.
          await tester.enterText(find.byType(TextField).last, 'half a thought');
          await tester.tap(find.text('Saturday'));
          await settle(tester);
          expect(sent, hasLength(2));
          expect(find.text('half a thought'), findsOneWidget, reason: 'what was being typed stays');
          await tester.tap(find.text('Saturday').first);
          await settle(tester);
          expect(sent, hasLength(3));
          expect(find.text('Saturday it is.'), findsOneWidget);
          final messages = [for (final m in sent.last['messages'] as List) '${(m as Map)['content']}'];
          expect(messages.last, 'Saturday');
          // What it drew itself comes back as a line, not as JSON.
          final own = messages.firstWhere((m) => m.startsWith('I can plan the run.'));
          expect(own, contains('[Drawn: choices.'));
          expect(own, isNot(contains('```')));

          // Closed now, and the same after the chat is opened again.
          for (final again in [false, true]) {
            if (again) {
              navigatorKey.currentState!.pop();
              await settle(tester, 20);
              await open(tester);
            }
            await tester.tap(find.text('Friday'));
            await settle(tester, 10);
            expect(sent, hasLength(3));
            final block = find.byType(AgentBlocks);
            expect(
              find.descendant(of: block, matching: find.byIcon(Icons.check_rounded)),
              findsOneWidget,
              reason: 'the picked one is marked',
            );
          }
        },
      );
    });

    testWidgets('the Claude plan draws too, without tools or a second call', (tester) async {
      phone(tester);
      var runs = 0;
      ClaudePlan.local = ClaudeCodeRunner(
        locate: () async => 'claude',
        run: (exe, args, {required stdin, required workingDirectory, required environment, required timeout}) async {
          runs++;
          final reply = jsonEncode({
            'reply': 'Two days would work.',
            'actions': [],
            'ui': [choices],
          });
          return ProcessResult(1, 0, jsonEncode({'type': 'result', 'subtype': 'success', 'result': reply}), '');
        },
      );
      await pumpSeeded(tester, (s) => s.setRaw(AiSettings.billing, AiSettings.claudeCode), (db, settings) async {
        await open(tester);
        await ask(tester, 'When can I run?');
        expect(runs, 1);
        expect(find.text('Two days would work.'), findsOneWidget);
        expect(find.text('Saturday'), findsOneWidget);
        final turn = ChatMemory(settings).load(true).last;
        expect(turn.blocks.single['kind'], 'choices');
        // In the history it keeps the shape it has to answer in, only shorter.
        final raw = jsonDecode(turn.raw!) as Map;
        expect(raw.containsKey('ui'), isFalse);
        expect(raw['reply'], contains('[Drawn: choices. Which day?; - Friday; - Saturday'));
      });
    });

    testWidgets('a drawing that cannot be read still leaves the words', (tester) async {
      phone(tester);
      AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
      AiSetup.newClient = () => MockClient((r) async => json(openAiOk('You spent €41.\n```ui\n{"kind": "chart", "se')));
      await pumpSeeded(
        tester,
        (s) {
          s.setRaw(AiSettings.billing, 'api');
          s.setRaw(AiSettings.model, 'openrouter');
        },
        (db, settings) async {
          await open(tester);
          await ask(tester, 'What did I spend?');
          expect(find.textContaining('You spent €41.'), findsOneWidget);
          expect(find.textContaining('could not be drawn'), findsOneWidget);
          expect(find.textContaining('"kind"'), findsNothing);
        },
      );
    });
  });

  test('both prompts say how to draw, once and briefly', () {
    final now = DateTime(2026, 12, 10);
    expect(agentToolPrompt(now), contains('```ui'));
    expect(agentSystemPrompt(now), contains('"ui": [ ... ]'));
    expect(agentSystemPrompt(now), isNot(contains('```ui')));
    expect(drawnAnswers.length, lessThan(3200));
    for (final k in agentBlockKinds) {
      expect(drawnAnswers, contains('\n$k'), reason: k);
    }
  });
}

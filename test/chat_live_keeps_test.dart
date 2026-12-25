// Live answers with everything around them: switches, Stop, cards, retries, closing the page.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/agent_activity.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/ai_stream.dart';
import 'package:hub/apps/ai/chat_memory.dart';
import 'package:hub/core/ai_access.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';

import 'ai_tools_test.dart' show pumpSeeded, settle;
import 'assistant_stream_test.dart' show chunk, openAiEnd, pieces, sse;

String tool(String name, Map<String, Object?> args) =>
    chunk({
      'tool_calls': [
        {
          'index': 0,
          'id': 'c1',
          'function': {'name': name, 'arguments': jsonEncode(args)},
        },
      ],
    }, finish: 'tool_calls') +
    openAiEnd;

void main() {
  late http.Client Function() oldClient;
  late AiKeyStore oldStore;
  late StreamController<List<int>> body;
  late List<String> sent;

  setUp(() {
    oldClient = AiSetup.newClient;
    oldStore = AiSetup.store;
    AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
    body = StreamController<List<int>>();
    sent = [];
  });
  tearDown(() {
    AiSetup.newClient = oldClient;
    AiSetup.store = oldStore;
  });

  void say(String text) => body.add(utf8.encode(chunk({'content': text})));

  Future<void> open(WidgetTester t) async {
    navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AiChatPage()));
    await settle(t, 40);
  }

  Future<void> ask(WidgetTester t, String text) async {
    await t.enterText(find.byType(TextField).last, text);
    await t.tap(find.byTooltip('Send').last);
    await settle(t);
  }

  /// [first] are whole answers given before the one that [say] writes.
  Future<void> chat(
    WidgetTester t,
    Future<void> Function(AppDatabase db, AppSettings s) then, {
    List<String> first = const [],
  }) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    AiSetup.newClient = () => MockClient.streaming((r, b) async {
      sent.add(await b.bytesToString());
      if (sent.length <= first.length) return sse(pieces(first[sent.length - 1], 64));
      if (sent.length == first.length + 1) return sse(body.stream);
      return sse(pieces(chunk({'content': 'Second try.'}, finish: 'stop') + openAiEnd));
    });
    await pumpSeeded(
      t,
      (s) {
        s.setRaw(AiSettings.billing, 'api');
        s.setRaw(AiSettings.model, 'openrouter');
        s.setRaw(AiSettings.openrouterModel, 'anthropic/claude-haiku-4.5');
      },
      (db, s) async {
        await open(t);
        await then(db, s);
        // A real connection ends when it is let go of.
        unawaited(body.close());
        await t.pump(const Duration(seconds: 6));
      },
    );
  }

  test('the mark for a switch never shows, also half written', () {
    expect(wordsSoFar('Mail is switched off for me. [swi'), 'Mail is switched off for me.');
    expect(wordsSoFar('Mail is switched off for me. [switch: mail]'), 'Mail is switched off for me.');
    expect(wordsSoFar('See [this] list'), 'See [this] list');
  });

  testWidgets('a card made before the stream broke waits; once added, Try again keeps it and tells the model', (
    t,
  ) async {
    await chat(
      t,
      first: [
        tool('propose_task', {'title': 'Call Alex'}),
      ],
      (db, s) async {
        await ask(t, 'remind me to call Alex');
        say('I made a card for ');
        await settle(t, 5);
        body.addError(const SocketException('gone'));
        await settle(t);
        expect(find.text(AiInterrupted.dropped), findsOneWidget);
        expect(find.text('Call Alex'), findsOneWidget);
        Future<int> tasks() async =>
            (await t.runAsync(() => db.select(db.todos).get()))!.where((x) => x.title == 'Call Alex').length;
        expect(await tasks(), 0);
        await t.tap(find.text('Add'));
        await settle(t);
        expect(await tasks(), 1);
        await t.tap(find.text('Try again'));
        await settle(t);
        expect(find.text('Second try.'), findsOneWidget);
        expect(find.text('Call Alex'), findsOneWidget);
        expect(sent.last, contains('Call Alex'));
        expect(await tasks(), 1);
      },
    );
  });

  testWidgets('AI switched off while it writes: it stops there, and Try again sends nothing', (t) async {
    await chat(t, (db, s) async {
      await ask(t, 'what is on');
      say('Exam week starts');
      await settle(t, 5);
      await t.runAsync(() => s.setRaw(aiEnabledKey, 'off'));
      await settle(t, 10);
      expect(find.byTooltip('Stop'), findsNothing);
      expect(find.text('Exam week starts'), findsOneWidget);
      await t.tap(find.text('Ask again'));
      await settle(t, 20);
      expect(sent, hasLength(1));
      expect(find.text('what is on'), findsWidgets);
    });
  });

  testWidgets('a part switched off while it looks around: the next look is refused', (t) async {
    await chat(t, (db, s) async {
      await ask(t, 'what is on');
      await t.runAsync(() => setAiLevel(s, 'calendar', AiLevel.off));
      body.add(utf8.encode(tool('get_calendar', {})));
      await settle(t);
      expect(sent, hasLength(1));
      expect(find.textContaining('You changed what AI may use'), findsOneWidget);
    });
  });

  testWidgets('a half answer from before a switch-off is not sent again', (t) async {
    await chat(t, (db, s) async {
      await ask(t, 'what is on');
      say('Exam week starts');
      await settle(t, 5);
      await t.tap(find.byTooltip('Stop'));
      await settle(t, 10);
      await t.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await setAiLevel(s, 'calendar', AiLevel.off);
      });
      await settle(t, 5);
      await ask(t, 'and now?');
      expect(sent, hasLength(2));
      expect(sent.last, contains('and now?'));
      expect(sent.last, isNot(contains('Exam week starts')));
    });
  });

  testWidgets('leaving while it writes keeps the words with the question', (t) async {
    await chat(t, (db, s) async {
      await ask(t, 'what is on');
      say('Exam week starts');
      await settle(t, 5);
      navigatorKey.currentState!.pop();
      await settle(t, 40);
      final kept = ChatMemory(s).list(agent: true).single;
      expect(ChatMemory(s).open(kept.id)!.turns.map((x) => x.text), ['what is on', 'Exam week starts', 'Stopped.']);
    });
  });

  testWidgets('an empty chat says what it may look at, and the mic starts with a screen reader tap', (t) async {
    final handle = t.ensureSemantics();
    await chat(t, (db, s) async {
      expect(find.textContaining('It can look at what you allow: wallet'), findsOneWidget);
      final mic = t.getSemantics(find.byKey(const ValueKey('voice-mic-hold')).last);
      expect(mic, isSemantics(label: 'Record voice message', isButton: true, hasTapAction: true));
      await t.runAsync(() => setAiAccess(s, AiAccess.none));
      await settle(t, 10);
      expect(find.textContaining('It reads nothing in Ember now'), findsOneWidget);
    });
    handle.dispose();
  });
}

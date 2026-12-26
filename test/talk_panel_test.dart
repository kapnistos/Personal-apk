// The talk panel (hold both volume buttons): opens quiet, to type or talk; a pause sends what was said; simple new
// things are added without a tap and the rest waits. Over another app only the panel shows, nothing of Ember.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/mastra_agent.dart';
import 'package:hub/apps/ai/voice_service.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/launch_actions.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/quick_capture.dart';
import 'package:hub/shell/shell.dart';

import 'ai_test.dart' show json;
import 'ai_tools_test.dart' show pumpSeeded, settle;

const _voice = MethodChannel('app.hub.personal/voice');
const _quick = MethodChannel('app.hub.personal/quick');

void main() {
  late http.Client Function() old;
  late List<MethodCall> voice;
  late List<String> quick, asked;
  late List<Map<String, dynamic>> actions;

  setUp(() {
    old = MastraAgent.newClient;
    voice = [];
    quick = [];
    asked = [];
    actions = [];
    VoiceService.debugOverrideAndroid = true;
    MastraAgent.newClient = () => MockClient((r) async {
      asked.add((((jsonDecode(r.body) as Map)['messages'] as List).last as Map)['content'] as String);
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

  /// The app with the panel opened by [action].
  Future<void> panel(
    WidgetTester t,
    Future<void> Function(AppDatabase db) body, {
    LaunchAction? action = LaunchAction.talk,
    void Function(AppSettings s)? setup,
  }) async {
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_voice, (c) async {
      voice.add(c);
      return c.method == 'startDictation' ? true : null;
    });
    m.setMockMethodCallHandler(_quick, (c) async {
      quick.add(c.method);
      return null;
    });
    addTearDown(() {
      m.setMockMethodCallHandler(_voice, null);
      m.setMockMethodCallHandler(_quick, null);
    });
    await pumpSeeded(
      t,
      (s) {
        s.setRaw(AiSettings.billing, 'mastra');
        setup?.call(s);
      },
      (db, settings) async {
        await t.runAsync(() => settings.setSync(mode: 'client', url: 'laptop:8787', token: 'key'));
        if (action != null) openLaunchAction(navigatorKey.currentContext!, action);
        await settle(t);
        await body(db);
        await t.pump(const Duration(seconds: 6));
      },
    );
  }

  Future<void> say(WidgetTester t, String words) async {
    await native(t, 'onDictationFinal', words);
    await settle(t, 40);
  }

  final inPanel = find.byWidgetPredicate((w) => w is AiChatPage && w.talk);

  /// Taps the panel's microphone.
  Future<void> talk(WidgetTester t) async {
    await t.tap(find.descendant(of: inPanel, matching: find.byTooltip('Talk')));
    await settle(t, 10);
  }

  int starts() => voice.where((c) => c.method == 'startDictation').length;
  Finder panelText(String s) => find.descendant(of: inPanel, matching: find.text(s));

  test('reads the names the Android side sends', () {
    expect(LaunchAction.fromId('talk'), LaunchAction.talk);
  });

  testWidgets('opens quiet; the mic listens in English, a pause sends, and a task and shopping are added with Undo', (
    t,
  ) async {
    actions = [
      {'type': 'task', 'title': 'Call the dentist'},
      {'type': 'shopping', 'name': 'Oat milk'},
    ];
    await panel(t, (db) async {
      expect(starts(), 0);
      await talk(t);
      expect(starts(), 1);
      expect((voice.firstWhere((c) => c.method == 'startDictation').arguments as Map)['language'], 'en-US');
      expect(asked, isEmpty);
      await say(t, 'call the dentist and add oat milk');
      expect(asked, ['call the dentist and add oat milk']);
      final todos = (await t.runAsync(() => db.select(db.todos).get()))!;
      expect(todos.where((x) => x.title == 'Call the dentist'), hasLength(1));
      final undo = find.descendant(of: inPanel, matching: find.text('Undo'));
      expect(undo, findsNWidgets(2));
      await t.ensureVisible(undo.first);
      await t.pump();
      await t.tap(undo.first);
      await settle(t);
      final after = (await t.runAsync(() => db.select(db.todos).get()))!;
      expect(after.where((x) => x.title == 'Call the dentist'), isEmpty);
    });
  });

  testWidgets('money waits for a tap', (t) async {
    actions = [
      {'type': 'expense', 'amount': 12.5, 'title': 'Lunch', 'note': 'Lunch', 'category': 'Food'},
    ];
    await panel(t, (db) async {
      final before = (await t.runAsync(() => db.select(db.entries).get()))!.length;
      await talk(t);
      await say(t, 'I spent twelve fifty on lunch');
      expect(asked, hasLength(1));
      expect(find.descendant(of: inPanel, matching: find.byKey(const ValueKey('ai-card-0'))), findsOneWidget);
      expect((await t.runAsync(() => db.select(db.entries).get()))!.length, before);
      expect(find.descendant(of: inPanel, matching: find.text('Undo')), findsNothing);
    });
  });

  testWidgets('more than five at once wait for a tap', (t) async {
    actions = [
      for (var i = 0; i < 6; i++) {'type': 'task', 'title': 'Misheard $i'},
    ];
    await panel(t, (db) async {
      await talk(t);
      await say(t, 'lots of things');
      expect(asked, hasLength(1));
      expect(find.descendant(of: inPanel, matching: find.byKey(const ValueKey('ai-card-0'))), findsOneWidget);
      final todos = (await t.runAsync(() => db.select(db.todos).get()))!;
      expect(todos.where((x) => x.title.startsWith('Misheard')), isEmpty);
    });
  });

  testWidgets('in silence it listens once more, then stops and says so', (t) async {
    await panel(t, (db) async {
      await talk(t);
      await native(t, 'onDictationError', {'code': 6, 'message': 'x'});
      await settle(t, 30);
      expect(starts(), 2);
      await native(t, 'onDictationError', {'code': 6, 'message': 'x'});
      await settle(t, 30);
      expect(starts(), 2);
      expect(asked, isEmpty);
      expect(panelText("Didn't hear anything. Tap the mic to try again."), findsOneWidget);
    });
  });

  testWidgets('typing works without the microphone ever opening', (t) async {
    actions = [
      {'type': 'note', 'title': 'Idea', 'body': 'A quieter panel'},
    ];
    await panel(t, (db) async {
      await t.enterText(find.descendant(of: inPanel, matching: find.byType(TextField)), 'note: a quieter panel');
      await t.pump();
      await t.tap(find.descendant(of: inPanel, matching: find.byTooltip('Send')));
      await settle(t, 40);
      expect(asked, ['note: a quieter panel']);
      expect(starts(), 0);
      final notes = (await t.runAsync(() => db.select(db.notes).get()))!;
      expect(notes.where((n) => n.title == 'Idea'), hasLength(1));
    });
  });

  testWidgets('in Ember, the buttons held again open no second panel, and closing stays in Ember', (t) async {
    await panel(t, (db) async {
      openLaunchAction(navigatorKey.currentContext!, LaunchAction.talk);
      await settle(t);
      expect(inPanel, findsOneWidget);
      await t.tap(find.descendant(of: inPanel, matching: find.byTooltip('Close')));
      await settle(t, 40);
      expect(inPanel, findsNothing);
      expect(quick, isNot(contains('leave')));
    });
  });

  group('over another app', () {
    tearDown(() => talkOver.value = false);

    /// Android moved Ember into the see-through window.
    Future<void> over(WidgetTester t, Future<void> Function() body) => panel(t, action: null, (db) async {
      expect(find.byType(Shell), findsOneWidget);
      talkOver.value = true;
      await settle(t);
      await body();
    });

    testWidgets('only the panel shows; closing it takes the window away and Ember is as it was', (t) async {
      await over(t, () async {
        expect(inPanel, findsOneWidget);
        expect(find.byType(Shell), findsNothing);
        expect(find.byType(Shell, skipOffstage: false), findsOneWidget);
        expect(quick, isNot(contains('leave')));
        await t.tap(find.descendant(of: inPanel, matching: find.byTooltip('Close')));
        await settle(t, 40);
        expect(quick.where((m) => m == 'leave'), hasLength(1));
        talkOver.value = false;
        await settle(t);
        expect(inPanel, findsNothing);
        expect(find.byType(Shell), findsOneWidget);
      });
    });

    testWidgets('Back closes the panel and leaves the page in Ember alone', (t) async {
      await over(t, () async {
        await t.binding.handlePopRoute();
        await settle(t, 40);
        expect(quick.where((m) => m == 'leave'), hasLength(1));
      });
    });

    testWidgets('opening Ember itself takes the panel away, and the panel can open again later', (t) async {
      await over(t, () async {
        talkOver.value = false;
        await settle(t);
        expect(inPanel, findsNothing);
        talkOver.value = true;
        await settle(t);
        expect(inPanel, findsOneWidget);
      });
    });
  });

  testWidgets('with AI off nothing opens and the microphone stays off', (t) async {
    await panel(t, setup: (s) => s.setRaw(aiEnabledKey, 'off'), (db) async {
      expect(inPanel, findsNothing);
      expect(starts(), 0);
      expect(find.text('Turn on AI in Settings to talk to Ember.'), findsOneWidget);
    });
  });
}

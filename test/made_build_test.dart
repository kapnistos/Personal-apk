import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/hub_tools.dart';
import 'package:hub/apps/made/made_builder.dart';
import 'package:hub/apps/made/made_model.dart';
import 'package:hub/apps/made/made_page.dart';
import 'package:hub/apps/made/made_refresh.dart';
import 'package:hub/apps/made/made_runner.dart';
import 'package:hub/core/ai_access.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';

import 'ai_test.dart' show json, openAiOk;
import 'ai_tools_test.dart' show settle;
import 'made_test.dart' show FakeMadeRunner, addMade, madeAnswer, madePage;

void main() {
  late AppDatabase db;
  late AppSettings settings;
  late FakeMadeRunner runner;
  late MadeRunner oldRunner;
  late AiKeyStore oldStore;
  final sent = <Map<String, dynamic>>[];

  /// What the model answers, in order: text, a whole reply, or a response.
  final answers = <Object>[];

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = AppDatabase(NativeDatabase.memory());
    settings = AppSettings(db);
    oldRunner = MadeRunner.instance;
    oldStore = AiSetup.store;
    MadeRunner.instance = runner = FakeMadeRunner();
    AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
    sent.clear();
    answers.clear();
    AiSetup.newClient = () => MockClient((r) async {
      sent.add(jsonDecode(r.body) as Map<String, dynamic>);
      final a = answers.removeAt(0);
      if (a is http.Response) return a;
      return json(a is Map<String, dynamic> ? a : openAiOk('$a'));
    });
  });
  tearDown(() async {
    MadeRunner.instance = oldRunner;
    AiSetup.store = oldStore;
    AiSetup.newClient = http.Client.new;
    MadeBuilds.instance.onDone = null;
  });

  Future<void> ready() async {
    await settings.load();
    await settings.setRaw(AiSettings.billing, 'api');
    await settings.setRaw(AiSettings.model, 'openrouter');
  }

  Future<void> done(String uid) async {
    for (var i = 0; i < 400 && (MadeBuilds.instance.job(uid)?.running ?? false); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  String asked(int i) => ((sent[i]['messages'] as List).last as Map)['content'].toString();

  group('building', () {
    setUp(ready);
    tearDown(() => db.close());

    test('a new app is there at once, then tried, repaired and saved', () async {
      runner.problems.add(['x is not defined (line 7)']);
      answers.addAll([
        madeAnswer(needs: '["tasks"]'),
        '<<<<<<< FIND\nconst goal = 5;\n=======\nconst goal = 6;\n>>>>>>> REPLACE',
      ]);
      final uid = await MadeBuilds.instance.create(db, settings, what: 'A gym log');
      expect((await db.madeApp(uid))!.built, isFalse);
      await done(uid);
      final app = (await db.madeApp(uid))!;
      expect((app.name, app.icon, app.version, app.needs), ('Gym log', 'sport', 1, 'tasks'));
      expect(app.html, contains('goal = 6'));
      expect(app.unasked.single.id, 'tasks'); // nothing is allowed until the owner says so
      expect(runner.tried.length, 2);
      expect(asked(0), contains('A gym log'));
      expect(asked(1), contains('x is not defined (line 7)'));
      expect(sent.first['max_tokens'], greaterThan(8000));
    });

    test('a change that keeps breaking the app leaves the old one', () async {
      await addMade(db, html: '');
      await db.saveMadePage('gym', html: madePage, needs: '', note: 'first');
      runner.problems.addAll(List.filled(3, ['still broken']));
      answers.addAll(List.filled(3, madeAnswer(page: '$madePage<!-- new -->')));
      MadeBuilds.instance.change(db, settings, 'gym', 'Make it blue');
      await done('gym');
      expect(MadeBuilds.instance.job('gym')!.error, contains('still here'));
      expect((await db.madeApp('gym'))!.html, madePage);
      // Asking again starts over.
      answers.add(madeAnswer(page: '$madePage<!-- new -->'));
      MadeBuilds.instance.change(db, settings, 'gym', 'Make it blue');
      await done('gym');
      expect(MadeBuilds.instance.job('gym'), isNull);
      expect((await db.madeApp('gym'))!.version, 2);
    });

    test('a change is tried with what the app saved, and the model never sees it', () async {
      await addMade(db, html: '');
      await db.saveMadePage('gym', html: madePage, needs: '', note: 'first');
      await db.setMadeValue('gym', 'sets/1', {'id': '1', 'name': 'Secret squat', 'kg': 60});
      runner.withData = (html, _) => [
        'Old flaw (line ${html.contains('new') ? 9 : 3})',
        if (html.contains('goal = 7')) 'Error: "Secret squat" has no reps, Secret squat (line 7)',
      ];
      answers.addAll([
        madeAnswer(page: '${madePage.replaceFirst('goal = 5', 'goal = 7')}<!-- new -->'),
        '<<<<<<< FIND\nconst goal = 7;\n=======\nconst goal = 8;\n>>>>>>> REPLACE',
      ]);
      MadeBuilds.instance.change(db, settings, 'gym', 'Count reps');
      await done('gym');
      expect(sent, hasLength(2));
      expect(asked(1), contains('already saved in it: Error: "…" has no reps, … (line 7)'));
      expect(asked(1), isNot(contains('Old flaw')));
      expect(jsonEncode(sent), isNot(contains('Secret')));
      expect((await db.madeApp('gym'))!.html, contains('goal = 8'));
    });

    test('goes on when the answer was cut off, and asks again when it was no app', () async {
      final whole = madeAnswer();
      final cut = <String, dynamic>{
        'choices': [
          {
            'message': {'role': 'assistant', 'content': whole.substring(0, 200)},
            'finish_reason': 'length',
          },
        ],
      };
      answers.addAll(['I would love to!', cut, whole.substring(200)]);
      final uid = await MadeBuilds.instance.create(db, settings, name: 'Lifting', what: 'A gym log');
      await done(uid);
      final app = (await db.madeApp(uid))!;
      expect(app.html, madePage);
      expect(app.name, 'Lifting'); // the owner's name wins
      expect(sent.length, 3);
    });

    test('says why it failed, and stopping leaves the app as it was', () async {
      answers.add(http.Response('{"error": {"message": "no credit"}}', 402));
      final told = <String>[];
      MadeBuilds.instance.onDone = (app, job) => told.add('${app.name} ${job.stage.name}');
      final uid = await MadeBuilds.instance.create(db, settings, what: 'A gym log');
      await done(uid);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(MadeBuilds.instance.job(uid)!.stage, MadeStage.failed);
      expect(MadeBuilds.instance.job(uid)!.error, isNotEmpty);
      expect(told, ['New app failed']);
      answers.add(madeAnswer());
      MadeBuilds.instance.retry(db, settings, (await db.madeApp(uid))!);
      MadeBuilds.instance.stop(uid);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect((await db.madeApp(uid))!.built, isFalse);
      expect(MadeBuilds.instance.job(uid), isNull);
    });

    test('a build that Ember was closed on starts again, once', () async {
      String? kept() => settings.raw(MadeBuilds.pendingKey);
      await addMade(db, html: '');
      await db.changeMadeApp('gym', const MadeAppsCompanion(brief: Value('A gym log')));
      Future<void> closedOn(Map<String, Object?> note) => settings.setRaw(
        MadeBuilds.pendingKey,
        jsonEncode({
          'gym': {'ask': 'A gym log', 'change': false, 'at': DateTime.now().millisecondsSinceEpoch, ...note},
        }),
      );
      // Tried again already, or long ago: left for the owner to start.
      for (final note in [
        {'again': true},
        {'at': 5},
      ]) {
        await closedOn(note);
        await MadeBuilds.instance.resume(db, settings);
        expect(MadeBuilds.instance.job('gym'), isNull);
        expect(kept(), '{}');
      }
      await closedOn({});
      answers.add(madeAnswer());
      await MadeBuilds.instance.resume(db, settings);
      expect(MadeBuilds.instance.job('gym')!.name, anyOf('', 'Gym log'));
      expect(kept(), contains('"again":true'));
      await done('gym');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect((await db.madeApp('gym'))!.built, isTrue);
      expect(kept(), '{}');

      // The same for a change, with what was asked.
      await closedOn({'ask': 'Make it blue', 'change': true});
      answers.add(madeAnswer(page: '$madePage<!-- blue -->'));
      await MadeBuilds.instance.resume(db, settings);
      await done('gym');
      expect(asked(1), contains('Make it blue'));
      expect((await db.madeApp('gym'))!.html, contains('blue'));
    });

    test('which model builds', () async {
      expect(madeModelChoice(settings), isNull);
      await settings.setRaw(madeModelKey, 'anthropic/claude-sonnet-5.5');
      expect(madeModelChoice(settings)!.modelId, 'anthropic/claude-sonnet-5.5');
      await settings.setRaw(AiSettings.billing, AiSettings.claudeCode);
      // A model of its own goes past the plan the chat uses.
      expect(madeModelChoice(settings)!.model!.provider, AiProvider.openrouter);
      await settings.setRaw(madeModelKey, 'meta.ember');
      expect(madeModelChoice(settings)!.model!.name, 'Muse Ember');
      expect(madeModelChoice(settings)!.effort, 'medium');
      await settings.setRaw(madeModelKey, '');
      expect(madeModelChoice(settings)!.planAlias, 'sonnet');
      await settings.setRaw(madeModelKey, 'opus');
      expect(madeModelChoice(settings)!.planAlias, 'opus');
      await settings.setRaw(AiSettings.billing, AiSettings.mastra);
      expect(madeModelChoice(settings)!.planAlias, 'opus');
    });

    test('updates apps that are due, and no others', () async {
      await addMade(db, uid: 'due');
      await addMade(db, uid: 'never');
      await addMade(db, uid: 'waiting', needs: 'money');
      for (final uid in ['due', 'waiting']) {
        await db.changeMadeApp(uid, const MadeAppsCompanion(refreshMinutes: Value(60)));
      }
      var now = DateTime(2026, 12, 10, 12);
      final r = MadeRefresh(db, settings, clock: () => now);
      await r.run();
      await r.run();
      expect(runner.refreshed, ['due']);
      now = now.add(const Duration(minutes: 61));
      await r.run();
      expect(runner.refreshed, ['due', 'due']);
    });

    test('an update that failed is tried again within the hour, also after the clock was set back', () async {
      await addMade(db, uid: 'daily');
      await db.changeMadeApp('daily', const MadeAppsCompanion(refreshMinutes: Value(24 * 60)));
      var now = DateTime(2026, 12, 10, 12);
      final r = MadeRefresh(db, settings, clock: () => now);
      runner.online = false;
      await r.run();
      now = now.add(const Duration(minutes: 5));
      await r.run();
      expect(runner.refreshed, hasLength(1));
      runner.online = true;
      now = now.add(const Duration(minutes: 30));
      await r.run();
      expect(runner.refreshed, hasLength(2));
      now = now.add(const Duration(hours: 2));
      await r.run();
      expect(runner.refreshed, hasLength(2));
      now = DateTime(2026, 12, 1);
      await r.run();
      expect(runner.refreshed, hasLength(3));
    });

    test('the assistant proposes, builds, changes, adds a record and takes each back', () async {
      final tools = HubTools(db, access: AiAccess.legacy({}));
      Future<Map<String, dynamic>> run(String name, Map<String, dynamic> a) async =>
          jsonDecode(await tools.run(name, a)) as Map<String, dynamic>;
      const offered = ['propose_app', 'propose_edit_app', 'propose_app_record'];
      expect(tools.tools.map((t) => t.name), containsAll(offered));
      expect(
        HubTools(db, access: AiAccess.legacy({'apps'})).tools.map((t) => t.name).toSet().intersection(offered.toSet()),
        isEmpty,
      );

      expect((await run('propose_app', {'name': 'Gym log', 'what': 'Sets and weights'}))['proposed'], isTrue);
      final build = tools.proposals.single;
      expect((build.verb, build.label), ('Build', 'New app'));
      // The card says it in one sentence; the rest is for the builder.
      for (final (what, card) in [
        ('Splits a bill with friends, with tip. What it shows: - the total', 'Splits a bill with friends, with tip.'),
        ('Splits a bill with friends\n- the total', 'Splits a bill with friends'),
        ('Sets and weights', 'Sets and weights'),
      ]) {
        expect(AgentAction('app', {'name': 'A', 'what': what}).detail, card);
      }
      answers.add(madeAnswer());
      final undoBuild = await build.apply(db, settings: settings);
      final uid = build.fields['uid'] as String;
      expect((await run('propose_edit_app', {'app': 'gym log', 'change': 'Add a timer'}))['proposed'], isFalse);
      await done(uid);

      Future<Map<String, dynamic>> record(Map<String, Object?> values) =>
          run('propose_app_record', {'app': 'Gym', 'list': 'sets', 'values': values});
      expect((await record({'kg': 1}))['error'], contains('no entries'));
      await db.setMadeValue(uid, 'sets/1', {'id': '1', 'createdAt': 1, 'name': 'Squat', 'kg': 60});
      expect((((await run('get_apps', {}))['apps'] as List).single as Map)['lists'], {
        'sets': {
          'records': 1,
          'example': {'name': 'Squat', 'kg': 60},
        },
      });
      for (final bad in <Map<String, Object?>>[
        {'kg': 60},
        {'name': 'Bench', 'kg': 'sixty'},
        {'name': 'Bench', 'kg': 60, 'reps': 5},
      ]) {
        expect((await record(bad))['proposed'], isFalse, reason: '$bad');
      }
      tools.proposals.clear();
      expect((await record({'name': 'Bench', 'kg': 50}))['proposed'], isTrue);
      final undo = await tools.proposals.single.apply(db, settings: settings);
      expect(((await run('get_app_data', {'app': 'Gym log', 'list': 'sets'}))['records'] as List).length, 2);
      await undo();
      expect(await db.madeValues(uid), hasLength(1));

      tools.proposals.clear();
      await run('propose_edit_app', {'app': 'Gym log', 'change': 'Add a timer'});
      answers.add(madeAnswer(page: '$madePage<!-- timer -->'));
      final undoEdit = await tools.proposals.single.apply(db, settings: settings);
      await done(uid);
      expect((await db.madeApp(uid))!.html, contains('timer'));
      await undoEdit();
      expect((await db.madeApp(uid))!.html, madePage);
      await undoBuild();
      expect(await db.madeApp(uid), isNull);
    });
  });

  testWidgets('asks again when a change wants more, and never over another page', (tester) async {
    await tester.runAsync(ready);
    await tester.runAsync(() => addMade(db, needs: 'tasks'));
    await tester.pumpWidget(HubApp(db: db, settings: settings));
    await settle(tester, 10);
    unawaited(openMadeApp(navigatorKey.currentContext!, 'gym'));
    await settle(tester, 30);
    expect(find.text('Gym log would like to use'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await settle(tester, 20);
    await tester.runAsync(() => db.changeMadeApp('gym', const MadeAppsCompanion(needs: Value('tasks,notes'))));
    await settle(tester, 30);
    expect(find.text('Gym log would like to use'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await settle(tester, 20);

    final yes = runner.bridge!.handle('confirm', {'text': 'Clear the list?'});
    await settle(tester, 10);
    expect(find.text('From Gym log'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'OK'));
    await settle(tester, 10);
    expect(await tester.runAsync(() => yes), {'value': true});

    unawaited(
      navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Elsewhere')))),
    );
    await settle(tester, 20);
    final late = runner.bridge!.handle('prompt', {'text': 'Your PIN?'});
    await settle(tester, 10);
    expect(find.text('Your PIN?'), findsNothing);
    expect((await tester.runAsync(() => late))!['error'], contains('not showing'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('make one, allow what it needs, fix it, save its card and delete it', (tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const needs = '["tasks", "web:api.x.com"]';
    answers.addAll([madeAnswer(needs: needs), madeAnswer(needs: needs, page: '$madePage<!-- 2 -->')]);
    await tester.runAsync(ready);
    await tester.pumpWidget(HubApp(db: db, settings: settings));
    await tester.pump(const Duration(milliseconds: 50));

    MadeBuilds.instance.onDone = announceMadeBuild;
    unawaited(newMadeApp(navigatorKey.currentContext!));
    await settle(tester, 20);
    await tester.enterText(find.byType(TextField).last, 'A gym log');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Build'));
    await settle(tester, 40);

    // It is built without a page to wait on, and a message says when it is done.
    expect(find.byType(MadeAppPage), findsNothing);
    expect(find.text('Gym log is ready'), findsOneWidget);
    await tester.tap(find.widgetWithText(SnackBarAction, 'Open'));
    await settle(tester, 30);

    // What it wants, then the app.
    expect(find.text('Gym log would like to use'), findsOneWidget);
    expect(find.textContaining('could send what it reads'), findsOneWidget);
    await tester.tap(find.widgetWithText(SwitchListTile, 'api.x.com'));
    await tester.pump();
    expect(find.textContaining('could send what it reads'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await settle(tester, 20);
    expect(find.text('running Gym log v1'), findsOneWidget);
    final app = (await tester.runAsync(() => db.watchMadeApps().first))!.single;
    expect((app.granted, app.denied), ('tasks', 'web:api.x.com'));

    // A problem offers a fix.
    await tester.runAsync(() => runner.bridge!.handle('problem', 'x is not defined'));
    await tester.pump();
    await tester.tap(find.text('Fix it'));
    await settle(tester, 40);
    expect(find.text('running Gym log v2'), findsOneWidget);
    expect(find.text('Fix it'), findsNothing);

    // An app's suggestion is a card; saving it is the owner's tap.
    final card = runner.bridge!.handle('propose', {
      'type': 'task',
      'fields': {'title': 'Buy shoes'},
    });
    await settle(tester, 20);
    expect(find.text('From Gym log: task'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await settle(tester, 20);
    expect(await tester.runAsync(() => card), {'value': true});
    expect((await tester.runAsync(() => db.watchTodos().first))!.single.title, 'Buy shoes');

    await tester.tap(find.byTooltip('More').last);
    await settle(tester, 20);
    await tester.tap(find.text('Delete'));
    await settle(tester, 20);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await settle(tester, 30);
    expect(await tester.runAsync(() => db.watchMadeApps().first), isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}

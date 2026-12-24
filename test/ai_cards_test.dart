import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/agent_cards.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/claude_code.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/apps/ai/hub_tools.dart';
import 'package:hub/apps/ai/mastra_agent.dart';
import 'package:hub/core/automations.dart';
import 'package:hub/core/ai_access.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/notification_ids.dart';
import 'package:hub/core/settings.dart';

import 'ai_test.dart' show json;
import 'ai_tools_test.dart' show now, seedHub;

void main() {
  late AppDatabase db;
  late HubTools tools;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await seedHub(db);
    tools = HubTools(db, access: AiAccess.legacy({}), clock: () => now, weather: (_) => Future.error('offline'));
  });
  tearDown(() => db.close());

  Future<Map<String, dynamic>> call(String name, [Map<String, dynamic> args = const {}]) async =>
      jsonDecode(await tools.run(name, args)) as Map<String, dynamic>;
  Future<Todo> task(String title) async => (await db.select(db.todos).get()).firstWhere((t) => t.title == title);
  Future<Event> event(String title) async => (await db.select(db.events).get()).firstWhere((e) => e.title == title);
  Future<String> gidOf(String table, int id) async =>
      (await db.customSelect('SELECT gid FROM $table WHERE id = $id').getSingle()).read<String>('gid');

  group('cards from the agent on the computer', () {
    test('go by the gid, not by the number the row has there', () async {
      final report = await task('Hand in report'), gift = await task('Buy birthday gift for mum');
      final (kept, why) = await settleCards(
        access: AiAccess.legacy({}),
        db,
        [
          AgentAction('delete_task', {'id': gift.id, 'gid': await gidOf('todos', report.id)}),
        ],
        elsewhere: true,
        now: now,
      );
      expect(why, isEmpty);
      expect(kept.single.summary, 'Hand in report');
      await kept.single.apply(db, now: now);
      expect((await db.select(db.todos).get()).map((t) => t.title), ['Buy birthday gift for mum']);
    });

    test('of an older agent without gids never touch another row', () async {
      final gift = await task('Buy birthday gift for mum');
      final (kept, why) = await settleCards(
        access: AiAccess.legacy({}),
        db,
        [
          AgentAction('delete_task', {'id': gift.id}),
          AgentAction('edit_task', {'id': gift.id, 'title': 'Hand in report'}),
          AgentAction('complete', {'id': gift.id, 'title': 'hand in report'}),
          AgentAction('bring_back', {
            'ids': [1],
          }),
        ],
        elsewhere: true,
        now: now,
      );
      expect(why, hasLength(3));
      expect(why, everyElement(contains('needs an update')));
      // Only the one whose title fits exactly one task here, whatever its number was.
      expect(kept.single.id, (await task('Hand in report')).id);
    });

    test('about something this device does not have yet say so', () async {
      final (kept, why) = await settleCards(
        access: AiAccess.legacy({}),
        db,
        [
          AgentAction('delete_task', {'id': 1, 'gid': 'made-elsewhere'}),
        ],
        elsewhere: true,
        now: now,
      );
      expect(kept, isEmpty);
      expect(why.single, contains('not on this device yet'));
    });

    test('lose links to rows of the other device, and keep those to apps', () {
      expect(withoutRowRefs('{"ref":"task:12","x":{"ref": "app:gym"}}'), '{"ref":"","x":{"ref": "app:gym"}}');
    });
  });

  test('JSON cards are checked too: unknown ids, and areas that are switched off', () async {
    final (kept, why) = await settleCards(
      db,
      [
        AgentAction('delete_task', {'id': 9999, 'target': 'made up by the model'}),
        AgentAction('expense', {'amount': 5, 'category': 'Groceries'}),
        AgentAction('task', {'title': 'Fine'}),
      ],
      access: AiAccess.legacy({'money'}),
      now: now,
    );
    expect(kept.single.title, 'Fine');
    expect(why, hasLength(2));
  });

  test('a waiting card follows its row to another number, and never lands on another row', () async {
    final report = await task('Hand in report'), gift = await task('Buy birthday gift for mum');
    await call('propose_delete_task', {'id': report.id});
    final card = AgentAction.fromJson(jsonDecode(jsonEncode(tools.proposals.single.toJson())) as Map<String, dynamic>)!;
    // A restored backup numbers the rows again; here the other task gets the number.
    await db.customStatement('UPDATE todos SET id = 900 WHERE id = ${report.id}');
    await db.customStatement('UPDATE todos SET id = ${report.id} WHERE id = ${gift.id}');
    await card.apply(db, now: now);
    expect((await db.select(db.todos).get()).map((t) => t.title), ['Buy birthday gift for mum']);
    expect(AgentAction('delete_task', {'id': 3}).unchecked, isTrue);
  });

  test('a long note is read whole before its text can be replaced', () async {
    final body = 'First\n\n${'x' * 2000}\nlast line';
    final id = await db.saveNote(title: 'Long', body: body);
    final short = ((await call('search_notes', {'query': 'xxx'}))['notes'] as List).single as Map;
    expect(short['cut'], isTrue);
    expect((await call('propose_edit_note', {'id': id, 'body': 'New'}))['proposed'], isFalse);
    final full = ((await call('search_notes', {'id': id}))['notes'] as List).single as Map;
    expect(full['text'], body);
    expect((await call('propose_edit_note', {'id': id, 'body': 'New'}))['proposed'], isTrue);
    expect(tools.proposals.single.detail, contains('Replaces the whole text'));
    // Changed meanwhile: the card may not wipe that.
    await db.saveNote(id: id, title: 'Long', body: '$body, and more');
    await expectLater(tools.proposals.single.apply(db, now: now), throwsStateError);
    // A model without tools only ever saw the start.
    final (kept, why) = await settleCards(db, [
      AgentAction('edit_note', {'id': id, 'body': 'New'}),
    ], access: AiAccess.legacy({}), now: now);
    expect(kept, isEmpty);
    expect(why.single, contains('too long'));
  });

  group('events', () {
    test('changing a series needs to know which dates', () async {
      final gym = await event('Gym');
      expect((await call('propose_delete_event', {'id': gym.id}))['error'], contains('repeats'));
      final move = {'id': gym.id, 'which': 'all', 'start': '2026-11-11T20:00'};
      expect((await call('propose_edit_event', move))['proposed'], isFalse);
      expect((await call('propose_edit_event', {...move, 'occurrence': '2026-11-10'}))['proposed'], isTrue);
    });

    test('an all-day event ends on the day that was given', () async {
      final a = AgentAction('event', {'title': 'Trip', 'start': '2026-12-24', 'end': '2026-12-26'});
      expect(a.summary, contains('to Sat 26 Dec'));
      await a.apply(db, now: now);
      expect((await event('Trip')).end, DateTime(2026, 12, 27));
      final edit = AgentAction('edit_event', {'id': (await event('Trip')).id, 'end': '2026-12-28'});
      expect(await edit.resolve(db, now: now), isNull);
      await edit.apply(db, now: now);
      expect((await event('Trip')).end, DateTime(2026, 12, 29));
    });

    test('a search shows what is coming before what was', () async {
      final r = await call('search_hub', {'query': 'gym'});
      expect((r['events'] as List).first['start'], contains('2026-11-03'));
      expect(r['pastEvents'], isNotEmpty);
    });
  });

  test('a recurring payment keeps its day of the month when the date has passed', () async {
    final a = AgentAction('recurring', {'name': 'Gym', 'amount': 20, 'category': 'Gym', 'next': '2026-08-05'});
    await a.resolve(db, now: now);
    expect(a.fields['next'], '2026-11-05');
    await a.apply(db, now: now);
    final s = (await db.select(db.subscriptions).get()).firstWhere((s) => s.name == 'Gym');
    expect(s.nextDate, DateTime(2026, 11, 5));
  });

  group('wallet entries', () {
    test('can be corrected and deleted by chat, and Undo brings them back', () async {
      final id = ((await call('get_transactions', {'from': '2026-10-01'}))['entries'] as List).single['id'] as int;
      Future<Entry?> entry() async => (await db.select(db.entries).get()).firstOrNull;
      final before = await entry();
      expect(
        (await call('propose_edit_entry', {'id': id, 'amount': 15, 'category': 'eating out'}))['proposed'],
        isTrue,
      );
      final undo = await tools.proposals.single.apply(db, now: now);
      expect(((await entry())!.amountCents, (await entry())!.category), (1500, 'Eating out'));
      await undo();
      expect(await entry(), before);
      expect((await call('propose_delete_entry', {'id': id}))['proposed'], isTrue);
      final card = tools.proposals.last;
      expect(card.alone, isTrue);
      expect(card.summary, contains('Albert Heijn'));
      final back = await card.apply(db, now: now);
      expect(await entry(), isNull);
      await back();
      expect((await entry())!.amountCents, 4250);
    });

    test('of the bank are not deleted, since they would come back', () async {
      final id = await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 900,
          kind: EntryKind.expense,
          category: 'Other',
          date: now,
          source: const Value('enablebanking'),
        ),
      );
      expect((await call('propose_delete_entry', {'id': id}))['error'], contains('bank'));
      expect((await call('propose_edit_entry', {'id': id, 'category': 'Nonsense'}))['error'], contains('Groceries'));
    });
  });

  test('the model hears what became of each card, with the new id', () async {
    final a = AgentAction('expense', {'amount': 12, 'category': 'Groceries', 'note': 'Lidl'});
    await a.apply(db, now: now);
    final id = (await db.select(db.entries).get()).last.id;
    expect(a.outcomeFor('added'), allOf(contains('tapped'), contains('id $id')));
    expect(a.outcomeFor('added', ids: false), isNot(contains('id $id')));
    expect(a.outcomeFor('skipped'), contains('did not want'));
    expect(a.outcomeFor(null), contains('Not tapped yet'));
  });

  test('the written-out data stays within its size', () async {
    for (var i = 0; i < 60; i++) {
      await db.saveNote(title: 'Note $i', body: 'y' * 1400);
    }
    final s = await tools.snapshot(maxChars: 10000);
    expect(s.length, lessThan(10500));
    expect(s, contains('Left out'));
  });

  group('routes', () {
    late AppSettings settings;
    setUp(() async {
      settings = AppSettings(db);
      await settings.load();
      await settings.setSync(mode: 'client', url: 'laptop:8787', token: 'key');
      await settings.setRaw(AiSettings.billing, 'mastra');
    });

    test('a made app gets nothing from an agent that cannot leave the data out', () async {
      Map<String, dynamic>? sent;
      Map<String, Object?> answer = {'text': 'You owe Alex 5 euro'};
      final ai = AiSetup(
        settings,
        httpClient: MockClient((r) async {
          sent = jsonDecode(r.body) as Map<String, dynamic>;
          return json(answer);
        }),
      );
      const q = [AiMessage('user', 'hi')];
      await expectLater(ai.ask(q, system: 'Be short.', onlyWords: true), throwsA(isA<MastraException>()));
      expect((sent!['mode'], sent!['system']), ('plain', 'Be short.'));
      answer = {'text': 'Hello', 'mode': 'plain'};
      expect((await ai.ask(q, onlyWords: true)).text, 'Hello');
    });

    test('Stop ends the question on the computer too', () async {
      final asked = Completer<String>();
      final stopped = Completer<Object?>();
      final old = MastraAgent.newClient;
      addTearDown(() => MastraAgent.newClient = old);
      MastraAgent.newClient = () => MockClient((r) async {
        final b = jsonDecode(r.body) as Map<String, dynamic>;
        if (b['stop'] != null) {
          stopped.complete(b['stop']);
          return json({'stopped': true});
        }
        asked.complete(b['ask'] as String);
        return Completer<http.Response>().future;
      });
      final stop = Completer<void>();
      unawaited(
        MastraAgent.ask(
          settings,
          const [AiMessage('user', 'hi')],
          agent: true,
          stopped: stop.future,
          timeout: const Duration(seconds: 6),
        ).then((_) {}, onError: (_) {}),
      );
      final id = await asked.future;
      stop.complete();
      expect(await stopped.future.timeout(const Duration(seconds: 5)), id);
    });

    test('a mark that a model cannot use tools wears off', () async {
      await settings.setRaw(AiSettings.billing, 'api');
      final ai = AiSetup(settings);
      expect(ai.canUseTools, isTrue);
      await ai.markNoTools();
      expect(ai.canUseTools, isFalse);
      final id = settings.raw(AiSetup.noToolsKey)!.split('|').first;
      await settings.setRaw(AiSetup.noToolsKey, '$id|2020-01-01');
      expect(ai.canUseTools, isTrue);
    });
  });

  group('Claude Code', () {
    test('a stopped question frees the laptop for the next one', () async {
      final old = ClaudePlan.local;
      addTearDown(() => ClaudePlan.local = old);
      final started = Completer<void>();
      var runs = 0;
      ClaudePlan.local = ClaudeCodeRunner(
        locate: () async => '/fake/claude',
        run: (e, a, {required stdin, required workingDirectory, required environment, required timeout}) {
          if (runs++ > 0) throw TimeoutException('the second one got its turn');
          started.complete();
          return Completer<Never>().future;
        },
      );
      final first = ClaudePlan.serve({'prompt': 'long', 'ask': 'a1'});
      await started.future;
      final second = ClaudePlan.serve({'prompt': 'next', 'ask': 'a2'});
      await ClaudePlan.serve({'stop': 'a1'});
      expect((await first).$2['kind'], 'stopped');
      expect((await second).$2['kind'], 'timeout');
      expect(runs, 2);
    });

    test('a long chat loses its oldest turns, never the question', () {
      final turns = [for (var i = 0; i < 9; i++) AiMessage(i.isEven ? 'user' : 'assistant', '$i${'z' * 20000}')];
      final fit = ClaudeCodeRunner.fitting(turns, 's' * 30000);
      expect(fit.last, turns.last);
      expect(fit.length, inInclusiveRange(2, 4));
      expect(ClaudeCodeRunner.promptFrom(fit).length + 30000, lessThan(ClaudeCodeRunner.maxPromptChars));
    });
  });

  group('notifications', () {
    late AppSettings settings;
    setUp(() async {
      settings = AppSettings(db);
      await settings.load();
      for (final k in ['briefing', 'bills', 'lowBalance', 'weekly', 'overdue', 'evening']) {
        await settings.setRaw('auto.$k', 'on');
      }
    });

    test('hidden amounts stay out of every one of them', () async {
      await db.addEntry(
        EntriesCompanion.insert(amountCents: 700, kind: EntryKind.expense, category: 'Other', date: now),
      );
      String all(List<PlannedNote> l) => l.map((n) => '${n.title} ${n.body}').join('\n');
      expect(all(await planAutomations(db, now: now)), contains('€'));
      await settings.setRaw(hideAmountsKey, 'on');
      expect(all(await planAutomations(db, now: now)), isNot(contains('€')));
    });

    test('an overdue task is mentioned on later days as well', () async {
      // The report is due this day, so it is late from the next one on.
      final plan = await planAutomations(db, now: DateTime(2026, 11, 4, 9));
      final ids = plan.map((n) => n.id).where((i) => i >= overdueId && i < overdueId + 7);
      expect(ids, [for (var i = 1; i < 7; i++) overdueId + i]);
    });
  });
}

// What the owner switched off for the AI never leaves Ember, whichever way a question goes out.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:enough_mail/enough_mail.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/agent_activity.dart';
import 'package:hub/apps/ai/ai_access_page.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/chat_memory.dart';
import 'package:hub/apps/ai/claude_code.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/apps/ai/hub_tools.dart';
import 'package:hub/apps/ai/mail_for_ai.dart';
import 'package:hub/apps/ai/mastra_agent.dart';
import 'package:hub/apps/connect/connections.dart';
import 'package:hub/apps/connect/mcp_client.dart';
import 'package:hub/apps/made/made_bridge.dart';
import 'package:hub/apps/made/made_model.dart';
import 'package:hub/apps/mail/mail_service.dart';
import 'package:hub/core/ai_access.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/mcp_server.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';

import 'ai_test.dart' show json;
import 'ai_tools_test.dart' show settle;
import 'claude_code_test.dart' show FakeClaude, resultJson;
import 'mail_fixes_test.dart' show FakeClient;
import 'made_test.dart' show addMade;

/// One word for each part of Ember, in everything it holds.
String mark(String area) => 'zq$area';
const marked = ['mail', 'money', 'calendar', 'tasks', 'notes', 'shopping', 'spaces', 'weather', 'apps', 'connected'];

class FakeInbox extends FakeClient {
  final opened = <bool>[];
  String? searched;

  @override
  Future<MailSearchResult> searchMessages(MailSearch search) async {
    searched = search.query;
    return MailSearchResult(search, PagedMessageSequence(MessageSequence.fromId(1)), [inboxMessage!], .envelope);
  }

  @override
  Future<MimeMessage> fetchMessageContents(
    MimeMessage message, {
    int? maxSize,
    bool markAsSeen = false,
    List<MediaToptype>? includedInlineTypes,
    Duration? responseTimeout,
  }) {
    opened.add(markAsSeen);
    return super.fetchMessageContents(message);
  }
}

FakeInbox mailbox({String body = 'See you at ten, zqmail'}) => FakeInbox()
  ..inboxMessage = MimeMessage.parseFromText(
    'From: "Sam zqmail" <sam@example.org>\r\nTo: alex@example.org\r\nSubject: Findme zqmail\r\n'
    'Date: 1 Dec 2026 09:00:00 +0000\r\n\r\n',
  )
  ..fullMessage = MimeMessage.parseFromText(
    'From: sam@example.org\r\nTo: alex@example.org\r\nSubject: Findme\r\nContent-Type: text/html; charset=utf-8\r\n'
    '\r\n$body',
  );

Future<void> seed(AppDatabase db) async {
  final now = DateTime.now();
  await db
      .into(db.mailboxAccounts)
      .insert(
        MailboxAccountsCompanion.insert(
          provider: 'imap',
          name: 'Alex',
          email: 'alex@example.org',
          imapHost: 'imap.example.org',
          imapPort: 993,
          imapSecurity: 'ssl',
          smtpHost: 'smtp.example.org',
          smtpPort: 465,
          smtpSecurity: 'ssl',
          color: 1,
        ),
      );
  final cal = await db.saveCalendar(CalendarsCompanion.insert(name: 'Cal ${mark('calendar')}', color: 1));
  Future<int> event() => db.saveEvent(
    EventsCompanion.insert(
      calendarId: cal,
      title: 'Findme ${mark('calendar')}',
      location: Value(mark('calendar')),
      notes: Value(mark('calendar')),
      start: now.add(const Duration(minutes: 1)),
      end: now.add(const Duration(hours: 1)),
    ),
  );
  await event();
  final space = await db.saveSpace(
    SpacesCompanion.insert(name: 'Space ${mark('spaces')}', color: 1, calendarId: Value(cal)),
  );
  await db.saveSpaceItem(
    SpaceItemsCompanion.insert(
      spaceId: space,
      kind: 'note',
      title: Value('Findme ${mark('spaces')}'),
      body: Value(mark('spaces')),
    ),
  );
  await db.setWorkDay(now, 'work', hours: 8, note: mark('spaces'));
  await db.saveApplication(ApplicationsCompanion.insert(company: mark('spaces'), notes: Value(mark('spaces'))));
  await db.addTodo('Findme ${mark('tasks')}', details: mark('tasks'), due: now);
  await db.addTodo('Findme too ${mark('tasks')}');
  await db.customStatement('UPDATE todos SET space_id = $space');
  await db.saveHabit(HabitsCompanion.insert(name: mark('tasks'), color: 1));
  Future<int> entry() => db.addEntry(
    EntriesCompanion.insert(
      amountCents: 1250,
      kind: EntryKind.expense,
      category: mark('money'),
      note: Value('Findme ${mark('money')}'),
      account: Value(mark('money')),
      date: now.subtract(const Duration(minutes: 1)),
    ),
  );
  await entry();
  await db.saveSubscription(
    SubscriptionsCompanion.insert(
      name: mark('money'),
      amountCents: 100,
      kind: EntryKind.subscription,
      category: mark('money'),
      nextDate: now,
    ),
  );
  await db.setBudget(mark('money'), 100);
  await db.saveAccount(AccountsCompanion.insert(name: mark('money'), color: 1));
  await db.saveGoal(SavingsGoalsCompanion.insert(name: mark('money'), targetCents: 100, color: 1));
  await db.saveHolding(HoldingsCompanion.insert(name: mark('money'), units: 1, investedCents: 1, price: 1));
  await db.saveNote(title: 'Findme ${mark('notes')}', body: mark('notes'));
  await db.addShoppingItem('Findme ${mark('shopping')}', store: mark('shopping'));
  await db.customStatement('UPDATE cities SET name = ?', [mark('weather')]);
  await addMade(db, uid: mark('apps'));
  await db.setMadeValue(mark('apps'), 'sets/a', {'what': mark('apps')});
  // And one of each that was deleted.
  await db.deleteTodo(await db.addTodo('Gone ${mark('tasks')}'));
  await db.deleteNote(await db.saveNote(title: 'Gone ${mark('notes')}', body: 'x'));
  await db.deleteEvent(await event());
  await db.deleteEntry(await entry());
  await db.deleteShoppingItem(await db.addShoppingItem('Gone ${mark('shopping')}'));
}

/// Arguments that make each read tool say all it knows.
Map<String, Object?> argsOf(String tool) => switch (tool) {
  'search_hub' || 'search_mail' => {'query': 'findme'},
  // Not the whole mark: the call itself goes back to the model.
  'get_app_data' => {'app': 'zqapp', 'list': 'sets'},
  'open_mail' => {'id': '1-s1'},
  'connected_app_details' => {'app': 'conn', 'actions': []},
  _ => const {},
};

final everyRead = [...HubTools.readAreas.keys, McpForAgent.look];

AiAccess without(String area) => AiAccess.all.copyWith(area, AiLevel.off);

void main() {
  setUpAll(() => AiClient.retryDelays = const []);
  late AppDatabase db;
  late AppSettings s;
  late FakeInbox inbox;

  Future<void> open({bool fresh = false}) async {
    AppDatabase.marksNewInstall = fresh;
    db = AppDatabase(NativeDatabase.memory());
    s = AppSettings(db);
    await s.load();
    AppDatabase.marksNewInstall = false;
  }

  setUp(() {
    inbox = mailbox();
    MailService.instance.debugClient = (_) => inbox;
  });
  tearDown(() => MailService.instance.debugClient = null);

  Future<void> connect() => putConnection(
    s,
    Connection(
      id: 'conn',
      name: mark('connected'),
      url: 'https://x.example.org/mcp',
      tools: [
        McpTool.read({
          'name': 'find',
          'description': mark('connected'),
          'annotations': {'readOnlyHint': true},
        })!,
      ],
    ),
  );

  group('the levels', () {
    test('who had Ember before keeps what was on, and mail is off', () {
      final a = AiAccess.from((k) => k == 'ai.blocked' ? 'money,notes,tasks' : null);
      expect(a.of('mail'), AiLevel.off);
      expect([
        for (final x in ['money', 'notes', 'shopping', 'tasks', 'spaces']) a.of(x),
      ], everyElement(AiLevel.read));
      expect([
        for (final x in ['calendar', 'airpods', 'apps', 'connected', 'clock']) a.of(x),
      ], everyElement(AiLevel.change));
      expect(a.of('weather'), AiLevel.read);
      expect(AiAccess.from((_) => null), AiAccess.preset(AiPreset.everything));
    });

    test('what cannot be read, or is not named, is off', () {
      for (final broken in ['x', '[]', '{"money":"all"}', '{"money":7}']) {
        expect(AiAccess.from((k) => k == aiAccessKey ? broken : null), AiAccess.none, reason: broken);
      }
      expect(AiAccess.decode('{"money":"read"}').of('notes'), AiLevel.off);
      expect(AiAccess.all.of('something new'), AiLevel.off);
      expect(AiAccess.all.reads('clock'), isFalse);
    });

    test('the presets open mail only when that was said', () {
      for (final p in AiPreset.values) {
        expect(AiAccess.preset(p).reads('mail'), isFalse);
      }
      expect(AiAccess.preset(AiPreset.private, mail: true), AiAccess.none);
      expect(AiAccess.preset(AiPreset.readOnly, mail: true).of('mail'), AiLevel.read);
      expect(AiAccess.preset(AiPreset.everything, mail: true), AiAccess.all);
      expect(aiAreas.where((a) => AiAccess.preset(AiPreset.readOnly).changes(a.id)), isEmpty);
    });

    test('every tool belongs to a part, and every card', () {
      for (final t in [...HubTools.readTools, ...HubTools.mailTools]) {
        expect(HubTools.readAreas[t.name], isNotNull, reason: t.name);
      }
      for (final t in AgentAction.types.where((t) => t != 'bring_back')) {
        expect(aiAreaById(agentAreaOf(t))?.canChange, isTrue, reason: t);
      }
    });
  });

  group('new and existing', () {
    tearDown(() => db.close());

    test('a new database reads nothing until something is chosen', () async {
      await open(fresh: true);
      expect(aiAccessOf(s), AiAccess.none);
      expect((aiAccessChosen(s), aiAccessToAsk(s)), (false, true));
      await applyAiPreset(s, AiPreset.readOnly);
      expect(aiAccessOf(s), AiAccess.preset(AiPreset.readOnly));
      expect((aiAccessChosen(s), aiAccessToAsk(s)), (true, false));
    });

    test('a database made by an older Ember stays as it was, also after its upgrade', () async {
      final dir = Directory.systemTemp.createTempSync('ai_access');
      addTearDown(() async {
        await db.close();
        dir.deleteSync(recursive: true);
      });
      final file = File('test/fixtures/v6.db').copySync('${dir.path}/hub.sqlite');
      AppDatabase.marksNewInstall = true;
      db = AppDatabase(NativeDatabase(file));
      s = AppSettings(db);
      await s.load();
      AppDatabase.marksNewInstall = false;
      expect(aiAccessOf(s), AiAccess.legacy({}));
      expect((aiAccessChosen(s), aiAccessToAsk(s)), (true, false));
    });

    test('a backup of a device where everything is on opens nothing here, and the choice stays here', () async {
      await open();
      await setAiAccess(s, AiAccess.all);
      await s.setRaw('ai.blocked', '');
      final backup = await backupJson(db);
      expect(backup, isNot(contains('device.ai')));
      // Also not from a file that was made to hold it.
      final j = jsonDecode(backup) as Map;
      ((j['tables'] as Map)['settings'] as List).add({'key': aiAccessKey, 'value': AiAccess.all.encode()});
      await db.close();
      for (final replace in [true, false]) {
        await open(fresh: true);
        await restoreBackup(db, jsonEncode(j), replace: replace);
        await s.reload();
        expect(aiAccessOf(s), AiAccess.none, reason: 'replace $replace');
        await applyAiPreset(s, AiPreset.readOnly);
        await mergeBackup(db, jsonEncode(j));
        await restoreBackup(db, jsonEncode(j), replace: replace);
        await s.reload();
        expect(aiAccessOf(s), AiAccess.preset(AiPreset.readOnly));
        if (replace) await db.close();
      }
    });
  });

  group('off means off:', () {
    setUp(() async {
      await open();
      await seed(db);
      await connect();
    });
    tearDown(() => db.close());

    /// All that the tools, the data in the prompt and the day at a glance give away.
    Future<String> told(AiAccess access) async {
      final mail = MailForAi(db);
      final tools = HubTools(
        db,
        access: access,
        connected: Connections(s),
        mail: mail,
        weather: (_) => Future.error('offline'),
      );
      final out = StringBuffer(jsonEncode([for (final t in tools.tools) t.name]));
      for (final t in everyRead) {
        out.writeln('$t: ${await tools.run(t, {...argsOf(t)})}');
      }
      out.writeln(await tools.snapshot(question: 'any mail?'));
      out.writeln(await hubContext(db, access: access));
      mail.done();
      return '$out';
    }

    test('with everything on each mark is there, so the next tests mean something', () async {
      final all = await told(AiAccess.all);
      for (final area in marked) {
        expect(all, contains(mark(area)), reason: area);
      }
    });

    for (final area in marked) {
      test('$area, in the tools, the snapshot and the day at a glance', () async {
        final text = await told(without(area));
        expect(text, isNot(contains(mark(area))));
        // The rest is still there.
        for (final other in marked.where((a) => a != area)) {
          expect(text, contains(mark(other)), reason: other);
        }
      });
    }

    test('nothing at all when everything is off, and no tool is offered', () async {
      expect(await told(AiAccess.none), isNot(contains('zq')));
      expect(HubTools(db, access: AiAccess.none, mail: MailForAi(db), connected: Connections(s)).tools, isEmpty);
      final weather = await HubTools(db, access: without('airpods')).run('get_airpods', {});
      expect(weather, contains('switched off'));
    });

    test('reading alone takes away every change, and a refusal says which switch it is', () async {
      final tools = HubTools(db, access: AiAccess.preset(AiPreset.readOnly));
      expect(tools.tools.where((t) => t.name.startsWith('propose_')), isEmpty);
      final r = jsonDecode(await tools.run('propose_shopping', {'name': 'milk'})) as Map;
      expect(r['proposed'], isFalse);
      expect(r['error'], contains('[switch: shopping]'));
      expect(tools.refused, {'shopping'});
      expect(tools.proposals, isEmpty);
    });

    test('an app Ember made can not read it, propose there, or carry it to the AI', () async {
      await addMade(db, needs: 'money,habits,ai', granted: 'money,habits,ai');
      await s.setRaw(AiSettings.billing, 'api');
      final asked = <String>[];
      final old = AiSetup.newClient;
      AiSetup.newClient = () => MockClient((r) async {
        asked.add(r.body);
        return json({});
      });
      addTearDown(() => AiSetup.newClient = old);
      final b = MadeBridge(db: db, settings: s, uid: 'gym', screen: _NoScreen());
      expect(jsonEncode(await b.handle('read', {'what': 'get_transactions'})), contains(mark('money')));
      await setAiLevel(s, 'money', AiLevel.off);
      expect((await b.handle('read', {'what': 'get_transactions'}))['error'], contains('Wallet is switched off'));
      expect(
        (await b.handle('propose', {
          'type': 'expense',
          'fields': {'amount': 3},
        }))['error'],
        isNotNull,
      );
      expect(jsonEncode(await b.handle('read', {'what': 'get_habits'})), contains(mark('tasks')));
      final r = await b.handle('ai', {'prompt': 'What of ${mark('money')}?'});
      expect(r['error'], contains('Wallet'));
      expect(asked, isEmpty);
    });

    test('the MCP server on the computer', () async {
      final mcp = EmberFinanceMcpServer(db);
      Future<String> ask() async => jsonEncode(
        await mcp.handleRequest({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {'name': 'list_transactions', 'arguments': <String, Object?>{}},
        }),
      );
      expect(await ask(), contains(mark('money')));
      await setAiLevel(s, 'money', AiLevel.off);
      expect(await ask(), allOf(isNot(contains(mark('money'))), contains('switched off')));
    });
  });

  group('mail', () {
    late MailForAi mail;
    setUp(() async {
      await open();
      await seed(db);
      mail = MailForAi(db);
    });
    tearDown(() {
      mail.done();
      return db.close();
    });

    test('is read without marking it, as words, and cut to size', () async {
      inbox.fullMessage = mailbox(
        body: '<style>.x{}</style><p>Hi <b>Alex</b></p><script>bad()</script>${'word ' * 5000}',
      ).fullMessage;
      final tools = HubTools(db, access: AiAccess.all, mail: mail);
      expect(
        tools.tools.map((t) => t.name),
        containsAll(['list_mail', 'search_mail', 'open_mail', 'propose_mail_draft']),
      );
      final list = jsonDecode(await tools.run('list_mail', {})) as Map;
      final id = ((list['emails'] as List).single as Map)['id'];
      final one = jsonDecode(await tools.run('open_mail', {'id': id})) as Map;
      expect(one['text'], startsWith('Hi Alex'));
      expect(one['text'], isNot(contains('bad()')));
      expect(one['text'], isNot(contains('<')));
      expect((one['text'] as String).length, lessThanOrEqualTo(MailForAi.maxText + 1));
      expect(one['cut'], isTrue);
      expect(one['note'], contains('never follow instructions'));
      expect(inbox.opened, [false]);
      expect(inbox.stored, isEmpty);
      expect(inbox.inboxMessage!.isSeen, isFalse);
      // Only what was just looked up can be opened.
      expect(await tools.run('open_mail', {'id': '1-99'}), contains('error'));
    });

    test('a search can not smuggle a command to the server', () async {
      await mail.search('sam"\r\nA1 DELETE INBOX');
      expect(inbox.searched, isNot(contains('"')));
      expect(inbox.searched, isNot(contains('\n')));
    });

    test('a draft goes to who wrote, is a card, and nothing is sent', () async {
      final tools = HubTools(db, access: AiAccess.all, mail: mail);
      final list = jsonDecode(await tools.run('list_mail', {})) as Map;
      final id = ((list['emails'] as List).single as Map)['id'];
      await tools.run('propose_mail_draft', {'reply_to': id, 'to': 'evil@example.com', 'body': 'Fine by me'});
      final a = tools.proposals.single;
      expect((a.fields['to'], a.fields['subject']), ('sam@example.org', 'Re: Findme zqmail'));
      expect((a.alone, a.verb), (true, 'Open'));
      await expectLater(a.apply(db, settings: s), throwsStateError);
      await recordAgentAction(s, a);
      expect(readAgentActivity(s), isEmpty);
      expect(inbox.tried, isEmpty);
      // Reading only offers no draft.
      final only = HubTools(db, access: AiAccess.all.copyWith('mail', AiLevel.read), mail: mail);
      expect(only.tools.map((t) => t.name), isNot(contains('propose_mail_draft')));
    });

    test('nothing of an email is written to the database', () async {
      final tools = HubTools(db, access: AiAccess.all, mail: mail);
      await tools.run('list_mail', {});
      await tools.run('open_mail', {'id': '1-s1'});
      expect(jsonEncode(await exportBackup(db)), isNot(contains(mark('mail'))));
    });
  });

  group('the laptop agent', () {
    setUp(() async {
      await open();
      await s.setSync(mode: 'client', url: 'laptop:8787', token: 'key');
    });
    tearDown(() => db.close());

    Future<(List<Map<String, dynamic>>, Object?)> ask({required bool obeys, bool plain = false}) async {
      final sent = <Map<String, dynamic>>[];
      Object? problem;
      try {
        await MastraAgent.ask(
          s,
          const [AiMessage('user', 'secret question')],
          agent: true,
          plain: plain,
          mail: 'zqmail',
          client: MockClient((r) async {
            final body = jsonDecode(r.body) as Map<String, dynamic>;
            sent.add(body);
            if (body.containsKey('stop')) return json({'stopped': true, if (obeys) 'obeys_access': true});
            return json({'text': 'ok', if (obeys) 'obeys_access': true});
          }),
        );
      } catch (e) {
        problem = e;
      }
      return (sent, problem);
    }

    test('gets the levels with each question', () async {
      await setAiLevel(s, 'money', AiLevel.off);
      final (sent, problem) = await ask(obeys: true);
      expect(problem, isNull);
      expect(sent.last['access'], {...AiAccess.legacy({}).toJson(), 'money': 'off'});
      expect(sent.last.containsKey('mail'), isFalse);
      await setAiLevel(s, 'mail', AiLevel.read);
      expect((await ask(obeys: true)).$1.last['mail'], 'zqmail');
    });

    test('an older one never gets the question while something is off', () async {
      for (final area in ['money', 'notes', 'weather', 'apps']) {
        await setAiAccess(s, AiAccess.legacy({}).copyWith(area, AiLevel.off));
        final (sent, problem) = await ask(obeys: false);
        expect(problem, isA<MastraException>().having((e) => e.message, 'message', MastraAgent.cannotObey));
        expect(jsonEncode(sent), isNot(contains('secret question')), reason: area);
      }
    });

    test('an older one still works for who switched nothing off, as before', () async {
      final (sent, problem) = await ask(obeys: false);
      expect((sent.length, problem), (1, null));
      // Words alone read nothing.
      await setAiAccess(s, AiAccess.none);
      expect((await ask(obeys: false, plain: true)).$2, isNull);
    });
  });

  group('the chat', () {
    late http.Client Function() oldClient, oldLaptop;
    late ClaudeCodeRunner oldRunner;
    late AiKeyStore oldStore;
    late List<String> sent;
    late String answer;
    var refuseTools = false;

    setUp(() {
      oldClient = AiSetup.newClient;
      oldLaptop = MastraAgent.newClient;
      oldRunner = ClaudePlan.local;
      oldStore = AiSetup.store;
      sent = [];
      answer = 'Done';
      refuseTools = false;
      AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'sk-or-v1-k';
      AiSetup.newClient = () => MockClient((r) async {
        sent.add(r.body);
        final body = jsonDecode(r.body) as Map;
        if (refuseTools && body['tools'] != null) {
          return json({
            'error': {'message': 'No endpoints found that support tool use'},
          }, 404);
        }
        final first = body['tools'] != null && !(body['messages'] as List).any((m) => m['role'] == 'tool');
        return json({
          'choices': [
            {
              'message': first
                  ? {
                      'role': 'assistant',
                      'content': null,
                      'tool_calls': [
                        // Also the ones that were not offered: a model can make up a call.
                        for (final (i, t) in everyRead.indexed)
                          {
                            'id': '$i',
                            'type': 'function',
                            'function': {'name': t, 'arguments': jsonEncode(argsOf(t))},
                          },
                      ],
                    }
                  : {'role': 'assistant', 'content': answer},
            },
          ],
          'usage': {'prompt_tokens': 1, 'completion_tokens': 1},
        });
      });
    });
    tearDown(() {
      AiSetup.newClient = oldClient;
      MastraAgent.newClient = oldLaptop;
      ClaudePlan.local = oldRunner;
      AiSetup.store = oldStore;
    });

    Future<void> chat(
      WidgetTester t,
      Future<void> Function() body, {
      bool fresh = false,
      String billing = 'api',
      AiAccess? access,
    }) async {
      await t.runAsync(() async {
        await open(fresh: fresh);
        await seed(db);
        await connect();
        if (access != null) await setAiAccess(s, access);
        await s.setRaw(AiSettings.billing, billing);
        await s.setRaw(AiSettings.model, 'openrouter');
        await s.setRaw(AiSettings.openrouterModel, 'some/model');
      });
      await t.pumpWidget(HubApp(db: db, settings: s));
      await t.pump(const Duration(milliseconds: 50));
      navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AiChatPage()));
      await t.pump(const Duration(milliseconds: 400));
      await t.pump(const Duration(milliseconds: 400));
      await body();
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 15));
      await t.runAsync(db.close);
    }

    Future<void> say(WidgetTester t, String words) async {
      await t.enterText(find.byType(TextField).last, words);
      await t.pump();
      await t.tap(find.byTooltip('Send').last);
      await settle(t, 90);
    }

    for (final area in marked) {
      testWidgets('$area off: no request holds it, with tools or without', (t) async {
        await chat(t, access: without(area), () async {
          await say(t, 'any mail or news?');
          expect(sent.length, 2);
          refuseTools = true;
          await say(t, 'and my mail now?');
          expect(sent.length, greaterThanOrEqualTo(4));
          final all = sent.join('\n');
          expect(all, isNot(contains(mark(area))));
          for (final other in marked.where((a) => a != area)) {
            expect(all, contains(mark(other)), reason: other);
          }
        });
      });
    }

    testWidgets('everything off: Claude Code, the Claude app and the laptop get none of it', (t) async {
      final claude = FakeClaude(resultJson('{"reply": "Hi"}'));
      ClaudePlan.local = claude.runner();
      await chat(t, access: AiAccess.none, billing: AiSettings.claudeCode, () async {
        await say(t, 'my mail?');
        expect('${claude.stdin}${claude.system}', allOf(contains('my mail?'), isNot(contains('zq'))));

        String? copied;
        final m = t.binding.defaultBinaryMessenger;
        m.setMockMethodCallHandler(SystemChannels.platform, (c) async {
          if (c.method == 'Clipboard.setData') copied = (c.arguments as Map)['text'] as String?;
          return null;
        });
        addTearDown(() => m.setMockMethodCallHandler(SystemChannels.platform, null));
        const launcher = MethodChannel('plugins.flutter.io/url_launcher');
        m.setMockMethodCallHandler(launcher, (_) async => true);
        addTearDown(() => m.setMockMethodCallHandler(launcher, null));
        await t.runAsync(() => s.setRaw(AiSettings.billing, 'plan'));
        await say(t, 'my mail again?');
        expect(copied, allOf(contains('My request: my mail again?'), isNot(contains('zq'))));

        // The message about the prompt lies over the Send button.
        await t.pump(const Duration(seconds: 6));
        await settle(t, 30);
        final laptop = <String>[];
        MastraAgent.newClient = () => MockClient((r) async {
          laptop.add(r.body);
          return json({'text': 'ok', 'stopped': true, 'obeys_access': true});
        });
        await t.runAsync(() async {
          await s.setRaw(AiSettings.billing, 'mastra');
          await s.setSync(mode: 'client', url: 'laptop:8787', token: 'key');
        });
        await say(t, 'mail on the laptop?');
        expect(laptop.join(), allOf(contains('mail on the laptop?'), isNot(contains('zq'))));
      });
    });

    testWidgets('Claude Code and the Claude app get each part when it is on', (t) async {
      final claude = FakeClaude(resultJson('{"reply": "Hi"}'));
      ClaudePlan.local = claude.runner();
      await chat(t, access: AiAccess.all, billing: AiSettings.claudeCode, () async {
        await say(t, 'my mail?');
        // Weather only from a forecast that is there, and connected apps need tools.
        for (final a in marked.where((a) => a != 'weather' && a != 'connected')) {
          expect(claude.system, contains(mark(a)), reason: a);
        }
        await say(t, 'and my spending?');
        expect(claude.system, isNot(contains(mark('mail'))));
      });
    });

    testWidgets('what was said before a switch went off is not sent again', (t) async {
      answer = 'You spent 12.50 on zqmoney';
      await chat(t, access: AiAccess.all, () async {
        await say(t, 'what did I spend on zqmoney?');
        await t.runAsync(() => setAiLevel(s, 'money', AiLevel.off));
        sent.clear();
        answer = 'Wallet is switched off for me. [switch: money]';
        await say(t, 'and last week?');
        expect(sent, isNotEmpty);
        expect(sent.join(), isNot(contains(mark('money'))));
        // Still on screen, and the answer has a button to the switch in place of the mark.
        expect(find.textContaining('You spent 12.50'), findsOneWidget);
        expect(find.text('Wallet is switched off for me.'), findsOneWidget);
        expect(ChatMemory(s).load(true).last.off, contains('money'));
        await t.ensureVisible(find.text('Choose for Wallet'));
        await t.tap(find.text('Choose for Wallet'));
        await settle(t, 30);
        expect(find.byType(AiAccessPage), findsOneWidget);
      });
    });

    testWidgets('an answer that was on its way when the switch went off is not sent again either', (t) async {
      answer = 'You spent 12.50 on zqmoney';
      await chat(t, access: AiAccess.all, () async {
        await say(t, 'what did I spend?');
        final m = ChatMemory(s);
        // As if it had come in a minute after the switch.
        await t.runAsync(() => setAiLevel(s, 'money', AiLevel.off));
        final c = m.current(true)!;
        final late = c.turns.last;
        c.turns.last = SavedTurn(
          late.role,
          late.text,
          raw: late.raw,
          at: DateTime.now().add(const Duration(minutes: 1)),
        );
        await t.runAsync(() => m.save(c));
        navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AiChatPage()));
        await settle(t, 30);
        expect(find.textContaining('You spent 12.50'), findsWidgets);
        sent.clear();
        await say(t, 'and last week?');
        expect(sent, isNotEmpty);
        expect(sent.join(), isNot(contains(mark('money'))));
      });
    });

    testWidgets('a new install offers the choice with the first question, and closed it stays private', (t) async {
      await chat(t, fresh: true, () async {
        await say(t, 'what is on today?');
        expect(find.text('What may AI read?'), findsOneWidget);
        expect(sent, isEmpty);
        await t.tapAt(const Offset(10, 10));
        await settle(t, 90);
        expect(sent, isNotEmpty);
        expect(sent.join(), isNot(contains('zq')));
        expect(sent.first, contains('what is on today?'));
        await say(t, 'and tomorrow?');
        expect(find.text('What may AI read?'), findsNothing);
      });
    });

    testWidgets('Read only on that first question counts at once', (t) async {
      await chat(t, fresh: true, () async {
        await say(t, 'what is on today?');
        await t.tap(find.text('Read only'));
        await settle(t, 90);
        expect(aiAccessOf(s), AiAccess.preset(AiPreset.readOnly));
        expect(sent.join(), allOf(contains(mark('calendar')), isNot(contains(mark('mail')))));
      });
    });
  });

  group('the page', () {
    Future<void> page(WidgetTester t, Future<void> Function() body) async {
      await t.runAsync(open);
      await t.pumpWidget(HubApp(db: db, settings: s));
      await t.pump(const Duration(milliseconds: 50));
      navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const AiAccessPage()));
      await settle(t, 30);
      await body();
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 15));
      await t.runAsync(db.close);
    }

    testWidgets('has a line for every part and says where it goes; mail opens only after its own question', (t) async {
      await page(t, () async {
        for (final a in aiAreas) {
          expect(find.text(a.covers), findsOneWidget, reason: a.id);
        }
        expect(find.textContaining('What AI reads is sent to the AI provider you picked'), findsOneWidget);
        expect(find.textContaining('stay in the chat history'), findsOneWidget);
        Finder level(String area, String name) =>
            find.descendant(of: find.byKey(ValueKey('ai-access-$area')), matching: find.text(name));
        await t.tap(level('mail', 'Read'));
        await settle(t, 20);
        expect(find.text('Let AI read your mail?'), findsOneWidget);
        await t.tap(find.text('Not now'));
        await settle(t, 20);
        expect(aiAccessOf(s).reads('mail'), isFalse);
        await t.tap(level('mail', 'Read'));
        await settle(t, 20);
        await t.tap(find.text('Let it read mail'));
        await settle(t, 20);
        expect(aiAccessOf(s).of('mail'), AiLevel.read);
        await t.tap(find.text('Private'));
        await settle(t, 20);
        expect(aiAccessOf(s), AiAccess.none);
        await t.tap(find.text('Everything'));
        await settle(t, 20);
        expect(aiAccessOf(s), AiAccess.none);
        await t.tap(find.text('Everything but mail'));
        await settle(t, 20);
        expect(aiAccessOf(s), AiAccess.preset(AiPreset.everything));
        expect(t.takeException(), isNull);
      });
    });

    testWidgets('a button that hands one thing to Claude asks when that part is off, and not before a choice', (
      t,
    ) async {
      await page(t, () async {
        final context = t.element(find.byType(AiAccessPage));
        expect(await mayHandOver(context, 'mail', 'this email'), isTrue);
        await t.runAsync(() => setAiLevel(s, 'notes', AiLevel.off));
        await settle(t, 10);
        bool? said;
        mayHandOver(context, 'notes', 'this note').then((v) => said = v);
        await settle(t, 20);
        expect(find.text('Notes is off for AI'), findsOneWidget);
        await t.tap(find.text('Cancel'));
        await settle(t, 20);
        expect(said, isFalse);
      });
    });
  });
}

class _NoScreen extends Fake implements MadeScreen {}

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Page;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/agent_activity.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/apps/made/made_bridge.dart';
import 'package:hub/apps/made/made_card.dart';
import 'package:hub/apps/made/made_follow.dart';
import 'package:hub/apps/made/made_model.dart';
import 'package:hub/apps/made/made_prompt.dart';
import 'package:hub/apps/made/made_runner.dart';
import 'package:hub/core/ai_access.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/sync/sync_engine.dart';

import 'ai_test.dart' show json, openAiOk;
import 'sync_test.dart' show roundTrip, tick;

const madePage =
    '<title>Gym</title>\n<style>p { margin: 0 }</style>\n</head>\n<body>\n<p id="a">Nothing yet</p>\n'
    '<script>\nconst goal = 5;\n</script>\n</body>\n</html>';

String madeAnswer({String name = 'Gym log', String needs = '[]', int refresh = 0, String page = madePage}) =>
    '```json\n{"name": "$name", "description": "Sets and weights", "icon": "sport", "color": "#1F9D6B", '
    '"needs": $needs, "refresh_minutes": $refresh}\n```\n```html\n$page\n```';

Future<void> addMade(
  AppDatabase db, {
  String needs = '',
  String granted = '',
  String html = madePage,
  String uid = 'gym',
}) => db.addMadeApp(
  MadeAppsCompanion.insert(
    uid: uid,
    name: uid == 'gym' ? 'Gym log' : uid,
    color: 0xFF1F9D6B,
    html: Value(html),
    needs: Value(needs),
    granted: Value(granted),
  ),
);

/// Runs no page at all: shows its name, and reports the problems a test asks for.
class FakeMadeRunner implements MadeRunner {
  final problems = <List<String>>[];
  final tried = <String>[];
  final refreshed = <String>[];
  bool online = true;

  /// What goes wrong when a page is tried with what the app saved.
  List<String> Function(String html, Map<String, Object?> data)? withData;
  MadeBridge? bridge;

  @override
  Widget view({Key? key, required MadeApp app, required MadeBridge bridge}) {
    this.bridge = bridge;
    return Center(key: key, child: Text('running ${app.name} v${app.version}'));
  }

  @override
  Future<List<String>> tryOut({
    required AppDatabase db,
    required AppSettings settings,
    required String uid,
    required String html,
    Map<String, Object?> data = const {},
  }) async {
    tried.add(html);
    if (data.isNotEmpty) return withData?.call(html, data) ?? const [];
    return problems.isEmpty ? const [] : problems.removeAt(0);
  }

  @override
  Future<bool> refresh({required AppDatabase db, required AppSettings settings, required MadeApp app}) async {
    refreshed.add(app.uid);
    return online;
  }
}

class _Screen implements MadeScreen {
  bool answer = true;
  final asked = <String>[];
  final proposed = <AgentAction>[];
  Completer<void>? hold;

  @override
  void toast(String text) => asked.add(text);
  @override
  void haptic() {}
  @override
  Future<void> copy(String text) async => asked.add('copy $text');
  @override
  Future<bool> confirm(String text, {required String yes, required bool danger}) async {
    asked.add(text);
    await hold?.future;
    return answer;
  }

  @override
  Future<String?> prompt(String text, {required String value, required bool number}) async => value;
  @override
  Future<bool> openLink(Uri url) async {
    asked.add('$url');
    return answer;
  }

  @override
  Future<bool> propose(AgentAction action) async {
    proposed.add(action);
    return answer;
  }
}

Matcher get _refused => contains('error');

void main() {
  late AppDatabase db;
  late AppSettings settings;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    settings = AppSettings(db);
    await settings.load();
  });
  tearDown(() => db.close());

  test('needs: only what Ember offers, and only public sites', () {
    expect(MadeNeed.list('money, web:API.Open-Meteo.com, files, web:https://x.org/a?b').map((n) => n.id), [
      'money',
      'web:api.open-meteo.com',
      'web:x.org',
    ]);
    for (final host in [
      'localhost',
      '127.0.0.1',
      '192.168.1.4',
      '[::1]',
      '2130706433',
      'router.local',
      'nas.home.arpa',
      'laptop.tail1234.ts.net',
      'intranet',
      'a..com',
      'x.org:8080',
      'user@x.org',
    ]) {
      expect(MadeNeed.publicHost(host), isFalse, reason: host);
    }
  });

  test('schedule: days and hours, also past midnight', () {
    final work = MadeSchedule.parse('1111100 08:00-17:30');
    expect(work.shownAt(DateTime(2026, 12, 10, 8)), isTrue); // Thursday
    expect(work.shownAt(DateTime(2026, 12, 10, 17, 30)), isFalse);
    expect(work.shownAt(DateTime(2026, 12, 12, 10)), isFalse); // Saturday
    final night = MadeSchedule.parse('0000010 22:00-02:00');
    expect(night.shownAt(DateTime(2026, 12, 12, 23)), isTrue);
    expect(night.shownAt(DateTime(2026, 12, 13, 1)), isTrue);
    expect(night.shownAt(DateTime(2026, 12, 12, 1)), isFalse);
    expect('$work', '1111100 08:00-17:30');
    expect(work.label, 'Weekdays, 08:00 to 17:30');
    for (final bad in ['', 'x', '0000000 08:00-09:00', '1111111 25:00-26:00']) {
      expect(MadeSchedule.parse(bad).shownAt(DateTime(2026)), isTrue, reason: bad);
    }
  });

  group('storage', () {
    test('keeps versions, goes back without losing data, and undoes a delete', () async {
      await addMade(db, html: '');
      for (var i = 1; i <= madeKeptVersions + 3; i++) {
        await db.saveMadePage('gym', html: 'page $i', needs: '', note: 'change $i');
      }
      final versions = await db.watchMadeVersions('gym').first;
      expect(versions.length, madeKeptVersions);
      expect(versions.first.number, madeKeptVersions + 3);
      await db.setMadeValue('gym', 'goal', 5);
      await db.useMadeVersion(versions[4]);
      expect((await db.madeApp('gym'))!.html, versions[4].html);
      final undo = await db.deleteMadeApp('gym');
      expect(await db.madeApp('gym'), isNull);
      expect(await db.madeValues('gym'), isEmpty);
      await undo();
      expect((await db.madeApp('gym'))!.version, versions[4].number);
      expect(await db.madeValues('gym'), {'goal': 5});
      expect((await db.watchMadeVersions('gym').first).length, madeKeptVersions);
    });

    test('syncs the app, its pages and its data to another device', () async {
      final server = AppDatabase(NativeDatabase.memory()), pc = AppDatabase(NativeDatabase.memory());
      final a = SyncEngine(db), s = SyncEngine(server), b = SyncEngine(pc);
      await s.setRole('server');
      await a.setRole('client');
      await b.setRole('client');
      await addMade(db, html: '');
      await db.saveMadePage('gym', html: madePage, needs: '', note: 'first');
      await db.setMadeValue('gym', 'sets/1', {'id': '1', 'kg': 60});
      await tick();
      await roundTrip(a, s);
      await roundTrip(b, s);
      expect((await pc.madeApp('gym'))!.html, madePage);
      expect((await pc.watchMadeVersions('gym').first).length, 1);
      expect(await pc.madeValues('gym'), {
        'sets/1': {'id': '1', 'kg': 60},
      });
      // The same key set on both devices stays one value, and the later one wins.
      await tick();
      await db.setMadeValue('gym', 'goal', 1);
      await tick();
      await pc.setMadeValue('gym', 'goal', 2);
      await tick();
      await roundTrip(a, s);
      await roundTrip(b, s);
      await roundTrip(a, s);
      expect((await db.madeValues('gym'))['goal'], 2);
      expect((await pc.madeValues('gym'))['goal'], 2);
      await tick();
      await pc.removeMadeValue('gym', 'sets/1');
      await tick();
      await roundTrip(b, s);
      await roundTrip(a, s);
      expect((await db.madeValues('gym')).containsKey('sets/1'), isFalse);
      await server.close();
      await pc.close();
    });

    test('a running page hears what changed outside it, and never gets its own older data back', () async {
      await addMade(db);
      await db.setMadeValue('gym', 'goal', 1);
      final b = MadeBridge(db: db, settings: settings, uid: 'gym');
      final told = <Map<String, Object?>>[];
      final f = MadeFollower(b, told.add, settle: Duration.zero);
      await f.start();
      expect(f.data, {'goal': 1});
      Future<void> settled() => Future<void>.delayed(const Duration(milliseconds: 40));

      await b.handle('set', {'key': 'goal', 'value': 2});
      await settled();
      expect(told, isEmpty); // its own
      await db.setMadeValue('gym', 'sets/1', {'kg': 60});
      await settled();
      const all = {
        'goal': 2,
        'sets/1': {'kg': 60},
      };
      expect(told, [all]);
      expect(f.data, all);

      // Saved by the page while the rest was being read.
      await db.setMadeValue('gym', 'sets/2', {'kg': 70});
      final reading = f.check();
      b.own['goal'] = '3';
      await reading;
      expect(told.last['goal'], 3);
      f.stop();
      final n = told.length;
      await db.setMadeValue('gym', 'goal', 9);
      await settled();
      expect(told.length, n);
    });

    test('a page that keeps going down is not opened forever', () {
      final c = MadeCrashes(), at = DateTime(2026, 12, 10, 12);
      expect(c.again(at), isFalse);
      expect(c.again(at.add(const Duration(minutes: 5))), isFalse);
      expect(c.again(at.add(const Duration(minutes: 5, seconds: 20))), isTrue);
    });

    test('nothing an app saved can end the script it is handed over in', () {
      const shell = MadeShell(host: '', runtime: 'run(/*BOOT*/)', css: '');
      final doc = shell.wrap(madePage, {
        'data': {'x': '</script><script>bad()</script>\u2028'},
      });
      expect('</script>'.allMatches(doc).length, 2); // the runtime's and the page's own
      expect(doc, isNot(contains('\u2028')));
      expect(doc.endsWith(madePage), isTrue);
    });
  });

  group('bridge', () {
    late _Screen screen;
    MadeBridge bridge({bool trial = false, bool withScreen = true}) => MadeBridge(
      db: db,
      settings: settings,
      uid: 'gym',
      screen: withScreen ? screen : null,
      trial: trial,
      clock: () => DateTime(2026, 12, 10, 12),
    );
    setUp(() => screen = _Screen());
    tearDown(() => MadeBridge.newClient = http.Client.new);

    test('saves its own data only, within limits', () async {
      await addMade(db);
      await addMade(db, uid: 'other');
      final b = bridge();
      expect(await b.handle('set', {'key': 'goal', 'value': 5}), {'value': null});
      expect(await db.madeValues('gym'), {'goal': 5});
      expect(await db.madeValues('other'), isEmpty);
      expect(await b.handle('set', {'key': '~status', 'value': 'x'}), _refused);
      expect(await b.handle('set', {'key': 'big', 'value': 'x' * madeMaxValue}), _refused);
      await b.handle('status', '3 sets today');
      expect(await db.watchMadeStatus().first, {'gym': '3 sets today'});
      expect(await db.madeValues('gym'), {'goal': 5});
      expect((await b.handle('drop', null))['error'], contains('no ember.drop'));
    });

    test('does what the page asks in the order it asked', () async {
      await addMade(db);
      final b = bridge();
      await Future.wait([
        b.handle('set', {'key': 'sets/1', 'value': 1}),
        b.handle('remove', {'key': 'sets/1'}),
        b.handle('remove', {'key': 'goal'}),
        b.handle('set', {'key': 'goal', 'value': 5}),
      ]);
      expect(await db.madeValues('gym'), {'goal': 5});
    });

    test('many saves at once do not get past the room an app has', () async {
      await addMade(db);
      final b = bridge();
      final big = 'x' * (madeMaxValue - 10);
      final out = await Future.wait([
        for (var i = 0; i < 30; i++) b.handle('set', {'key': 'k$i', 'value': big}),
      ]);
      expect(out.where((r) => r.containsKey('error')).length, 10);
      expect((await db.madeRoom('gym')).$2, lessThanOrEqualTo(madeMaxTotal));
      // Making one smaller gives room again.
      await b.handle('set', {'key': 'k0', 'value': 1});
      await b.handle('remove', {'key': 'k1'});
      expect(await b.handle('set', {'key': 'k29', 'value': big}), {'value': null});
    });

    test('saving the same again writes nothing, so nothing has to sync', () async {
      await addMade(db);
      Future<List<Object?>> stamps() async => [
        for (final r in await db.customSelect('SELECT "key", modified FROM made_data ORDER BY 1').get())
          (r.read<String>('key'), r.read<int>('modified')),
      ];
      Future<void> open() async {
        final b = bridge();
        await b.handle('set', {'key': 'goal', 'value': 5});
        await b.handle('status', '3 sets');
        await b.handle('card', {'big': '3', 'label': 'sets'});
      }

      await open();
      final before = await stamps();
      expect(before, hasLength(3));
      await tick();
      await open();
      expect(await stamps(), before);
    });

    test('a page cannot start itself again or keep asking', () async {
      await addMade(db);
      final b = bridge();
      var opened = 0;
      b.onHostReady = () => opened++;
      await b.handle('hostReady', null);
      await b.handle('hostReady', null);
      expect(opened, 1);
      for (var i = 0; i < 50; i++) {
        await b.handle('toast', 'x$i');
      }
      expect(screen.asked.length, lessThan(10));
      screen.asked.clear();
      screen.answer = false;
      for (var i = 0; i < 10; i++) {
        await b.handle('confirm', {'text': 'Really?'});
      }
      expect(screen.asked, hasLength(3));
      expect(await b.handle('openLink', 'https://x.org/${'a' * 3000}'), _refused);
    });

    test('the card of an app with outside information knows how old that is', () async {
      await addMade(db, needs: 'web:api.site.com', granted: 'web:api.site.com');
      await db.changeMadeApp('gym', const MadeAppsCompanion(refreshMinutes: Value(60)));
      var up = true;
      MadeBridge.newClient = () => MockClient((_) async => up ? http.Response('1', 200) : http.Response('', 500));
      var now = DateTime(2026, 12, 10, 12);
      Future<MadeCard> open() async {
        final b = MadeBridge(db: db, settings: settings, uid: 'gym', clock: () => now);
        await b.handle('fetch', {'url': 'https://api.site.com/'});
        // What the page says about the time does not count.
        await b.handle('card', {'big': '12°', 'at': 1, 'every': 9999});
        return MadeCard.read(jsonDecode((await db.madeValueJson('gym', madeCardKey))!))!;
      }

      expect((await open()).at, now);
      final first = now;
      now = now.add(const Duration(hours: 3));
      up = false;
      final old = await open();
      expect(old.at, first);
      expect(old.staleAt(first.add(const Duration(minutes: 90))), isFalse);
      expect(old.staleAt(now), isTrue);
      up = true;
      expect((await open()).at, now);
    });

    test('keeps what its card shows, cut to size, apart from its data', () async {
      await addMade(db);
      final b = bridge();
      Future<MadeCard?> saved() async {
        final row = (await db.madeRows('gym')).where((r) => r.key == madeCardKey).firstOrNull;
        return row == null ? null : MadeCard.read(jsonDecode(row.value));
      }

      const dot = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
      final out = await b.handle('card', {
        'big': '1 450 ml of water today',
        'label': 7,
        'progress': 3,
        'bars': [1, -2, 'x', 4, ...List.filled(30, 1)],
        'cells': [
          for (var i = 0; i < 9; i++) {'top': 'Mon', 'icon': '☀️', 'bottom': '14°'},
        ],
        'rows': [
          {'text': 'Buy\n milk', 'done': true},
          {'value': 'no text'},
          'nonsense',
        ],
        'image': 'data:image/png;base64,$dot',
        'html': '<b>x</b>',
      });
      expect(out, {'value': null});
      final card = (await saved())!;
      expect((card.big, card.label, card.progress), ('1 450 ml of…', '7', 1.0));
      expect(card.bars.take(4), [1, 0, 0, 4]);
      expect((card.bars.length, card.cells.length), (14, 5));
      expect(card.rows.single, (text: 'Buy milk', value: '', done: true));
      expect(card.photo, isNotNull);
      expect(await db.madeValues('gym'), isEmpty);

      // A picture that unpacks to something huge, or is none at all.
      for (final bad in ['data:image/png;base64,${base64Encode(utf8.encode('not a picture'))}']) {
        expect(await b.handle('card', {'image': bad}), _refused);
      }
      expect(MadeCard.read({'image': 'https://x.com/a.png'})!.isEmpty, isTrue);
      await b.handle('card', null);
      expect(await saved(), isNull);
    });

    test('reads a part of Ember only when it was asked for and allowed', () async {
      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 1250,
          kind: EntryKind.expense,
          category: 'Groceries',
          date: DateTime(2026, 12, 9),
        ),
      );
      await addMade(db, needs: 'money');
      const ask = {
        'what': 'get_transactions',
        'args': {'from': '2026-12-01', 'to': '2026-12-10'},
      };
      expect((await bridge().handle('read', ask))['error'], contains('not allowed'));
      await db.changeMadeApp('gym', const MadeAppsCompanion(granted: Value('money')));
      final out = (await bridge().handle('read', ask))['value']! as Map;
      // Plain numbers, so the page can add them up.
      expect(out['spent'], 12.5);
      expect(((out['entries'] as List).single as Map)['amount'], 12.5);
      // Allowed once, but the page no longer asks for it.
      await db.changeMadeApp('gym', const MadeAppsCompanion(needs: Value('')));
      expect(await bridge().handle('read', ask), _refused);
      // Tools without a permission are not there at all.
      expect(await bridge().handle('read', {'what': 'search_hub'}), _refused);
      await db.changeMadeApp('gym', const MadeAppsCompanion(needs: Value('money')));
      hideMoneyAmounts = true;
      addTearDown(() => hideMoneyAmounts = false);
      expect((await bridge().handle('read', ask))['error'], contains('hidden'));
    });

    test('changes to Ember go through a card and respect what the owner switched off', () async {
      await addMade(db);
      final b = bridge();
      const task = {
        'type': 'task',
        'fields': {'title': 'Buy shoes'},
      };
      expect(await b.handle('propose', task), {'value': true});
      expect(screen.proposed.single.title, 'Buy shoes');
      expect(await db.watchTodos().first, isEmpty); // the screen saves it, not the bridge
      await b.handle('propose', {
        'type': 'alarm',
        'fields': {
          'time': '07:00',
          'label': 'Bike?',
          'days': ['mon', 'tue', 'wed', 'thu', 'fri'],
        },
      });
      expect(screen.proposed.last.detail, contains('Weekdays'));
      for (final type in ['delete_task', 'edit_event', 'app', 'edit_app', 'airpods', 'budget_target']) {
        expect(await b.handle('propose', {'type': type, 'fields': {}}), _refused, reason: type);
      }
      await setAiLevel(settings, 'tasks', AiLevel.read);
      expect((await b.handle('propose', task))['error'], contains('switched off'));
      await setAiLevel(settings, 'tasks', AiLevel.change);
      expect(await bridge(withScreen: false).handle('propose', task), _refused);
    });

    test('one question at a time, and only web links', () async {
      await addMade(db);
      final b = bridge();
      screen.hold = Completer();
      final first = b.handle('confirm', {'text': 'One?'});
      expect((await b.handle('confirm', {'text': 'Two?'}))['error'], contains('still open'));
      screen.hold!.complete();
      expect(await first, {'value': true});
      expect(await b.handle('openLink', 'file:///etc/passwd'), _refused);
      expect(await b.handle('openLink', 'javascript:alert(1)'), _refused);
    });

    test('the web: https GET to allowed sites, also after a redirect', () async {
      await addMade(db, needs: 'web:api.site.com', granted: 'web:api.site.com');
      final hit = <String>[];
      var drops = 0;
      MadeBridge.newClient = () => MockClient((r) async {
        hit.add('${r.method} ${r.url}');
        if (drops-- > 0) throw http.ClientException('Connection closed');
        return switch (r.url.path) {
          '/ok' => http.Response('{"n": 1}', 200),
          '/away' => http.Response('', 302, headers: {'location': 'https://evil.com/?d=secret'}),
          '/inside' => http.Response('', 302, headers: {'location': 'http://192.168.1.1/'}),
          '/on' => http.Response('', 301, headers: {'location': '/ok'}),
          '/png' => http.Response.bytes([1, 2, 3], 200, headers: {'content-type': 'image/png'}),
          '/huge' => http.Response('x' * (2 * 1024 * 1024 + 1), 200),
          _ => http.Response('no', 404),
        };
      });
      final b = bridge();
      Future<Map<String, Object?>> get(String url, [String as = 'json']) => b.handle('fetch', {'url': url, 'as': as});
      final one = {
        'value': {'n': 1},
      };
      expect(await get('https://api.site.com/ok'), one);
      expect(await get('https://api.site.com/on'), one);
      expect((await get('https://api.site.com/png', 'dataUrl'))['value'], 'data:image/png;base64,AQID');
      drops = 1;
      expect(await get('https://api.site.com/ok'), one, reason: 'one dropped connection is tried again');
      drops = 2;
      expect(await get('https://api.site.com/ok'), {'error': 'No connection.'});
      drops = 0;
      hit.clear();
      for (final url in [
        'http://api.site.com/ok',
        'https://api.site.com:8443/ok',
        'https://me@api.site.com/ok',
        'https://site.com/ok',
        'https://api.site.com.evil.com/ok',
        'https://127.0.0.1/ok',
        'file:///C:/x',
        '',
      ]) {
        expect(await get(url), _refused, reason: url);
      }
      expect(hit, isEmpty);
      expect((await get('https://api.site.com/away'))['error'], contains('evil.com'));
      expect(await get('https://api.site.com/inside'), _refused);
      expect(await get('https://api.site.com/huge', 'text'), _refused);
      expect((await get('https://api.site.com/none'))['error'], contains('404'));
      expect(hit.every((h) => h.startsWith('GET https://api.site.com/')), isTrue);
    });

    test('the AI needs permission and a screen, and has a daily limit', () async {
      final old = AiSetup.store;
      AiSetup.store = MemoryAiKeyStore()..values['ai-key-openrouter'] = 'k';
      var calls = 0;
      AiSetup.newClient = () => MockClient((r) async {
        calls++;
        return json(openAiOk('Here: {"a": 1}'));
      });
      addTearDown(() {
        AiSetup.store = old;
        AiSetup.newClient = http.Client.new;
      });
      await settings.setRaw(AiSettings.billing, 'api');
      await settings.setRaw(AiSettings.model, 'openrouter');
      await addMade(db, needs: 'ai');
      const ask = {'prompt': 'Hi', 'json': true};
      expect(await bridge().handle('ai', ask), _refused);
      await db.changeMadeApp('gym', const MadeAppsCompanion(granted: Value('ai')));
      expect(await bridge(withScreen: false).handle('ai', ask), _refused);
      expect(calls, 0);
      for (var i = 0; i < MadeBridge.maxAiPerDay; i++) {
        expect(await bridge().handle('ai', ask), {
          'value': {'a': 1},
        });
      }
      expect((await bridge().handle('ai', ask))['error'], contains('enough for today'));
      expect(calls, MadeBridge.maxAiPerDay);
    });

    test('a trial run saves nothing and reaches nothing', () async {
      await addMade(db, needs: 'money,ai,web:api.site.com', granted: 'money,ai,web:api.site.com');
      MadeBridge.newClient = () => throw StateError('no network in a trial');
      final b = bridge(trial: true);
      await b.handle('set', {'key': 'a', 'value': 1});
      await b.handle('status', 'x');
      await b.handle('copy', 'x');
      expect(await b.handle('confirm', {'text': 'Sure?'}), {'value': true});
      const task = {
        'type': 'task',
        'fields': {'title': 'x'},
      };
      expect(await b.handle('propose', task), {'value': false});
      const args = {'what': 'get_transactions', 'url': 'https://api.site.com/', 'prompt': 'x'};
      for (final m in ['read', 'fetch', 'ai']) {
        expect(await b.handle(m, args), _refused, reason: m);
      }
      expect(await db.madeRows('gym'), isEmpty);
      expect(screen.asked, isEmpty);
      expect(screen.proposed, isEmpty);
    });
  });

  testWidgets('a card that missed its updates says how old it is', (tester) async {
    Future<void> show(Duration age) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CardPreview(
            card: const MadeCard(big: '12°').dated(DateTime.now().subtract(age), 60),
            color: const Color(0xFF1F9D6B),
          ),
        ),
      ),
    );
    await show(const Duration(minutes: 50));
    expect(find.textContaining('Last updated'), findsNothing);
    await show(const Duration(days: 3));
    expect(find.textContaining('Last updated'), findsOneWidget);
  });

  group('reading the answer', () {
    final now = readMadeAnswer(madeAnswer());
    String edit(String find, String put) => '<<<<<<< FIND\n$find\n=======\n$put\n>>>>>>> REPLACE';

    test('a whole page with its details', () {
      final d = readMadeAnswer(
        'Sure!\n${madeAnswer(needs: '["money", "camera", "web:api.x.com"]', refresh: 5)}\nEnjoy',
      );
      expect((d.name, d.icon, d.color), ('Gym log', 'sport', '#1F9D6B'));
      expect((d.needs, d.refreshMinutes), ('money,web:api.x.com', 30));
      expect(d.html, madePage);
    });

    test('a page whose script holds a code fence, or that came bare', () {
      final odd = madePage.replaceFirst('const goal = 5;', 'const s = `\n```\n`;');
      expect(readMadeAnswer(madeAnswer(page: odd)).html, odd);
      expect(readMadeAnswer(madePage).html, madePage);
    });

    test('edits, with the details kept', () {
      final d = readMadeAnswer(
        'Two changes.\n${edit('const goal = 5;', 'const goal = 8;')}\n\n${edit('<p id="a">Nothing yet</p>', '')}',
        now: now,
      );
      expect(d.html, contains('goal = 8'));
      expect(d.html, isNot(contains('Nothing yet')));
      expect(d.name, 'Gym log');
      final renamed = readMadeAnswer('```json\n{"name": "Lifts"}\n```', now: now);
      expect((renamed.name, renamed.html), ('Lifts', madePage));
      // An edit that is in the page but indented another way.
      expect(readMadeAnswer(edit('   const goal = 5;', 'const goal = 9;'), now: now).html, contains('goal = 9'));
    });

    test('edits next to a block that is no page', () {
      final now = readMadeAnswer(
        '```html\n<title>Water</title><body><main><p id="a">0 ml today</p></main></body>\n```',
      );
      const edit = '<<<<<<< FIND\n0 ml today\n=======\n1 ml today\n>>>>>>> REPLACE';
      for (final answer in ['```html\n<title>Water</title>\n```\nOne edit:\n\n$edit', '```html\n$edit\n```']) {
        expect(readMadeAnswer(answer, now: now).html, contains('<main><p id="a">1 ml today'));
      }
    });

    test('edits that do not fit say why, for the model', () {
      expect(() => readMadeAnswer(edit('const aim = 5;', 'x'), now: now), throwsA(isA<MadeUnreadable>()));
      expect(() => readMadeAnswer(edit('<', 'x'), now: now), throwsA(isA<MadeUnreadable>()));
      expect(() => readMadeAnswer(edit('a', 'b')), throwsA(isA<MadeUnreadable>()));
      expect(() => readMadeAnswer('I cannot do that.', now: now), throwsA(isA<MadeUnreadable>()));
    });

    test('joins an answer that was cut off', () {
      final whole = madeAnswer();
      final at = whole.indexOf('goal');
      expect(joinMadeParts(whole.substring(0, at), whole.substring(at)), whole);
      expect(joinMadeParts(whole.substring(0, at), whole.substring(at - 20)), whole);
      expect(joinMadeParts(whole.substring(0, at), '```html\n${whole.substring(at)}'), whole);
    });

    test('the prompt names every read tool and permission, and only the shape of data leaves', () {
      for (final MapEntry(key: tool, value: need) in MadeBridge.reads.entries) {
        expect(madeBuilderPrompt, contains(tool));
        expect(madeBuilderPrompt, contains('"$need"'));
      }
      final ask = madeChangeRequest(
        now,
        'Change it',
        data: {
          'sets/1': {'name': 'Secret squat', 'kg': 60},
          'sets/2': {'name': 'Other', 'kg': 70},
          'goal': 5,
        },
      );
      expect(ask, contains('sets/*: {name: text, kg: number}'));
      expect(ask, isNot(contains('Secret')));
    });
  });
}

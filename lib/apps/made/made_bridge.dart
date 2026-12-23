import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show ImageDescriptor, ImmutableBuffer;

import 'package:drift/drift.dart' show Variable;
import 'package:http/http.dart' as http;

import '../../core/db/database.dart';
import '../../core/diagnostics.dart';
import '../../core/format.dart';
import '../../core/settings.dart';
import '../ai/agent_activity.dart';
import '../ai/ai_service.dart';
import '../ai/ai_usage.dart';
import '../ai/hub_agent.dart';
import '../ai/hub_tools.dart';
import 'made_card.dart';
import 'made_model.dart';

/// What a page asks of the screen it is on. A background update has no screen, so there these are refused.
abstract class MadeScreen {
  void toast(String text);
  Future<bool> confirm(String text, {required String yes, required bool danger});
  Future<String?> prompt(String text, {required String value, required bool number});
  Future<void> copy(String text);
  Future<bool> openLink(Uri url);
  void haptic();

  /// Shows the change on a card and saves it when the owner agrees. Returns whether it was saved.
  Future<bool> propose(AgentAction action);
}

class MadeRefused implements Exception {
  const MadeRefused(this.message);
  final String message;
}

/// Answers the calls a made app sends from its sandbox.
///
/// The page is untrusted: a model wrote it, and what it shows may come from the web. So every check is here and
/// not in the page. It can only touch its own data, read the parts of Ember the owner allowed, and reach the
/// sites the owner allowed; changing anything else in Ember always takes a tap.
class MadeBridge {
  MadeBridge({
    required this.db,
    required this.settings,
    required this.uid,
    this.screen,
    this.trial = false,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  final AppDatabase db;
  final AppSettings settings;
  final String uid;
  final MadeScreen? screen;

  /// The check after a build: nothing is saved and nothing leaves the device.
  final bool trial;
  final DateTime Function() clock;

  /// Swapped for a MockClient in tests.
  static http.Client Function() newClient = http.Client.new;

  final problems = <String>[];
  final ready = Completer<void>();
  final tried = Completer<void>();
  Completer<bool>? refreshed;

  /// The page stopped answering, so the engine it blocks has to be ended.
  bool froze = false;
  void Function(String problem)? onProblem;
  void Function()? onHostReady;

  /// What the page itself last wrote, by key, so its own changes are not sent back to it as news.
  final own = <String, String?>{};
  bool _asking = false;

  /// Ends when everything the page saved so far is in the database.
  Future<void> _last = Future.value();

  static const maxAiPerDay = 40;

  /// Which permission each read tool needs.
  static const reads = {
    'get_calendar': 'calendar',
    'get_tasks': 'tasks',
    'get_transactions': 'money',
    'get_money_summary': 'money',
    'get_recurring': 'money',
    'get_accounts': 'money',
    'get_savings': 'money',
    'get_investments': 'money',
    'search_notes': 'notes',
    'get_habits': 'habits',
    'get_shopping_list': 'shopping',
    'get_spaces': 'spaces',
    'get_work_log': 'spaces',
    'get_applications': 'spaces',
    'get_weather': 'weather',
  };

  /// Changes a page may propose. Editing and deleting what is already there stay with the owner.
  static const proposals = {
    'task',
    'event',
    'note',
    'shopping',
    'expense',
    'income',
    'habit',
    'work_day',
    'alarm',
    'timer',
  };

  /// One call from the page: {value} or {error}, never a throw.
  Future<Map<String, Object?>> handle(String method, Object? args) async {
    try {
      final run = _run(method, args);
      if (const {'set', 'remove', 'status', 'card'}.contains(method)) {
        _last = Future.wait([_last, run.then((_) {}, onError: (_) {})]);
      }
      return {'value': await run};
    } on MadeRefused catch (e) {
      return {'error': e.message};
    } on AiException catch (e) {
      return {'error': e.message};
    } catch (e, st) {
      Diagnostics.instance.record(e, st, where: 'made app $method');
      return {'error': 'Ember could not do that.'};
    }
  }

  Future<Object?> _run(String method, Object? args) async {
    final m = args is Map ? args.cast<String, Object?>() : const <String, Object?>{};
    switch (method) {
      case 'hostReady':
        onHostReady?.call();
        return null;
      case 'ready':
        if (!ready.isCompleted) ready.complete();
        return null;
      case 'tried':
        if (!tried.isCompleted) tried.complete();
        return null;
      case 'refreshed':
        await _last;
        final r = refreshed;
        if (r != null && !r.isCompleted) r.complete(args == true);
        return null;
      case 'problem':
        final text = _clip('$args', 600);
        if (problems.length < 20 && !problems.contains(text)) {
          problems.add(text);
          onProblem?.call(text);
        }
        return null;
      case 'set':
        return _set('${m['key'] ?? ''}', m['value']);
      case 'remove':
        return _remove('${m['key'] ?? ''}');
      case 'status':
        if (!trial) {
          await _app();
          await db.setMadeValue(uid, madeStatusKey, _clip('${args ?? ''}', 60));
        }
        return null;
      case 'card':
        final card = args == null ? null : MadeCard.read(args);
        final photo = card?.photo;
        if (photo != null && !await _fitsCard(photo)) {
          throw const MadeRefused('That picture cannot be shown on a card. Draw it smaller on a canvas first.');
        }
        if (!trial) {
          await _app();
          await (card == null || card.isEmpty
              ? db.removeMadeValue(uid, madeCardKey)
              : db.setMadeValue(uid, madeCardKey, card.toJson()));
        }
        return null;
      case 'read':
        return _read('${m['what'] ?? ''}', m['args']);
      case 'fetch':
        return _fetch('${m['url'] ?? ''}', '${m['as'] ?? 'json'}');
      case 'ai':
        return _ai('${m['prompt'] ?? ''}', json: m['json'] == true);
      case 'propose':
        return _propose('${m['type'] ?? ''}', m['fields']);
      case 'toast':
        screen?.toast(_clip('$args', 200));
        return null;
      case 'haptic':
        screen?.haptic();
        return null;
      case 'copy':
        if (!trial) await _onScreen.copy(_clip('$args', 100000));
        return null;
      case 'confirm':
        if (trial) return true;
        return _one(
          () => _onScreen.confirm(
            _clip('${m['text'] ?? ''}', 600),
            yes: _clip('${m['yes'] ?? 'OK'}', 24),
            danger: m['danger'] == true,
          ),
        );
      case 'prompt':
        if (trial) return m['number'] == true ? '5' : 'Test';
        return _one(
          () => _onScreen.prompt(
            _clip('${m['text'] ?? ''}', 300),
            value: _clip('${m['value'] ?? ''}', 2000),
            number: m['number'] == true,
          ),
        );
      case 'openLink':
        if (trial) return false;
        final uri = Uri.tryParse('$args');
        if (uri == null || !(uri.isScheme('https') || uri.isScheme('http')) || uri.host.isEmpty) {
          throw const MadeRefused('That is not a web link.');
        }
        return _one(() => _onScreen.openLink(uri));
    }
    throw MadeRefused('There is no ember.$method.');
  }

  /// A small file can still unpack into a picture that fills the memory, so its size is read first.
  static Future<bool> _fitsCard(Uint8List bytes) async {
    try {
      final buffer = await ImmutableBuffer.fromUint8List(bytes);
      final d = await ImageDescriptor.encoded(buffer);
      final ok = d.width * d.height <= 2000 * 2000;
      d.dispose();
      buffer.dispose();
      return ok;
    } catch (_) {
      return false;
    }
  }

  MadeScreen get _onScreen => screen ?? (throw const MadeRefused('Ember is not showing this app right now.'));

  /// One question at a time, so a page cannot bury the owner in dialogs.
  Future<T> _one<T>(Future<T> Function() ask) async {
    if (_asking) throw const MadeRefused('Another question is still open.');
    _asking = true;
    try {
      return await ask();
    } finally {
      _asking = false;
    }
  }

  Future<MadeApp> _app() async => await db.madeApp(uid) ?? (throw const MadeRefused('This app is gone.'));

  Future<void> _need(String id) async {
    if (!(await _app()).allows(id)) throw MadeRefused('${MadeNeed.parse(id)!.title} is not allowed for this app.');
  }

  // Its own data

  static void _checkKey(String key) {
    if (key.isEmpty || key.length > 200 || key.startsWith('~')) throw const MadeRefused('That key cannot be used.');
  }

  Future<Object?> _set(String key, Object? value) async {
    _checkKey(key);
    final json = jsonEncode(value);
    if (json.length > madeMaxValue) throw const MadeRefused('That is too much to save in one item.');
    if (trial) return null;
    await _app();
    final others = await db
        .customSelect(
          'SELECT COUNT(*) AS n, COALESCE(SUM(LENGTH(value)), 0) AS size FROM made_data WHERE app = ? AND "key" <> ?',
          variables: [Variable.withString(uid), Variable.withString(key)],
        )
        .getSingle();
    if (others.read<int>('n') >= madeMaxKeys || others.read<int>('size') + json.length > madeMaxTotal) {
      throw const MadeRefused('This app has no room left to save more.');
    }
    own[key] = json;
    await db.setMadeValue(uid, key, value);
    return null;
  }

  Future<Object?> _remove(String key) async {
    _checkKey(key);
    if (trial) return null;
    own[key] = null;
    await db.removeMadeValue(uid, key);
    return null;
  }

  // The rest of Ember

  Future<Object?> _read(String what, Object? args) async {
    final need = reads[what];
    if (need == null) throw MadeRefused('There is nothing called $what to read.');
    if (trial) throw const MadeRefused('Not allowed yet.');
    await _need(need);
    if (need == 'money' && hideMoneyAmounts) throw const MadeRefused('Amounts are hidden in Ember right now.');
    final tools = HubTools(db, currency: settings.currency, writes: false, numbers: true, clock: clock);
    final out = jsonDecode(await tools.run(what, args is Map ? Map<String, dynamic>.from(args) : {}));
    if (out is Map && out['error'] is String) throw MadeRefused(out['error'] as String);
    return out;
  }

  Future<Object?> _propose(String type, Object? fields) async {
    if (!proposals.contains(type)) throw MadeRefused('An app cannot propose "$type".');
    if (trial) return false;
    if (blockedAgentAreas(settings).contains(agentAreaOf(type))) {
      throw const MadeRefused('Changes to this part of Ember are switched off.');
    }
    final action = AgentAction(type, fields is Map ? Map<String, dynamic>.from(fields) : {});
    if (!action.valid) throw const MadeRefused('Something needed is missing.');
    final problem = await action.resolve(db, now: clock());
    if (problem != null) throw MadeRefused(problem);
    return _one(() => _onScreen.propose(action));
  }

  // The web

  Future<Object?> _fetch(String url, String as, {bool retry = true}) async {
    if (trial) throw const MadeRefused('No connection.');
    final app = await _app();
    final allowed = {
      for (final n in app.needList)
        if (n.isWeb && app.grantedIds.contains(n.id)) n.host,
    };
    var uri = Uri.tryParse(url.trim());
    // Phones drop a connection now and then, so a first failure gets one more try.
    Future<Object?> again(Object e, StackTrace st) async {
      if (retry) {
        await Future<void>.delayed(const Duration(milliseconds: 800));
        return _fetch(url, as, retry: false);
      }
      Diagnostics.instance.record(e, st, where: 'made app fetch');
      throw const MadeRefused('No connection.');
    }

    final client = newClient();
    try {
      for (var hop = 0; hop < 4; hop++) {
        if (uri == null || !uri.isScheme('https') || uri.userInfo.isNotEmpty || uri.port != 443) {
          throw const MadeRefused('Only https web addresses work.');
        }
        final host = uri.host.toLowerCase();
        if (!MadeNeed.publicHost(host) || !allowed.contains(host)) {
          throw MadeRefused('$host is not allowed for this app.');
        }
        // Followed by hand, so a redirect cannot lead somewhere that was not allowed.
        final req = http.Request('GET', uri)
          ..followRedirects = false
          ..headers['accept'] = as == 'json' ? 'application/json' : '*/*'
          ..headers['user-agent'] = 'Ember';
        final res = await client.send(req).timeout(const Duration(seconds: 20));
        if (res.statusCode >= 300 && res.statusCode < 400) {
          final to = res.headers['location'];
          uri = to == null ? null : uri.resolve(to);
          continue;
        }
        if (res.statusCode >= 400) throw MadeRefused('$host answered with error ${res.statusCode}.');
        final bytes = <int>[];
        await for (final chunk in res.stream.timeout(const Duration(seconds: 20))) {
          bytes.addAll(chunk);
          if (bytes.length > 2 * 1024 * 1024) throw const MadeRefused('That page is too big.');
        }
        if (as == 'dataUrl') {
          final type = (res.headers['content-type'] ?? '').split(';').first.trim();
          if (!type.startsWith('image/')) throw const MadeRefused('That is not a picture.');
          return 'data:$type;base64,${base64Encode(bytes)}';
        }
        final text = utf8.decode(bytes, allowMalformed: true);
        if (as == 'text') return text;
        try {
          return jsonDecode(text);
        } on FormatException {
          throw MadeRefused('$host did not send JSON.');
        }
      }
      throw const MadeRefused('Too many redirects.');
    } on TimeoutException {
      throw const MadeRefused('That took too long.');
    } on IOException catch (e, st) {
      return again(e, st);
    } on http.ClientException catch (e, st) {
      return again(e, st);
    } finally {
      client.close();
    }
  }

  // The AI

  static const aiCountKey = 'made.ai';

  Future<Object?> _ai(String prompt, {required bool json}) async {
    if (trial) throw const MadeRefused('No connection.');
    if (screen == null) throw const MadeRefused('The AI only answers while the app is open.');
    await _need('ai');
    if (!settings.aiEnabled) throw const MadeRefused('AI help is switched off in Ember.');
    if (prompt.trim().isEmpty || prompt.length > 20000) throw const MadeRefused('That question is empty or too long.');
    return _one(() async {
      // A cap per app per day, so a page in a loop cannot run up a bill.
      final today = AppDatabase.dayKey(clock());
      var counts = <String, Object?>{};
      try {
        final saved = jsonDecode(settings.raw(aiCountKey) ?? '{}');
        if (saved is Map && saved['day'] == today) counts = saved.cast<String, Object?>();
      } catch (_) {}
      final used = (counts[uid] as num?)?.toInt() ?? 0;
      if (used >= maxAiPerDay) throw const MadeRefused('This app has asked the AI enough for today.');
      await settings.setRaw(aiCountKey, jsonEncode({...counts, 'day': today, uid: used + 1}), quiet: true);
      final ai = AiSetup(settings);
      try {
        if (!await ai.apiReady()) throw const MadeRefused('Set up the AI in Ember first.');
        final r = await ai.ask(
          [AiMessage('user', prompt)],
          system: json
              ? 'You answer inside a small app. Reply with valid JSON only: no other words and no code fence.'
              : 'You answer inside a small app. Be short and plain. No headings.',
          // This permission is for the AI, not for what Ember knows: the agent on the computer may not look anything up.
          onlyWords: true,
        );
        await AiUsage(settings).record(r.model ?? ai.modelId, r.inputTokens, r.outputTokens, r.cost);
        if (!json) return r.text;
        final body = RegExp(r'[\[{][\s\S]*[\]}]').firstMatch(r.text)?.group(0);
        try {
          return jsonDecode(body ?? r.text);
        } on FormatException {
          throw const MadeRefused('The AI did not answer in the right form. Try again.');
        }
      } finally {
        ai.close();
      }
    });
  }

  static String _clip(String s, int n) => s.length > n ? s.substring(0, n) : s;
}

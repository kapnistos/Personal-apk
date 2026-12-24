import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show ImageDescriptor, ImmutableBuffer;

import 'package:http/http.dart' as http;

import '../../core/ai_access.dart';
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

  /// How often a page may ask, so one in a loop cannot wear out the phone, a website or the owner. Far more than an
  /// app that works needs: an import may save everything it is allowed to keep at once.
  late final _budgets = <String, _Budget>{
    'set': _Budget(2 * madeMaxKeys, 20),
    'remove': _Budget(2 * madeMaxKeys, 20),
    'status': _Budget(100, 2),
    'card': _Budget(100, 2),
    'fetch': _Budget(100, 2),
    'read': _Budget(200, 5),
    'toast': _Budget(6, 0.5),
    'copy': _Budget(6, 0.5),
    'haptic': _Budget(20, 5),
  };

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
      if (!(_budgets[method]?.take(clock()) ?? true)) throw const MadeRefused('This app asks for that too often.');
      if (!const {'set', 'remove', 'status', 'card'}.contains(method)) return {'value': await _run(method, args)};
      // One after the other, in the order the page asked. A page does not wait for its answers, so a record that is
      // added and removed right away would otherwise be removed first and then stay.
      final run = _last.then((_) => _run(method, args));
      _last = run.then((_) {}, onError: (_) {});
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
        // Only once: the page itself can send this too, and would start over and over.
        final open = onHostReady;
        onHostReady = null;
        open?.call();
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
          final line = _clip('${args ?? ''}', 60);
          if (await db.madeValueJson(uid, madeStatusKey) != jsonEncode(line)) {
            await db.setMadeValue(uid, madeStatusKey, line);
          }
        }
        return null;
      case 'card':
        final card = args == null ? null : MadeCard.read(args);
        final photo = card?.photo;
        if (photo != null && !await _fitsCard(photo)) {
          throw const MadeRefused('That picture cannot be shown on a card. Draw it smaller on a canvas first.');
        }
        if (!trial) {
          final app = await _app();
          await (card == null || card.isEmpty ? db.removeMadeValue(uid, madeCardKey) : _saveCard(app, card));
        }
        return null;
      case 'read':
        return _read('${m['what'] ?? ''}', m['args']);
      case 'fetch':
        return _inSlot(() => _fetch('${m['url'] ?? ''}', '${m['as'] ?? 'json'}'));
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
        return _ask(
          () => _onScreen.confirm(
            _clip('${m['text'] ?? ''}', 600),
            yes: _clip('${m['yes'] ?? 'OK'}', 24),
            danger: m['danger'] == true,
          ),
        );
      case 'prompt':
        if (trial) return m['number'] == true ? '5' : 'Test';
        return _ask(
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
        if (uri.toString().length > 2000) throw const MadeRefused('That link is too long.');
        return _ask(() => _onScreen.openLink(uri));
    }
    throw MadeRefused('There is no ember.$method.');
  }

  /// Saves the card when it says something new. An app writes the same one every time it opens, and each write goes
  /// to the other devices.
  Future<void> _saveCard(MadeApp app, MadeCard card) async {
    final json = await db.madeValueJson(uid, madeCardKey);
    MadeCard? old;
    try {
      old = json == null ? null : MadeCard.read(jsonDecode(json));
    } catch (_) {}
    var next = card.dated(null, 0);
    if (app.refreshMinutes > 0) next = next.dated(_fresh ?? old?.at, app.refreshMinutes);
    if (old != null && jsonEncode(old.dated(null, 0).toJson()) == jsonEncode(card.dated(null, 0).toJson())) {
      final a = old.at, b = next.at;
      final same = b == null || (a != null && b.difference(a).inMinutes.abs() < 10);
      if (same && old.every == next.every) return;
    }
    await db.setMadeValue(uid, madeCardKey, next.toJson());
  }

  /// When this page last got something from outside itself: a website or another part of Ember.
  DateTime? _fresh;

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

  int _noes = 0;
  DateTime? _closed;
  DateTime? _quietUntil;

  /// A question on screen. One that comes straight back after every "no" would keep the owner from leaving the page,
  /// so after three in a row the app has to wait.
  Future<T> _ask<T>(Future<T> Function() ask) async {
    final now = clock(), quiet = _quietUntil, closed = _closed;
    if (quiet != null && now.isBefore(quiet)) throw const MadeRefused('This app asked too many questions in a row.');
    final again = closed != null && now.difference(closed).inMilliseconds < 1000;
    final answer = await _one(ask);
    _closed = clock();
    _noes = answer == null || answer == false ? (again ? _noes + 1 : 1) : 0;
    if (_noes >= 3) {
      _noes = 0;
      _quietUntil = _closed!.add(const Duration(seconds: 30));
    }
    return answer;
  }

  Future<MadeApp> _app() async => await db.madeApp(uid) ?? (throw const MadeRefused('This app is gone.'));

  Future<void> _need(String id) async {
    if (!(await _app()).allows(id)) throw MadeRefused('${MadeNeed.parse(id)!.title} is not allowed for this app.');
  }

  // Its own data

  static void _checkKey(String key) {
    if (key.isEmpty || key.length > 200 || key.startsWith('~')) throw const MadeRefused('That key cannot be used.');
  }

  var _room = (0, 0);
  DateTime? _countedAt;

  Future<Object?> _set(String key, Object? value) async {
    _checkKey(key);
    final json = jsonEncode(value);
    if (json.length > madeMaxValue) throw const MadeRefused('That is too much to save in one item.');
    if (trial) return null;
    await _app();
    final before = await db.madeValueJson(uid, key);
    if (before == json) return null;
    // Counted once and kept up to date here, as an import saves thousands of records in a row. Counted again after a
    // moment, because sync and the assistant write too.
    final now = clock(), at = _countedAt;
    if (at == null || now.difference(at).inSeconds.abs() >= 2) {
      _room = await db.madeRoom(uid);
      _countedAt = now;
    }
    final keys = _room.$1 + (before == null ? 1 : 0), size = _room.$2 + json.length - (before?.length ?? 0);
    if (keys > madeMaxKeys || size > madeMaxTotal) {
      throw const MadeRefused('This app has no room left to save more.');
    }
    _room = (keys, size);
    own[key] = json;
    await db.setMadeValue(uid, key, value);
    return null;
  }

  Future<Object?> _remove(String key) async {
    _checkKey(key);
    if (trial) return null;
    own[key] = null;
    _countedAt = null;
    await db.removeMadeValue(uid, key);
    return null;
  }

  // The rest of Ember

  /// The part of Ember behind a permission of an app (see [aiAreas]); null for the AI itself and for websites.
  static String? _areaOf(String need) => switch (need) {
    'habits' => 'tasks',
    _ => aiAreaById(need)?.id,
  };

  Future<Object?> _read(String what, Object? args) async {
    final need = reads[what];
    if (need == null) throw MadeRefused('There is nothing called $what to read.');
    if (trial) throw const MadeRefused('Not allowed yet.');
    await _need(need);
    // An AI wrote this app, so what the owner closed for the AI is closed for the app as well.
    final access = aiAccessOf(settings), area = _areaOf(need)!;
    if (!access.reads(area)) {
      throw MadeRefused('${aiAreaById(area)!.title} is switched off for AI, and for apps it made. See AI settings.');
    }
    if (need == 'money' && hideMoneyAmounts) throw const MadeRefused('Amounts are hidden in Ember right now.');
    final tools = HubTools(db, access: access, currency: settings.currency, writes: false, numbers: true, clock: clock);
    final out = jsonDecode(await tools.run(what, args is Map ? Map<String, dynamic>.from(args) : {}));
    if (out is Map && out['error'] is String) throw MadeRefused(out['error'] as String);
    _fresh = clock();
    return out;
  }

  Future<Object?> _propose(String type, Object? fields) async {
    if (!proposals.contains(type)) throw MadeRefused('An app cannot propose "$type".');
    if (trial) return false;
    if (!aiAccessOf(settings).changes(agentAreaOf(type))) {
      throw const MadeRefused('Changes to this part of Ember are switched off.');
    }
    final action = AgentAction(type, fields is Map ? Map<String, dynamic>.from(fields) : {});
    if (!action.valid) throw const MadeRefused('Something needed is missing.');
    final problem = await action.resolve(db, now: clock());
    if (problem != null) throw MadeRefused(problem);
    return _ask(() => _onScreen.propose(action));
  }

  // The web

  /// How many answers are on their way, and who waits for a place. Each may be 2 MB.
  int _fetching = 0;
  final _waiting = <Completer<void>>[];

  Future<Object?> _inSlot(Future<Object?> Function() get) async {
    if (_fetching >= 6) {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    } else {
      _fetching++;
    }
    try {
      final out = await get();
      _fresh = clock();
      return out;
    } finally {
      // The place goes straight to the next one.
      _waiting.isEmpty ? _fetching-- : _waiting.removeAt(0).complete();
    }
  }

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
    // A site that sends a little every few seconds would otherwise never end.
    final spent = Stopwatch()..start();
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
          final next = to == null ? null : Uri.tryParse(to);
          uri = next == null ? null : uri.resolveUri(next);
          continue;
        }
        if (res.statusCode >= 400) throw MadeRefused('$host answered with error ${res.statusCode}.');
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in res.stream.timeout(const Duration(seconds: 20))) {
          bytes.add(chunk);
          if (spent.elapsed.inSeconds >= 60) throw TimeoutException(null);
          if (bytes.length > 2 * 1024 * 1024) throw const MadeRefused('That page is too big.');
        }
        if (as == 'dataUrl') {
          final type = (res.headers['content-type'] ?? '').split(';').first.trim();
          if (!type.startsWith('image/')) throw const MadeRefused('That is not a picture.');
          return 'data:$type;base64,${base64Encode(bytes.takeBytes())}';
        }
        final text = utf8.decode(bytes.takeBytes(), allowMalformed: true);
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
    // The question can hold anything the app saved, also what it read from Ember earlier. Ember cannot tell which, so an
    // app that uses a part the AI may not read cannot ask the AI at all.
    final access = aiAccessOf(settings);
    final shut = {
      if (!access.reads('apps')) 'apps',
      for (final n in (await _app()).needList)
        if (_areaOf(n.id) case final area? when !access.reads(area)) area,
    };
    if (shut.isNotEmpty) {
      throw MadeRefused(
        'This app can\'t ask the AI while ${shut.map((a) => aiAreaById(a)!.title).join(' and ')} is switched off for AI. '
        'See AI settings.',
      );
    }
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

/// So many calls at once, and [perSecond] after that.
class _Budget {
  _Budget(this.burst, this.perSecond) : _left = burst.toDouble();
  final int burst;
  final double perSecond;
  double _left;
  DateTime? _at;

  bool take(DateTime now) {
    final past = _at == null ? 0 : now.difference(_at!).inMilliseconds;
    _at = now;
    if (past > 0) _left = math.min(burst.toDouble(), _left + past / 1000 * perSecond);
    if (_left < 1) return false;
    _left--;
    return true;
  }
}

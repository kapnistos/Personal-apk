import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';

import '../../core/db/database.dart';
import '../../core/diagnostics.dart';
import '../../core/settings.dart';
import '../ai/agent_activity.dart';
import '../ai/ai_service.dart';
import '../ai/ai_usage.dart';
import '../ai/claude_code.dart' show ClaudePlanUnavailable;
import 'made_model.dart';
import 'made_prompt.dart';
import 'made_runner.dart';

enum MadeStage {
  writing('Writing the app…'),
  checking('Trying it out…'),
  fixing('Fixing a problem it found…'),
  failed('');

  const MadeStage(this.label);
  final String label;
}

/// One app being built or changed.
class MadeJob {
  MadeJob(this.uid, this.ask, {required this.change}) : started = DateTime.now();
  final String uid;

  /// What the app is called, once that is known.
  String name = '';

  /// What was asked for, in the owner's words.
  final String ask;

  /// A change to an app that works, rather than a first build.
  final bool change;
  final DateTime started;
  MadeStage stage = MadeStage.writing;
  String error = '';
  bool _stopped = false;
  AiSetup? _ai;
  AppSettings? _settings;

  bool get running => stage != MadeStage.failed;
}

/// Which model builds apps. Empty follows the chat, except that the Claude plan builds with Sonnet: the chat's
/// Haiku writes pages that need too many repairs. Otherwise a Claude Code name, one of [aiModels], or an
/// OpenRouter id; those go through a key of their own, whatever the chat uses.
const madeModelKey = 'made.model';

AiModelChoice? madeModelChoice(AppSettings s) {
  final ai = AiSetup(s);
  final own = s.raw(madeModelKey)?.trim() ?? '';
  // Meta's models think as long as they can unless told otherwise, which is most of the wait.
  final effort = own.contains('muse-') || own.startsWith('meta.') ? 'medium' : null;
  if (own.contains('/')) return AiModelChoice(model: aiModelById('openrouter'), modelId: own, effort: effort);
  final direct = aiModels.where((m) => m.id == own).firstOrNull;
  if (direct != null) return AiModelChoice(model: direct, effort: effort);
  // The agent on the computer and the Claude app cannot write a page, so those build with Claude Code.
  if (!ai.useApi) {
    final alias = const {'haiku', 'sonnet', 'opus'}.contains(own) ? own : (ai.planAlias == 'opus' ? 'opus' : 'sonnet');
    return AiModelChoice(planAlias: alias);
  }
  return null;
}

/// Builds and changes apps in the background: ask the model, try the page out of sight, let the model repair
/// what broke, and only then save it. Leaving the screen does not stop it.
class MadeBuilds extends ChangeNotifier {
  MadeBuilds._();
  static final instance = MadeBuilds._();

  static const maxRepairs = 2;
  static const _wait = Duration(minutes: 8);

  final _jobs = <String, MadeJob>{};
  MadeJob? job(String uid) => _jobs[uid];
  List<MadeJob> get running => [
    for (final j in _jobs.values)
      if (j.running) j,
  ];

  /// Builds under way on this device, kept so one that was cut short can start again.
  static const pendingKey = 'made.pending';
  static const _resumeFor = Duration(days: 1);

  static Map<String, Object?> _pending(AppSettings s) {
    try {
      return (jsonDecode(s.raw(pendingKey) ?? '{}') as Map).cast<String, Object?>();
    } catch (_) {
      return {};
    }
  }

  static Future<void> _keep(AppSettings s, String uid, Map<String, Object?>? what) {
    final all = _pending(s);
    what == null ? all.remove(uid) : all[uid] = what;
    return s.setRaw(pendingKey, jsonEncode(all), quiet: true).catchError((_) {});
  }

  /// Starts builds again that ended because Ember was closed. Once each: one that brings Ember down must not do so
  /// on every start.
  Future<void> resume(AppDatabase db, AppSettings settings) async {
    for (final MapEntry(key: uid, :value) in _pending(settings).entries.toList()) {
      if (_jobs.containsKey(uid)) continue;
      final app = await db.madeApp(uid);
      final p = value is Map ? value : const {};
      final change = p['change'] == true;
      final at = DateTime.fromMillisecondsSinceEpoch(p['at'] is int ? p['at'] as int : 0);
      if (app == null || p['again'] == true || app.built != change || DateTime.now().difference(at) > _resumeFor) {
        await _keep(settings, uid, null);
        continue;
      }
      unawaited(
        _run(
          db,
          settings,
          MadeJob(uid, '${p['ask'] ?? app.brief}', change: change),
          named: app.name != 'New app',
          problems: [for (final x in p['problems'] is List ? p['problems'] as List : const []) '$x'],
          again: true,
        ),
      );
    }
  }

  /// Told when a job ends, well or not, while its app may not be on screen.
  void Function(MadeApp app, MadeJob job)? onDone;

  static String newUid() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(36).toRadixString(36)).join();
  }

  /// Adds the app right away, so it has a place on Home while it is built, and starts building.
  Future<String> create(AppDatabase db, AppSettings settings, {String name = '', required String what}) async {
    final uid = newUid();
    final all = await db.watchMadeApps().first;
    final n = name.trim();
    await db.addMadeApp(
      MadeAppsCompanion.insert(
        uid: uid,
        name: n.isEmpty ? 'New app' : (n.length > 28 ? n.substring(0, 28).trim() : n),
        color: madeColor(null, seed: all.length),
        brief: Value(what.trim()),
        position: Value(all.isEmpty ? 0 : all.map((a) => a.position).reduce(max) + 1),
      ),
    );
    unawaited(_run(db, settings, MadeJob(uid, what.trim(), change: false), named: n.isNotEmpty));
    return uid;
  }

  /// Starts a first build again after it failed or the app was closed.
  void retry(AppDatabase db, AppSettings settings, MadeApp app) =>
      unawaited(_run(db, settings, MadeJob(app.uid, app.brief, change: false), named: app.name != 'New app'));

  void change(AppDatabase db, AppSettings settings, String uid, String ask) =>
      unawaited(_run(db, settings, MadeJob(uid, ask.trim(), change: true)));

  void repair(AppDatabase db, AppSettings settings, String uid, List<String> problems) =>
      unawaited(_run(db, settings, MadeJob(uid, 'Fix what broke', change: true), problems: problems));

  /// Stops a job. What was there before stays.
  void stop(String uid) {
    final j = _jobs.remove(uid);
    if (j == null) return;
    j._stopped = true;
    j._ai?.close();
    final settings = j._settings;
    if (settings != null) unawaited(_keep(settings, uid, null));
    notifyListeners();
  }

  void _stage(MadeJob j, MadeStage s) {
    if (j._stopped) return;
    j.stage = s;
    notifyListeners();
  }

  Future<void> _run(
    AppDatabase db,
    AppSettings settings,
    MadeJob j, {
    bool named = true,
    List<String> problems = const [],
    bool again = false,
  }) async {
    if (_jobs[j.uid]?.running ?? false) return;
    _jobs[j.uid] = j;
    j._settings = settings;
    notifyListeners();
    unawaited(
      _keep(settings, j.uid, {
        'ask': j.ask,
        'change': j.change,
        'at': j.started.millisecondsSinceEpoch,
        if (problems.isNotEmpty) 'problems': problems,
        if (again) 'again': true,
      }),
    );
    final ai = j._ai = AiSetup(settings);
    try {
      if (!settings.aiEnabled) {
        throw const AiException('AI is switched off. Turn it on under Settings, Privacy and app lock.');
      }
      final choice = madeModelChoice(settings);
      final provider = choice?.model?.provider ?? (choice == null ? ai.model.provider : null);
      if (provider != null && !provider.keyOptional && (await ai.keyFor(provider)).isEmpty) {
        throw AiException('Add your ${provider.label} key in AI settings first.');
      }
      // Changing an app sends its code and what it keeps by name. A new one is made from the owner's words alone.
      if (j.change && !aiAccessOf(settings).reads('apps')) {
        throw const AiException('Your apps is switched off for AI. Switch it on under AI settings to change an app.');
      }
      final app = await db.madeApp(j.uid);
      if (app == null) throw const AiException('This app is gone.');
      if (named) {
        j.name = app.name;
        notifyListeners();
      }
      final before = _draftOf(app);
      final data = j.change ? await db.madeValues(j.uid) : const <String, Object?>{};
      final known = <String>{};
      final String first;
      if (!j.change) {
        first = madeNewRequest(named ? app.name : '', j.ask);
      } else {
        first = madeChangeRequest(
          before,
          problems.isEmpty ? 'Change it like this:\n\n${j.ask}' : madeRepairAsk(problems),
          data: data,
        );
      }
      var draft = await _ask(j, settings, first, now: j.change ? before : null);
      var left = <String>[];
      for (var round = 0; ; round++) {
        _stage(j, MadeStage.checking);
        left = await _try(db, settings, j, draft);
        // A change can work on an empty app and still trip over what is already saved in it.
        if (left.isEmpty && data.isNotEmpty && !j._stopped) {
          left = await _try(db, settings, j, draft, data: data);
          // What the page did wrong before as well is no reason to throw the change away.
          if (left.isNotEmpty && known.isEmpty) {
            known.addAll((await _try(db, settings, j, before, data: data)).map(_noLine));
          }
          left = [
            for (final p in left)
              if (!known.contains(_noLine(p)))
                'With what the user already saved in it: ${madeWithoutData(p, draft.html, data)}',
          ];
        }
        if (left.isEmpty || round >= maxRepairs || j._stopped) break;
        _stage(j, MadeStage.fixing);
        draft = await _ask(j, settings, madeChangeRequest(draft, madeRepairAsk(left)), now: draft);
      }
      if (j._stopped) return;
      // A first version with a flaw is still worth having, with a Fix button when it shows. A change that breaks
      // an app that worked is not.
      if (j.change && left.any((p) => !madeOnlyLooks(p))) {
        Diagnostics.instance.record(left.join('\n'), StackTrace.empty, where: 'made app change');
        throw const AiException(
          'The change kept breaking the app, so the version you had is still here. Try asking in other words.',
        );
      }
      final now = await db.madeApp(j.uid);
      if (now == null || j._stopped) return;
      await db.saveMadePage(
        j.uid,
        html: draft.html,
        needs: draft.needs,
        note: j.ask,
        more: MadeAppsCompanion(
          name: Value(draft.name.isEmpty || (named && !j.change) ? now.name : draft.name),
          description: Value(draft.description),
          icon: Value(draft.icon.isEmpty ? now.icon : draft.icon),
          color: Value(draft.color.isEmpty ? now.color : madeColor(draft.color, seed: now.position)),
          refreshMinutes: Value(draft.refreshMinutes),
        ),
      );
      _jobs.remove(j.uid);
      notifyListeners();
      final done = await db.madeApp(j.uid);
      if (done == null) return;
      onDone?.call(done, j);
      // Once with its own data, so its card shows something before it is first opened.
      unawaited(MadeRunner.instance.refresh(db: db, settings: settings, app: done).catchError((_) => false));
    } catch (e, st) {
      if (j._stopped) return;
      if (e is! AiException) Diagnostics.instance.record(e, st, where: 'made app');
      j.error = e is AiException ? e.message : 'Something went wrong while building. Try again.';
      _stage(j, MadeStage.failed);
      final app = await db.madeApp(j.uid);
      if (app != null) onDone?.call(app, j);
    } finally {
      ai.close();
      // A stopped job may have been followed by a new one for the same app, which keeps its own note.
      if (!j._stopped) await _keep(settings, j.uid, null);
    }
  }

  static MadeDraft _draftOf(MadeApp a) => MadeDraft(
    html: a.html,
    name: a.name,
    description: a.description,
    icon: a.icon,
    color: '#${(a.color & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
    needs: a.needs,
    refreshMinutes: a.refreshMinutes,
  );

  static String _noLine(String problem) => problem.replaceFirst(RegExp(r' \(line \d+\)$'), '');

  Future<List<String>> _try(
    AppDatabase db,
    AppSettings settings,
    MadeJob j,
    MadeDraft d, {
    Map<String, Object?> data = const {},
  }) async {
    try {
      return await MadeRunner.instance.tryOut(db: db, settings: settings, uid: j.uid, html: d.html, data: data);
    } catch (e, st) {
      // No way to run pages here: save it unchecked; problems still show when it opens.
      Diagnostics.instance.record(e, st, where: 'made app check');
      return const [];
    }
  }

  /// One answer from the model as a page, with one more go when it cannot be read.
  Future<MadeDraft> _ask(MadeJob j, AppSettings settings, String request, {MadeDraft? now}) async {
    final messages = [AiMessage('user', request)];
    for (var attempt = 0; ; attempt++) {
      final text = await _answer(j, settings, messages);
      try {
        return readMadeAnswer(text, now: now);
      } on MadeUnreadable catch (e) {
        if (attempt >= 1) {
          throw const AiException('The model did not write a working app. Try again, or pick a stronger model.');
        }
        messages
          ..add(AiMessage('assistant', text.isEmpty ? '(nothing)' : text))
          ..add(AiMessage('user', e.why));
      }
    }
  }

  /// The whole answer, asking the model to go on when it stops at the length limit.
  Future<String> _answer(MadeJob j, AppSettings settings, List<AiMessage> messages) async {
    var text = '';
    var choice = madeModelChoice(settings);
    // Where thinking counts as part of the answer, there has to be room for both.
    var limit = choice?.effort == null ? 16000 : 40000;
    for (var part = 0; part < 4; part++) {
      if (j._stopped) throw const AiException('Stopped.');
      final AiReply r;
      try {
        r = await j._ai!.ask(
          [
            ...messages,
            if (text.isNotEmpty) ...[
              AiMessage('assistant', text.trimRight()),
              const AiMessage(
                'user',
                'You were cut off. Go on from exactly the next character. Do not repeat anything, and add no words '
                    'or fence before it.',
              ),
            ],
          ],
          system: madeBuilderPrompt,
          maxTokens: limit,
          timeout: _wait,
          as: choice,
        );
      } on ClaudePlanUnavailable {
        // No Claude Code here or on the computer: a key of the owner's own works as well.
        final ai = j._ai!;
        if (ai.usePlan || choice?.planAlias == null || (await ai.keyFor(ai.model.provider)).isEmpty) rethrow;
        choice = AiModelChoice(model: ai.model);
        part--;
        continue;
      } on AiException catch (e) {
        // Some models take at most 8k tokens in one answer.
        if (limit > 8000 && e.status == 400 && e.message.contains(RegExp('token', caseSensitive: false))) {
          limit = 8000;
          part--;
          continue;
        }
        rethrow;
      }
      await AiUsage(settings).record(r.model ?? j._ai!.modelId, r.inputTokens, r.outputTokens, r.cost);
      text = text.isEmpty ? r.text : joinMadeParts(text.trimRight(), r.text);
      if (!r.cutOff) return text;
    }
    throw const AiException(
      'The app got too long to write in one go. Ask for something smaller first, then add to it.',
    );
  }
}

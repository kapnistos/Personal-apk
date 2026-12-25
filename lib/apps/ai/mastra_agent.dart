import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../../core/settings.dart';
import 'agent_activity.dart';
import '../../core/sync/sync_service.dart' show SyncService;
import 'agent_cards.dart' show blocksWithoutRowRefs, withoutRowRefs;
import 'ai_blocks.dart';
import 'ai_service.dart';
import 'hub_agent.dart' show AgentAction;

/// Why the Ember agent could not answer.
enum MastraFailure { notSetup, unreachable, refused, busy, other }

class MastraException extends AiException {
  const MastraException(super.message, this.kind);
  final MastraFailure kind;
}

/// The answer from the agent on your computer, with the changes it proposes.
class MastraAnswer {
  const MastraAnswer(this.reply, {this.actions = const [], this.blocks = const []});
  final AiReply reply;
  final List<AgentAction> actions;

  /// The laid-out answers the agent composed, drawn by the app.
  final List<AgentBlock> blocks;
}

/// Ember's agent on your own computer, built on Mastra (`server/agent` in the repo).
///
/// The service runs next to Ember in Server mode, reads the app's database there
/// with its own tools, and answers with a reply plus the changes it proposes.
/// Ember shows each change as a card; nothing is saved until the user taps it.
class MastraAgent {
  /// Swapped for a fake in tests.
  static http.Client Function() newClient = () =>
      SyncService.own(IOClient(HttpClient()..connectionTimeout = const Duration(seconds: 5)));

  /// Where the agent service answers, and with which key: the computer you sync
  /// with, or this one when it is the server. Null when sync is not set up.
  static (String, String)? route(AppSettings settings) {
    final token = settings.syncToken.trim();
    if (token.isEmpty) return null;
    if (settings.syncMode == 'client' && settings.syncUrl.trim().isNotEmpty) {
      return (SyncService.instance.addressFor(settings.syncUrl.trim()), token);
    }
    if (settings.syncMode == 'server') return ('http://127.0.0.1', token);
    return null;
  }

  static bool ready(AppSettings settings) => route(settings) != null;

  static const setupHelp =
      'The Ember agent runs on the computer that keeps your Ember data. Set up Settings → Sync, keep Ember in Server '
      'mode there, and run server/agent on that computer.';

  /// A name for one question, so a Stop can say which one it means.
  static String newAskId() => [for (var i = 0; i < 4; i++) _rand.nextInt(1 << 30).toRadixString(36)].join();
  static final _rand = Random.secure();

  static const tooOld = 'The Ember agent on your computer is an older version. Update server/agent there first.';

  /// Tells the computer behind [path] to give up on the question [id], so it is free for the next one. An older one
  /// just refuses this.
  static Future<void> sendStop(String url, String token, String path, String id, http.Client client) async {
    try {
      await client
          .post(
            SyncService.endpoint(url, path),
            headers: {'authorization': 'Bearer $token', 'content-type': 'application/json'},
            body: jsonEncode({'stop': id}),
          )
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // It also gives up by itself after a while.
    } finally {
      client.close();
    }
  }

  static const cannotObey =
      'The agent on your computer is an older version that would not keep to what you switched off for AI, so Ember '
      'did not ask it. Update server/agent there first.';

  /// Finds out whether the agent there keeps to the switches, before it gets the question: an older one would answer
  /// this too, but only says that it stopped. Gives back the answer when it is an error, which then counts as the answer
  /// to the question; null when the question may go.
  static Future<http.Response?> _refusal(String url, String token, http.Client client) async {
    final res = await client
        .post(
          SyncService.endpoint(url, '/agent'),
          headers: {'authorization': 'Bearer $token', 'content-type': 'application/json'},
          body: jsonEncode({'stop': newAskId()}),
        )
        .timeout(const Duration(seconds: 15));
    Object? j;
    try {
      j = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {}
    if (j is Map && j['obeys_access'] == true && res.statusCode == 200) return null;
    if (res.statusCode == 200 || res.statusCode == 400) {
      throw const MastraException(cannotObey, MastraFailure.notSetup);
    }
    return res;
  }

  /// Asks the agent, with [agent] true to let it propose changes.
  ///
  /// What the owner lets the AI read goes along, and the agent keeps to it. One too old for that is not asked at all
  /// while something is switched off. [mail] are the latest emails when the question is about them: only this device can
  /// reach the inbox.
  ///
  /// [plain] asks the model alone, with [system] as its instructions and none of the owner's data. [strict] refuses an
  /// answer from an agent too old to know that. When [stopped] ends first, the question is given up on, there too.
  static Future<MastraAnswer> ask(
    AppSettings settings,
    List<AiMessage> messages, {
    required bool agent,
    bool plain = false,
    bool strict = false,
    String? system,
    String? mail,
    Future<void>? stopped,
    http.Client? client,
    Duration timeout = const Duration(seconds: 100),
  }) async {
    final access = aiAccessOf(settings), mustObey = !plain && access.needsObeying;
    final r = route(settings);
    if (r == null) throw const MastraException(setupHelp, MastraFailure.notSetup);
    final (url, token) = r;
    final c = client ?? newClient();
    final id = newAskId();
    var over = false;
    void giveUp() {
      if (over) return;
      over = true;
      if (client == null) c.close();
      unawaited(sendStop(url, token, '/agent', id, newClient()));
    }

    unawaited(stopped?.then((_) => giveUp()));
    try {
      http.Response res;
      try {
        final no = mustObey ? await _refusal(url, token, c) : null;
        res =
            no ??
            await c
                .post(
                  SyncService.endpoint(url, '/agent'),
                  headers: {'authorization': 'Bearer $token', 'content-type': 'application/json'},
                  body: jsonEncode({
                    'mode': plain ? 'plain' : (agent ? 'agent' : 'chat'),
                    'ask': id,
                    // Cards about something that is there are looked up here by what it is called on every device.
                    'gids': true,
                    if (plain) 'system': ?system,
                    if (!plain) 'access': access.toJson(),
                    if (!plain && access.reads('mail')) 'mail': ?mail,
                    'messages': [
                      for (final m in messages) {'role': m.role, 'content': m.content},
                    ],
                    if (settings.currency.isNotEmpty) 'currency': settings.currency,
                    if (settings.name.trim().isNotEmpty) 'name': settings.name.trim(),
                  }),
                )
                .timeout(timeout);
      } on MastraException {
        rethrow;
      } on TimeoutException {
        giveUp();
        throw const MastraException('The agent took too long to answer. Try again.', MastraFailure.other);
      } catch (_) {
        throw const MastraException(
          'Could not reach your computer. Is it on, with Ember in Server mode and the agent running?',
          MastraFailure.unreachable,
        );
      }
      if (res.statusCode == 401) {
        throw const MastraException(
          'The computer refused the sync key. Check it in Settings → Sync.',
          MastraFailure.refused,
        );
      }
      if (res.statusCode == 404) {
        throw const MastraException(
          'The agent is not running on your computer. Start server/agent there and try again.',
          MastraFailure.notSetup,
        );
      }
      Map<String, dynamic> j;
      try {
        j = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      } catch (_) {
        throw MastraException('The agent answered with error ${res.statusCode}.', MastraFailure.other);
      }
      final error = j['error'] as String?;
      if (error != null) {
        throw MastraException(error, res.statusCode == 429 ? MastraFailure.busy : MastraFailure.other);
      }
      if (plain && strict && j['mode'] != 'plain') throw const MastraException(tooOld, MastraFailure.notSetup);
      if (mustObey && j['obeys_access'] != true) throw const MastraException(cannotObey, MastraFailure.notSetup);
      final actions = <AgentAction>[
        if (agent && !plain)
          if (j['actions'] is List)
            for (final a in j['actions'] as List) ?AgentAction.fromJson(a),
      ];
      final blocks = <AgentBlock>[
        if (blocksWithoutRowRefs(j['ui']) case final List ui)
          for (final b in ui) ?AgentBlock.fromJson(b),
      ];
      return MastraAnswer(
        AiReply(
          withoutRowRefs((j['text'] as String? ?? '').trim()),
          inputTokens: (j['input_tokens'] as num?)?.toInt() ?? 0,
          outputTokens: (j['output_tokens'] as num?)?.toInt() ?? 0,
          model: j['model'] as String?,
          toolsUsed: [
            if (j['tools'] is List)
              for (final t in j['tools'] as List)
                if (t is String) t,
          ],
        ),
        actions: actions,
        blocks: blocks,
      );
    } finally {
      over = true;
      if (client == null) c.close();
    }
  }
}

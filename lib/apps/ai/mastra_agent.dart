import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../../core/settings.dart';
import '../../core/sync/sync_service.dart' show SyncService;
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
      IOClient(HttpClient()..connectionTimeout = const Duration(seconds: 5));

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

  /// Asks the agent, with [agent] true to let it propose changes.
  static Future<MastraAnswer> ask(
    AppSettings settings,
    List<AiMessage> messages, {
    required bool agent,
    http.Client? client,
    Duration timeout = const Duration(seconds: 100),
  }) async {
    final r = route(settings);
    if (r == null) throw const MastraException(setupHelp, MastraFailure.notSetup);
    final (url, token) = r;
    final c = client ?? newClient();
    try {
      http.Response res;
      try {
        res = await c
            .post(
              SyncService.endpoint(url, '/agent'),
              headers: {'authorization': 'Bearer $token', 'content-type': 'application/json'},
              body: jsonEncode({
                'mode': agent ? 'agent' : 'chat',
                'messages': [
                  for (final m in messages) {'role': m.role, 'content': m.content},
                ],
                if (settings.currency.isNotEmpty) 'currency': settings.currency,
                if (settings.name.trim().isNotEmpty) 'name': settings.name.trim(),
              }),
            )
            .timeout(timeout);
      } on TimeoutException {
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
      final actions = <AgentAction>[
        if (j['actions'] is List)
          for (final a in j['actions'] as List) ?AgentAction.fromJson(a),
      ];
      final blocks = <AgentBlock>[
        if (j['ui'] is List)
          for (final b in j['ui'] as List) ?AgentBlock.fromJson(b),
      ];
      return MastraAnswer(
        AiReply(
          (j['text'] as String? ?? '').trim(),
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
      if (client == null) c.close();
    }
  }
}

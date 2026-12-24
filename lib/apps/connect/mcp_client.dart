import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../made/made_model.dart' show MadeNeed;

/// Something an app offers to do, as its server describes it.
class McpTool {
  const McpTool({
    required this.name,
    this.title = '',
    this.description = '',
    this.schema = const {},
    this.readOnly = false,
  });
  final String name;
  final String title;
  final String description;
  final Map<String, Object?> schema;

  /// The app says it only looks. Anything less clear counts as a change, which is asked about first.
  final bool readOnly;

  String get label {
    if (title.isNotEmpty) return title;
    final words = name.replaceAll(RegExp(r'[_\-./]+'), ' ').trim();
    return words.isEmpty ? name : words[0].toUpperCase() + words.substring(1);
  }

  static McpTool? read(Object? j) {
    if (j is! Map || j['name'] is! String || (j['name'] as String).isEmpty) return null;
    final hints = j['annotations'];
    String text(Object? v) => v is String ? v.trim() : '';
    final own = text(j['title']);
    return McpTool(
      name: j['name'] as String,
      title: own.isEmpty && hints is Map ? text(hints['title']) : own,
      description: text(j['description']),
      schema: j['inputSchema'] is Map ? (j['inputSchema'] as Map).cast<String, Object?>() : const {},
      readOnly: hints is Map && hints['readOnlyHint'] == true,
    );
  }

  Map<String, Object?> toJson() => {
    'name': name,
    if (title.isNotEmpty) 'title': title,
    if (description.isNotEmpty) 'description': description,
    if (schema.isNotEmpty) 'inputSchema': schema,
    if (readOnly) 'annotations': {'readOnlyHint': true},
  };
}

/// Why an app could not be used, in words for the owner.
class McpException implements Exception {
  const McpException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The request left, and no answer came back.
class McpNoAnswer extends McpException {
  const McpNoAnswer(super.message);
}

/// The app wants the owner to sign in, or to do it again. [challenge] is its WWW-Authenticate header.
class McpNeedsSignIn extends McpException {
  const McpNeedsSignIn([this.challenge = '']) : super('Sign in again to keep using it.');
  final String challenge;
}

/// Where a connection may go: https to a named site on the open internet.
Uri? mcpAddress(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return null;
  if (!text.contains('://')) text = 'https://$text';
  final u = Uri.tryParse(text);
  if (u == null || !u.isScheme('https') || u.userInfo.isNotEmpty || !MadeNeed.publicHost(u.host.toLowerCase())) {
    return null;
  }
  return u.removeFragment();
}

/// A request that never follows a redirect, so a key is only ever sent to the address it is for.
Future<http.StreamedResponse> mcpSend(
  http.Client client,
  String method,
  Uri url, {
  Map<String, String> headers = const {},
  String? body,
  Duration timeout = const Duration(seconds: 15),
}) {
  final r = http.Request(method, url)
    ..followRedirects = false
    ..headers.addAll(headers);
  if (body != null) r.body = body;
  return client.send(r).timeout(timeout);
}

/// Talks to one app's own server over MCP's streamable HTTP: what it can do, and doing it. Made for one piece of work
/// and then closed.
class McpClient {
  McpClient(this.url, {this.token, http.Client? client}) : _http = client ?? http.Client();
  final Uri url;

  /// The key to send, when the owner signed in. Asked for again with [fresh] once the app refused the last one.
  final Future<String?> Function({bool fresh})? token;
  final http.Client _http;

  static const _version = '2025-06-18';

  /// Servers that keep no session: every request says who asks.
  static const _stateless = '2026-07-28';
  static const _me = {'name': 'Ember', 'version': '1'};
  static const _maxAnswer = 4 * 1024 * 1024;
  static const _maxTools = 300;

  var _id = 0;
  String? _spoken;
  String? _session;
  String? _newKey;

  void close() => _http.close();

  Future<List<McpTool>> tools() async {
    final out = <McpTool>[];
    String? cursor;
    for (var page = 0; page < 20 && out.length < _maxTools; page++) {
      final r = await _call('tools/list', {'cursor': ?cursor});
      for (final t in r['tools'] is List ? r['tools'] as List : const []) {
        final tool = McpTool.read(t);
        if (tool != null && out.length < _maxTools) out.add(tool);
      }
      cursor = r['nextCursor'] is String ? r['nextCursor'] as String : null;
      if (cursor == null) break;
    }
    return out;
  }

  /// Does one thing. Gives what came back as text, or throws with the app's own words when it failed.
  Future<String> run(String tool, Map<String, Object?> input) async {
    final r = await _call('tools/call', {'name': tool, 'arguments': input}, const Duration(seconds: 60));
    if (r['resultType'] == 'input_required') throw const McpException('It asked for something Ember cannot answer.');
    final data = r['structuredContent'];
    final text = data != null
        ? jsonEncode(data)
        : [
            for (final c in r['content'] is List ? r['content'] as List : const [])
              if (c is Map) c['type'] == 'text' ? '${c['text']}' : '[${c['type']}]',
          ].join('\n');
    if (r['isError'] == true) throw McpException(_short(text.isEmpty ? 'It could not do that.' : text));
    return text;
  }

  static String _short(String s) => s.length <= 300 ? s : '${s.substring(0, 300)}…';

  Future<Map<String, Object?>> _call(
    String method,
    Map<String, Object?> params, [
    Duration timeout = const Duration(seconds: 20),
  ]) async {
    for (var fresh = false; ; fresh = true) {
      try {
        if (_spoken == null) await _hello(fresh);
        return await _request(method, params, timeout, fresh: fresh);
      } on McpNeedsSignIn {
        // Once more with a new key. Without one there is nothing to renew.
        if (fresh || token == null) rethrow;
        _spoken = _session = null;
      }
    }
  }

  Future<void> _hello(bool fresh) async {
    const time = Duration(seconds: 20);
    try {
      final r = await _request(
        'initialize',
        {'protocolVersion': _version, 'capabilities': const <String, Object?>{}, 'clientInfo': _me},
        time,
        fresh: fresh,
      );
      _spoken = r['protocolVersion'] is String ? r['protocolVersion'] as String : _version;
      await _request('notifications/initialized', null, time, fresh: fresh, quiet: true);
    } on McpNeedsSignIn {
      rethrow;
    } on McpException catch (first) {
      // A server of the newer kind has no such greeting.
      _spoken = _stateless;
      try {
        await _request('server/discover', const {}, time, fresh: fresh);
      } on McpNeedsSignIn {
        _spoken = null;
        rethrow;
      } catch (_) {
        _spoken = null;
        throw first;
      }
    }
  }

  Future<Map<String, Object?>> _request(
    String method,
    Map<String, Object?>? params,
    Duration timeout, {
    bool fresh = false,
    bool quiet = false,
  }) async {
    final id = ++_id;
    final stateless = _spoken == _stateless;
    // Once for this piece of work: asking anew for each request would renew the key every time.
    final key = fresh ? _newKey ??= await token?.call(fresh: true) : await token?.call();
    final http.StreamedResponse r;
    try {
      r = await mcpSend(
        _http,
        'POST',
        url,
        timeout: timeout,
        headers: {
          'content-type': 'application/json',
          'accept': 'application/json, text/event-stream',
          if (key != null) 'authorization': 'Bearer $key',
          'mcp-protocol-version': ?_spoken,
          'mcp-session-id': ?_session,
          if (stateless) 'mcp-method': method,
          if (stateless && params?['name'] is String) 'mcp-name': _header(params!['name']! as String),
        },
        body: jsonEncode({
          'jsonrpc': '2.0',
          if (!quiet) 'id': id,
          'method': method,
          'params': ?(stateless ? {...?params, '_meta': _meta} : params),
        }),
      );
    } on TimeoutException {
      throw const McpNoAnswer('It took too long to answer.');
    } catch (_) {
      throw const McpException('It could not be reached. Check your connection.');
    }
    if (r.statusCode == 401) {
      _leave(r);
      throw McpNeedsSignIn(r.headers['www-authenticate'] ?? '');
    }
    if (quiet) {
      _leave(r);
      return const {};
    }
    if (!stateless) _session ??= r.headers['mcp-session-id'];
    final answer = await _answer(
      r,
      id,
    ).timeout(timeout, onTimeout: () => throw const McpNoAnswer('It took too long to answer.'));
    final error = answer?['error'];
    if (error is Map) throw McpException(_short('${error['message'] ?? 'It could not do that.'}'));
    final result = answer?['result'];
    if (result is Map) return result.cast<String, Object?>();
    throw McpException(switch (r.statusCode) {
      403 => 'It does not let this account do that.',
      404 || 405 => 'There is nothing to connect to at that address.',
      final s => 'It gave an answer Ember does not understand ($s).',
    });
  }

  static void _leave(http.StreamedResponse r) => unawaited(r.stream.listen((_) {}, onError: (_) {}).cancel());

  static const _meta = {
    'io.modelcontextprotocol/protocolVersion': _stateless,
    'io.modelcontextprotocol/clientInfo': _me,
    'io.modelcontextprotocol/clientCapabilities': <String, Object?>{},
  };

  static String _header(String v) =>
      RegExp(r'^[\x21-\x7e]+$').hasMatch(v) ? v : '=?base64?${base64Encode(utf8.encode(v))}?=';

  /// The answer to request [id], from one JSON body or from the first matching event of a stream, which some servers
  /// keep open long after.
  static Future<Map<String, Object?>?> _answer(http.StreamedResponse r, int id) async {
    Map<String, Object?>? match(String text) {
      try {
        final j = jsonDecode(text);
        for (final m in j is List ? j : [j]) {
          if (m is Map && m['id'] == id && (m.containsKey('result') || m['error'] is Map)) {
            return m.cast<String, Object?>();
          }
        }
      } catch (_) {}
      return null;
    }

    var size = 0;
    final bytes = r.stream.map((b) {
      size += b.length;
      if (size > _maxAnswer) throw const McpException('The answer was too long.');
      return b;
    });
    const text = Utf8Decoder(allowMalformed: true);
    if (!(r.headers['content-type'] ?? '').contains('text/event-stream')) {
      final body = await text.bind(bytes).join();
      final found = match(body);
      if (found != null) return found;
      // An error without an id still has the reason in it.
      try {
        final j = jsonDecode(body);
        if (j is Map && j['error'] is Map) return {'error': j['error']};
      } catch (_) {}
      return null;
    }
    var data = '';
    await for (final line in const LineSplitter().bind(text.bind(bytes))) {
      if (line.startsWith('data:')) {
        data += (data.isEmpty ? '' : '\n') + line.substring(5).trimLeft();
      } else if (line.isEmpty && data.isNotEmpty) {
        final found = match(data);
        if (found != null) return found;
        data = '';
      }
    }
    return data.isEmpty ? null : match(data);
  }
}

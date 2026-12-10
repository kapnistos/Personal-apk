import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'mcp_client.dart';

/// What is kept of a sign-in: where to renew the key, who Ember is there, and the key. Lives in the device's secure
/// storage, never in the database or a backup.
class McpAccess {
  const McpAccess({
    required this.tokenUrl,
    required this.clientId,
    required this.key,
    this.clientSecret = '',
    this.basic = false,
    this.renewKey = '',
    this.until,
    this.resource = '',
    this.revokeUrl = '',
  });
  final String tokenUrl;
  final String clientId;
  final String clientSecret;

  /// The secret goes in a header instead of the form.
  final bool basic;
  final String key;
  final String renewKey;
  final DateTime? until;
  final String resource;
  final String revokeUrl;

  bool get old => until != null && DateTime.now().isAfter(until!.subtract(const Duration(minutes: 2)));

  McpAccess _renewed(_Key now) => McpAccess(
    tokenUrl: tokenUrl,
    clientId: clientId,
    clientSecret: clientSecret,
    basic: basic,
    key: now.key,
    // Some apps hand out a new one each time, others expect the first to be kept.
    renewKey: now.renewKey ?? renewKey,
    until: now.until,
    resource: resource,
    revokeUrl: revokeUrl,
  );

  String toJson() => jsonEncode({
    'tokenUrl': tokenUrl,
    'clientId': clientId,
    'clientSecret': clientSecret,
    'basic': basic,
    'key': key,
    'renewKey': renewKey,
    'until': until?.millisecondsSinceEpoch,
    'resource': resource,
    'revokeUrl': revokeUrl,
  });

  static McpAccess? read(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final j = jsonDecode(raw) as Map;
      return McpAccess(
        tokenUrl: j['tokenUrl'] as String,
        clientId: j['clientId'] as String,
        clientSecret: '${j['clientSecret'] ?? ''}',
        basic: j['basic'] == true,
        key: j['key'] as String,
        renewKey: '${j['renewKey'] ?? ''}',
        until: j['until'] is int ? DateTime.fromMillisecondsSinceEpoch(j['until'] as int) : null,
        resource: '${j['resource'] ?? ''}',
        revokeUrl: '${j['revokeUrl'] ?? ''}',
      );
    } catch (_) {
      return null;
    }
  }
}

typedef _Key = ({String key, String? renewKey, DateTime? until});
typedef _Client = ({String id, String secret, bool basic});

/// Signs the owner in at an app, on the app's own page in the browser. Ember never sees the password: the browser
/// comes back to this device with a one-time code, which only the copy of Ember that asked can trade for a key.
class McpSignIn {
  McpSignIn(this.server, {required this.open, http.Client? client, this.wait = const Duration(minutes: 10)})
    : _http = client ?? http.Client();
  final Uri server;

  /// Shows the app's page.
  final Future<bool> Function(Uri page) open;
  final Duration wait;
  final http.Client _http;
  HttpServer? _back;
  bool _stopped = false;

  void cancel() {
    _stopped = true;
    unawaited(_back?.close(force: true));
  }

  static String _random(int bytes) {
    final r = Random.secure();
    return _url64(List.generate(bytes, (_) => r.nextInt(256)));
  }

  static String _url64(List<int> bytes) => base64UrlEncode(bytes).replaceAll('=', '');

  Future<McpAccess> run({String challenge = ''}) async {
    try {
      final at = await _find(challenge);
      final back = _back = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final redirect = 'http://127.0.0.1:${back.port}/callback';
      final me = await _register(at, redirect);
      if (_stopped) throw const McpException('Sign-in stopped.');
      final verifier = _random(48), state = _random(24);
      final page = at.authorize.replace(
        queryParameters: {
          ...at.authorize.queryParameters,
          'response_type': 'code',
          'client_id': me.id,
          'redirect_uri': redirect,
          'state': state,
          'code_challenge': _url64(sha256.convert(ascii.encode(verifier)).bytes),
          'code_challenge_method': 'S256',
          'resource': at.resource,
          if (at.scopes.isNotEmpty) 'scope': at.scopes.join(' '),
        },
      );
      // Listening first: a browser that is already signed in comes straight back.
      final coming = _code(back, state, at);
      unawaited(coming.then((_) {}, onError: (_) {}));
      if (!await open(page)) throw const McpException('The browser did not open.');
      final now = await _trade(_http, at.token, me, {
        'grant_type': 'authorization_code',
        'code': await coming,
        'code_verifier': verifier,
        'redirect_uri': redirect,
        'resource': at.resource,
      });
      return McpAccess(
        tokenUrl: '${at.token}',
        clientId: me.id,
        clientSecret: me.secret,
        basic: me.basic,
        key: now.key,
        renewKey: now.renewKey ?? '',
        until: now.until,
        resource: at.resource,
        revokeUrl: '${at.revoke ?? ''}',
      );
    } finally {
      unawaited(_back?.close());
      _http.close();
    }
  }

  /// Renews a key. Null when the app says this sign-in is over.
  static Future<McpAccess?> renew(McpAccess a, http.Client client) async {
    if (a.renewKey.isEmpty) return null;
    try {
      return a._renewed(
        await _trade(
          client,
          Uri.parse(a.tokenUrl),
          (id: a.clientId, secret: a.clientSecret, basic: a.basic),
          {
            'grant_type': 'refresh_token',
            'refresh_token': a.renewKey,
            if (a.resource.isNotEmpty) 'resource': a.resource,
          },
        ),
      );
    } on _Refused {
      return null;
    }
  }

  /// Tells the app to forget the key. Best effort: the key is gone from this device either way.
  static Future<void> revoke(McpAccess a, http.Client client) async {
    final url = mcpAddress(a.revokeUrl);
    if (url == null) return;
    try {
      await _post(
        client,
        url,
        (id: a.clientId, secret: a.clientSecret, basic: a.basic),
        {'token': a.renewKey.isEmpty ? a.key : a.renewKey},
      );
    } catch (_) {}
  }

  // Finding the sign-in page

  Future<Map<String, Object?>?> _json(Uri url) async {
    try {
      final r = await mcpSend(_http, 'GET', url, headers: const {'accept': 'application/json'});
      final body = await _read(r);
      final j = r.statusCode == 200 ? jsonDecode(body) : null;
      return j is Map ? j.cast<String, Object?>() : null;
    } catch (_) {
      return null;
    }
  }

  static Future<String> _read(http.StreamedResponse r) async {
    final out = BytesBuilder(copy: false);
    await for (final b in r.stream.timeout(const Duration(seconds: 15))) {
      out.add(b);
      if (out.length > 200000) throw const McpException('The answer was too long.');
    }
    return utf8.decode(out.takeBytes(), allowMalformed: true);
  }

  static String _end(String path) => path.endsWith('/') ? path.substring(0, path.length - 1) : path;

  Future<_Place> _find(String challenge) async {
    const gone = McpException('Ember could not find its sign-in page.');
    Uri known(Uri at, String name, [String after = '']) =>
        Uri(scheme: 'https', host: at.host, port: at.hasPort ? at.port : null, path: '/.well-known/$name$after');

    Map<String, Object?>? about;
    for (final u in {
      ?mcpAddress(RegExp(r'resource_metadata\s*=\s*"?([^",\s]+)').firstMatch(challenge)?.group(1) ?? ''),
      known(server, 'oauth-protected-resource', _end(server.path)),
      known(server, 'oauth-protected-resource'),
    }) {
      about = await _json(u);
      if (about != null) break;
    }
    final resource = about?['resource'];
    // What it names must be this server, or the key would be good somewhere else.
    if (resource is String && mcpAddress(resource)?.origin != server.origin) throw gone;
    final issuers = about?['authorization_servers'];
    // Older servers are their own sign-in server and say nothing about it.
    final issuer = issuers is List && issuers.isNotEmpty ? mcpAddress('${issuers.first}') : Uri.parse(server.origin);
    if (issuer == null) throw gone;
    final own = _end(issuer.path);
    Map<String, Object?>? m;
    for (final u in {
      known(issuer, 'oauth-authorization-server', own),
      known(issuer, 'openid-configuration', own),
      if (own.isNotEmpty) issuer.replace(path: '$own/.well-known/openid-configuration'),
    }) {
      m = await _json(u);
      if (m != null) break;
    }
    // Its details must be about the sign-in server they were read from.
    if (m == null || _end('${m['issuer']}') != _end('$issuer')) throw gone;
    final authorize = mcpAddress('${m['authorization_endpoint'] ?? ''}');
    final token = mcpAddress('${m['token_endpoint'] ?? ''}');
    final methods = m['code_challenge_methods_supported'];
    if (authorize == null || token == null || (methods is List && !methods.contains('S256'))) throw gone;
    final asked = RegExp(r'scope\s*=\s*"([^"]*)"').firstMatch(challenge)?.group(1);
    final offered = about?['scopes_supported'];
    return _Place(
      issuer: '${m['issuer']}',
      authorize: authorize,
      token: token,
      register: mcpAddress('${m['registration_endpoint'] ?? ''}'),
      revoke: mcpAddress('${m['revocation_endpoint'] ?? ''}'),
      resource: resource is String ? resource : '$server',
      namesItself: m['authorization_response_iss_parameter_supported'] == true,
      scopes: asked != null
          ? [
              for (final s in asked.split(RegExp(r'\s+')))
                if (s.isNotEmpty) s,
            ]
          : [
              for (final s in offered is List ? offered : const [])
                if (s is String) s,
            ],
    );
  }

  /// Introduces Ember to the app. Each sign-in is its own, because the way back has a new address every time.
  Future<_Client> _register(_Place at, String redirect) async {
    const no = McpException('It only lets in apps it has approved, and Ember is not one of them yet.');
    if (at.register == null) throw no;
    final int status;
    final String body;
    try {
      final r = await mcpSend(
        _http,
        'POST',
        at.register!,
        headers: const {'content-type': 'application/json', 'accept': 'application/json'},
        body: jsonEncode({
          'client_name': 'Ember',
          'redirect_uris': [redirect],
          'grant_types': ['authorization_code', 'refresh_token'],
          'response_types': ['code'],
          'token_endpoint_auth_method': 'none',
          if (at.scopes.isNotEmpty) 'scope': at.scopes.join(' '),
        }),
      );
      status = r.statusCode;
      body = await _read(r);
    } on McpException {
      rethrow;
    } catch (_) {
      throw const McpException('It could not be reached. Check your connection.');
    }
    try {
      final j = jsonDecode(body) as Map;
      if (status < 300 && j['client_id'] is String) {
        return (
          id: j['client_id'] as String,
          secret: j['client_secret'] is String ? j['client_secret'] as String : '',
          basic: j['token_endpoint_auth_method'] == 'client_secret_basic',
        );
      }
    } catch (_) {}
    throw no;
  }

  // Coming back

  Future<String> _code(HttpServer back, String state, _Place at) async {
    final done = Completer<String>();
    final listening = back.listen(
      (request) async {
        final q = request.uri.queryParameters;
        final mine = request.uri.path == '/callback' && q['state'] == state;
        final ok = mine && q['code'] != null && (q['iss'] == null ? !at.namesItself : q['iss'] == at.issuer);
        request.response
          ..statusCode = mine ? 200 : 404
          ..headers.contentType = ContentType.html
          ..headers.set('cache-control', 'no-store')
          ..write(_page(ok));
        try {
          await request.response.close();
        } catch (_) {}
        // Anything on this device may knock here; only the answer to this question counts.
        if (!mine || done.isCompleted) return;
        ok
            ? done.complete(q['code'])
            : done.completeError(
                McpException(
                  q['error'] == 'access_denied' ? 'You did not allow it.' : 'The sign-in did not go through.',
                ),
              );
      },
      onDone: () {
        if (!done.isCompleted) done.completeError(const McpException('Sign-in stopped.'));
      },
    );
    try {
      return await done.future.timeout(wait, onTimeout: () => throw const McpException('The sign-in took too long.'));
    } finally {
      unawaited(listening.cancel());
    }
  }

  static String _page(bool ok) =>
      '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">'
      '<title>Ember</title><style>body{font:17px/1.5 system-ui;margin:0;min-height:100vh;display:grid;'
      'place-items:center;text-align:center;background:Canvas;color:CanvasText;color-scheme:light dark}'
      'a{color:inherit}</style><div><h2>${ok ? 'Connected' : 'Not connected'}</h2>'
      '<p>${ok ? 'You can go back to Ember.' : 'Go back to Ember and try again.'}</p>'
      '<p><a href="ember://connected">Open Ember</a></p></div>'
      '${ok ? '<script>location.href="ember://connected"</script>' : ''}';

  // Keys

  static Future<(int, String)> _post(http.Client client, Uri url, _Client me, Map<String, String> form) async {
    final inHeader = me.basic && me.secret.isNotEmpty;
    final pair = '${Uri.encodeQueryComponent(me.id)}:${Uri.encodeQueryComponent(me.secret)}';
    final r = await mcpSend(
      client,
      'POST',
      url,
      headers: {
        'content-type': 'application/x-www-form-urlencoded',
        'accept': 'application/json',
        if (inHeader) 'authorization': 'Basic ${base64Encode(utf8.encode(pair))}',
      },
      body: Uri(
        queryParameters: {
          ...form,
          if (!inHeader) 'client_id': me.id,
          if (!inHeader && me.secret.isNotEmpty) 'client_secret': me.secret,
        },
      ).query,
    );
    return (r.statusCode, await _read(r));
  }

  static Future<_Key> _trade(http.Client client, Uri url, _Client me, Map<String, String> form) async {
    final int status;
    final String body;
    try {
      (status, body) = await _post(client, url, me, form);
    } catch (_) {
      throw const McpException('It could not be reached. Check your connection.');
    }
    Object? j;
    try {
      j = jsonDecode(body);
    } catch (_) {}
    if (status == 200 && j is Map && j['access_token'] is String && (j['access_token'] as String).isNotEmpty) {
      final seconds = num.tryParse('${j['expires_in'] ?? ''}');
      return (
        key: j['access_token'] as String,
        renewKey: j['refresh_token'] is String ? j['refresh_token'] as String : null,
        until: seconds == null ? null : DateTime.now().add(Duration(seconds: seconds.toInt())),
      );
    }
    if (status >= 500 || status == 429) throw const McpException('It is not working right now. Try again later.');
    throw const _Refused();
  }
}

class _Refused extends McpException {
  const _Refused() : super('The sign-in did not go through.');
}

class _Place {
  const _Place({
    required this.issuer,
    required this.authorize,
    required this.token,
    required this.register,
    required this.revoke,
    required this.resource,
    required this.namesItself,
    required this.scopes,
  });
  final String issuer;
  final Uri authorize;
  final Uri token;
  final Uri? register;
  final Uri? revoke;
  final String resource;

  /// Its answer says which sign-in server it came from, so one that does not say is not its.
  final bool namesItself;
  final List<String> scopes;
}

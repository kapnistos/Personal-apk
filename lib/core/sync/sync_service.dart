import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart' show IOClient;

import '../../apps/ai/claude_code.dart';
import '../../apps/research/research_file_sync.dart';
import '../backup.dart';
import '../db/database.dart';
import '../plain_http.dart';
import '../recently_deleted.dart';
import 'sync_addresses.dart';
import 'sync_engine.dart';
import 'sync_log.dart';
import 'sync_schema.dart';

const syncPort = 8787;

/// Runs Hub's sync, either as the server (the always-on laptop) or as a
/// client (phone, other PCs). Status changes are published through [status].
class SyncService {
  SyncService._();
  static final instance = SyncService._();

  final status = ValueNotifier<String>('Off');

  /// Sync attempts in a row that failed, as a client. Home shows a quiet dot on the profile picture once
  /// this reaches [failuresToShow], so a dead connection doesn't go unnoticed for days.
  final failures = ValueNotifier<int>(0);
  static const failuresToShow = 3;

  /// Set after another device deleted a lot at once, until it has been looked at ([noteBigDeletion]).
  final bigDeletion = ValueNotifier<({int count, DateTime at})?>(null);

  /// The last attempts, for Settings → Sync → Sync details. Only written beside sync, never read by it.
  final log = SyncLog();
  HttpServer? _server;
  Timer? _timer;
  StreamSubscription? _changes;
  Timer? _debounce;
  bool _running = false;
  Future<void>? _round;

  /// Done once the sync that runs now has finished or failed; at once when none runs.
  Future<void> settled() => _running ? _round! : Future.value();

  static String newToken() {
    final r = Random.secure();
    return List.generate(24, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  /// Applies the saved configuration. Safe to call again after settings change.
  Future<void> configure(AppDatabase db, {required String mode, required String url, required String token}) async {
    await stop();
    failures.value = 0;
    await log.load(db);
    bigDeletion.value = readBigDeletion((await db.readSettings())[bigDeletionKey]);
    final engine = SyncEngine(db);
    if (mode == 'server' && token.isNotEmpty) {
      await engine.setRole('server');
      await _startServer(engine, token);
    } else if (mode == 'client' && url.isNotEmpty && token.isNotEmpty) {
      await engine.setRole('client');
      _known = decodeKnown((await db.readSettings())[syncKnownKey]);
      _active = null;
      _probe = true;
      _startClient(engine, url, token);
    } else {
      await engine.setRole('none');
      status.value = 'Off';
    }
  }

  /// Applies what another device sent. When that deletes a lot here, a safety copy is made first and Settings says so
  /// afterwards: a mistake or a fault on one device should not quietly empty the other.
  Future<int> _apply(SyncEngine engine, Map<String, dynamic> changes) async {
    final deleted = await engine.db.countDeletions((changes['tombstones'] as List?) ?? const []);
    final big = deleted >= bigDeletionFrom;
    if (big) await safetyBackup(engine.db, 'big-delete');
    final n = await engine.apply(changes);
    if (big) {
      await engine.db.noteBigDeletion(deleted);
      bigDeletion.value = (count: deleted, at: DateTime.now());
    }
    return n;
  }

  Future<void> seenBigDeletion(AppDatabase db) async {
    if (bigDeletion.value == null) return;
    // After the frame that may be building right now.
    await Future<void>.value();
    bigDeletion.value = null;
    await db.writeSetting(bigDeletionKey, '');
  }

  Future<void> stop() async {
    _timer?.cancel();
    _debounce?.cancel();
    await _changes?.cancel();
    _changes = null;
    // Coming back to the app syncs too: without this it kept doing so after sync was switched off.
    _client = null;
    await _server?.close(force: true);
    _server = null;
  }

  // Server

  Future<void> _startServer(SyncEngine engine, String token) async {
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, syncPort);
    } catch (e) {
      status.value = 'Could not open port $syncPort: $e';
      return;
    }
    final ips = await localAddresses();
    status.value = 'Serving on ${ips.isEmpty ? 'port $syncPort' : ips.map((ip) => '$ip:$syncPort').join(', ')}';
    _server!.listen((req) => unawaited(handle(req, engine, token)));
  }

  /// Whether [header] carries [token]. Takes as long for a key that is almost right as for one that is not.
  @visibleForTesting
  static bool rightKey(String? header, String token) {
    final a = sha256.convert(utf8.encode(header ?? '')).bytes, b = sha256.convert(utf8.encode('Bearer $token')).bytes;
    var different = 0;
    for (var i = 0; i < a.length; i++) {
      different |= a[i] ^ b[i];
    }
    return different == 0;
  }

  /// The most one device may send at once. Far above everything a first sync holds.
  @visibleForTesting
  static int maxSyncBytes = 256 * 1024 * 1024;

  /// What a device sent to /sync. A [FormatException] when it is not that, before anything is touched.
  static ({int since, Map<String, dynamic> changes}) _syncRequest(String raw) {
    if (jsonDecode(raw) case {'changes': final Map<String, dynamic> changes, 'since': final num? since}) {
      return (since: since?.toInt() ?? 0, changes: changes);
    }
    throw const FormatException('Not a sync request');
  }

  /// Answers one request to the server. Every path needs the sync key.
  @visibleForTesting
  Future<void> handle(HttpRequest req, SyncEngine engine, String token) async {
    final res = req.response..headers.contentType = ContentType.json;
    try {
      // Lets a phone check this is its computer before it sends the key here (see sync_addresses.dart).
      if (req.method == 'GET' && req.uri.path == '/hello') {
        final nonce = req.uri.queryParameters['n'] ?? '';
        if (nonce.isEmpty || nonce.length > 64) {
          res.statusCode = HttpStatus.badRequest;
          return;
        }
        res.write(jsonEncode({'app': 'hub', 'proof': helloProof(token, nonce)}));
        return;
      }
      if (!rightKey(req.headers.value('authorization'), token)) {
        res.statusCode = HttpStatus.unauthorized;
        res.write(jsonEncode({'error': 'wrong token'}));
        // Beside the answer, not before it: the log never holds a device up.
        if (req.uri.path == '/sync') {
          unawaited(
            log.record(
              engine.db,
              SyncAttempt(
                at: SyncLog.clock(),
                ok: false,
                server: true,
                via: _from(req),
                reason: 'A device used the wrong key',
              ),
            ),
          );
        }
        return;
      }
      if (req.method == 'GET' && req.uri.path == '/ping') {
        res.write(jsonEncode({'app': 'hub', 'time': SyncEngine.now(), 'addresses': await advertisedHosts()}));
        return;
      }
      if (req.method == 'POST' && req.uri.path == '/sync') {
        final raw = await _readCapped(req, maxSyncBytes, strict: true);
        if (raw == null) {
          res.statusCode = HttpStatus.requestEntityTooLarge;
          res.write(jsonEncode({'error': 'That is too much for one sync.'}));
          return;
        }
        final (:since, changes: theirs) = _syncRequest(raw);
        // A device syncing for the first time: keep a copy of the server's data before it merges in.
        if (since == 0) await safetyBackup(engine.db, 'first-sync');
        final received = await _apply(engine, theirs);
        final now = await engine.serve();
        final changes = await engine.collect(since == 0 ? -1 : since);
        res.write(
          jsonEncode({
            'now': now,
            'changes': changes,
            'addresses': await advertisedHosts(),
            'joins': true,
            'id': await engine.serverId(),
          }),
        );
        status.value = 'Last device synced at ${_hm(DateTime.now())}';
        unawaited(
          log.record(
            engine.db,
            SyncAttempt(
              at: SyncLog.clock(),
              ok: true,
              server: true,
              via: _from(req),
              sent: countChanges(changes),
              received: received,
            ),
          ),
        );
        return;
      }
      // The Ember agent (Mastra) on this laptop, for phones.
      if (req.method == 'POST' && req.uri.path == '/agent') {
        final raw = await _readCapped(req, 512 * 1024);
        final (code, body) = raw == null
            ? (HttpStatus.requestEntityTooLarge, <String, Object?>{'error': 'That request is too long for the agent.'})
            : await _agent(raw);
        res.statusCode = code;
        res.write(jsonEncode(body));
        return;
      }
      // Your Claude plan through Claude Code on this laptop, for phones.
      if (req.method == 'POST' && req.uri.path == '/ai') {
        final raw = await _readCapped(req, ClaudeCodeRunner.maxPromptChars * 4 + 4096);
        final live = raw == null ? null : _tryJson(raw);
        if (ClaudePlan.wantsLive(live)) return await ClaudePlan.serveLive(live, res);
        final (code, body) = raw == null
            ? (
                HttpStatus.requestEntityTooLarge,
                <String, Object?>{'error': 'That question is too long for Claude Code.'},
              )
            : await ClaudePlan.serve(_tryJson(raw));
        res.statusCode = code;
        res.write(jsonEncode(body));
        return;
      }
      // Research files (attachments, curves, PDFs) travel beside the rows.
      if (await handleResearchFiles(req)) return;
      res.statusCode = HttpStatus.notFound;
    } catch (e) {
      try {
        res.statusCode = e is FormatException ? HttpStatus.badRequest : HttpStatus.internalServerError;
        res.write(jsonEncode({'error': e is FormatException ? 'That could not be read.' : '$e'}));
      } catch (_) {
        // The answer was already on its way (a file, say): all that is left is to end it.
      }
    } finally {
      // Fails when the device hung up meanwhile, and nobody is left to tell.
      await res.close().then((_) {}, onError: (_) {});
    }
  }

  /// Hands one request to the agent service on this computer (`server/agent`), on
  /// its own port and reachable from this computer only.
  static Future<(int, Map<String, Object?>)> _agent(String body) async {
    final port = int.tryParse(Platform.environment['MASTRA_PORT'] ?? '') ?? 8791;
    final token = Platform.environment['MASTRA_TOKEN']?.trim() ?? '';
    try {
      final res = await http
          .post(
            Uri.parse('http://127.0.0.1:$port/agent'),
            headers: {'content-type': 'application/json', if (token.isNotEmpty) 'authorization': 'Bearer $token'},
            body: body,
          )
          .timeout(const Duration(seconds: 110));
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      return (
        res.statusCode,
        decoded is Map ? decoded.cast<String, Object?>() : <String, Object?>{'error': 'The agent answered oddly.'},
      );
    } on TimeoutException {
      return (HttpStatus.gatewayTimeout, <String, Object?>{'error': 'The agent took too long to answer.'});
    } catch (_) {
      return (
        HttpStatus.badGateway,
        <String, Object?>{'error': 'The agent is not running on this computer. Start server/agent there.'},
      );
    }
  }

  /// The request body as text, or null when it is longer than [maxBytes]. The rest of a long one is still read (and
  /// dropped), up to a point: hanging up on a device that is still sending looks like a lost connection there, and it
  /// never sees why.
  static Future<String?> _readCapped(HttpRequest req, int maxBytes, {bool strict = false}) async {
    final bytes = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in req) {
      length += chunk.length;
      if (length <= maxBytes) {
        bytes.add(chunk);
      } else {
        bytes.clear();
        if (length > maxBytes + 16 * 1024 * 1024) return null;
      }
    }
    if (length > maxBytes) return null;
    return utf8.decode(bytes.takeBytes(), allowMalformed: !strict);
  }

  static Object? _tryJson(String s) {
    try {
      return jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  static Future<List<String>> localAddresses() async {
    try {
      final list = await NetworkInterface.list(type: InternetAddressType.IPv4);
      final all = [
        for (final i in list)
          for (final a in i.addresses) a.address,
      ];
      // Tailscale addresses first: they work from anywhere.
      all.sort((a, b) => (b.startsWith('100.') ? 1 : 0) - (a.startsWith('100.') ? 1 : 0));
      return all;
    } catch (_) {
      return [];
    }
  }

  /// This computer's addresses as the phone should know them. Read at each request, as they change when the
  /// computer moves between networks while it runs.
  @visibleForTesting
  static Future<List<String>> Function() advertisedHosts = () async => advertisable(await localAddresses());

  // Client

  /// Hosts the server told about, newest first ([syncKnownKey]).
  List<String> _known = [];

  /// The address that answered last, and whether to look again before the next sync.
  String? _active;
  bool _probe = true;

  /// How an address is checked; tests swap it.
  @visibleForTesting
  AddressCheck? check;

  /// Where to reach the computer saved as [saved] right now: another of its addresses when it moved networks.
  /// Sync, the laptop's AI and the agent all follow it.
  String addressFor(String saved) {
    final c = _client;
    final active = _active;
    return c != null && active != null && c.$2.trim() == saved.trim() ? active : saved;
  }

  Future<String> _address(String saved, String token) async {
    final active = _active;
    if (!_probe && active != null) return active;
    final candidates = candidateUrls(saved, _known);
    final found = candidates.length == 1
        ? saved
        : await firstReachable(candidates, check ?? httpCheck(token, endpoint));
    if (found == null) throw const SocketException('No address answered');
    // Sync was set up again meanwhile: this address belongs to the setup before.
    if (_client?.$2 != saved || _client?.$3 != token) return found;
    _probe = false;
    return _active = found;
  }

  Future<void> _remember(AppDatabase db, Object? hosts) async {
    if (hosts is! List) return;
    final next = mergeKnown([for (final h in hosts) '$h'], _known);
    if (listEquals(next, _known)) return;
    _known = next;
    await db.writeSetting(syncKnownKey, jsonEncode(next));
  }

  void _startClient(SyncEngine engine, String url, String token) {
    status.value = 'Waiting for first sync';
    _timer = Timer.periodic(const Duration(minutes: 2), (_) {
      if (!_outOfSight) syncNow();
    });
    _changes = engine.db
        .tableUpdates(
          TableUpdateQuery.onAllTables(engine.db.allTables.where((t) => syncedTables.contains(t.actualTableName))),
        )
        .listen((_) {
          _debounce?.cancel();
          _debounce = Timer(const Duration(seconds: 4), syncSoon);
        });
    _client = (engine, url, token);
    unawaited(syncNow());
  }

  /// Whether this is a phone with Ember in the background, kept running by the AirPods connection, say. Asking
  /// the server every two minutes then only costs battery: a change here still syncs, and so does coming back.
  static bool get _outOfSight =>
      (Platform.isAndroid || Platform.isIOS) &&
      switch (WidgetsBinding.instance.lifecycleState) {
        AppLifecycleState.hidden || AppLifecycleState.paused || AppLifecycleState.detached => true,
        _ => false,
      };

  (SyncEngine, String, String)? _client;

  static Uri endpoint(String base, String path) {
    var b = base.trim();
    if (!b.contains('://')) b = 'http://$b';
    final u = Uri.parse(b);
    // Everything that goes to the person's own computer passes here: sync, files, their Claude plan, the agent.
    PlainHttp.allowOwnComputer(u.host);
    return u.replace(port: u.hasPort ? u.port : syncPort, path: path);
  }

  /// How far the computer's clock was ahead of this device's at the last sync; null when they agree or that is not
  /// known. The newest change wins, so a clock that is far off makes the wrong one win.
  final clockOff = ValueNotifier<Duration?>(null);

  /// Compares the time the computer put on its answer ([date], every one has it) with when the question left and the
  /// answer came. Null up to two minutes.
  @visibleForTesting
  static Duration? clockDifference(String? date, int sent, int back) {
    if (date == null) return null;
    try {
      final there = HttpDate.parse(date).millisecondsSinceEpoch;
      final off = there > back ? there - back : (there < sent ? there - sent : 0);
      return off.abs() < 2 * 60 * 1000 ? null : Duration(milliseconds: off);
    } catch (_) {
      return null;
    }
  }

  /// Something changed while a sync was running, which may have read that table already.
  bool _again = false;

  /// [syncNow] for a change made here: when one runs, another follows right after it. The change would otherwise wait
  /// for the next one, which on a phone that is put away may be hours later.
  @visibleForTesting
  Future<void> syncSoon() {
    if (_running) _again = true;
    return syncNow();
  }

  /// How long the computer may take to answer, as long as little is sent.
  @visibleForTesting
  static Duration patience = const Duration(seconds: 30);

  /// Sends the changes and waits for the answer. A first sync holds everything there is: the computer needs time for
  /// that, and a phone on a slow connection needs time to load it, so what counts there is that something still comes.
  static Future<http.Response> _exchange(Uri to, String token, String body, {required bool everything}) async {
    final client = IOClient(HttpClient()..connectionTimeout = const Duration(seconds: 15));
    try {
      final req = http.Request('POST', to)
        ..headers.addAll({'authorization': 'Bearer $token', 'content-type': 'application/json'})
        ..body = body;
      final wait = everything ? patience * 10 : patience + Duration(seconds: body.length ~/ (50 * 1024));
      final res = await client.send(req).timeout(wait);
      final bytes = await http.ByteStream(res.stream.timeout(patience)).toBytes();
      return http.Response.bytes(bytes, res.statusCode, headers: res.headers);
    } finally {
      client.close();
    }
  }

  /// Sends local changes and receives everyone else's. Does nothing when a sync runs.
  Future<void> syncNow() async {
    if (_client == null || _running) return;
    _running = true;
    final round = Completer<void>();
    _round = round.future;
    try {
      while (true) {
        final c = _client;
        if (c == null) break;
        _again = false;
        final ok = await _roundTrip(c);
        // Set up again meanwhile: the new setup still has to sync.
        if (_client == c && !(ok && _again)) break;
      }
    } finally {
      _running = false;
      round.complete();
    }
  }

  /// One round trip; true when it worked.
  Future<bool> _roundTrip((SyncEngine, String, String) c) async {
    final (engine, saved, token) = c;
    try {
      final url = await _address(saved, token);
      final state = await engine.state();
      final pushStart = SyncEngine.now();
      final changes = await engine.collect(state['lastPush']!);
      final res = await _exchange(
        endpoint(url, '/sync'),
        token,
        jsonEncode({'since': state['lastPull'], 'changes': changes}),
        everything: state['lastPull'] == 0,
      );
      // Sync was switched off or set up again while this was on its way: the answer is not for this setup.
      if (_client != c) return false;
      if (res.statusCode == 401) throw 'The server refused the sync key.';
      if (res.statusCode != 200) throw 'Server answered ${res.statusCode}.';
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      clockOff.value = clockDifference(res.headers['date'], pushStart, SyncEngine.now());
      final id = body['id'];
      if (await engine.meet(id: id is String ? id : null, mark: helloProof(token, 'server'))) {
        status.value = 'Another computer. Comparing everything once';
        return _again = true;
      }
      // The first time this device meets the server, keep a copy of how it was. Only once there is something to merge
      // in: a server that can't be reached would otherwise leave a new copy at every try.
      if (state['lastPull'] == 0) await safetyBackup(engine.db, 'first-sync');
      final received = await _apply(engine, (body['changes'] as Map).cast<String, dynamic>());
      await _remember(engine.db, body['addresses']);
      await engine.saveState(lastPull: (body['now'] as num).toInt(), lastPush: pushStart);
      // A server that can join rows both sides made: compare everything once, so the ones from before are joined too.
      if (body['joins'] == true && await engine.recheckOnce()) {
        _debounce?.cancel();
        _debounce = Timer(const Duration(seconds: 1), syncNow);
      }
      // Then the files those rows point at. A file that doesn't make it is tried again next time.
      final files = await syncResearchFiles(
        engine.db,
        (path, [query]) => endpoint(url, path).replace(queryParameters: query),
        token,
      );
      final via = url == saved ? '' : ' over ${endpoint(url, '').host}';
      status.value = files.failed == 0
          ? 'Synced at ${_hm(DateTime.now())}$via'
          : 'Synced at ${_hm(DateTime.now())}$via, ${files.failed} research ${files.failed == 1 ? 'file' : 'files'} still to send';
      failures.value = 0;
      await log.record(
        engine.db,
        SyncAttempt(
          at: SyncLog.clock(),
          ok: true,
          via: endpoint(url, '').host,
          sent: countChanges(changes),
          received: received,
        ),
      );
      return true;
    } on SocketException catch (e) {
      _failed('Server not reachable. Is the laptop on and Tailscale connected?');
      await log.failed(engine.db, e);
    } on TimeoutException catch (e) {
      _failed('Server not reachable (timed out).');
      await log.failed(engine.db, e);
    } catch (e) {
      _failed('Sync failed: $e');
      await log.failed(engine.db, e);
    }
    return false;
  }

  void _failed(String message) {
    // Next time, look at every address again: the computer may be on another network now.
    _probe = true;
    status.value = message;
    failures.value++;
  }

  /// Checks a server address and key before saving them.
  /// Whether what goes to [url] can be read on the way: plain http to an address on the internet.
  static bool readableOnTheWay(String url) {
    var b = url.trim();
    if (!b.contains('://')) b = 'http://$b';
    final u = Uri.tryParse(b);
    return u != null && u.isScheme('http') && u.host.contains(RegExp('[.:]')) && !isPrivateHost(u.host);
  }

  static Future<String?> test(String url, String token) async {
    try {
      final res = await http
          .get(endpoint(url, '/ping'), headers: {'authorization': 'Bearer $token'})
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 401) return 'The server refused this sync key.';
      if (res.statusCode != 200 || !res.body.contains('"hub"')) return 'That address is not an Ember server.';
      return null;
    } catch (_) {
      return 'Could not reach the server. Check the address and that Tailscale is connected.';
    }
  }

  /// The address a device came from, for the computer's log.
  static String? _from(HttpRequest req) {
    try {
      return req.connectionInfo?.remoteAddress.address;
    } catch (_) {
      return null;
    }
  }

  static String _hm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

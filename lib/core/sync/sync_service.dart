import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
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
import 'sync_live.dart';
import 'sync_log.dart';
import 'sync_seal.dart';
import 'sync_zip.dart';

const syncPort = 8787;

/// The computer this device synced with: its [name] (empty from 1.1.0), the [host] it answered at, and whether Ember
/// [found] it by looking around.
@immutable
class SyncPlace {
  const SyncPlace({required this.host, this.name = '', this.found = false});
  final String host, name;
  final bool found;

  /// Which computer and where, as a person would say it.
  String get text {
    final who = name.isEmpty ? 'Your computer' : name;
    final a = InternetAddress.tryParse(host);
    final tailscale = host.endsWith('.ts.net') || a != null && a.rawAddress[0] == 100 && isPrivateAddress(a);
    final where = tailscale
        ? 'over Tailscale'
        : (found ? 'found on this Wi-Fi' : (isPrivateHost(host) ? 'on this network' : 'over the internet'));
    return '$who, $where ($host)';
  }

  @override
  bool operator ==(Object other) =>
      other is SyncPlace && other.host == host && other.name == name && other.found == found;
  @override
  int get hashCode => Object.hash(host, name, found);
}

/// Runs Hub's sync, either as the server (the always-on laptop) or as a
/// client (phone, other PCs). Status changes are published through [status].
class SyncService {
  SyncService._();
  static final instance = SyncService._();

  /// A second device in the same test.
  @visibleForTesting
  factory SyncService.another() => SyncService._();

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
    _db = db;
    encrypted.value = null;
    plainDevice.value = false;
    failures.value = 0;
    _tries = _breaks = _wakes = 0;
    _waits = _zips = false;
    _mayAsk = true;
    await log.load(db);
    bigDeletion.value = readBigDeletion((await db.readSettings())[bigDeletionKey]);
    final engine = SyncEngine(db);
    if (mode == 'server' && token.isNotEmpty) {
      await engine.setRole('server');
      await _startServer(engine, token);
    } else if (mode == 'client' && url.isNotEmpty && token.isNotEmpty) {
      await engine.setRole('client');
      final kept = await db.readSettings();
      _known = decodeKnown(kept[syncKnownKey]);
      // Kept with the address it stood in for, so another address in Settings starts afresh.
      _active = switch ((kept[syncLastKey] ?? '').split(' ')) {
        [final last, final instead] when instead == url.trim() => last,
        _ => null,
      };
      place.value = null;
      olderFound.value = null;
      search.value = null;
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
    _soon?.cancel();
    _hangUp();
    if (_sight case final sight?) WidgetsBinding.instance.removeObserver(sight);
    _sight = null;
    final let = waiting.release();
    await _server?.close(force: true);
    _server = null;
    await let;
  }

  // Encryption (see sync_seal.dart)

  /// Whether the last answer of the computer was encrypted; null before the first. False only with 1.1.0.
  final encrypted = ValueNotifier<bool?>(null);

  /// On the computer: whether a device synced without encryption since it started.
  final plainDevice = ValueNotifier<bool>(false);

  AppDatabase? _db;
  final _seals = SealedServer();

  /// The devices that wait for news, on the computer.
  @visibleForTesting
  final waiting = WaitingDevices();

  /// Marks of the sync keys that were used encrypted. With those nothing goes out readable any more.
  static const sealedKey = 'device.sync.sealed';

  Future<bool> _pinned(String token) async {
    final db = _db;
    // Not known: rather nothing than readable.
    return db == null || _marks(await db.readSettings()).contains(helloProof(token, 'sealed'));
  }

  static List<String> _marks(Map<String, String> settings) => (settings[sealedKey] ?? '').split(' ');

  Future<void> _used(String token, {required bool sealed}) async {
    encrypted.value = sealed;
    final db = _db;
    if (sealed && db != null && !await _pinned(token)) {
      final marks = [helloProof(token, 'sealed'), ..._marks(await db.readSettings())].take(20);
      await db.writeSetting(sealedKey, marks.join(' ').trim());
    }
  }

  /// [inner], for requests to the person's own computer. Everything that carries the sync key goes through this: it
  /// encrypts them and keeps the key here.
  static http.Client own(http.Client inner) => SealedClient(inner, pinned: instance._pinned, onUsed: instance._used);

  // Server

  Future<void> _startServer(SyncEngine engine, String token) async {
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, syncPort);
    } catch (_) {
      status.value =
          'Your devices can\'t reach this computer: something else here already uses port $syncPort. Close it, a second '
          'Ember for example, then choose Off and Server again.';
      return;
    }
    final ips = await localAddresses();
    status.value = ips.isEmpty ? 'Ready, but this computer is not on a network' : 'Ready for your devices';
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
  static ({int since, Map<String, dynamic> changes, bool gzip}) _syncRequest(String raw) {
    final body = jsonDecode(raw);
    if (body case {'changes': final Map<String, dynamic> changes, 'since': final num? since}) {
      return (since: since?.toInt() ?? 0, changes: changes, gzip: body['gzip'] == true);
    }
    throw const FormatException('Not a sync request');
  }

  /// Answers one request to the server, encrypted when it came that way. Every path needs the sync key.
  @visibleForTesting
  Future<void> handle(HttpRequest req, SyncEngine engine, String token) async {
    // Read before anything is waited for: a question for news that is still coming in when sync stops is not kept.
    final round = waiting.round;
    if (!SealedServer.isSealed(req)) return _answer(req, engine, token, sealed: false, round: round);
    HttpRequest? inner;
    try {
      inner = await _seals.open(req, token);
    } catch (_) {}
    if (inner != null) return _answer(inner, engine, token, sealed: true, round: round);
    try {
      req.response.statusCode = HttpStatus.unauthorized;
      await req.response.close();
    } catch (_) {}
  }

  Future<void> _answer(
    HttpRequest req,
    SyncEngine engine,
    String token, {
    required bool sealed,
    required int round,
  }) async {
    final res = req.response..headers.contentType = ContentType.json;
    try {
      // Lets a phone check this is its computer before it sends the key here (see sync_addresses.dart).
      if (!sealed && req.method == 'GET' && req.uri.path == '/hello') {
        final nonce = req.uri.queryParameters['n'] ?? '';
        if (!isNonce(nonce)) {
          res.statusCode = HttpStatus.badRequest;
          return;
        }
        final local = req.connectionInfo?.remoteAddress.isLoopback ?? false;
        final answer = helloAnswer(
          token,
          nonce,
          host: req.headers.host ?? '',
          mine: [...await ownAddresses(), if (local) '127.0.0.1'],
        );
        res.write(jsonEncode({...answer, 'ticket': _seals.ticket(nonce)}));
        return;
      }
      if (!sealed && !rightKey(req.headers.value('authorization'), token)) {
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
        final sent = await _readBytes(req, maxSyncBytes);
        final unpacked = sent == null ? null : await unzip(sent, most: maxSyncBytes);
        if (unpacked == null) {
          res.statusCode = HttpStatus.requestEntityTooLarge;
          res.write(jsonEncode({'error': 'That is too much for one sync.'}));
          return;
        }
        final (:since, changes: theirs, gzip: zips) = _syncRequest(utf8.decode(unpacked));
        // A device syncing for the first time: keep a copy of the server's data before it merges in.
        if (since == 0) await safetyBackup(engine.db, 'first-sync');
        final received = await _apply(engine, theirs);
        final now = await engine.serve();
        final changes = await engine.collect(since == 0 ? -1 : since);
        final answer = utf8.encode(
          jsonEncode({
            'now': now,
            'changes': changes,
            'addresses': await advertisedHosts(),
            'joins': true,
            'id': await engine.serverId(),
            'name': computerName,
            // What this computer can do beyond 1.2: read compressed changes, and say when there is news.
            'gzip': true,
            'wait': true,
          }),
        );
        res.add(zips ? await zip(answer, most: maxSyncBytes) : answer);
        if (!sealed) plainDevice.value = true;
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
      // Whether something changed here, answered once it did (see sync_live.dart).
      if (req.method == 'POST' && req.uri.path == '/wait') {
        final raw = await _readCapped(req, 4096);
        await waiting.serve(req, engine, raw == null ? null : _tryJson(raw), round: round);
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
  static Future<String?> _readCapped(HttpRequest req, int maxBytes) async {
    final bytes = await _readBytes(req, maxBytes);
    return bytes == null ? null : utf8.decode(bytes, allowMalformed: true);
  }

  static Future<Uint8List?> _readBytes(HttpRequest req, int maxBytes) async {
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
    return length > maxBytes ? null : bytes.takeBytes();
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

  /// The addresses this computer proves to have (see [helloAnswer]); tests swap it.
  @visibleForTesting
  static Future<List<String>> Function() ownAddresses = localAddresses;

  /// What this computer is called on its network, so the phone can say which one it syncs with.
  static String get computerName {
    try {
      return Platform.localHostname;
    } catch (_) {
      return '';
    }
  }

  // Client

  /// Hosts the server told about, newest first ([syncKnownKey]).
  List<String> _known = [];

  /// The address that worked last; null until one did.
  String? _active;

  /// The computer of the last good sync: what it is called, where it answered, and whether looking around found it.
  final place = ValueNotifier<SyncPlace?>(null);

  /// A computer found by looking around that knows the key but runs 1.1.0, so it can't prove that it is not somebody
  /// in between. Only the person can say it is the right one (see sync_addresses.dart).
  final olderFound = ValueNotifier<String?>(null);

  /// What looking for the computer comes to, in plain words; null when there was nothing to look for.
  final search = ValueNotifier<String?>(null);

  /// Someone asked to look around: then a look just before does not matter.
  bool _askedToLook = false;

  /// How an address is asked to prove itself, how the network is looked at, and which networks there are; tests swap
  /// them.
  @visibleForTesting
  Future<Proven> Function(String url, String token) prove = _prove;
  @visibleForTesting
  Future<Found?> Function(String me, String token, {required int port, bool Function()? stopped}) look = _look;
  @visibleForTesting
  Future<List<String>> Function() networks = wifiAddresses;

  static Future<Proven> _prove(String url, String token) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      return await askHello(client, endpoint(url, '/hello'), token, timeout: const Duration(seconds: 6));
    } finally {
      client.close(force: true);
    }
  }

  static Future<Found?> _look(String me, String token, {required int port, bool Function()? stopped}) =>
      lookOnNetwork(me, token, port: port, stopped: stopped);

  /// Whether Ember may look around without being asked: on a phone that is in someone's hand.
  @visibleForTesting
  bool Function() mayLook = () =>
      (Platform.isAndroid || Platform.isIOS) && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  /// Where to reach the computer saved as [saved] right now: another of its addresses when it moved networks.
  /// Sync, the laptop's AI and the agent all follow it.
  String addressFor(String saved) {
    final c = _client;
    final active = _active;
    return c != null && active != null && c.$2.trim() == saved.trim() ? active : saved;
  }

  /// Where the computer is now: the address that worked last, else one of the others, else what looking around finds.
  /// Asked before every sync and not only after one failed, as the phone can have moved to a network where a stranger
  /// has that address.
  /// Null when sync was set up again meanwhile.
  Future<String?> _address((SyncEngine, String, String) c) async {
    final (engine, saved, token) = c;
    final asked = _askedToLook;
    _askedToLook = false;
    final settings = await engine.db.readSettings();
    final mark = helloProof(token, 'proves');
    final proves = settings[syncProvesKey] == mark;
    var otherKey = false, sure = false;
    Future<bool> right(String url) async {
      final p = await prove(url, token);
      // The address someone typed only has to know the key. The others also have to be the computer itself, once that
      // computer has shown it can say so.
      if (p == Proven.here) sure = true;
      if (url == saved.trim() && p == Proven.otherKey) otherKey = true;
      return p == Proven.here || p == Proven.key && (!proves || url == saved.trim());
    }

    final candidates = candidateUrls(saved, _known);
    final last = _active;
    var looked = false;
    var found = last != null && await firstReachable([last], right) != null ? last : null;
    if (found == null) {
      candidates.remove(last);
      found = await firstReachable(candidates, right);
    }
    // Not at a quick retry: looking around is for the rounds there always were.
    if (found == null && _client == c && (asked || !_quick)) {
      found = await _lookAround(c, settings, asked: asked);
      looked = sure = found != null;
    }
    if (_client != c) return null;
    if (found == null) throw otherKey ? otherKeyThere : const SocketException('No address answered');
    olderFound.value = null;
    search.value = null;
    // A public address of the computer is only allowed once it proved itself.
    PlainHttp.allowOwnComputer(address(found, '').host);
    if (sure && !proves) await engine.db.writeSetting(syncProvesKey, mark);
    if (found != last) await engine.db.writeSetting(syncLastKey, '$found ${saved.trim()}');
    _foundByLooking = looked || found == last && _foundByLooking;
    return _active = found;
  }

  bool _foundByLooking = false;

  /// What [syncFailureReason] knows as the wrong key.
  @visibleForTesting
  static const otherKeyThere = 'The computer at that address has another sync key.';

  /// How long the same network is left alone after a look that nobody asked for.
  static const _leaveAlone = Duration(hours: 6);

  /// Looks for the computer on the Wi-Fi this phone is on, once: when the person [asked], or by itself at most once in
  /// a while on the same network.
  Future<String?> _lookAround(
    (SyncEngine, String, String) c,
    Map<String, String> settings, {
    required bool asked,
  }) async {
    final (engine, saved, token) = c;
    if (!asked && !mayLook()) return null;
    final here = await networks();
    if (here.isEmpty) {
      if (asked) search.value = noWifi;
      return null;
    }
    final now = SyncLog.clock();
    if (!asked) {
      final [net, at] = [...(settings[syncLookedKey] ?? '').split(' '), ''].take(2).toList();
      final before = now.millisecondsSinceEpoch - (int.tryParse(at) ?? 0);
      if (net == networkOf(here.first) && before >= 0 && before < _leaveAlone.inMilliseconds) return null;
    }
    await engine.db.writeSetting(syncLookedKey, '${networkOf(here.first)} ${now.millisecondsSinceEpoch}');
    search.value = lookingAround;
    final base = address(saved, '');
    final found = await _lookOn(here, token, port: base.port, stopped: () => _client != c);
    if (_client != c) return null;
    if (found == null) {
      search.value = notFound;
    } else if (found.sure) {
      return 'http://${found.host}:${base.port}';
    } else {
      olderFound.value = base.port == syncPort ? found.host : '${found.host}:${base.port}';
      search.value = null;
    }
    return null;
  }

  Future<Found?> _lookOn(List<String> here, String token, {required int port, bool Function()? stopped}) async {
    Found? maybe;
    for (final me in here.take(2)) {
      final f = await look(me, token, port: port, stopped: stopped);
      if (f != null && f.sure) return f;
      maybe ??= f;
    }
    return maybe;
  }

  static const lookingAround = 'Looking for your computer on this Wi-Fi…';
  static const noWifi =
      'This device is not on Wi-Fi, so Ember can\'t look for your computer. Connect to the Wi-Fi your '
      'computer is on, or use Tailscale on both.';
  static const notFound =
      'Your computer was not found on this Wi-Fi. Check that it is on, that Ember is open there and '
      'set to Server, that it uses the same Wi-Fi, and that its firewall lets Ember through. Many campus and cafe '
      'networks keep devices apart; Tailscale on both works there.';

  /// Find my computer: tries every address and then looks around, once.
  Future<void> findComputer() async {
    if (_client == null) return;
    await settled();
    _askedToLook = true;
    await syncNow();
  }

  /// The same before sync is set up, with only the [token] known. Says in [search] when it finds nothing.
  Future<Found?> findWith(String token) async {
    final here = await networks();
    if (here.isEmpty) {
      search.value = noWifi;
      return null;
    }
    search.value = lookingAround;
    final found = await _lookOn(here, token.trim(), port: syncPort);
    search.value = found == null ? notFound : null;
    return found;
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
    final c = _client = (engine, url, token);
    _changes = syncedChanges(engine.db).listen((_) {
      _debounce?.cancel();
      _debounce = Timer(settle, () => _changed(c));
    });
    if (Platform.isAndroid || Platform.isIOS) {
      WidgetsBinding.instance.addObserver(_sight = _Sight(sightChanged));
    }
    unawaited(syncNow());
  }

  /// How long a change here waits for the next one before it goes out.
  @visibleForTesting
  static Duration settle = const Duration(seconds: 4);

  /// Something changed here. That can also be what just came from the computer: while this device hears of news there
  /// by itself, a sync with nothing to send is left out.
  Future<void> _changed((SyncEngine, String, String) c) async {
    if (_wait != null && !_running) {
      try {
        final state = await c.$1.state();
        // At 0 everything is still to be compared once.
        if (state['lastPull'] != 0 && !await c.$1.hasNews(state['lastPush']!)) return;
      } catch (_) {
        // Then it syncs, as it always did.
      }
    }
    if (_client == c) await syncSoon();
  }

  // News from the computer, and trying again soon

  /// Whether the computer said it can tell when there is news, and whether it can read compressed changes.
  bool _waits = false, _zips = false;

  /// False once a computer that said it can turned out not to know the question.
  bool _mayAsk = true;

  /// The time of the computer at the last good sync.
  int _heard = 0;

  /// The connection of the question that is open now; closing it is hanging up.
  http.Client? _wait;

  /// The next sync that is not up to the timer: after news, or after a failure.
  Timer? _soon;

  /// Failed syncs, broken waits and quick news in a row.
  int _tries = 0, _breaks = 0, _wakes = 0;

  /// Tells the computer that a new question comes from the device that asked before.
  final _me = newToken();

  _Sight? _sight;

  /// After how long a sync that failed is tried again. After the last one it is up to the timer.
  @visibleForTesting
  static List<Duration> retryAfter = const [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];

  /// How long nothing at all may come from the computer while waiting. It sends something every ten seconds.
  @visibleForTesting
  static Duration silence = const Duration(seconds: 25);

  /// News that comes sooner than this after the last sync counts as quick. After a few of those in a row the next sync
  /// waits longer and longer, so nothing that keeps changing (or a fault) makes two devices sync without end.
  @visibleForTesting
  static Duration calm = const Duration(seconds: 10);

  /// Whether someone may be looking at Ember: always on a computer. Not known on a phone (a sync in the background, say)
  /// counts as no.
  @visibleForTesting
  bool Function() inFront = () =>
      !(Platform.isAndroid || Platform.isIOS) ||
      switch (WidgetsBinding.instance.lifecycleState) {
        AppLifecycleState.resumed || AppLifecycleState.inactive => true,
        _ => false,
      };

  /// Ember came into sight or left it.
  @visibleForTesting
  void sightChanged() {
    if (!inFront()) {
      _soon?.cancel();
      _hangUp();
      return;
    }
    _tries = _breaks = 0;
    // Coming back syncs as well, and the wait starts after that: only when no sync did.
    Timer.run(_listen);
  }

  void _hangUp() {
    final wait = _wait;
    _wait = null;
    wait?.close();
  }

  void _syncIn(Duration after) {
    _soon?.cancel();
    _soon = Timer(after, () {
      if (inFront()) unawaited(_sync(quick: true));
    });
  }

  /// Keeps one question open at the computer, and syncs when it has news.
  Future<void> _listen() async {
    final c = _client, at = _active;
    if (c == null || at == null || _running || _wait != null || !_waits || !_mayAsk || !inFront()) return;
    final since = _heard;
    final client = _wait = own(IOClient(HttpClient()..connectionTimeout = const Duration(seconds: 15)));
    final open = Stopwatch()..start();
    try {
      while (true) {
        final asked = Stopwatch()..start();
        final news = await askForNews(client, endpoint(at, '/wait'), c.$3, since: since, me: _me, silence: silence);
        if (_wait != client) return;
        if (news == News.never) _mayAsk = false;
        if (news == News.never || news == News.later) return;
        _breaks = 0;
        if (open.elapsed >= calm) _wakes = 0;
        if (news == News.yes) {
          final extra = ++_wakes - 4;
          _syncIn(extra < 0 ? Duration.zero : Duration(seconds: min(60, 2 << min(extra, 5))));
          return;
        }
        // "Nothing" is only an answer after a wait. Up to the timer then, rather than asking without end.
        if (asked.elapsed < const Duration(seconds: 1)) return;
      }
    } catch (e) {
      if (_wait != client) return;
      // The computer went away or was started again, or the phone changed networks: a sync finds out.
      if (_passing(e) && _breaks < retryAfter.length) _syncIn(retryAfter[_breaks++]);
    } finally {
      client.close();
      if (_wait == client) _wait = null;
    }
  }

  /// Whether [e] can be over in a moment. A wrong key is not, nor is a computer that stopped encrypting.
  static bool _passing(Object e) =>
      e is SocketException && e is! NotOurComputer ||
      e is TimeoutException ||
      e is http.ClientException ||
      e is HttpException ||
      e is SealBroken;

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
    final u = address(base, path);
    // Everything that goes to the person's own computer passes here: sync, files, their Claude plan, the agent.
    PlainHttp.allowOwnComputer(u.host);
    return u;
  }

  static Uri address(String base, String path) {
    var b = base.trim();
    if (!b.contains('://')) b = 'http://$b';
    final u = Uri.parse(b);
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
  static Future<http.Response> _exchange(Uri to, String token, Uint8List body, {required bool everything}) async {
    final client = own(IOClient(HttpClient()..connectionTimeout = const Duration(seconds: 15)));
    try {
      final req = http.Request('POST', to)
        ..headers.addAll({'authorization': 'Bearer $token', 'content-type': 'application/json'})
        ..bodyBytes = body;
      final wait = everything ? patience * 10 : patience + Duration(seconds: body.length ~/ (50 * 1024));
      final res = await client.send(req).timeout(wait);
      final bytes = await http.ByteStream(res.stream.timeout(patience)).toBytes();
      return http.Response.bytes(bytes, res.statusCode, headers: res.headers);
    } finally {
      client.close();
    }
  }

  /// Sends local changes and receives everyone else's. Does nothing when a sync runs.
  Future<void> syncNow() => _sync();

  /// Whether a failure of the round that runs counts. A [_sync] that is quick was not there before Ember tried again
  /// soon, so its failures are left out of [failures] and the log: those still mean what they did.
  bool _counts = true;

  /// Whether the round that runs is only a quick retry. No longer once a usual sync was asked for meanwhile, or sync was
  /// set up again.
  bool _quick = false;

  Future<void> _sync({bool quick = false}) async {
    if (_running && !quick) {
      _counts = true;
      _quick = false;
    }
    if (_client == null || _running) return;
    _running = true;
    _counts = !quick;
    _quick = quick;
    _soon?.cancel();
    // What this device sends now is news at the computer, and not to this device.
    _hangUp();
    var ok = false;
    _again = _passed = false;
    final round = Completer<void>();
    _round = round.future;
    try {
      while (true) {
        final c = _client;
        if (c == null) break;
        _again = false;
        ok = await _roundTrip(c);
        // Set up again meanwhile: the new setup still has to sync.
        if (_client == c && !(ok && _again)) break;
      }
    } finally {
      _running = false;
      round.complete();
    }
    if (_client == null) return;
    if (ok) {
      _tries = 0;
      unawaited(_listen());
    } else if (_passed && _tries < retryAfter.length && inFront()) {
      _syncIn(retryAfter[_tries++]);
    }
  }

  /// Whether the last failure was one that can be over in a moment.
  bool _passed = false;

  /// One round trip; true when it worked.
  Future<bool> _roundTrip((SyncEngine, String, String) c) async {
    final (engine, saved, token) = c;
    try {
      final url = await _address(c);
      if (url == null) return false;
      final state = await engine.state();
      // Written down before anything is read: what changes here while this sync runs gets a later time, also when the
      // clock is set back meanwhile. It would otherwise count as sent, and nobody would ever hear of it.
      final pushStart = await engine.serve();
      final sent = SyncEngine.now();
      final changes = await engine.collect(state['lastPush']!);
      final plain = utf8.encode(jsonEncode({'since': state['lastPull'], 'changes': changes, 'gzip': true}));
      final small = _zips ? await zip(plain, most: maxSyncBytes) : plain;
      Future<http.Response> send(Uint8List body) =>
          _exchange(endpoint(url, '/sync'), token, body, everything: state['lastPull'] == 0);
      var res = await send(small);
      if (_client == c && isZipped(small) && res.statusCode != 200 && res.statusCode != 401) {
        // An older version may have been put back on the computer since it said it can read this.
        _zips = false;
        if (res.statusCode == 400) res = await send(plain);
      }
      // Sync was switched off or set up again while this was on its way: the answer is not for this setup.
      if (_client != c) return false;
      if (res.statusCode == 401) throw 'The server refused the sync key.';
      if (res.statusCode != 200) throw 'Server answered ${res.statusCode}.';
      final answer = await unzip(res.bodyBytes, most: maxSyncBytes);
      if (answer == null) throw const FormatException('Too much for one sync');
      final body = jsonDecode(utf8.decode(answer)) as Map<String, dynamic>;
      if (_client != c) return false;
      _zips = body['gzip'] == true;
      _waits = body['wait'] == true;
      clockOff.value = clockDifference(res.headers['date'], sent, SyncEngine.now());
      final id = body['id'];
      if (await engine.meet(id: id is String ? id : null, mark: helloProof(token, 'server'))) {
        status.value = 'Another computer. Comparing everything once';
        return _again = true;
      }
      // The first time this device meets the server, keep a copy of how it was. Only once there is something to merge
      // in: a server that can't be reached would otherwise leave a new copy at every try.
      if (state['lastPull'] == 0) await safetyBackup(engine.db, 'first-sync');
      place.value = SyncPlace(
        host: endpoint(url, '').host,
        name: body['name'] is String ? body['name'] as String : '',
        found: _foundByLooking,
      );
      final received = await _apply(engine, (body['changes'] as Map).cast<String, dynamic>());
      await _remember(engine.db, body['addresses']);
      await engine.saveState(lastPull: _heard = (body['now'] as num).toInt(), lastPush: pushStart);
      // A server that can join rows both sides made: compare everything once, so the ones from before are joined too.
      if (body['joins'] == true && await engine.recheckOnce()) {
        _debounce?.cancel();
        _debounce = Timer(const Duration(seconds: 1), syncNow);
      }
      // Then the files those rows point at. A file that doesn't make it is tried again next time.
      final client = own(http.Client());
      final ResearchFileSyncResult files;
      try {
        files = await syncResearchFiles(
          engine.db,
          (path, [query]) => endpoint(url, path).replace(queryParameters: query),
          token,
          client: client,
        );
      } finally {
        client.close();
      }
      final via = url == saved.trim() ? '' : ' over ${endpoint(url, '').host}';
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
      await _failed(
        engine,
        e,
        'Your computer is not reachable. Check that it is on with Ember open, and that both are on the same Wi-Fi or '
        'both on Tailscale.',
      );
    } on TimeoutException catch (e) {
      await _failed(engine, e, 'Your computer is not reachable right now: it took too long to answer.');
    } catch (e) {
      await _failed(
        engine,
        e,
        e == otherKeyThere
            ? '$e Copy the key from the computer again, or this is another computer with Ember.'
            : e is NotSealedAnyMore
            ? '$e'
            : 'Sync failed: $e',
      );
    }
    return false;
  }

  Future<void> _failed(SyncEngine engine, Object e, String message) async {
    _passed = _passing(e);
    if (!_counts && _passed) return;
    status.value = message;
    failures.value++;
    await log.failed(engine.db, e);
  }

  /// Whether what goes to [url] can be read on the way: plain http to an address on the internet.
  static bool readableOnTheWay(String url) {
    var b = url.trim();
    if (!b.contains('://')) b = 'http://$b';
    final u = Uri.tryParse(b);
    return u != null && u.isScheme('http') && u.host.contains(RegExp('[.:]')) && !isPrivateHost(u.host);
  }

  /// Checks a server address and key before saving them. Null when they are right.
  static Future<String?> test(String url, String token) async {
    const away =
        'No answer from that address. Check it, and that Ember is open on your computer. Away from home, both need '
        'Tailscale.';
    // The key stays here until the computer proved it has it too.
    try {
      final hello = endpoint(url, '/hello');
      final proven = await instance.prove(url, token.trim());
      if (proven == Proven.key || proven == Proven.here) return null;
      if (proven == Proven.otherKey) {
        return 'Your computer has another sync key. Copy it again from Settings → Sync there.';
      }
      await (await Socket.connect(hello.host, hello.port, timeout: const Duration(seconds: 4))).close();
      return 'Something answers at that address, but it is not Ember.';
    } catch (_) {
      return away;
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

/// Tells when Ember comes into sight or leaves it.
class _Sight with WidgetsBindingObserver {
  _Sight(this.changed);
  final void Function() changed;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // In between: on the way in or out, or only behind the notifications.
    if (state != AppLifecycleState.inactive) changed();
  }
}

// Encrypted sync: what an eavesdropper sees, what someone in between can do, and older versions.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_addresses.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_seal.dart';
import 'package:hub/core/sync/sync_service.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/sync_section.dart';

import 'core_sync_old.dart';

const _key = 'made-up-key-0123456789';

/// One request that went over the network, as someone in between has it.
class _Sent {
  _Sent(this.method, this.uri, this.headers, this.body);
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final Uint8List body;
}

/// A machine between the phone and the computer that sees everything and can change it.
class _Between {
  _Between(this._http, this._to);
  final HttpServer _http;
  final int _to;
  final requests = <_Sent>[];
  final answers = <Uint8List>[];
  Uint8List Function(Uint8List body)? changeRequest, changeAnswer;
  Map<String, Object?> Function(Map<String, Object?> hello)? changeHello;
  String get url => 'http://127.0.0.1:${_http.port}';

  static Future<_Between> start(int to) async {
    final b = _Between(await HttpServer.bind('127.0.0.1', 0), to);
    addTearDown(() => b._http.close(force: true));
    b._http.listen((r) => unawaited(b._pass(r).catchError((_) {})));
    return b;
  }

  Future<void> _pass(HttpRequest r) async {
    var body = Uint8List.fromList([for (final c in await r.toList()) ...c]);
    final headers = <String, String>{};
    r.headers.forEach((k, v) {
      if (!{'content-length', 'transfer-encoding', 'host', 'connection'}.contains(k)) headers[k] = v.join(',');
    });
    requests.add(_Sent(r.method, r.uri, headers, body));
    if (r.uri.path == '/sealed') body = changeRequest?.call(body) ?? body;
    final res = await send(_Sent(r.method, r.uri, headers, body));
    var out = res.bodyBytes;
    answers.add(out);
    if (r.uri.path == '/hello' && changeHello != null) {
      out = utf8.encode(jsonEncode(changeHello!((jsonDecode(res.body) as Map).cast<String, Object?>())));
    } else if (r.uri.path == '/sealed') {
      out = changeAnswer?.call(out) ?? out;
    }
    r.response.statusCode = res.statusCode;
    if (res.headers[sealHeader] case final h?) r.response.headers.set(sealHeader, h);
    r.response.add(out);
    await r.response.close();
  }

  /// Sends [s] to the computer, the first time or once more.
  Future<http.Response> send(_Sent s) async {
    final req = http.Request(s.method, Uri.parse('http://127.0.0.1:$_to').replace(path: s.uri.path, query: s.uri.query))
      ..headers.addAll(s.headers)
      ..bodyBytes = s.body;
    return http.Response.fromStream(await req.send());
  }

  /// Everything that was on the wire, as text.
  String get wire => [
    for (final r in requests) ...['${r.method} ${r.uri} ${r.headers}', latin1.decode(r.body)],
    for (final a in answers) latin1.decode(a),
  ].join('\n');
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final s = SyncService.instance;
  final advertised = SyncService.advertisedHosts;
  late AppDatabase phone, laptop;

  Future<int> computer({bool old = false}) async {
    final engine = old ? OldSyncEngine(laptop) : SyncEngine(laptop);
    await engine.setRole('server');
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((r) => engine is OldSyncEngine ? oldHandle(r, engine, _key) : s.handle(r, engine, _key));
    return server.port;
  }

  Future<void> connect(String url) async {
    await s.configure(phone, mode: 'client', url: url, token: _key);
    await s.settled();
  }

  Future<void> sync() async {
    await s.syncNow();
    await s.settled();
  }

  Future<List<String>> titles(AppDatabase db) async => [for (final n in await db.select(db.notes).get()) n.title];

  setUp(() async {
    phone = AppDatabase(NativeDatabase.memory());
    laptop = AppDatabase(NativeDatabase.memory());
    await SyncEngine(phone).recheckOnce();
    await SyncEngine(phone).saveState(lastPull: 1, lastPush: 1);
    SyncService.advertisedHosts = () async => [];
  });
  tearDown(() async {
    await s.stop();
    await s.settled();
    SyncService.advertisedHosts = advertised;
    for (final n in [s.place, s.search, s.olderFound, s.encrypted]) {
      n.value = null;
    }
    await phone.close();
    await laptop.close();
  });

  group('messages', () {
    final ticket = Uint8List(40);
    final nonce = 'ab' * 16;
    Future<List<Uint8List>> seal(List<int> body, {int number = 0}) async {
      final sealer = Sealer((await SealKeys.derive(_key, nonce, ticket)).up, number);
      return [
        await sealer.head({'x': 1}),
        await for (final f in sealer.add(Stream.value(body))) f,
        await sealer.close(),
      ];
    }

    Future<Uint8List> open(Iterable<Uint8List> frames, {int number = 0, String key = _key, bool down = false}) async {
      final keys = await SealKeys.derive(key, nonce, ticket);
      final opener = Opener(down ? keys.down : keys.up, number, Stream.fromIterable(frames));
      expect(await opener.head(), {'x': 1});
      return Uint8List.fromList([await for (final f in opener.body()) ...f]);
    }

    test('come out as they went in, whatever their size and however they are cut up', () async {
      final r = Random(1);
      for (final n in [0, 1, 65535, 65536, 65537, 131072, 200000]) {
        final body = Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
        final frames = await seal(body);
        expect(await open(frames), body, reason: '$n');
        if (n > 1000) continue;
        final all = [for (final f in frames) ...f];
        expect(
          await open([
            for (final b in all) Uint8List.fromList([b]),
          ]),
          body,
        );
      }
    });

    test('do not open when changed, swapped, cut off, added to, or meant for another place', () async {
      final frames = await seal(Uint8List(200000));
      final broken = throwsA(isA<SealBroken>());
      expect(frames, hasLength(5));
      for (final at in [0, 1, 4, 5, 40, frames[2].length - 1]) {
        final bad = [...frames]..[2] = (Uint8List.fromList(frames[2])..[at] ^= 1);
        await expectLater(open(bad), broken, reason: 'byte $at');
      }
      await expectLater(open([frames[0], frames[2], frames[1], frames[3], frames[4]]), broken);
      await expectLater(open([frames[0], frames[1], frames[3], frames[4]]), broken);
      await expectLater(open(frames.take(4)), broken);
      await expectLater(open([frames[0], frames[4]]), broken);
      await expectLater(open([...frames, Uint8List(1)]), broken);
      await expectLater(open(frames, number: 1), broken);
      await expectLater(open(frames, key: 'another'), broken);
      await expectLater(open(frames, down: true), broken);
    });

    // Worked out with Python's hmac and the cryptography package, so both ends can't be wrong in the same way.
    test('have the keys and bytes the standards say', () async {
      final keys = await SealKeys.derive(_key, nonce, ticket);
      String hex(List<int> b) => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
      expect(hex(await keys.up.extractBytes()), upHex);
      expect(hex(await keys.down.extractBytes()), downHex);
      final sealer = Sealer(keys.up, 7);
      await sealer.head({});
      await sealer.add(Stream.value(utf8.encode('hello'))).drain<void>();
      expect(hex(await sealer.close()), frameHex);
    });
  });

  group('sync', () {
    test('nobody on the way can read the key or the data, or see what was asked', () async {
      final between = await _Between.start(await computer());
      await phone.saveNote(title: 'Secret from the phone', body: 'x');
      await laptop.saveNote(title: 'Secret from the laptop', body: 'x');
      await connect(between.url);
      expect(s.failures.value, 0, reason: s.status.value);
      expect(await titles(phone), unorderedEquals(await titles(laptop)));
      expect(await titles(phone), hasLength(2));
      for (final word in [_key, 'Secret', 'Bearer', 'authorization', '/sync', 'tombstones', 'notes']) {
        expect(between.wire.contains(word), isFalse, reason: word);
      }
      expect(s.encrypted.value, isTrue);
      expect(s.plainDevice.value, isFalse);
      expect(s.clockOff.value, isNull);
    });

    test('a message that was sent before is not taken again, not even twice at once', () async {
      final between = await _Between.start(await computer());
      await phone.saveNote(title: 'once', body: 'x');
      await connect(between.url);
      expect(await titles(laptop), ['once']);
      final sent = between.requests.firstWhere((r) => r.uri.path == '/sealed');
      expect((await between.send(sent)).statusCode, HttpStatus.unauthorized);
      // The first one is held up, and somebody sends copies of it.
      await phone.saveNote(title: 'twice', body: 'x');
      final codes = <int>[];
      between.changeRequest = (body) {
        final held = between.requests.last;
        unawaited(between.send(held).then((r) => codes.add(r.statusCode)));
        unawaited(between.send(held).then((r) => codes.add(r.statusCode)));
        return body;
      };
      await sync();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final last = await between.send(between.requests.last);
      expect(last.statusCode, HttpStatus.unauthorized);
      expect(codes.where((c) => c == 200).length, lessThanOrEqualTo(1));
    });

    test('nor when its ticket is written in another way', () async {
      final between = await _Between.start(await computer());
      await phone.saveNote(title: 'once', body: 'x');
      await connect(between.url);
      expect(await titles(laptop), contains('once'));
      final sent = between.requests.lastWhere((r) => r.uri.path == '/sealed');
      final [nonce, ticket, no] = sent.headers[sealHeader]!.split(' ');
      // The same forty bytes for whoever decodes them.
      for (final other in {
        ticket.replaceAll('-', '+').replaceAll('_', '/'),
        ticket.replaceAll('=', '%3D'),
        ticket.replaceAll('=', '%3d'),
      }) {
        final again = await between.send(
          _Sent(sent.method, sent.uri, {...sent.headers, sealHeader: '$nonce $other $no'}, sent.body),
        );
        expect(again.headers[sealHeader], isNull, reason: 'answered $other a second time');
        expect(again.statusCode, isNot(200));
      }
    });

    test('an answer from before is not taken for a new one', () async {
      final between = await _Between.start(await computer());
      await connect(between.url);
      final old = between.answers.last;
      await laptop.saveNote(title: 'new', body: 'x');
      between.changeAnswer = (_) => old;
      await sync();
      expect(s.failures.value, 1);
      expect(await titles(phone), isEmpty);
      between.changeAnswer = null;
      await sync();
      expect(await titles(phone), ['new']);
    });

    test('changed or cut off on the way, nothing of it is applied', () async {
      final between = await _Between.start(await computer());
      await phone.saveNote(title: 'from the phone', body: 'x' * 100000);
      await laptop.saveNote(title: 'from the laptop', body: 'x' * 100000);
      final ways = <Uint8List Function(Uint8List)>[
        (b) => Uint8List.fromList(b)..[b.length - 3] ^= 1,
        (b) => Uint8List.sublistView(b, 0, b.length - 1),
        (b) => Uint8List.sublistView(b, 0, b.length ~/ 2),
        (b) => Uint8List(0),
      ];
      for (final way in ways) {
        between.changeRequest = way;
        await connect(between.url);
        expect(s.failures.value, 1);
        expect(await titles(laptop), ['from the laptop']);
      }
      between.changeRequest = null;
      for (final way in ways) {
        between.changeAnswer = way;
        await connect(between.url);
        expect(s.failures.value, 1);
        expect(await titles(phone), ['from the phone']);
      }
      between.changeAnswer = null;
      await sync();
      expect(await titles(phone), hasLength(2));
      expect(await titles(laptop), hasLength(2));
    });

    test('with 1.1.0 it works as before and says it is not encrypted; after an update it is, and stays so', () async {
      await useOldTriggers(laptop);
      await phone.saveNote(title: 'one', body: 'x');
      await connect('http://127.0.0.1:${await computer(old: true)}');
      expect(s.failures.value, 0, reason: s.status.value);
      expect(await titles(laptop), ['one']);
      expect(s.encrypted.value, isFalse);

      final between = await _Between.start(await computer());
      await connect(between.url);
      expect((s.failures.value, s.encrypted.value), (0, true), reason: s.status.value);

      // Someone in between makes the computer look like 1.1.0 again, also after the app was started again.
      between.changeHello = (h) => h..remove('ticket');
      between.requests.clear();
      await phone.saveNote(title: 'two', body: 'x');
      for (final again in [sync, () => connect(between.url)]) {
        await again();
        expect(s.failures.value, 1);
        expect(s.status.value, NotSealedAnyMore.text);
        expect(s.log.entries.value.first.reason, 'The computer answered without encryption');
        expect({for (final r in between.requests) r.uri.path}, {'/hello'});
        between.changeHello = null;
        await sync();
        expect(s.failures.value, 0);
        between.changeHello = (h) => h..remove('ticket');
        between.requests.clear();
      }
      expect(await titles(laptop), containsAll(['one', 'two']));

      // Also when another key was in use for a while.
      await phone.writeSetting(SyncService.sealedKey, '${(await phone.readSettings())[SyncService.sealedKey]} other');
      between.requests.clear();
      await connect(between.url);
      expect(s.status.value, NotSealedAnyMore.text);
      expect({for (final r in between.requests) r.uri.path}, {'/hello'});
    });

    test('a 1.1.0 phone still works with this computer, which says so', () async {
      await useOldTriggers(phone);
      final engine = OldSyncEngine(phone);
      await engine.setRole('client');
      await phone.saveNote(title: 'old phone', body: 'x');
      await SyncEngine(phone).saveState(lastPull: 1, lastPush: 1);
      await oldRoundTrip(engine, 'http://127.0.0.1:${await computer()}', _key);
      expect(await titles(laptop), ['old phone']);
      expect(s.plainDevice.value, isTrue);
      s.plainDevice.value = false;
    });
  });

  group('requests of any kind', () {
    late HttpServer server;
    late SealedServer seals;
    var now = Duration.zero;
    var pinned = false;
    var next = <Completer<void>>[];

    Future<void> answer(HttpRequest r) async {
      if (r.method == 'PUT') {
        final got = await r.fold<int>(0, (n, c) => n + c.length);
        r.response.statusCode = 201;
        r.response.write('${r.uri.queryParameters['path']} $got ${r.contentLength}');
      } else if (r.uri.path == '/live') {
        // As ClaudePlan.serveLive does.
        r.response
          ..headers.contentType = ContentType('application', 'x-ndjson', charset: 'utf-8')
          ..bufferOutput = false
          ..write('\n');
        for (var i = 0; i < 3; i++) {
          await next[i].future;
          r.response.write('piece $i\n');
        }
        r.response.write('${'x' * 200000}\n');
      } else if (r.uri.path == '/breaks') {
        try {
          await r.response.addStream(() async* {
            yield Uint8List(100000);
            throw 'disk';
          }());
        } catch (_) {}
      } else {
        r.response.statusCode = 404;
      }
      await r.response.close().catchError((_) {});
    }

    setUp(() async {
      now = Duration.zero;
      pinned = false;
      seals = SealedServer(clock: () => now);
      server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((r) async {
        if (r.uri.path == '/hello') {
          final n = r.uri.queryParameters['n']!;
          r.response.write(jsonEncode({'app': 'hub', 'proof': helloProof(_key, n), 'ticket': seals.ticket(n)}));
          return r.response.close();
        }
        final inner = await seals.open(r, _key);
        if (inner != null) return answer(inner);
        r.response.statusCode = 401;
        await r.response.close().catchError((_) {});
      });
    });
    tearDown(() => server.close(force: true));

    SealedClient client() {
      final c = SealedClient(
        http.Client(),
        pinned: (_) async => pinned,
        onUsed: (_, {required sealed}) async => pinned = sealed,
      );
      addTearDown(c.close);
      return c;
    }

    Uri at(String p) => Uri.parse('http://127.0.0.1:${server.port}$p');
    const auth = {'authorization': 'Bearer $_key'};

    test('files go up with their name and size, and an empty answer keeps its status', () async {
      final c = client();
      final put = http.Request('PUT', at('/files').replace(queryParameters: {'path': 'a b/ü.csv'}))
        ..headers.addAll(auth)
        ..bodyBytes = Uint8List(300000);
      final res = await http.Response.fromStream(await c.send(put));
      expect((res.statusCode, utf8.decode(res.bodyBytes)), (201, 'a b/ü.csv 300000 300000'));
      expect((await c.get(at('/none'), headers: auth)).statusCode, 404);
      expect(pinned, isTrue);
    });

    test('an answer that is written bit by bit is read bit by bit, in order and whole', () async {
      next = [for (var i = 0; i < 3; i++) Completer()];
      final res = await client().send(http.Request('POST', at('/live'))..headers.addAll(auth));
      expect(res.headers['content-type'], contains('x-ndjson'));
      final got = StringBuffer();
      final whole = res.stream.transform(utf8.decoder).forEach(got.write);
      Future<void> until(String text) async {
        for (var i = 0; i < 100 && !got.toString().endsWith(text); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(got.toString(), endsWith(text));
      }

      await until('\n');
      for (var i = 0; i < 3; i++) {
        // The computer waits for this, so what is read here was sent before the answer was done.
        next[i].complete();
        await until('piece $i\n');
        if (i == 1) break;
      }
      next[2].complete();
      await whole;
      expect(got.toString(), '\npiece 0\npiece 1\npiece 2\n${'x' * 200000}\n');
    });

    test('an answer that breaks off on the computer is an error here', () async {
      await expectLater(client().get(at('/breaks'), headers: auth), throwsA(anything));
    });

    test('a ticket runs out, and does not survive a restart of the computer', () async {
      final c = client();
      expect((await c.get(at('/x'), headers: auth)).statusCode, 404);
      now += SealedServer.life + const Duration(seconds: 1);
      await expectLater(c.get(at('/x'), headers: auth), throwsA(isA<SealBroken>()));
      expect((await c.get(at('/x'), headers: auth)).statusCode, 404, reason: 'with a new one');
      seals = SealedServer(clock: () => now);
      await expectLater(c.get(at('/x'), headers: auth), throwsA(isA<SealBroken>()));
      expect((await c.get(at('/x'), headers: auth)).statusCode, 404);
    });

    test('a machine without the key gets nothing but a random number', () async {
      final seen = <String>[];
      final stranger = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => stranger.close(force: true));
      stranger.listen((r) {
        seen.add('${r.method} ${r.uri.path} ${r.headers.value('authorization')}');
        r.response.write('{"app":"hub","proof":"x","ticket":"x"}');
        r.response.close();
      });
      await expectLater(
        client().post(Uri.parse('http://127.0.0.1:${stranger.port}/ai'), headers: auth, body: 'private'),
        throwsA(isA<SocketException>()),
      );
      expect(seen, ['GET /hello null']);
    });
  });

  testWidgets('the sync page says whether it is encrypted', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: const Scaffold(body: SyncWhere()),
      ),
    );
    s.encrypted.value = true;
    await t.pump();
    expect(find.text(SyncWhere.encryptedText), findsOneWidget);
    s.encrypted.value = false;
    await t.pump();
    expect(find.text(SyncWhere.plainText), findsOneWidget);
  });
}

const upHex = 'bf861a83c4c543aea694dc8f4da1b030e5b36589371c36e976bf130e61d8a26e';
const downHex = '3b681013e71a39420e3d111dea6389328bcdcf57929655a57279322073d84e35';
const frameHex = '0100000015f43c8e8895e906fb2835f45c1de04e93556df0f636';

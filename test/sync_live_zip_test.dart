// Smaller sync bodies, only between two that both understand them.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_addresses.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_seal.dart';
import 'package:hub/core/sync/sync_service.dart';
import 'package:hub/core/sync/sync_zip.dart';

const _key = 'made-up-key';
const _mb = 1024 * 1024;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('zip', () {
    test('comes back as it was, whatever the size', () async {
      final r = Random(1);
      for (final n in [0, 1, zipFrom - 1, zipFrom, 70000, 256 * 1024, 600001]) {
        final raw = Uint8List.fromList([for (var i = 0; i < n; i++) 32 + r.nextInt(20)]);
        final small = await zip(raw, most: _mb);
        expect(isZipped(small), n >= zipFrom, reason: '$n');
        expect(await unzip(small, most: _mb), raw);
      }
    });

    test('leaves alone what does not get smaller, and what the other side would not unpack', () async {
      final r = Random(1);
      final noise = Uint8List.fromList([for (var i = 0; i < 5000; i++) r.nextInt(256)]);
      expect(await zip(noise, most: _mb), same(noise));
      final big = Uint8List(3000);
      expect(await zip(big, most: 2999), same(big));
    });

    test('a small body that unpacks to far too much is dropped on the way', () async {
      final bomb = Uint8List.fromList(gzip.encode(Uint8List(200 * _mb)));
      expect(bomb.length, lessThan(_mb));
      final before = ProcessInfo.currentRss;
      final clock = Stopwatch()..start();
      expect(await unzip(bomb, most: 2 * _mb), isNull);
      printOnFailure('${clock.elapsedMilliseconds} ms');
      expect(ProcessInfo.currentRss - before, lessThan(60 * _mb));
      expect((await unzip(bomb, most: 200 * _mb))!.length, 200 * _mb);
    });

    test('damaged is an error', () async {
      final bad = Uint8List.fromList([0x1f, 0x8b, ...List.filled(500, 7)]);
      await expectLater(unzip(bad, most: _mb), throwsFormatException);
    });
  });

  group('sync', () {
    final s = SyncService.instance;
    late SyncService laptop;
    late AppDatabase phone, computer;
    late SyncEngine engine;

    /// What each /sync brought and what was answered: whether compressed.
    final brought = <bool>[];
    late bool version12;

    /// Answered in place of anything else.
    List<int>? instead;
    late String url;

    setUp(() async {
      phone = AppDatabase(NativeDatabase.memory());
      computer = AppDatabase(NativeDatabase.memory());
      laptop = SyncService.another();
      engine = SyncEngine(computer);
      await engine.setRole('server');
      SyncService.advertisedHosts = () async => [];
      s.inFront = () => false;
      brought.clear();
      version12 = false;
      instead = null;
      final seals = SealedServer();
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((r) async {
        if (!version12) return laptop.handle(r, engine, _key);
        // As 1.2 answers: it knows nothing of compression.
        final res = r.response;
        if (r.uri.path == '/hello') {
          final n = r.uri.queryParameters['n']!;
          final hello = helloAnswer(_key, n, host: '127.0.0.1', mine: ['127.0.0.1']);
          res.write(jsonEncode({...hello, 'ticket': seals.ticket(n)}));
          return res.close();
        }
        final inner = (await seals.open(r, _key))!;
        final bytes = await inner.fold(<int>[], (all, c) => all..addAll(c));
        brought.add(isZipped(bytes));
        if (instead case final answer?) {
          inner.response.add(answer);
          return inner.response.close();
        }
        try {
          final body = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
          await engine.apply((body['changes'] as Map).cast<String, dynamic>());
          final now = await engine.serve();
          final changes = await engine.collect(body['since'] as int);
          inner.response.write(jsonEncode({'now': now, 'changes': changes, 'id': await engine.serverId()}));
        } on FormatException {
          inner.response.statusCode = 400;
        }
        await inner.response.close();
      });
      url = 'http://127.0.0.1:${server.port}';
    });
    tearDown(() async {
      await s.stop();
      await s.settled();
      await laptop.stop();
      s.inFront = () => true;
      SyncService.maxSyncBytes = 256 * _mb;
      await phone.close();
      await computer.close();
    });

    Future<void> sync() async {
      await s.syncNow();
      await s.settled();
      expect(s.failures.value, 0, reason: s.status.value);
    }

    Future<void> connect() async {
      await s.configure(phone, mode: 'client', url: url, token: _key);
      await s.settled();
      await sync();
    }

    Future<Set<String>> titles(AppDatabase db) async => {for (final n in await db.select(db.notes).get()) n.title};
    final long = 'a long note ' * 5000;

    Future<Uint8List> post(List<int> body, {int status = 200}) async {
      final c = SealedClient(http.Client(), pinned: (_) async => true, onUsed: (_, {required sealed}) async {});
      try {
        final req = http.Request('POST', Uri.parse('$url/sync'))
          ..headers['authorization'] = 'Bearer $_key'
          ..bodyBytes = body;
        final res = await http.Response.fromStream(await c.send(req));
        expect(res.statusCode, status);
        return res.bodyBytes;
      } finally {
        c.close();
      }
    }

    List<int> ask({bool gzip = false, Object changes = const <String, Object?>{}}) =>
        utf8.encode(jsonEncode({'since': 1, 'changes': changes, if (gzip) 'gzip': true}));

    test('both new: long notes go both ways', () async {
      await connect();
      await phone.saveNote(title: 'up', body: long);
      await computer.saveNote(title: 'down', body: long);
      await sync();
      expect(await titles(phone), {'up', 'down'});
      expect(await titles(computer), {'up', 'down'});
      expect((await computer.select(computer.notes).get()).map((n) => n.body), everyElement(long));
      expect((await phone.select(phone.notes).get()).map((n) => n.body), everyElement(long));
    });

    test('a phone on 1.2 never gets something compressed; a new one does', () async {
      await computer.saveNote(title: 'down', body: long);
      final old = await post(ask());
      expect(isZipped(old), isFalse);
      expect(utf8.decode(old), contains('a long note'));
      final small = await post(ask(gzip: true));
      expect(isZipped(small), isTrue);
      expect(small.length, lessThan(old.length ~/ 10));
      // And compressed from the phone, which only a new one sends.
      final up = await zip(Uint8List.fromList(ask(changes: {'pad': long})), most: _mb);
      expect(isZipped(up), isTrue);
      expect(isZipped(await post(up)), isFalse);
    });

    test('a computer on 1.2 never gets something compressed', () async {
      version12 = true;
      await connect();
      await phone.saveNote(title: 'up', body: long);
      await sync();
      expect(await titles(computer), {'up'});
      expect(brought, everyElement(isFalse));
    });

    test('a computer put back to 1.2 gets it again as it can read it, in the same round', () async {
      await connect();
      version12 = true;
      await phone.saveNote(title: 'up', body: long);
      // The session went with the restart, and every sync makes its own.
      await sync();
      expect(await titles(computer), {'up'});
      expect(brought, [true, false]);
    });

    test('a bomb is refused, and changes nothing', () async {
      SyncService.maxSyncBytes = _mb;
      final bomb = gzip.encode(utf8.encode('{"since":1,"changes":{},"pad":"${' ' * (20 * _mb)}"}'));
      expect(bomb.length, lessThan(_mb ~/ 10));
      await post(bomb, status: 413);
      await post([0x1f, 0x8b, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10], status: 400);
      expect(await titles(computer), isEmpty);
    });

    test('a computer that answers with a bomb does no harm', () async {
      await connect();
      await phone.saveNote(title: 'mine', body: 'x');
      final before = await SyncEngine(phone).state();
      version12 = true;
      SyncService.maxSyncBytes = _mb;
      instead = gzip.encode(utf8.encode('{"now":1,"changes":{},"pad":"${' ' * (20 * _mb)}"}'));
      await s.syncNow();
      expect(s.failures.value, 1);
      expect(await SyncEngine(phone).state(), before);
      instead = null;
      await sync();
      expect(await titles(computer), {'mine'});
    });
  });

  test('how much smaller (made-up data)', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.batch((b) {
      for (var i = 0; i < 3000; i++) {
        b.customStatement(
          "INSERT INTO entries (counterparty, amount_cents, date, category, kind) VALUES (?, ?, ?, ?, 'expense')",
          ['Shop ${i % 90}', -i * 7 % 9000, 1760000000 + i * 5000, 'Food'],
        );
      }
    });
    final raw = utf8.encode(jsonEncode(await SyncEngine(db).collect(-1)));
    final clock = Stopwatch()..start();
    final small = await zip(raw, most: 256 * _mb);
    // ignore: avoid_print
    print('sync body: ${raw.length} -> ${small.length} bytes in ${clock.elapsedMilliseconds} ms');
    expect(small.length, lessThan(raw.length ~/ 3));
  });
}

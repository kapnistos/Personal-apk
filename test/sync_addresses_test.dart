import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_addresses.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_service.dart';

/// A sync server on a free local port that answers like the computer, with [token], and notes every key it is sent.
class _Server {
  _Server._(this.http, this.db, this.keysSeen);
  final HttpServer http;
  final AppDatabase db;
  final List<String> keysSeen;
  int get port => http.port;

  static Future<_Server> start(String token) async {
    final db = AppDatabase(NativeDatabase.memory());
    final engine = SyncEngine(db);
    await engine.setRole('server');
    final seen = <String>[];
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    s.listen((req) {
      final auth = req.headers.value('authorization');
      if (auth != null) seen.add(auth);
      SyncService.instance.handle(req, engine, token);
    });
    return _Server._(s, db, seen);
  }

  Future<void> close() async {
    await http.close(force: true);
    await db.close();
  }
}

Future<void> _waitForStatus(bool Function(String) done) async {
  final until = DateTime.now().add(const Duration(seconds: 20));
  while (!done(SyncService.instance.status.value)) {
    if (DateTime.now().isAfter(until)) fail('status stayed "${SyncService.instance.status.value}"');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  group('address helpers', () {
    test('new hosts come first, old ones are kept, loopback is never told about', () {
      expect(mergeKnown(['192.168.1.20', '127.0.0.1', '169.254.1.1'], ['203.0.113.7', '192.168.1.20']), [
        '192.168.1.20',
        '203.0.113.7',
      ]);
      final many = [for (var i = 0; i < 20; i++) '10.0.0.$i'];
      expect(mergeKnown(many, ['1.2.3.4']).length, maxKnownHosts);
    });

    test('candidates keep the saved address first, with its port', () {
      expect(candidateUrls('192.168.1.20:8787', ['192.168.1.20', '100.64.0.2', '203.0.113.7']), [
        '192.168.1.20:8787',
        'http://100.64.0.2:8787',
        'http://203.0.113.7:8787',
      ]);
      expect(candidateUrls('http://pc.local:9000', []), ['http://pc.local:9000']);
    });

    test('the first one in the list wins, even when another is faster', () async {
      final got = await firstReachable(['a', 'b'], (u) async {
        if (u == 'a') await Future<void>.delayed(const Duration(milliseconds: 50));
        return true;
      });
      expect(got, 'a');
      expect(await firstReachable(['a', 'b'], (u) async => u == 'b'), 'b');
      expect(await firstReachable(['a', 'b'], (u) async => throw 'down'), isNull);
    });

    test('a proof depends on the key and the challenge', () {
      expect(helloProof('k', 'n1'), helloProof('k', 'n1'));
      expect(helloProof('k', 'n1'), isNot(helloProof('k', 'n2')));
      expect(helloProof('k', 'n1'), isNot(helloProof('other', 'n1')));
    });
  });

  group('phone finds the computer on another network', () {
    late AppDatabase phone;
    final restoreHosts = SyncService.advertisedHosts;

    setUp(() async {
      phone = AppDatabase(NativeDatabase.memory());
      // Past the first sync, so no safety copy is written to disk.
      await SyncEngine(phone).setRole('client');
      await SyncEngine(phone).saveState(lastPull: 1, lastPush: 1);
    });

    tearDown(() async {
      await SyncService.instance.stop();
      SyncService.advertisedHosts = restoreHosts;
      await phone.close();
    });

    test('the server tells its addresses, and the phone remembers them', () async {
      final server = await _Server.start('secret');
      addTearDown(server.close);
      SyncService.advertisedHosts = () async => ['192.168.1.20', '203.0.113.7'];
      await SyncService.instance.configure(
        phone,
        mode: 'client',
        url: 'http://127.0.0.1:${server.port}',
        token: 'secret',
      );
      await _waitForStatus((s) => s.startsWith('Synced at'));
      expect(decodeKnown((await phone.readSettings())[syncKnownKey]), ['192.168.1.20', '203.0.113.7']);
      // The saved address worked, so it stays the one in use.
      expect(SyncService.instance.addressFor('http://127.0.0.1:${server.port}'), 'http://127.0.0.1:${server.port}');
    });

    test('when the saved address is gone, a known one that proves the key is used', () async {
      final server = await _Server.start('secret');
      addTearDown(server.close);
      await phone.writeSetting(syncKnownKey, '["127.0.0.1"]');
      final saved = 'http://ember-old-network.invalid:${server.port}';
      await SyncService.instance.configure(phone, mode: 'client', url: saved, token: 'secret');
      await _waitForStatus((s) => s.startsWith('Synced at'));
      expect(SyncService.instance.status.value, contains('over 127.0.0.1'));
      expect(SyncService.instance.addressFor(saved), 'http://127.0.0.1:${server.port}');
    });

    test('a stranger on a known address never receives the sync key', () async {
      final stranger = await _Server.start('someone-else');
      addTearDown(stranger.close);
      await phone.writeSetting(syncKnownKey, '["127.0.0.1"]');
      final saved = 'http://ember-old-network.invalid:${stranger.port}';
      await SyncService.instance.configure(phone, mode: 'client', url: saved, token: 'secret');
      await _waitForStatus((s) => s.contains('not reachable'));
      expect(stranger.keysSeen, isEmpty);
      expect(SyncService.instance.failures.value, 1);
    });

    test('a hello without a challenge is refused, and other paths still need the key', () async {
      final server = await _Server.start('secret');
      addTearDown(server.close);
      final c = HttpClient();
      addTearDown(c.close);
      Future<int> get(String path) async {
        final req = await c.get('127.0.0.1', server.port, path);
        final res = await req.close();
        await res.drain<void>();
        return res.statusCode;
      }

      expect(await get('/hello'), HttpStatus.badRequest);
      expect(await get('/ping'), HttpStatus.unauthorized);
      expect(await get('/hello?n=abc'), HttpStatus.badRequest, reason: 'only what a phone sends is answered');
      expect(await get('/hello?n=${newNonce()}'), HttpStatus.ok);
    });
  });
}

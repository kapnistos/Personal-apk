// The phone finds the computer by itself, and strangers on the same network never get the sync key.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_addresses.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_log.dart';
import 'package:hub/core/sync/sync_service.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/sync_section.dart';

import 'core_sync_old.dart';

const _key = 'made-up-key';

/// One machine on the network, at [host], with everything it was sent.
class _Machine {
  _Machine(this.http);
  final HttpServer http;
  final seen = <String>[];
  int hellos = 0;
  String get host => http.address.address;

  static Future<_Machine> start(String host, int port, Future<void> Function(HttpRequest) answer) async {
    final m = _Machine(await HttpServer.bind(host, port));
    addTearDown(() => m.http.close(force: true));
    m.http.listen((r) {
      if (r.uri.path == '/hello') m.hellos++;
      m.seen.add('${r.uri}');
      r.headers.forEach((k, v) => m.seen.add('$k: $v'));
      unawaited(answer(r).catchError((_) {}));
    });
    return m;
  }

  void expectNoKey() => expect(seen.where((s) => s.contains(_key)), isEmpty, reason: '$host was sent the key');
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  // The binding above makes every connection answer 400 otherwise.
  HttpOverrides.global = null;
  final s = SyncService.instance;
  final ownAddresses = SyncService.ownAddresses, advertised = SyncService.advertisedHosts;
  final (look, networks, mayLook) = (s.look, s.networks, s.mayLook);
  late AppDatabase phone, laptop;
  late int port;

  /// The computer, at [host]. [old] answers as 1.1.0 does.
  Future<_Machine> computer(String host, {bool old = false, String key = _key}) async {
    final engine = old ? OldSyncEngine(laptop) : SyncEngine(laptop);
    await engine.setRole('server');
    if (!old) SyncService.ownAddresses = () async => [host];
    final m = await _Machine.start(
      host,
      0,
      (r) => engine is OldSyncEngine ? oldHandle(r, engine, key) : s.handle(r, engine, key),
    );
    port = m.http.port;
    return m;
  }

  /// Somebody at [host] who asks the computer at [real] whatever they are asked, under [asHost]'s name.
  Future<_Machine> goBetween(String host, String real, {required String asHost, bool strip = false}) =>
      _Machine.start(host, port, (r) async {
        final c = HttpClient();
        final req = await c.getUrl(Uri(scheme: 'http', host: real, port: port, path: r.uri.path, query: r.uri.query));
        req.headers.host = asHost;
        final body = await utf8.decodeStream(await req.close());
        final answer = jsonDecode(body) as Map;
        if (strip) answer.remove('here');
        r.response.write(jsonEncode(answer));
        await r.response.close();
        c.close();
      });

  Future<Proven> ask(String host) async {
    final c = HttpClient();
    addTearDown(c.close);
    return askHello(
      c,
      Uri(scheme: 'http', host: host, port: port, path: '/hello'),
      _key,
      timeout: const Duration(seconds: 5),
    );
  }

  Future<void> sync() async {
    await s.syncNow();
    await s.settled();
  }

  Future<void> connect(String url) async {
    await s.configure(phone, mode: 'client', url: url, token: _key);
    await s.settled();
  }

  /// Looks around for real, at these machines only.
  void lookAt(List<String> hosts, {String on = '10.9.8.7'}) {
    looks = 0;
    s.networks = () async => [on];
    s.look = (me, token, {required port, stopped}) {
      looks++;
      return lookOnNetwork(me, token, port: port, hosts: hosts, stopped: stopped);
    };
  }

  setUp(() async {
    phone = AppDatabase(NativeDatabase.memory());
    laptop = AppDatabase(NativeDatabase.memory());
    await SyncEngine(phone).recheckOnce();
    await SyncEngine(phone).saveState(lastPull: 1, lastPush: 1);
    SyncService.advertisedHosts = () async => [];
    s.networks = () async => [];
    s.mayLook = () => false;
  });
  tearDown(() async {
    await s.stop();
    await s.settled();
    SyncService.ownAddresses = ownAddresses;
    SyncService.advertisedHosts = advertised;
    s.look = look;
    s.networks = networks;
    s.mayLook = mayLook;
    s.place.value = null;
    s.search.value = null;
    s.olderFound.value = null;
    SyncLog.clock = DateTime.now;
    await phone.close();
    await laptop.close();
  });

  group('proof', () {
    test('the computer proves the key and its address; one with another key proves nothing', () async {
      await computer('127.0.0.2');
      expect(await ask('127.0.0.2'), Proven.here);
      await computer('127.0.0.4', key: 'something else');
      expect(await ask('127.0.0.4'), Proven.otherKey);
    });

    test('1.1.0 proves the key only', () async {
      await computer('127.0.0.2', old: true);
      expect(await ask('127.0.0.2'), Proven.key);
    });

    test('someone who passes the question on never counts as the computer', () async {
      await computer('127.0.0.2');
      await goBetween('127.0.0.3', '127.0.0.2', asHost: '127.0.0.3');
      await goBetween('127.0.0.5', '127.0.0.2', asHost: '127.0.0.2');
      // The key is right, as the real computer answered; the address is not.
      expect(await ask('127.0.0.3'), Proven.key);
      expect(await ask('127.0.0.5'), Proven.key);
    });

    test('a redirect to the computer is not followed', () async {
      final real = await computer('127.0.0.2');
      await _Machine.start('127.0.0.3', port, (r) async {
        await r.response.redirect(r.uri.replace(scheme: 'http', host: '127.0.0.2', port: port));
      });
      expect(await ask('127.0.0.3'), Proven.nothing);
      expect(real.hellos, 0);
    });

    test('the two proofs can not stand in for each other', () {
      final n = newNonce();
      expect(isNonce(n), isTrue);
      for (final bad in ['', 'abc', '${n}0', n.toUpperCase().replaceAll(RegExp('[0-9]'), 'A'), 'here:10.0.0.1:$n']) {
        expect(isNonce(bad), isFalse, reason: bad);
      }
      expect(hereProof(_key, '10.0.0.1', n), isNot(hereProof(_key, '10.0.0.2', n)));
      expect(hereProof(_key, '10.0.0.1', n), isNot(helloProof(_key, n)));
    });
  });

  group('looking around', () {
    test('finds the computer between strangers, asks each once and tells nobody the key', () async {
      final real = await computer('127.0.0.9');
      final strangers = [
        await _Machine.start('127.0.0.2', port, (r) async {
          // One that never stops talking.
          for (var i = 0; i < 100; i++) {
            r.response.write('x' * 1000);
          }
          await r.response.close();
        }),
        await _Machine.start('127.0.0.3', port, (r) async {
          r.response.write('{"app":"hub","proof":"${'0' * 64}","here":"${'0' * 64}"}');
          await r.response.close();
        }),
        await _Machine.start('127.0.0.4', port, (r) async => Completer<void>().future),
        await goBetween('127.0.0.5', '127.0.0.9', asHost: '127.0.0.5'),
      ];
      final found = await lookOnNetwork(
        '127.0.0.1',
        _key,
        port: port,
        atOnce: 2,
        answer: const Duration(milliseconds: 500),
        hosts: [for (var i = 1; i < 12; i++) '127.0.0.$i'],
      );
      expect(found, (host: '127.0.0.9', sure: true));
      for (final m in [...strangers, real]) {
        m.expectNoKey();
      }
      for (final m in strangers) {
        expect(m.hellos, 1);
      }
    });

    test('only on Wi-Fi, and only on addresses of a home network', () {
      for (final wifi in ['wlan0', 'swlan0', 'ap0', 'en0']) {
        expect(isWifi(wifi, phone: true), isTrue, reason: wifi);
      }
      for (final other in ['rmnet_data1', 'tun0', 'utun3', 'pdp_ip0', 'lo', 'dummy0', 'rndis0']) {
        expect(isWifi(other, phone: true), isFalse, reason: other);
      }
      expect(isWifi('Wi-Fi', phone: false), isTrue);
      expect(isWifi('vEthernet (WSL)', phone: false), isFalse);
      for (final fine in ['192.168.1.5', '10.1.2.3', '172.20.10.2']) {
        expect(canLookAround(fine), isTrue, reason: fine);
      }
      for (final not in ['100.64.0.2', '127.0.0.1', '169.254.3.4', '203.0.113.7', '8.8.8.8', 'x']) {
        expect(canLookAround(not), isFalse, reason: not);
      }
    });
  });

  group('sync', () {
    test('on another Wi-Fi the phone finds the computer, says where, and goes there first the next time', () async {
      final real = await computer('127.0.0.9');
      lookAt(['127.0.0.3', '127.0.0.9']);
      s.mayLook = () => true;
      await connect('127.0.0.250:$port');
      expect(s.failures.value, 0, reason: s.status.value);
      expect(s.place.value?.host, '127.0.0.9');
      expect(s.place.value?.text, '${Platform.localHostname}, found on this Wi-Fi (127.0.0.9)');
      expect(looks, 1);

      // After a restart: straight there.
      real.hellos = 0;
      await connect('127.0.0.250:$port');
      // One to find it, one for the encryption.
      expect((s.failures.value, looks, real.hellos), (0, 1, 2));
      // Another address in Settings starts afresh.
      await connect('127.0.0.251:$port');
      expect(looks, 1, reason: 'the same network a moment ago');
      expect(s.failures.value, 1);
    });

    test('looks once by itself on a network, always when asked, and never without Wi-Fi', () async {
      await computer('127.0.0.9');
      lookAt(['127.0.0.3']);
      await connect('127.0.0.250:$port');
      await sync();
      expect(looks, 0, reason: 'not in hand');
      s.mayLook = () => true;
      await sync();
      await sync();
      expect(looks, 1);
      expect(s.search.value, SyncService.notFound);
      await s.findComputer();
      expect(looks, 2);
      s.networks = () async => ['10.9.9.7'];
      await sync();
      expect(looks, 3, reason: 'another network');
      SyncLog.clock = () => DateTime.now().add(const Duration(hours: 7));
      await sync();
      await sync();
      expect(looks, 4);
      s.networks = () async => [];
      await s.findComputer();
      expect(looks, 4);
      expect(s.search.value, SyncService.noWifi);
    });

    test('a 1.1.0 computer that is found is shown, not used, until the person says so', () async {
      final old = await computer('127.0.0.9', old: true);
      lookAt(['127.0.0.9']);
      await connect('127.0.0.250:$port');
      await s.findComputer();
      expect(s.olderFound.value, '127.0.0.9:$port');
      expect(s.failures.value, greaterThan(0));
      old.expectNoKey();
      // Typed or confirmed, it works as it did.
      expect(await SyncService.test('127.0.0.9:$port', _key), isNull);
      await connect('127.0.0.9:$port');
      expect(s.failures.value, 0, reason: s.status.value);
      expect(s.olderFound.value, isNull);
      expect(s.place.value?.text, startsWith('Your computer, '));
    });

    test('an address that worked and now belongs to a stranger does not get the key', () async {
      final real = await computer('127.0.0.9');
      await connect('127.0.0.9:$port');
      expect(s.failures.value, 0, reason: s.status.value);
      await real.http.close(force: true);
      final stranger = await _Machine.start('127.0.0.9', port, (r) async => r.response.close());
      await sync();
      expect(s.failures.value, 1);
      expect(stranger.hellos, greaterThan(0));
      stranger.expectNoKey();
    });

    test('once the computer proved its address, nobody can pose as an older one at an address it once had', () async {
      final real = await computer('127.0.0.9');
      SyncService.advertisedHosts = () async => ['127.0.0.3'];
      await phone.writeSetting(syncKnownKey, '["127.0.0.3","127.0.0.9"]');
      final between = await goBetween('127.0.0.3', '127.0.0.9', asHost: '127.0.0.3', strip: true);
      await connect('127.0.0.9:$port');
      expect(s.failures.value, 0, reason: s.status.value);
      await connect('127.0.0.250:$port');
      expect(s.place.value?.host, '127.0.0.9');
      expect(between.hellos, greaterThan(0));
      between.expectNoKey();
      real.expectNoKey();
    });

    test('checking a typed address says what is wrong, without giving the key away', () async {
      final other = await computer('127.0.0.9', key: 'something else');
      expect(await SyncService.test('127.0.0.9:$port', _key), 'The server has another sync key.');
      other.expectNoKey();
      await connect('127.0.0.9:$port');
      expect(s.status.value, contains('another sync key'));
      expect(s.log.entries.value.first.reason, 'Wrong key');
      other.expectNoKey();
      final site = await _Machine.start('127.0.0.8', port, (r) async => r.response.close());
      expect(await SyncService.test('127.0.0.8:$port', _key), 'That address is not an Ember server.');
      site.expectNoKey();
      expect(await SyncService.test('127.0.0.250:$port', _key), startsWith('Could not reach'));
    });
  });

  testWidgets('the sync page says which computer, what looking came to, and asks about an older one', (t) async {
    String? used;
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: SyncWhere(onUse: (h) => used = h)),
      ),
    );
    expect(find.byType(Text), findsNothing);
    s.place.value = const SyncPlace(host: '192.168.1.20', name: 'DESK', found: true);
    await t.pump();
    expect(find.text('DESK, found on this Wi-Fi (192.168.1.20)'), findsOneWidget);
    s.search.value = SyncService.notFound;
    await t.pump();
    expect(find.textContaining('was not found on this Wi-Fi'), findsOneWidget);
    s.olderFound.value = '10.0.0.5';
    await t.pump();
    await t.tap(find.text('It is the same, use it'));
    expect(used, '10.0.0.5');
    expect(const SyncPlace(host: '100.64.0.2').text, 'Your computer, over Tailscale (100.64.0.2)');
  });
}

int looks = 0;

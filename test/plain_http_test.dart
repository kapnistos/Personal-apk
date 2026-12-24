// Plain http stays at home: nothing readable goes over the internet, and sync works as before.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart' show NetworkImage;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:hub/apps/calendar/feed_sync.dart';
import 'package:hub/apps/mail/mail_service.dart';
import 'package:hub/core/load_banner.dart';
import 'package:hub/core/plain_http.dart';
import 'package:hub/core/sync/sync_service.dart';

/// Not a real site: an address kept for examples (RFC 5737). A connection to it would hang, so a quick answer also shows
/// that none was tried.
const internet = 'http://203.0.113.7';

final refused = throwsA(predicate(PlainHttpRefused.isIt, 'refused as not encrypted'));

/// Runs [body] with a small server on this computer and Ember's rule in place.
Future<void> withServer(
  Future<void> Function(HttpServer server, List<String> seen) body, {
  bool Function(InternetAddress)? private,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final seen = <String>[];
  server.listen((r) async {
    seen.add(r.uri.path);
    if (r.uri.path == '/away') {
      r.response.statusCode = 302;
      r.response.headers.set('location', '$internet/');
    } else {
      r.response.write('hello');
    }
    await r.response.close();
  });
  final before = HttpOverrides.current;
  HttpOverrides.global = PlainHttp(private: private ?? isPrivateAddress);
  try {
    await body(server, seen);
  } finally {
    HttpOverrides.global = before;
    await server.close(force: true);
  }
}

void main() {
  test('which addresses count as home', () {
    for (final a in [
      '127.0.0.1', '10.1.2.3', '192.168.1.20', '172.16.0.1', '172.31.255.1', '169.254.3.4', '::1', 'fe80::1', //
      '100.64.0.1', '100.101.102.103', '100.127.255.254', 'fd7a:115c:a1e0::1', '::ffff:192.168.1.20',
      'localhost', 'laptop', 'laptop.local', 'laptop.fritz.lan', 'laptop.tail1234.ts.net',
    ]) {
      expect(isPrivateHost(a), isTrue, reason: a);
    }
    for (final a in [
      '203.0.113.7', '100.63.0.1', '100.128.0.1', '172.32.0.1', '172.15.0.1', '192.169.0.1', '2001:db8::1', //
      '::ffff:203.0.113.7', 'example.com', '10.example.com', '192.168.1.20.example.com', 'local.example.com', '',
    ]) {
      expect(isPrivateHost(a), isFalse, reason: a);
    }
  });

  test('http works at home and is refused on the internet, before anything is sent', () async {
    await withServer((server, seen) async {
      expect((await http.get(Uri.parse('http://127.0.0.1:${server.port}/a'))).body, 'hello');
      expect((await http.get(Uri.parse('http://localhost:${server.port}/b'))).body, 'hello');
      await expectLater(http.get(Uri.parse('$internet/')).timeout(const Duration(seconds: 3)), refused);
      await expectLater(
        http.post(Uri.parse('$internet:8787/sync'), body: 'x').timeout(const Duration(seconds: 3)),
        refused,
      );
      expect(seen, ['/a', '/b']);
    });
  });

  test('a redirect cannot lead to an unencrypted page either', () async {
    await withServer((server, seen) async {
      await expectLater(
        http.get(Uri.parse('http://127.0.0.1:${server.port}/away')).timeout(const Duration(seconds: 3)),
        refused,
      );
      expect(seen, ['/away']);
    });
  });

  test('a name is judged by the address it leads to, and hears nothing when that is not at home', () async {
    // Stands for a site whose name leads to the internet: here every address counts as one.
    await withServer((server, seen) async {
      Future<ConnectionTask<Socket>> here(String host, int port) => Socket.startConnect('127.0.0.1', port);
      final url = Uri.parse('http://example.com:${server.port}/');
      final outside = PlainHttp(private: (_) => false, connect: here).createHttpClient(null);
      addTearDown(() => outside.close(force: true));
      await expectLater(outside.getUrl(url), refused);
      expect(seen, isEmpty);
      // The same name at home, such as a computer with a name of its own in the router.
      final home = PlainHttp(connect: here).createHttpClient(null);
      addTearDown(() => home.close(force: true));
      final res = await (await home.getUrl(url)).close();
      expect(await utf8.decodeStream(res), 'hello');
    });
  });

  test('the computer set up for sync answers wherever it is', () async {
    await withServer(private: (_) => false, (server, seen) async {
      final url = Uri.parse('http://127.0.0.1:${server.port}/ping');
      await expectLater(http.get(url), refused);
      // What every sync, file and agent request goes through.
      expect((await http.get(SyncService.endpoint('127.0.0.1:${server.port}', '/ping'))).body, 'hello');
      expect(seen, ['/ping']);
    });
  });

  test('sync says when others could read along', () {
    for (final fine in [
      '192.168.1.20',
      'http://100.101.102.103:8787',
      'laptop',
      'https://sync.example.com',
      '',
      '20',
    ]) {
      expect(SyncService.readableOnTheWay(fine), isFalse, reason: fine);
    }
    for (final open in ['203.0.113.7', 'http://203.0.113.7:8787', 'sync.example.com']) {
      expect(SyncService.readableOnTheWay(open), isTrue, reason: open);
    }
  });

  test('https still goes through with its own certificates checked', () async {
    const certificate = 'test/fixtures/localhost_certificate.pem';
    final context = SecurityContext()
      ..useCertificateChain(certificate)
      ..usePrivateKey('test/fixtures/test_rsa_key.pem');
    final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, context);
    server.listen((r) => (r.response..write('safe')).close());
    addTearDown(() => server.close(force: true));
    final url = Uri.parse('https://localhost:${server.port}/');
    final trusting = PlainHttp().createHttpClient(SecurityContext()..setTrustedCertificates(certificate));
    addTearDown(() => trusting.close(force: true));
    final res = await (await trusting.getUrl(url)).close();
    expect(await utf8.decodeStream(res), 'safe');
    final normal = PlainHttp().createHttpClient(null);
    addTearDown(() => normal.close(force: true));
    await expectLater(normal.getUrl(url), throwsA(isA<HandshakeException>()));
  });

  test('old http links of feeds, pictures and calendars ask for https; those at home stay', () {
    expect(preferHttps('http://example.com/feed?a=1'), 'https://example.com/feed?a=1');
    expect(preferHttps('http://example.com:80/feed'), 'https://example.com/feed');
    expect(preferHttps('https://example.com/feed'), 'https://example.com/feed');
    expect(preferHttps('http://192.168.1.20:8080/feed'), 'http://192.168.1.20:8080/feed');
    expect(FeedSync.normalize('http://example.com/a.ics').toString(), 'https://example.com/a.ics');
    expect(FeedSync.normalize('webcal://example.com/a.ics').toString(), 'https://example.com/a.ics');
    expect(FeedSync.normalize('http://nas.local/a.ics').toString(), 'http://nas.local/a.ics');
    expect(NetworkImage(preferHttps('http://example.com/a.jpg')).url, 'https://example.com/a.jpg');
  });

  test('the message says what is wrong instead of "No connection"', () {
    expect(friendlyLoadError(const PlainHttpRefused()), 'That address is not encrypted');
  });

  test('a mail server is only at home by its address, not by a name that starts like one', () {
    expect(MailService.isPrivateHost('192.168.1.20'), isTrue);
    expect(MailService.isPrivateHost('100.101.102.103'), isTrue);
    expect(MailService.isPrivateHost('localhost'), isTrue);
    expect(MailService.isPrivateHost('10.example.com'), isFalse);
    expect(MailService.isPrivateHost('127.example.com'), isFalse);
    expect(MailService.isPrivateHost('100.200.1.1'), isFalse);
  });
}

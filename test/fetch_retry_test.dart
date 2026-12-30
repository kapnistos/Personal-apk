import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/core/fetch.dart';
import 'package:hub/core/plain_http.dart';

void main() {
  group('fetchGet retry helper', () {
    test('retries once and only once on 502/503/504', () async {
      for (final status in [502, 503, 504]) {
        var calls = 0;
        final slept = <Duration>[];
        final client = MockClient((_) async {
          calls++;
          return calls == 1 ? http.Response('err', status) : http.Response('ok', 200);
        });
        final res = await fetchGet(
          Uri.parse('https://example.com/data'),
          client: client,
          timeout: const Duration(seconds: 5),
          retryDelay: const Duration(milliseconds: 123),
          sleep: (d) async => slept.add(d),
        );
        expect(res.statusCode, 200, reason: 'status $status');
        expect(calls, 2, reason: 'status $status');
        expect(slept, [const Duration(milliseconds: 123)]);
      }

      // If the second attempt also fails with 503, it stops after one retry.
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response('still down', 503);
      });
      final res = await fetchGet(
        Uri.parse('https://example.com/data'),
        client: client,
        timeout: const Duration(seconds: 5),
        sleep: (_) async {},
      );
      expect(res.statusCode, 503);
      expect(calls, 2);
    });

    test('retries once on dropped connection and timeout', () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        if (calls == 1) throw const SocketException('reset');
        return http.Response('ok', 200);
      });
      final res = await fetchGet(
        Uri.parse('https://example.com/drop'),
        client: client,
        timeout: const Duration(seconds: 5),
        sleep: (_) async {},
      );
      expect(res.statusCode, 200);
      expect(calls, 2);

      var timeoutCalls = 0;
      final timeoutClient = MockClient((_) async {
        timeoutCalls++;
        if (timeoutCalls == 1) throw TimeoutException('slow');
        return http.Response('ok', 200);
      });
      final res2 = await fetchGet(
        Uri.parse('https://example.com/timeout'),
        client: timeoutClient,
        timeout: const Duration(seconds: 5),
        sleep: (_) async {},
      );
      expect(res2.statusCode, 200);
      expect(timeoutCalls, 2);
    });

    test('never retries 404, other 4xx, or PlainHttpRefused', () async {
      for (final status in [400, 401, 403, 404, 429]) {
        var calls = 0;
        final client = MockClient((_) async {
          calls++;
          return http.Response('no', status);
        });
        final res = await fetchGet(
          Uri.parse('https://example.com/missing'),
          client: client,
          timeout: const Duration(seconds: 5),
          sleep: (_) async {},
        );
        expect(res.statusCode, status);
        expect(calls, 1, reason: 'must not retry HTTP $status');
      }

      var refusedCalls = 0;
      final refusedClient = MockClient((_) async {
        refusedCalls++;
        throw const PlainHttpRefused();
      });
      await expectLater(
        fetchGet(
          Uri.parse('http://public.example/feed'),
          client: refusedClient,
          timeout: const Duration(seconds: 5),
          sleep: (_) async {},
        ),
        throwsA(isA<PlainHttpRefused>()),
      );
      expect(refusedCalls, 1);
    });

    test('honours a short Retry-After and skips a long Retry-After', () async {
      var calls = 0;
      final slept = <Duration>[];
      final shortClient = MockClient((_) async {
        calls++;
        if (calls == 1) return http.Response('busy', 503, headers: {'retry-after': '2'});
        return http.Response('ok', 200);
      });
      final res = await fetchGet(
        Uri.parse('https://example.com/short'),
        client: shortClient,
        timeout: const Duration(seconds: 10),
        maxRetryAfter: const Duration(seconds: 3),
        sleep: (d) async => slept.add(d),
      );
      expect(res.statusCode, 200);
      expect(calls, 2);
      expect(slept, [const Duration(seconds: 2)]);

      // Too long Retry-After returns the 503 immediately without retrying or sleeping.
      calls = 0;
      slept.clear();
      final longClient = MockClient((_) async {
        calls++;
        return http.Response('busy', 503, headers: {'retry-after': '120'});
      });
      final res2 = await fetchGet(
        Uri.parse('https://example.com/long'),
        client: longClient,
        timeout: const Duration(seconds: 10),
        maxRetryAfter: const Duration(seconds: 3),
        sleep: (d) async => slept.add(d),
      );
      expect(res2.statusCode, 503);
      expect(calls, 1);
      expect(slept, isEmpty);
    });

    test('does not retry when a hanging request uses up the whole timeout', () async {
      var calls = 0;
      final slept = <Duration>[];
      final client = MockClient((_) {
        calls++;
        return Completer<http.Response>().future;
      });
      await expectLater(
        fetchGet(
          Uri.parse('https://example.com/hang'),
          client: client,
          timeout: const Duration(milliseconds: 60),
          retryDelay: const Duration(milliseconds: 10),
          sleep: (d) async => slept.add(d),
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(calls, 1);
      expect(slept, isEmpty);
    });

    test('closes the client it creates, even when the request hangs and times out', () async {
      var closed = false;
      await http.runWithClient(
        () async {
          await expectLater(
            fetchGet(Uri.parse('https://example.com/hang-close'), timeout: const Duration(milliseconds: 40)),
            throwsA(isA<TimeoutException>()),
          );
        },
        () => _ClosingSpyClient(onSend: (_) => Completer<http.StreamedResponse>().future, onClose: () => closed = true),
      );
      expect(closed, isTrue);
    });

    test('does not retry 503 when remaining time is less than the pause', () async {
      var fakeNow = DateTime.utc(2026, 12, 30, 12, 0, 0);
      var calls = 0;
      final slept = <Duration>[];
      final client = MockClient((_) async {
        calls++;
        fakeNow = fakeNow.add(const Duration(seconds: 11, milliseconds: 900));
        return http.Response('busy', 503);
      });
      final res = await fetchGet(
        Uri.parse('https://example.com/budget'),
        client: client,
        timeout: const Duration(seconds: 12),
        retryDelay: const Duration(milliseconds: 400),
        sleep: (d) async => slept.add(d),
        now: () => fakeNow,
      );
      expect(res.statusCode, 503);
      expect(calls, 1);
      expect(slept, isEmpty);
    });

    test('runLimited runs at most N tasks at a time and preserves order', () async {
      var active = 0;
      var peak = 0;
      final out = await runLimited(List.generate(14, (i) => i), 6, (i) async {
        active++;
        if (active > peak) peak = active;
        await Future<void>.delayed(Duration(milliseconds: (i % 3) * 5));
        active--;
        return i * 2;
      });
      expect(peak, 6);
      expect(out, [for (var i = 0; i < 14; i++) i * 2]);
    });
  });

  group('HttpValidators', () {
    test('parses case-insensitive headers and merges 304 headers', () {
      final v = HttpValidators.fromHeaders({'ETag': '"abc"', 'Last-Modified': 'Wed, 30 Dec 2026 10:00:00 GMT'})!;
      expect(v.toHeaders(), {'If-None-Match': '"abc"', 'If-Modified-Since': 'Wed, 30 Dec 2026 10:00:00 GMT'});
      final merged = v.mergeFromHeaders({'etag': '"def"'});
      expect(merged.etag, '"def"');
      expect(merged.lastModified, 'Wed, 30 Dec 2026 10:00:00 GMT');
      expect(HttpValidators.fromJson(merged.toJson())?.toHeaders(), merged.toHeaders());
    });
  });
}

class _ClosingSpyClient extends http.BaseClient {
  _ClosingSpyClient({required this.onSend, required this.onClose});

  final Future<http.StreamedResponse> Function(http.BaseRequest) onSend;
  final void Function() onClose;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => onSend(request);

  @override
  void close() => onClose();
}

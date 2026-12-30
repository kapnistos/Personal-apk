import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'plain_http.dart';

/// Saved `ETag` and `Last-Modified` values for a URL, used for conditional GET requests.
class HttpValidators {
  const HttpValidators({this.etag, this.lastModified});

  final String? etag;
  final String? lastModified;

  bool get isEmpty => (etag == null || etag!.isEmpty) && (lastModified == null || lastModified!.isEmpty);

  /// Headers to send on the next GET request.
  Map<String, String> toHeaders() => {
    if (etag != null && etag!.isNotEmpty) 'If-None-Match': etag!,
    if (lastModified != null && lastModified!.isNotEmpty) 'If-Modified-Since': lastModified!,
  };

  Map<String, String> toJson() => {
    if (etag != null && etag!.isNotEmpty) 'etag': etag!,
    if (lastModified != null && lastModified!.isNotEmpty) 'lastModified': lastModified!,
  };

  /// Reads validators from response headers (case-insensitive). Returns null when neither is present.
  static HttpValidators? fromHeaders(Map<String, String> headers) {
    String? etag;
    String? lastModified;
    for (final e in headers.entries) {
      final k = e.key.toLowerCase();
      if (k == 'etag') etag = e.value.trim();
      if (k == 'last-modified') lastModified = e.value.trim();
    }
    final v = HttpValidators(etag: etag, lastModified: lastModified);
    return v.isEmpty ? null : v;
  }

  /// Merges fresh headers (for example from a 304 response) over previously saved validators.
  HttpValidators mergeFromHeaders(Map<String, String> headers) {
    final fresh = fromHeaders(headers);
    if (fresh == null) return this;
    return HttpValidators(
      etag: (fresh.etag != null && fresh.etag!.isNotEmpty) ? fresh.etag : etag,
      lastModified: (fresh.lastModified != null && fresh.lastModified!.isNotEmpty) ? fresh.lastModified : lastModified,
    );
  }

  static HttpValidators? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final etag = raw['etag'] is String ? (raw['etag'] as String).trim() : null;
    final lastModified = raw['lastModified'] is String ? (raw['lastModified'] as String).trim() : null;
    final v = HttpValidators(etag: etag, lastModified: lastModified);
    return v.isEmpty ? null : v;
  }
}

/// Whether [status] is a short-lived server gateway failure worth retrying once for GET.
bool isRetryableStatus(int status) => status == 502 || status == 503 || status == 504;

/// Whether [error] is a dropped connection or timeout worth retrying once for GET.
/// Never retries [PlainHttpRefused].
bool isRetryableError(Object error) {
  if (PlainHttpRefused.isIt(error)) return false;
  return error is TimeoutException ||
      error is SocketException ||
      error is http.ClientException ||
      error is HttpException;
}

/// Parses a `Retry-After` header (seconds or HTTP-date) into a non-negative delay, or null if absent/invalid.
Duration? parseRetryAfter(Map<String, String> headers, {DateTime? now}) {
  String? raw;
  for (final e in headers.entries) {
    if (e.key.toLowerCase() == 'retry-after') {
      raw = e.value.trim();
      break;
    }
  }
  if (raw == null || raw.isEmpty) return null;
  final seconds = int.tryParse(raw);
  if (seconds != null) {
    return seconds <= 0 ? Duration.zero : Duration(seconds: seconds);
  }
  try {
    final target = HttpDate.parse(raw);
    final diff = target.difference((now ?? DateTime.now()).toUtc());
    return diff.isNegative ? Duration.zero : diff;
  } on FormatException {
    return null;
  }
}

/// Performs an HTTP GET with at most one retry after a short pause on a dropped connection,
/// a client-thrown timeout before the deadline, or 502/503/504, staying within [timeout] as the
/// overall deadline.
///
/// A request that uses up its whole [timeout] is NOT retried, so slow connections keep the full
/// time limit. Honours a short `Retry-After` header when present. Never retries 4xx or
/// [PlainHttpRefused]. When [client] is omitted, creates an own [http.Client] and closes it in
/// `finally` so an abandoned download stops.
Future<http.Response> fetchGet(
  Uri uri, {
  http.Client? client,
  Map<String, String>? headers,
  required Duration timeout,
  Duration retryDelay = const Duration(milliseconds: 400),
  Duration maxRetryAfter = const Duration(seconds: 3),
  Future<void> Function(Duration delay)? sleep,
  DateTime Function()? now,
}) async {
  final clock = now ?? DateTime.now;
  final pause = sleep ?? Future<void>.delayed;
  final deadline = clock().add(timeout);
  final ownClient = client == null ? http.Client() : null;
  final activeClient = client ?? ownClient!;

  var timedOutByUs = false;

  Future<http.Response> send(Duration remaining, {bool markTimeout = false}) {
    final call = activeClient.get(uri, headers: headers);
    return call.timeout(
      remaining,
      onTimeout: () {
        if (markTimeout) timedOutByUs = true;
        throw TimeoutException('Request timed out', remaining);
      },
    );
  }

  Duration timeLeft() => deadline.difference(clock());

  try {
    final firstLeft = timeLeft();
    if (firstLeft <= Duration.zero) {
      throw TimeoutException('Request timed out', timeout);
    }

    http.Response? retryResponse;
    Object? retryError;
    StackTrace? retryStack;

    try {
      final res = await send(firstLeft, markTimeout: true);
      if (!isRetryableStatus(res.statusCode)) return res;
      retryResponse = res;
    } catch (e, st) {
      if (timedOutByUs || !isRetryableError(e)) rethrow;
      retryError = e;
      retryStack = st;
    }

    final leftBeforeWait = timeLeft();
    if (leftBeforeWait <= Duration.zero) {
      if (retryResponse != null) return retryResponse;
      Error.throwWithStackTrace(retryError!, retryStack!);
    }

    final retryAfter = retryResponse == null ? null : parseRetryAfter(retryResponse.headers, now: clock());
    if (retryAfter != null && retryAfter > maxRetryAfter) {
      return retryResponse!;
    }
    final delay = retryAfter ?? retryDelay;
    if (delay >= leftBeforeWait) {
      if (retryResponse != null) return retryResponse;
      Error.throwWithStackTrace(retryError!, retryStack!);
    }

    await pause(delay);

    final secondLeft = timeLeft();
    if (secondLeft <= Duration.zero) {
      if (retryResponse != null) return retryResponse;
      Error.throwWithStackTrace(retryError!, retryStack!);
    }

    return await send(secondLeft);
  } finally {
    ownClient?.close();
  }
}

/// Runs [work] over [items] with at most [limit] calls in flight at once, preserving input order.
Future<List<R>> runLimited<T, R>(List<T> items, int limit, Future<R> Function(T item) work) async {
  if (items.isEmpty) return <R>[];
  final maxActive = limit < 1 ? 1 : limit;
  final results = List<R?>.filled(items.length, null);
  var next = 0;

  Future<void> worker() async {
    while (true) {
      final index = next++;
      if (index >= items.length) return;
      results[index] = await work(items[index]);
    }
  }

  final count = items.length < maxActive ? items.length : maxActive;
  await Future.wait([for (var i = 0; i < count; i++) worker()]);
  return results.cast<R>();
}

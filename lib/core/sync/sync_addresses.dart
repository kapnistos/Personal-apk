/// The computer's addresses change with the network it is on (home Wi-Fi, campus, Tailscale). The server tells
/// the phone every address it has at each sync; the phone keeps them here and, when the saved address stops
/// answering, tries the others. Moving between networks then needs no change in Settings.
///
/// The sync key only goes to the address the person saved, or to one that first proves it knows the key
/// ([helloProof]), so a stranger who ends up on an old address never sees it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// Settings key with the addresses the server last told about (a JSON list of hosts). A device setting like the
/// saved address: restoring another device's backup never overwrites it (see deviceSetting in backup.dart).
const syncKnownKey = 'syncKnown';

/// At most this many hosts are remembered, newest first.
const maxKnownHosts = 8;

/// What the server answers to a `/hello` challenge: proof it holds [token], without sending it.
String helloProof(String token, String nonce) =>
    Hmac(sha256, utf8.encode(token)).convert(utf8.encode('ember-hello:$nonce')).toString();

/// A fresh random challenge.
String newNonce() {
  final r = Random.secure();
  return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

/// Hosts worth telling a phone about: no loopback or link-local ones, which never work from another device.
List<String> advertisable(Iterable<String> hosts) => [
  for (final h in hosts)
    if (h.isNotEmpty && !h.startsWith('127.') && !h.startsWith('169.254.') && h != '0.0.0.0') h,
];

/// [fresh] first (what the server says now), then the older ones it didn't mention, without repeats.
List<String> mergeKnown(Iterable<String> fresh, Iterable<String> old) {
  final out = <String>[];
  for (final h in [...advertisable(fresh), ...old]) {
    if (!out.contains(h)) out.add(h);
    if (out.length == maxKnownHosts) break;
  }
  return out;
}

List<String> decodeKnown(String? raw) {
  if (raw == null || raw.isEmpty) return [];
  try {
    final v = jsonDecode(raw);
    return v is List ? [for (final h in v) '$h'] : [];
  } catch (_) {
    return [];
  }
}

Uri _base(String url) {
  var b = url.trim();
  if (!b.contains('://')) b = 'http://$b';
  return Uri.parse(b);
}

/// The saved address first, then the same address with each known host, keeping its scheme and port.
List<String> candidateUrls(String saved, List<String> known) {
  final base = _base(saved);
  final out = [saved.trim()];
  for (final h in known) {
    if (h == base.host) continue;
    final u = base.replace(host: h).toString();
    if (!out.contains(u)) out.add(u);
  }
  return out;
}

/// Checks one address: true when an Ember server with this key answers there.
typedef AddressCheck = Future<bool> Function(String url, {required bool saved});

/// Asks every candidate at once and returns the first one, in [candidates] order, that answered; null if none.
/// The saved address (first) wins whenever it works, so a working setup never changes.
Future<String?> firstReachable(List<String> candidates, AddressCheck check) async {
  final answers = [for (var i = 0; i < candidates.length; i++) _quietly(() => check(candidates[i], saved: i == 0))];
  for (var i = 0; i < candidates.length; i++) {
    if (await answers[i]) return candidates[i];
  }
  return null;
}

/// A check that failed in any way is an address that did not answer.
Future<bool> _quietly(Future<bool> Function() check) async {
  try {
    return await check();
  } catch (_) {
    return false;
  }
}

/// The real check: the saved address with the key (as before), any other one only after it proved it holds the key.
AddressCheck httpCheck(
  String token,
  Uri Function(String base, String path) endpoint, {
  Duration timeout = const Duration(seconds: 4),
  http.Client? client,
}) {
  return (url, {required saved}) async {
    final c = client ?? http.Client();
    try {
      if (saved) {
        final res = await c.get(endpoint(url, '/ping'), headers: {'authorization': 'Bearer $token'}).timeout(timeout);
        return res.statusCode == 200 && res.body.contains('"hub"');
      }
      final nonce = newNonce();
      final res = await c.get(endpoint(url, '/hello').replace(queryParameters: {'n': nonce})).timeout(timeout);
      if (res.statusCode != 200) return false;
      final body = jsonDecode(res.body);
      return body is Map && body['app'] == 'hub' && body['proof'] == helloProof(token, nonce);
    } catch (_) {
      return false;
    } finally {
      if (client == null) c.close();
    }
  };
}

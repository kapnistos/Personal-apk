/// How the phone finds the computer. Its address changes with the network it is on (home Wi-Fi, campus, Tailscale).
/// The computer tells the phone every address it has at each sync; the phone keeps them, tries the one that worked last,
/// then the others, and then looks on the Wi-Fi it is on ([lookOnNetwork]). Moving between networks then needs no change
/// in Settings.
///
/// ## Who may hear the sync key
///
/// Any address can belong to a stranger: 192.168.1.20 is the computer at home and somebody else's in a cafe. So the
/// phone first asks `GET /hello` with a fresh random number n, and sends nothing else. The answer has two proofs, both
/// HMAC-SHA256 with the sync key K:
///
/// - `proof` = HMAC(K, "ember-hello:" + n). The machine knows K, or can ask one that does. All that 1.1.0 can say.
/// - `here` = HMAC(K, "ember-here:" + address + ":" + n), for the address in the request, and only when the computer
///   itself has that address. This also shows the phone talks to the computer and not to someone passing on questions.
///
/// Why this is safe:
///
/// - A stranger learns n and that Ember is in use. Not K: it is 192 random bits ([SyncService.newToken]), so neither
///   proof can be turned back into it or guessed from it. K itself is only sent after the proof was right.
/// - An answer from before does not fit a new n.
/// - Someone on the same network can pass the phone's question on to the real computer, which answers anybody. The
///   `proof` that comes back is right, but `here` is not: asked about the stranger's address, the computer finds that it
///   does not have it and says nothing; asked about its own, the answer is not for the address the phone wrote to.
/// - Redirects are not followed, which would be another way to pass a question on.
///
/// So an address that nobody chose needs `here`: one found by looking around always, one the computer told about as
/// soon as that computer has shown once that it can ([syncProvesKey]; before that a stranger could pose as an older
/// version). The address a person typed only needs `proof`, as it may be a name, or a router that passes it on to the
/// computer. A 1.1.0 computer that is found by looking around is shown to the person, who compares the address with the
/// one on the computer's screen, and is not used by itself.
///
/// What this does not do: someone who controls the network itself can still listen to plain http, or take over the
/// address after the proof.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../plain_http.dart';

/// Settings key with the addresses the server last told about (a JSON list of hosts). A device setting like the
/// saved address: restoring another device's backup never overwrites it (see deviceSetting in backup.dart).
const syncKnownKey = 'syncKnown';

/// At most this many hosts are remembered, newest first.
const maxKnownHosts = 8;

/// Settings of this device: the address that worked last, a mark of the key whose computer can prove its address, and
/// the network looked on last, with when.
const syncLastKey = 'device.sync.address';
const syncProvesKey = 'device.sync.proves';
const syncLookedKey = 'device.sync.looked';

/// What the server answers to a `/hello` challenge: proof it holds [token], without sending it.
String helloProof(String token, String nonce) => _mac(token, 'ember-hello:$nonce');

/// Proof that the computer with [token] is the one at [host] (see the top of this file).
String hereProof(String token, String host, String nonce) => _mac(token, 'ember-here:$host:$nonce');

String _mac(String token, String text) => Hmac(sha256, utf8.encode(token)).convert(utf8.encode(text)).toString();

/// What a phone sends as a challenge. Nothing else is answered.
bool isNonce(String n) => RegExp(r'^[0-9a-f]{32}$').hasMatch(n);

/// The computer's answer to `/hello` with [nonce], asked at [host], as the one that has the addresses [mine].
Map<String, Object?> helloAnswer(String token, String nonce, {required String host, required Iterable<String> mine}) =>
    {'app': 'hub', 'proof': helloProof(token, nonce), if (mine.contains(host)) 'here': hereProof(token, host, nonce)};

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

/// What a machine proved: nothing, that Ember runs there with another key, that it knows the key (or can ask one that
/// does), or that it is the computer with the key at this very address.
enum Proven { nothing, otherKey, key, here }

/// Asks the machine at [hello], an address with the path `/hello`, to prove itself. Sends a random number only.
Future<Proven> askHello(HttpClient client, Uri hello, String token, {required Duration timeout}) async {
  final nonce = newNonce();
  Future<Proven> ask() async {
    final req = await client.getUrl(hello.replace(queryParameters: {'n': nonce}));
    req.followRedirects = false;
    final res = await req.close();
    if (res.statusCode != HttpStatus.ok) return Proven.nothing;
    // A stranger may send for ever.
    final bytes = <int>[];
    await for (final chunk in res) {
      bytes.addAll(chunk);
      if (bytes.length > 4096) return Proven.nothing;
    }
    final body = jsonDecode(utf8.decode(bytes));
    if (body is! Map || body['app'] != 'hub') return Proven.nothing;
    if (body['here'] == hereProof(token, hello.host, nonce)) return Proven.here;
    return body['proof'] == helloProof(token, nonce) ? Proven.key : Proven.otherKey;
  }

  try {
    return await ask().timeout(timeout);
  } catch (_) {
    return Proven.nothing;
  }
}

/// Asks every candidate at once and returns the first one, in [candidates] order, that [check] accepts; null if none.
Future<String?> firstReachable(List<String> candidates, Future<bool> Function(String url) check) async {
  Future<bool> quietly(String url) async {
    try {
      return await check(url);
    } catch (_) {
      return false;
    }
  }

  final answers = [for (final c in candidates) quietly(c)];
  for (var i = 0; i < candidates.length; i++) {
    if (await answers[i]) return candidates[i];
  }
  return null;
}

/// This device's own addresses on Wi-Fi, also as a hotspot. On a computer: on any network that is not a virtual one.
/// Only home-like addresses: Ember never looks around on the internet.
Future<List<String>> wifiAddresses() async {
  try {
    final phone = Platform.isAndroid || Platform.isIOS;
    return [
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4))
        if (isWifi(i.name, phone: phone))
          for (final a in i.addresses)
            if (canLookAround(a.address)) a.address,
    ];
  } catch (_) {
    return [];
  }
}

/// Whether [name] is a Wi-Fi connection. Never mobile data (rmnet, pdp_ip) or a VPN (tun, utun).
bool isWifi(String name, {required bool phone}) => phone
    ? RegExp(r'^(wlan|swlan|ap\d|en0|bridge100)').hasMatch(name)
    : !RegExp(
        'vethernet|virtual|vmware|vbox|docker|wsl|tailscale|loopback|bluetooth',
        caseSensitive: false,
      ).hasMatch(name);

/// Whether the addresses around [address] are a home network's. Tailscale's are not next to each other.
bool canLookAround(String address) {
  final a = InternetAddress.tryParse(address);
  return a != null &&
      a.type == InternetAddressType.IPv4 &&
      isPrivateAddress(a) &&
      !a.isLoopback &&
      !a.isLinkLocal &&
      a.rawAddress[0] != 100;
}

/// The first three numbers of [address]: the part of the network [lookOnNetwork] looks at.
String networkOf(String address) => address.substring(0, address.lastIndexOf('.'));

/// A computer found by looking around: at [host], and whether it proved to be there itself ([Proven.here]). When not,
/// it runs 1.1.0, or somebody passes the questions on.
typedef Found = ({String host, bool sure});

/// Asks the up to 253 neighbours of [me], once each and [atOnce] at a time, whether they are the computer with [token].
/// Ends at the first that is sure. Bigger networks are not gone through: that would be thousands of addresses.
Future<Found?> lookOnNetwork(
  String me,
  String token, {
  int port = 8787,
  int atOnce = 32,
  Duration connect = const Duration(milliseconds: 800),
  Duration answer = const Duration(seconds: 3),
  Iterable<String>? hosts,
  bool Function()? stopped,
}) async {
  final net = networkOf(me);
  final todo = (hosts ?? [for (var i = 1; i < 255; i++) '$net.$i']).where((h) => h != me).iterator;
  Found? sure, maybe;
  final client = HttpClient()..connectionTimeout = connect;
  Future<void> worker() async {
    while (sure == null && !(stopped?.call() ?? false) && todo.moveNext()) {
      final host = todo.current;
      final uri = Uri(scheme: 'http', host: host, port: port, path: '/hello');
      switch (await askHello(client, uri, token, timeout: answer)) {
        case Proven.here:
          sure ??= (host: host, sure: true);
        case Proven.key:
          maybe ??= (host: host, sure: false);
        case Proven.nothing || Proven.otherKey:
      }
    }
  }

  try {
    await Future.wait([for (var i = 0; i < atOnce; i++) worker()]);
  } finally {
    client.close(force: true);
  }
  return sure ?? maybe;
}

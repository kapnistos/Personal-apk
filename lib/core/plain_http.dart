/// Unencrypted connections (http://) only go to addresses at home: this device, the home network, Tailscale.
///
/// Android's `usesCleartextTraffic` does not reach Ember's own connections: dart:io opens its sockets itself and never
/// asks Android. So the rule lives here, where every connection of `package:http`, `HttpClient` and `Image.network` is
/// opened, also the ones a redirect leads to. main.dart puts it in place before anything else runs.
library;

import 'dart:io';

/// Thrown instead of sending something readable over the internet. A [SocketException], so every screen that knows
/// what to say about a connection that failed knows this one too.
class PlainHttpRefused extends SocketException {
  const PlainHttpRefused() : super(text);
  static const text = 'This address is not encrypted (http). Use one that starts with https.';

  /// Whether [e] is this refusal, also after package:http wrapped it in an error of its own.
  static bool isIt(Object? e) => e is SocketException && e.message == text;
}

class PlainHttp extends HttpOverrides {
  /// [private] says whether an address is at home, [connect] opens a connection; tests swap them.
  PlainHttp({this.private = isPrivateAddress, this.connect = _connect});
  final bool Function(InternetAddress address) private;
  final Future<ConnectionTask<Socket>> Function(String host, int port) connect;
  static Future<ConnectionTask<Socket>> _connect(String host, int port) => Socket.startConnect(host, port);

  /// Hosts that may be reached without encryption wherever they are: only the computer someone set up as their own sync
  /// server (SyncService.endpoint). On a campus network that computer can have a public address, and the phone follows
  /// it there.
  static final _own = <String>{};
  static void allowOwnComputer(String host) => _own.add(host.toLowerCase());

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (url, proxyHost, proxyPort) => _open(url, context, proxyHost, proxyPort);

  Future<ConnectionTask<Socket>> _open(Uri url, SecurityContext? context, String? proxyHost, int? proxyPort) async {
    final host = url.host;
    if (url.isScheme('https')) {
      // Through a proxy HttpClient sets up the encryption itself, once the proxy answers.
      return proxyHost == null
          ? SecureSocket.startConnect(host, url.port, context: context)
          : Socket.startConnect(proxyHost, proxyPort!);
    }
    if (!url.isScheme('http')) throw ArgumentError('Unsupported scheme in $url');
    final fine = _own.contains(host.toLowerCase()) || isHomeName(host);
    final literal = InternetAddress.tryParse(host);
    // Known before connecting, so nothing at all is sent. Behind a proxy a name can't be checked, so it is refused.
    if (!fine && (literal != null ? !private(literal) : proxyHost != null)) throw const PlainHttpRefused();
    if (proxyHost != null) return Socket.startConnect(proxyHost, proxyPort!);
    final task = await connect(host, url.port);
    if (fine || literal != null) return task;
    // A name is judged by the address it led to. Looking it up beforehand could give another answer than the
    // connection gets. Nothing was sent yet at this point.
    return ConnectionTask.fromSocket(
      task.socket.then((s) {
        if (private(s.remoteAddress)) return s;
        s.destroy();
        throw const PlainHttpRefused();
      }),
      task.cancel,
    );
  }
}

/// Names that only mean something on a home network or in Tailscale. Such a computer can still have a public IPv6
/// address, so its address alone would not tell.
bool isHomeName(String host) {
  final h = host.toLowerCase();
  if (h.isEmpty || InternetAddress.tryParse(h) != null) return false;
  return !h.contains('.') ||
      RegExp(r'\.(localhost|local|lan|home|home\.arpa|internal|localdomain|ts\.net)$').hasMatch(h);
}

/// Whether [host], a name or an address as typed, is certainly on this device, the home network or Tailscale.
bool isPrivateHost(String host) {
  final a = InternetAddress.tryParse(host);
  return a == null ? isHomeName(host) : isPrivateAddress(a);
}

/// This device, a private network (RFC 1918, IPv6 fc00::/7), link-local, or Tailscale (100.64.0.0/10).
bool isPrivateAddress(InternetAddress address) {
  var b = address.rawAddress;
  if (b.length == 16) {
    final mapped = b.take(10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff;
    if (!mapped) {
      return address.isLoopback ||
          b.every((x) => x == 0) ||
          (b[0] & 0xfe) == 0xfc ||
          (b[0] == 0xfe && (b[1] & 0xc0) == 0x80);
    }
    b = b.sublist(12);
  }
  if (b.length != 4) return false;
  return switch ((b[0], b[1])) {
    (127, _) || (10, _) || (192, 168) || (169, 254) => true,
    (172, final x) => x >= 16 && x < 32,
    (100, final x) => x >= 64 && x < 128,
    (0, 0) => b[2] == 0 && b[3] == 0,
    _ => false,
  };
}

/// [url] with https when it is plain http to somewhere on the internet. For what other people publish (news, pictures,
/// calendars): nearly every site answers on both, and old links still say http.
String preferHttps(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null || !u.isScheme('http') || u.host.isEmpty || isPrivateHost(u.host)) return url;
  // A site on a port of its own has nothing to say about where its https is.
  return (u.hasPort && u.port != 80 ? u.replace(scheme: 'https') : u.replace(scheme: 'https', port: 443)).toString();
}

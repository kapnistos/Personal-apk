// Encrypted sync: a copy of a request that is held back on its way to the computer.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/sync/sync_addresses.dart';
import 'package:hub/core/sync/sync_seal.dart';

const _key = 'made-up-key-0123456789';

void main() {
  late HttpServer server;
  late SealedServer seals;
  var now = Duration.zero;
  var taken = 0, asked = 0;

  setUp(() async {
    now = Duration.zero;
    taken = asked = 0;
    seals = SealedServer(clock: () => now);
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((r) async {
      asked++;
      final inner = await seals.open(r, _key);
      if (inner == null) {
        r.response.statusCode = HttpStatus.unauthorized;
        return r.response.close().then((_) {}, onError: (_) {});
      }
      taken++;
      await inner.drain<void>();
      await inner.response.close();
    });
  });
  tearDown(() => server.close(force: true));

  /// What a phone sends for one request, and the header beside it.
  Future<(String, Uint8List)> message() async {
    final nonce = newNonce(), ticket = seals.ticket(nonce);
    final keys = await SealKeys.derive(_key, nonce, base64Url.decode(ticket));
    final sealer = Sealer(keys.up, 0);
    final head = await sealer.head({'m': 'POST', 'p': '/ai', 'l': 0});
    return ('$nonce $ticket 0', Uint8List.fromList([...head, ...await sealer.close()]));
  }

  /// Opens a request that says how long it will be, and gives the socket to send the rest on and the answer's first line.
  Future<(Socket, Future<String>)> open(String header, int length) async {
    final socket = await Socket.connect('127.0.0.1', server.port);
    addTearDown(socket.destroy);
    socket.write('POST /sealed HTTP/1.1\r\nhost: 127.0.0.1\r\n$sealHeader: $header\r\ncontent-length: $length\r\n\r\n');
    await socket.flush();
    return (socket, socket.cast<List<int>>().transform(latin1.decoder).transform(const LineSplitter()).first);
  }

  test('a copy that starts in time and is held back until its session is forgotten is not taken', () async {
    final (header, body) = await message();
    final (first, answer) = await open(header, body.length);
    first.add(body);
    expect(await answer, contains('200'));
    expect(taken, 1);
    // Whoever listened opens a request with the ticket while it is good, and keeps the rest for later.
    final (held, second) = await open(header, body.length);
    while (asked < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    now += SealedServer.life + const Duration(minutes: 2);
    held.add(body);
    expect(await second, contains('401'));
    expect(taken, 1, reason: 'the same question was answered twice');
  });
}

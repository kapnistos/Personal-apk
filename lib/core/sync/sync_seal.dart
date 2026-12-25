/// Encrypted sync: what goes between a phone and its computer, sealed with the sync key both already have.
///
/// ## How it works
///
/// 1. The phone asks `GET /hello` with a fresh random number n (see sync_addresses.dart). A computer that can do this
///    adds a ticket t to its answer: when it was made, 16 random bytes, and a mark only this computer can make for n.
/// 2. Both work out two keys, one for each direction: HKDF-SHA256 of the sync key, with n and t as the salt.
/// 3. The phone sends every request as `POST /sealed`. The real method, path, length and body are inside, and so are the
///    status, type and body of the answer. The sync key itself is never sent.
///
/// A message is a row of frames: one byte that says whether it is the last, four bytes of length, and up to 64 KB sealed
/// with ChaCha20-Poly1305 (RFC 8439). The first frame holds the head (JSON), the others the body.
///
/// ## Why it is safe
///
/// - Never the same nonce twice under a key: n and t are new for every session, so the keys are too, and a nonce is the
///   number of the request in the session, the number of the frame, and whether it is the last. The answers have a key of
///   their own. The phone gives every request another number and the computer answers each number once.
/// - Nothing can be changed, left out, swapped or cut off: the place of a frame is part of its nonce, and a message
///   without its last frame is an error. A sync cut short is not applied, and of a file nothing stays.
/// - An answer belongs to its question: it is sealed for the same number, in the same session.
/// - Nothing can be played again: the computer remembers which numbers of a session it took, for as long as the ticket is
///   good. A ticket is only good for [SealedServer.life] and not after a restart, as its mark is made with a secret that
///   lives in memory. An old answer does not fit the phone's new n.
/// - Strangers cost the computer nothing to remember: a session is only kept once a message in it opened, which takes
///   the key.
/// - No way back: once a request with this sync key was sealed, this device never again sends that key or any data the
///   old way, whatever a computer says ([SealedClient.pinned]). Someone in between can stop sync, not read it.
///
/// ## What it does not do
///
/// - The first time a new phone meets an updated computer, someone in control of the network can still hide the ticket;
///   the phone then takes it for 1.1.0 and does as 1.1.0 did, and says that it is not encrypted.
/// - Whoever has the sync key can read everything. It is the only secret, there is no forward secrecy, and up to 1.1.0
///   the key itself went over the network. When that was ever a network shared with strangers, make a new key.
/// - The size and time of messages can be seen, and that it is Ember.
/// - A computer still answers other devices that run 1.1.0 the old way, when they know the key.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import 'sync_addresses.dart';

/// The header that carries n, the ticket and the number of the request; on an answer, that it is sealed.
const sealHeader = 'x-ember-sealed';
const _path = '/sealed';

/// Something sealed that does not open: changed, cut off, played again, or with another key.
class SealBroken implements Exception {
  const SealBroken([this.what = 'The encrypted message could not be opened.']);
  final String what;
  @override
  String toString() => what;
}

/// The computer does not offer encryption although it has before with this key.
class NotSealedAnyMore implements Exception {
  const NotSealedAnyMore();
  static const text =
      'Your computer answered without encryption, although it used it before. Nothing was sent. Update Ember there; '
      'if you put an older version back on purpose, make a new sync key.';
  @override
  String toString() => text;
}

/// The machine at this address has not shown that it knows the sync key, so nothing was sent to it.
class NotOurComputer extends SocketException {
  const NotOurComputer() : super('That is not the computer with this sync key.');
}

/// The keys of one session: [up] for what the phone sends, [down] for the answers.
class SealKeys {
  const SealKeys(this.up, this.down);
  final SecretKey up, down;

  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  static Future<SealKeys> derive(String token, String nonce, Uint8List ticket) async {
    final secret = SecretKey(utf8.encode(token));
    // Both have a fixed length, so there is one way to read them back.
    final salt = [...utf8.encode(nonce), ...ticket];
    Future<SecretKey> key(String way) =>
        _hkdf.deriveKey(secretKey: secret, nonce: salt, info: utf8.encode('ember sealed sync 1 $way'));
    return SealKeys(await key('up'), await key('down'));
  }
}

const _frame = 64 * 1024;
const _tag = 16;
const _most = 0xffffffff;
final _cipher = Chacha20.poly1305Aead();

List<int> _nonce(int number, int index, bool last) {
  if (number > _most || index > _most) throw const SealBroken('Too much for one session.');
  final b = ByteData(12)
    ..setUint32(0, number)
    ..setUint32(4, index)
    ..setUint32(8, last ? 1 : 0);
  return b.buffer.asUint8List();
}

/// Seals one message: request or answer [number] under [key].
class Sealer {
  Sealer(this._key, this._number);
  final SecretKey _key;
  final int _number;
  int _index = 0;

  Future<Uint8List> _seal(List<int> clear, {required bool last}) async {
    final box = await _cipher.encrypt(clear, secretKey: _key, nonce: _nonce(_number, _index++, last));
    // A big first sync is many frames: the screen gets its turn in between.
    await Future<void>.delayed(Duration.zero);
    final head = ByteData(5)
      ..setUint8(0, last ? 1 : 0)
      ..setUint32(1, box.cipherText.length + _tag);
    return (BytesBuilder(copy: false)
          ..add(head.buffer.asUint8List())
          ..add(box.cipherText)
          ..add(box.mac.bytes))
        .takeBytes();
  }

  Future<Uint8List> head(Map<String, Object?> head) => _seal(utf8.encode(jsonEncode(head)), last: false);

  final _waiting = BytesBuilder();

  /// Frames for as much of [body] as fills them; the rest waits.
  Stream<Uint8List> add(Stream<List<int>> body) async* {
    await for (final chunk in body) {
      _waiting.add(chunk);
      if (_waiting.length <= _frame) continue;
      final all = _waiting.takeBytes();
      var at = 0;
      for (; all.length - at > _frame; at += _frame) {
        yield await _seal(Uint8List.sublistView(all, at, at + _frame), last: false);
      }
      _waiting.add(Uint8List.sublistView(all, at));
    }
  }

  /// A frame for what [add] kept back, for an answer that is read while it is written. Null when nothing waits.
  Future<Uint8List?> flush() async => _waiting.isEmpty ? null : await _seal(_waiting.takeBytes(), last: false);

  /// The last frame, without which a message does not count.
  Future<Uint8List> close() => _seal(_waiting.takeBytes(), last: true);
}

/// Opens one message.
class Opener {
  Opener(this._key, this._number, Stream<List<int>> sealed) : _in = StreamIterator(sealed);
  final SecretKey _key;
  final int _number;
  final StreamIterator<List<int>> _in;
  int _index = 0;
  Uint8List _have = Uint8List(0);

  Future<Uint8List> _take(int n) async {
    if (_have.length < n) {
      final more = BytesBuilder(copy: false)..add(_have);
      while (more.length < n) {
        if (!await _in.moveNext()) throw const SealBroken('The encrypted message was cut off.');
        more.add(_in.current);
      }
      _have = more.takeBytes();
    }
    final out = Uint8List.sublistView(_have, 0, n);
    _have = Uint8List.sublistView(_have, n);
    return out;
  }

  Future<(Uint8List, bool)> _open() async {
    final head = ByteData.sublistView(await _take(5));
    final last = head.getUint8(0) == 1, length = head.getUint32(1);
    if (head.getUint8(0) > 1 || length < _tag || length > _frame + _tag) throw const SealBroken();
    final sealed = await _take(length);
    final box = SecretBox(
      Uint8List.sublistView(sealed, 0, length - _tag),
      nonce: _nonce(_number, _index++, last),
      mac: Mac(Uint8List.sublistView(sealed, length - _tag)),
    );
    try {
      final clear = await _cipher.decrypt(box, secretKey: _key);
      await Future<void>.delayed(Duration.zero);
      return (clear is Uint8List ? clear : Uint8List.fromList(clear), last);
    } on SecretBoxAuthenticationError {
      throw const SealBroken();
    }
  }

  Future<Map<String, Object?>> head() async {
    final (clear, last) = await _open();
    final head = last ? null : jsonDecode(utf8.decode(clear));
    return head is Map<String, Object?> ? head : throw const SealBroken();
  }

  /// The body, frame by frame. Ends with an error when the last frame does not come.
  Stream<Uint8List> body() async* {
    try {
      while (true) {
        final (clear, last) = await _open();
        if (clear.isNotEmpty) yield clear;
        if (!last) continue;
        if (_have.isNotEmpty || await _in.moveNext()) throw const SealBroken();
        return;
      }
    } finally {
      await _in.cancel();
    }
  }

  Future<void> cancel() => _in.cancel();

  /// Reads what nobody asked for, so the other side gets its answer rather than a lost connection.
  Future<void> drop() async {
    for (var n = 0; n < 1024 * 1024 && await _in.moveNext(); n += _in.current.length) {}
    await _in.cancel();
  }
}

// The computer.

/// Makes tickets and opens what phones send.
class SealedServer {
  SealedServer({Duration Function()? clock}) : _clock = clock ?? _uptime;

  /// How long a ticket is good. A request that started in time may take longer.
  static const life = Duration(minutes: 15);

  /// How long the first frame of a request may take to come. It is a hundred bytes, and whoever holds it back has either
  /// lost the connection or keeps the computer waiting on purpose.
  static const patience = Duration(minutes: 1);

  /// Not the time of day, which can be set back.
  final Duration Function() _clock;
  static final _since = Stopwatch()..start();
  static Duration _uptime() => _since.elapsed;

  final _secret = _random(32);

  /// The numbers taken in each session, until its ticket runs out.
  final _taken = <String, ({Duration until, Set<int> numbers})>{};

  static Uint8List _random(int n) {
    final r = Random.secure();
    return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
  }

  List<int> _mark(List<int> start, String nonce) =>
      hash.Hmac(hash.sha256, _secret).convert([...start, ...utf8.encode(nonce)]).bytes.sublist(0, 16);

  /// A ticket for the phone that asked with [nonce].
  String ticket(String nonce) {
    final made = ByteData(8)..setUint64(0, _clock().inMilliseconds);
    final start = [...made.buffer.asUint8List(), ..._random(16)];
    return base64Url.encode([...start, ..._mark(start, nonce)]);
  }

  Uint8List? _good(String ticket, String nonce) {
    final Uint8List t;
    try {
      t = base64Url.decode(ticket);
    } catch (_) {
      return null;
    }
    if (t.length != 40 || !isNonce(nonce)) return null;
    final mark = _mark(Uint8List.sublistView(t, 0, 24), nonce);
    var different = 0;
    for (var i = 0; i < 16; i++) {
      different |= mark[i] ^ t[24 + i];
    }
    if (different != 0) return null;
    final age = _clock().inMilliseconds - ByteData.sublistView(t).getUint64(0);
    return age >= 0 && age <= life.inMilliseconds ? t : null;
  }

  static bool isSealed(HttpRequest req) => req.method == 'POST' && req.uri.path == _path;

  /// The request inside [req], ready to be answered like any other; its answer goes out sealed. Null when it is not
  /// one of this session, does not open with [token], or was here before; [req] then still needs an answer.
  Future<HttpRequest?> open(HttpRequest req, String token) async {
    final parts = (req.headers.value(sealHeader) ?? '').split(' ');
    if (parts.length != 3) return null;
    final [nonce, ticket, no] = parts;
    final good = _good(ticket, nonce), number = int.tryParse(no);
    if (good == null || number == null || number < 0 || number > _most) return null;
    final keys = await SealKeys.derive(token, nonce, good);
    final opener = Opener(keys.up, number, req);
    final String method;
    final Uri uri;
    final int length;
    try {
      final head = await opener.head().timeout(patience);
      if (head case {'m': final String m, 'p': final String p, 'l': final int l}) {
        (method, uri, length) = (m, Uri.parse(p), l);
      } else {
        throw const SealBroken();
      }
    } catch (_) {
      unawaited(opener.cancel().catchError((_) {}));
      return null;
    }
    // From here to the end nothing waits, so of two copies that come at once only one is taken.
    // Once more: a copy held back until its session is forgotten below would otherwise count as new.
    if (_good(ticket, nonce) == null) {
      unawaited(opener.cancel().catchError((_) {}));
      return null;
    }
    final now = _clock();
    _taken.removeWhere((_, s) => s.until < now);
    final made = Duration(milliseconds: ByteData.sublistView(good).getUint64(0));
    // By its bytes, not as it was written: base64 can write the same ticket in more than one way, and each would count
    // as a new session with the same keys.
    final session = _taken['$nonce ${base64Url.encode(good)}'] ??= (
      until: made + life + const Duration(minutes: 1),
      numbers: {},
    );
    if (!session.numbers.add(number)) {
      unawaited(opener.cancel().catchError((_) {}));
      return null;
    }
    final response = _SealedResponse(req.response, Sealer(keys.down, number));
    return _OpenedRequest(req, opener, method, uri, length, response);
  }
}

/// The request that was inside. Has what the sync server reads of one, and nothing else.
class _OpenedRequest extends StreamView<Uint8List> implements HttpRequest {
  _OpenedRequest(this._outer, Opener body, this.method, this.uri, this.contentLength, _SealedResponse answer)
    : response = answer,
      super(body.body()) {
    answer._unread = () => _read ? Future.value() : body.drop();
  }
  bool _read = false;

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    _read = true;
    return super.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  }

  final HttpRequest _outer;
  @override
  final String method;
  @override
  final Uri uri;
  @override
  final int contentLength;
  @override
  final HttpResponse response;
  @override
  HttpConnectionInfo? get connectionInfo => _outer.connectionInfo;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnsupportedError('Not in a sealed request: ${i.memberName}');
}

/// The answer that goes out sealed. Its head waits for the first bytes, so the status can be set until then.
class _SealedResponse implements HttpResponse {
  _SealedResponse(this._outer, this._sealer) {
    _outer.headers
      ..contentType = ContentType.binary
      ..set(sealHeader, '1');
  }
  final HttpResponse _outer;
  final Sealer _sealer;
  final _text = BytesBuilder(copy: false);
  bool _started = false;
  Future<void> Function()? _unread;

  @override
  int statusCode = HttpStatus.ok;
  @override
  int contentLength = -1;
  @override
  final HttpHeaders headers = _InnerHeaders();

  @override
  void write(Object? object) => add(utf8.encode('$object'));
  @override
  void add(List<int> data) {
    _text.add(data);
    if (!_live) return;
    // One after the other: the place of a frame is part of what seals it.
    _sending = _sending.then((_) async {
      if (_cut || _text.isEmpty) return;
      try {
        await for (final f in _frames(null, end: false)) {
          _outer.add(f);
        }
        if (await _sealer.flush() case final f?) _outer.add(f);
        await _outer.flush();
      } catch (_) {
        _cut = true;
      }
    });
  }

  /// Off for an answer that is read while it is written (your Claude plan): each piece then goes out at once.
  @override
  bool get bufferOutput => !_live;
  @override
  set bufferOutput(bool on) {
    _live = !on;
    _outer.bufferOutput = on;
  }

  bool _live = false;
  Future<void> _sending = Future.value();

  Stream<Uint8List> _frames(Stream<List<int>>? body, {required bool end}) async* {
    if (!_started) {
      _started = true;
      yield await _sealer.head({
        's': statusCode,
        'l': contentLength,
        't': headers.contentType?.toString(),
        'd': HttpDate.format(DateTime.now()),
      });
    }
    if (_text.isNotEmpty) yield* _sealer.add(Stream.value(_text.takeBytes()));
    if (body != null) yield* _sealer.add(body);
    if (end) yield await _sealer.close();
  }

  bool _cut = false;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    // When what is sent breaks off, the last frame never comes, so the phone knows it does not have it all.
    try {
      await _outer.addStream(_frames(stream, end: false));
    } catch (_) {
      _cut = true;
      rethrow;
    }
  }

  @override
  Future<void> close() async {
    await _unread?.call();
    await _sending;
    if (!_cut) await _outer.addStream(_frames(null, end: true));
    await _outer.close();
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnsupportedError('Not in a sealed answer: ${i.memberName}');
}

class _InnerHeaders implements HttpHeaders {
  @override
  ContentType? contentType;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnsupportedError('Not in a sealed answer: ${i.memberName}');
}

// The phone.

/// Sends requests for the person's own computer sealed, and answers as if nothing happened: whoever uses it writes to
/// `/sync` with the key as `authorization: Bearer`, and that header stays here. Only a computer that knows the key but
/// can't seal (1.1.0) gets the request as it is, and only when it never could.
class SealedClient extends http.BaseClient {
  SealedClient(this._inner, {required this.pinned, required this.onUsed, this.patience = const Duration(seconds: 8)});
  final http.Client _inner;

  /// Whether a request with this key was ever sealed. Asked right before anything is sent the old way.
  final Future<bool> Function(String token) pinned;

  /// Told after each answer whether it was sealed.
  final Future<void> Function(String token, {required bool sealed}) onUsed;

  /// How long the hello may take.
  final Duration patience;

  final _sessions = <String, Future<_Session>>{};

  /// Well before the ticket runs out.
  static const _renew = Duration(minutes: 8);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final auth = request.headers['authorization'] ?? '';
    if (!auth.startsWith('Bearer ')) throw ArgumentError('Only for requests with the sync key');
    final token = auth.substring(7);
    final base = request.url.replace(path: '/', query: '').origin;
    final id = '$base $token';
    Future<_Session> meet() async {
      try {
        return await (_sessions[id] ??= _hello(request.url, token));
      } catch (_) {
        unawaited(_sessions.remove(id));
        rethrow;
      }
    }

    var session = await meet();
    if (session.age.elapsed > _renew) {
      unawaited(_sessions.remove(id));
      session = await meet();
    }
    final keys = session.keys;
    if (keys == null) {
      unawaited(_sessions.remove(id));
      if (await pinned(token)) throw const NotSealedAnyMore();
      request.followRedirects = false;
      final answer = await _inner.send(request);
      if (answer.statusCode == 200) await onUsed(token, sealed: false);
      return answer;
    }

    final number = session.next++;
    final sealer = Sealer(keys.up, number);
    final url = request.url;
    final body = request.finalize();
    Stream<List<int>> message() async* {
      yield await sealer.head({
        'm': request.method,
        'p': url.hasQuery ? '${url.path}?${url.query}' : url.path,
        'l': request.contentLength ?? -1,
      });
      yield* sealer.add(body);
      yield await sealer.close();
    }

    final out = http.StreamedRequest('POST', Uri.parse('$base$_path'))
      ..followRedirects = false
      ..headers[sealHeader] = '${session.nonce} ${session.ticket} $number'
      ..headers['content-type'] = 'application/octet-stream';
    // An error while sending ends the connection; the answer below then fails as well.
    message().pipe(out.sink).ignore();
    final http.StreamedResponse answer;
    try {
      answer = await _inner.send(out);
    } catch (_) {
      unawaited(_sessions.remove(id));
      rethrow;
    }
    if (answer.statusCode != 200 || answer.headers[sealHeader] == null) {
      // Not from someone with the key, so whatever it says means nothing: a new session the next time.
      unawaited(_sessions.remove(id));
      unawaited(answer.stream.listen((_) {}).cancel().catchError((_) {}));
      throw const SealBroken('The computer did not take the encrypted message. Try again.');
    }
    final opener = Opener(keys.down, number, answer.stream);
    final head = await opener.head();
    if (head case {'s': final int status, 'l': final int length}) {
      await onUsed(token, sealed: true);
      return http.StreamedResponse(
        opener.body(),
        status,
        contentLength: length < 0 ? null : length,
        request: request,
        headers: {if (head['t'] case final String t) 'content-type': t, if (head['d'] case final String d) 'date': d},
      );
    }
    throw const SealBroken();
  }

  Future<_Session> _hello(Uri url, String token) async {
    final nonce = newNonce();
    final hello = Uri.parse(url.origin).replace(path: '/hello', queryParameters: {'n': nonce});
    Future<Object?> ask() async {
      final res = await _inner.send(http.Request('GET', hello)..followRedirects = false);
      final bytes = <int>[];
      await for (final chunk in res.stream) {
        bytes.addAll(chunk);
        if (bytes.length > 4096) return null;
      }
      return res.statusCode == 200 ? jsonDecode(utf8.decode(bytes)) : null;
    }

    Object? body;
    try {
      body = await ask().timeout(patience);
    } on FormatException {
      body = null;
    }
    if (body is! Map || body['proof'] != helloProof(token, nonce)) throw const NotOurComputer();
    final ticket = body['ticket'];
    if (ticket is! String) return _Session(nonce, '', null);
    final Uint8List raw;
    try {
      raw = base64Url.decode(ticket);
    } on FormatException {
      throw const SealBroken();
    }
    if (raw.length != 40) throw const SealBroken();
    return _Session(nonce, ticket, await SealKeys.derive(token, nonce, raw));
  }

  @override
  void close() => _inner.close();
}

class _Session {
  _Session(this.nonce, this.ticket, this.keys);
  final String nonce, ticket;

  /// Null with a computer that can't seal.
  final SealKeys? keys;
  final age = Stopwatch()..start();
  int next = 0;
}

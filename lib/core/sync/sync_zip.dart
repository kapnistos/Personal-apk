/// Smaller sync bodies. A body is only compressed for a side that said it can read it ("gzip" in what it sent), and is
/// known by how it starts: JSON never begins like gzip does. Compressed before it is sealed, as sealed bytes no longer
/// get smaller.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:math' show min;
import 'dart:typed_data';

/// Below this it is not worth it: such a body fits in a packet or two either way.
const zipFrom = 1024;

/// How much is worked on before the screen and the other requests get their turn.
const _step = 256 * 1024;

bool isZipped(List<int> body) => body.length > 2 && body[0] == 0x1f && body[1] == 0x8b;

/// [raw], compressed when that makes it smaller. What is above [most] stays as it is: the other side would not unpack
/// it.
Future<Uint8List> zip(Uint8List raw, {required int most}) async {
  if (raw.length < zipFrom || raw.length > most) return raw;
  final out = _Pieces(raw.length);
  final sink = gzip.encoder.startChunkedConversion(out);
  try {
    for (var at = 0; at < raw.length; at += _step) {
      sink.addSlice(raw, at, min(at + _step, raw.length), false);
      await Future<void>.delayed(Duration.zero);
    }
    sink.close();
  } on _TooMuch {
    return raw;
  }
  return out.bytes.takeBytes();
}

/// What is in [body], or [body] itself when it is not compressed. Null as soon as it turns out to hold more than
/// [most] bytes: a small body can unpack to a thousand times its size. A [FormatException] when it is damaged.
Future<Uint8List?> unzip(Uint8List body, {required int most}) async {
  if (!isZipped(body)) return body;
  final out = _Pieces(most);
  final sink = gzip.decoder.startChunkedConversion(out);
  // Small steps, as each can hold a thousand times as much.
  const step = 16 * 1024;
  try {
    for (var at = 0; at < body.length; at += step) {
      sink.addSlice(body, at, min(at + step, body.length), false);
      await Future<void>.delayed(Duration.zero);
    }
    sink.close();
  } on _TooMuch {
    return null;
  }
  return out.bytes.takeBytes();
}

class _TooMuch implements Exception {
  const _TooMuch();
}

/// Collects what comes out, and stops it above [most].
class _Pieces extends ByteConversionSink {
  _Pieces(this.most);
  final int most;
  final bytes = BytesBuilder(copy: false);
  int length = 0;

  @override
  void add(List<int> chunk) {
    length += chunk.length;
    if (length > most) throw const _TooMuch();
    bytes.add(chunk);
  }

  @override
  void close() {}
}

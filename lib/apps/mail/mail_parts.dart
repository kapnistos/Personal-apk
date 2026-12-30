import 'dart:convert';
import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart';

/// Where a file of a large email is, for when someone asks for it.
class RemotePart {
  const RemotePart(this.id, this.size);

  /// Its number inside the email, such as "2" or "1.3".
  final String id;

  /// About how many bytes it has once unpacked.
  final int size;
}

final _remote = Expando<RemotePart>();

/// Set for a part that is still on the server.
RemotePart? remoteOf(MimePart part) => part.mimeData == null ? _remote[part] : null;

String _name(BodyPart b) => (b.contentDisposition?.filename ?? b.contentType?.parameters['name'] ?? '').trim();

/// The parts of [shape] with the words of the email itself, not of a file or another email inside it.
List<BodyPart> wordsOf(BodyPart shape) {
  final found = <BodyPart>[], named = <BodyPart>[];
  void look(BodyPart b) {
    final type = b.contentType?.mediaType;
    if (type == null || type.isMessage) return;
    if (b.parts case final parts? when parts.isNotEmpty) return parts.forEach(look);
    if (b.fetchId == null || (type.sub != MediaSubtype.textPlain && type.sub != MediaSubtype.textHtml)) return;
    if (b.contentDisposition?.disposition == ContentDisposition.attachment) return;
    (_name(b).isEmpty ? found : named).add(b);
  }

  look(shape);
  return found.isEmpty ? named : found;
}

/// Puts an email together from its [shape] and the parts that were fetched into [got], as if it had come whole. Files
/// that were not fetched stay behind as a [RemotePart].
MimeMessage assemble(MimeMessage got, BodyPart shape) {
  MimePart build(BodyPart b) {
    final part = MimePart();
    if (b.contentType case final t?) part.addHeader('Content-Type', t.render());
    if (b.contentDisposition case final d?) part.addHeader('Content-Disposition', d.render());
    if (b.encoding case final e?) part.addHeader('Content-Transfer-Encoding', e);
    final type = b.contentType?.mediaType;
    if (b.parts case final parts? when parts.isNotEmpty && !(type?.isMessage ?? false)) {
      part.parts = [for (final x in parts) build(x)];
      return part;
    }
    final id = b.fetchId!;
    final data = got.getPart(id)?.mimeData;
    if (data != null) {
      part.mimeData = data;
    } else {
      final size = b.size ?? 0;
      _remote[part] = RemotePart(id, b.encoding == 'base64' ? size * 57 ~/ 78 : size);
    }
    return part;
  }

  got.parts = [for (final x in shape.parts!) build(x)];
  return got;
}

/// [m], or a mended copy when the library choked on it: a header that ends in a single quotation mark, as some spam
/// has, stops it from reading the rest.
MimeMessage sound(MimeMessage m) {
  try {
    // Without a single header the library gave up before it had read any.
    if ((m.headers?.isNotEmpty ?? false) && (!m.mediaType.isMultipart || (m.parts?.isNotEmpty ?? false))) return m;
  } catch (_) {
    // Mended below.
  }
  final data = switch (m.mimeData) {
    BinaryMimeData(:final data) => latin1.decode(data),
    TextMimeData(:final text) => text,
    _ => null,
  };
  if (data == null) return m;
  final mended = data.replaceAll(RegExp(r'="(?=[ \t]*(?:;|\r?\n))'), '=');
  if (mended == data) return m;
  try {
    return MimeMessage.parseFromData(Uint8List.fromList(latin1.encode(mended)))
      ..uid = m.uid
      ..flags = m.flags;
  } catch (_) {
    return m;
  }
}

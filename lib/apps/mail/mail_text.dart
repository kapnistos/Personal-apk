import 'package:enough_mail/enough_mail.dart';
import 'package:flutter/foundation.dart';

import '../../core/html_entities.dart';

/// A piece of a message: plain words, or words that lead to [link] (a web page, or a `mailto:` address).
@immutable
class MailSpan {
  const MailSpan(this.text, [this.link]);
  final String text;
  final Uri? link;

  @override
  bool operator ==(Object other) => other is MailSpan && other.text == text && other.link == link;

  @override
  int get hashCode => Object.hash(text, link);

  @override
  String toString() => link == null ? text : '[$text]($link)';
}

/// Readable text for a message: the plain part, or the HTML part flattened.
String messageText(MimeMessage m) => messageSpans(m).map((s) => s.text).join();

/// The same text as [messageText], with the links and addresses in it.
List<MailSpan> messageSpans(MimeMessage m) {
  final plain = m.decodeTextPlainPart();
  if (plain != null && plain.trim().isNotEmpty) return findLinks(plain.replaceAll('\r\n', '\n').trim());
  final html = m.decodeTextHtmlPart();
  return html == null ? const [] : htmlToSpans(html);
}

String htmlToText(String html) => htmlToSpans(html).map((s) => s.text).join();

/// Only pages and addresses can be opened from a mail, never a file or a script on this device.
Uri? _safeLink(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null) return null;
  return switch (uri.scheme) {
    'http' || 'https' => uri.host.isEmpty ? null : uri,
    'mailto' => uri.path.contains('@') ? uri : null,
    _ => null,
  };
}

// Characters that never appear in a mail mark where a link starts, where its number ends and where it stops.
const _open = '\uE000', _mid = '\uE001', _close = '\uE002';
final _start = RegExp('$_open(\\d+)$_mid');

List<MailSpan> htmlToSpans(String html) {
  final links = <Uri?>[];
  var s = html
      .replaceAll(RegExp('[$_open$_mid$_close]'), '')
      .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
      .replaceAll(RegExp(r'<(style|script|head)\b[^>]*>[\s\S]*?</\1>', caseSensitive: false), '')
      .replaceAllMapped(
        RegExp(
          r'<a(?:\s[^>]*?)?\shref\s*=\s*("[^"]*"|'
          "'[^']*'"
          r'|[^\s>]+)[^>]*>',
          caseSensitive: false,
        ),
        (m) {
          links.add(_safeLink(decodeEntities(m[1]!.replaceAll(RegExp('^["\']|["\']\$'), ''))));
          return '$_open${links.length - 1}$_mid';
        },
      )
      .replaceAll(RegExp(r'</a\s*>', caseSensitive: false), _close)
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'</(p|div|tr|h[1-6]|li|table)>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<li[^>]*>', caseSensitive: false), '• ')
      .replaceAll(RegExp(r'<[^>]+>'), '');
  s = decodeEntities(s)
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      // Space at the edge of a link goes outside it, so lines trim as if the link were not there.
      .replaceAllMapped(RegExp('($_open\\d+$_mid)(\\s+)'), (m) => '${m[2]}${m[1]}')
      .replaceAllMapped(RegExp('(\\s+)$_close'), (m) => '$_close${m[1]}')
      // A link around only a picture has no words to tap.
      .replaceAll(RegExp('$_open\\d+$_mid$_close'), '')
      .split('\n')
      .map((l) => l.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
      .join('\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();

  final out = <MailSpan>[];
  void words(String t) => out.addAll(findLinks(t.replaceAll(RegExp('[$_open$_mid$_close]'), '')));
  var at = 0;
  for (final m in _start.allMatches(s)) {
    if (m.start < at) continue;
    var end = s.indexOf(_close, m.end);
    if (end < 0) end = s.length;
    // A link that was never closed ends where the next one starts.
    final next = s.indexOf(_open, m.end);
    if (next >= 0 && next < end) end = next;
    words(s.substring(at, m.start));
    final n = int.tryParse(m[1]!) ?? -1;
    final link = n >= 0 && n < links.length ? links[n] : null;
    final text = s.substring(m.end, end).replaceAll(RegExp('[$_mid$_close]'), '');
    if (link == null) {
      words(text);
    } else if (text.isNotEmpty) {
      out.add(MailSpan(text, link));
    }
    at = end;
  }
  words(s.substring(at));
  return out;
}

final _address = RegExp(
  r'(?:https?://|www\.)[^\s<>"]+|[\p{L}\p{N}._%+-]+@[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)+',
  unicode: true,
  caseSensitive: false,
);

/// Finds the web and mail addresses written out in [text].
List<MailSpan> findLinks(String text) {
  final out = <MailSpan>[];
  var at = 0;
  for (final m in _address.allMatches(text)) {
    var found = m[0]!;
    // The full stop or bracket after an address belongs to the sentence, unless the address opened the bracket.
    while (found.isNotEmpty) {
      final last = found[found.length - 1];
      if ('.,;:!?\'»”’*'.contains(last) ||
          (last == ')' && !found.contains('(')) ||
          (last == ']' && !found.contains('['))) {
        found = found.substring(0, found.length - 1);
      } else {
        break;
      }
    }
    final lower = found.toLowerCase();
    final link = _safeLink(
      lower.startsWith('http')
          ? found
          : lower.startsWith('www.')
          ? 'https://$found'
          : 'mailto:$found',
    );
    if (link == null) continue;
    if (m.start > at) out.add(MailSpan(text.substring(at, m.start)));
    out.add(MailSpan(found, link));
    at = m.start + found.length;
  }
  if (at < text.length) out.add(MailSpan(text.substring(at)));
  return out;
}

/// The address a `mailto:` link writes to.
String mailtoAddress(Uri link) {
  try {
    return Uri.decodeComponent(link.path);
  } catch (_) {
    return link.path;
  }
}

/// True when the words of a link name another site than the one it opens, as in many scam mails.
bool linkLies(MailSpan s) {
  final link = s.link;
  if (link == null) return false;
  if (link.scheme == 'mailto') {
    final named = RegExp(r'[^\s<>()]+@[^\s<>()]+').firstMatch(s.text)?[0];
    return named != null && named.toLowerCase() != mailtoAddress(link).toLowerCase();
  }
  final named = RegExp(
    r'^\s*(?:https?://)?((?:[\p{L}\p{N}-]+\.)+\p{L}{2,})(?=[/:?#\s]|$)',
    unicode: true,
    caseSensitive: false,
  ).firstMatch(s.text)?[1];
  if (named == null) return false;
  String bare(String h) => h.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
  final says = bare(named), goes = bare(link.host);
  return goes != says && !goes.endsWith('.$says');
}

/// Reads `Sam <sam@example.org>, kim@example.org` as typed. Commas and semicolons separate people, and so do
/// spaces when only addresses were typed. The second value is the first part that is no address, or null.
(List<MailAddress>, String?) parseRecipients(String typed) {
  final out = <MailAddress>[];
  final address = RegExp(r'^[^\s@<>(),;:"]+@[^\s@<>(),;:"]+$');
  // A comma inside quotes is part of a name: "Berg, Sam" <sam@example.org>.
  for (final m in RegExp(r'(?:"[^"]*"|[^,;\n"]|")+').allMatches(typed)) {
    final part = m[0]!.trim();
    if (part.isEmpty) continue;
    final named = RegExp(r'^(.*?)<([^<>]*)>$').firstMatch(part);
    if (named != null) {
      final email = named[2]!.trim();
      if (!address.hasMatch(email)) return (out, part);
      final name = named[1]!.trim().replaceAll('"', '').trim();
      out.add(MailAddress(name.isEmpty ? null : name, email));
      continue;
    }
    for (final word in part.split(RegExp(r'\s+'))) {
      if (!address.hasMatch(word)) return (out, part);
      out.add(MailAddress(null, word));
    }
  }
  return (out, null);
}

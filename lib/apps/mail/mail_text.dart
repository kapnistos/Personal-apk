import 'dart:convert';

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

/// The longest text shown of one email. Laying out more would freeze the page for seconds.
const _maxShown = 200000;

/// [messageSpans] for the screen: a long email is read off the UI thread, and an endless one is cut.
Future<List<MailSpan>> readMessage(MimeMessage m) async {
  final pieces = _pieces(m);
  if (pieces.fold(0, (n, p) => n + p.$1.length) < 30000) return _read(pieces);
  return compute(_read, pieces);
}

List<MailSpan> _read(List<(String, bool)> pieces) {
  final spans = _spans(pieces);
  var left = _maxShown;
  for (var i = 0; i < spans.length; i++) {
    if (spans[i].text.length > left) {
      return [
        ...spans.take(i),
        MailSpan(spans[i].text.substring(0, left), spans[i].link),
        const MailSpan('\n\n[This email is very long. The rest is not shown here.]'),
      ];
    }
    left -= spans[i].text.length;
  }
  return spans;
}

/// The part of [text] worth quoting in a reply. A text field with a whole newsletter in it is slow to type in.
String quotable(String text) => text.length <= 20000 ? text : '${text.substring(0, 20000)}\n[…]';

/// Who a reply goes to, and who gets a copy: the sender, and with [all] everyone else on the email. Never me: not
/// [me], the account it came in on, nor another address of the owner in [own], also with a "+tag" in it. A reply to
/// something I wrote goes to the people I wrote to.
(List<String>, List<String>) replyRecipients(MimeMessage m, String me, {bool all = false, Set<String> own = const {}}) {
  final mine = {
    for (final a in {me, ...own}) _withoutTag(a),
  };
  final taken = <String>{};
  List<String> fresh(List<MailAddress>? from) => [
    for (final a in from ?? const <MailAddress>[])
      if (a.email.contains('@') && !mine.contains(_withoutTag(a.email)) && taken.add(a.email.toLowerCase())) a.email,
  ];
  final wrote = m.from?.any((a) => mine.contains(_withoutTag(a.email))) ?? false;
  final answer = (m.replyTo?.isNotEmpty ?? false) ? m.replyTo : m.from;
  final to = wrote ? fresh(m.to) : fresh(answer);
  if (all) to.addAll(fresh(m.to));
  final cc = all ? fresh(m.cc) : const <String>[];
  // Nobody but me on it: then to me it is.
  if (to.isEmpty && cc.isEmpty) to.addAll([for (final a in (answer ?? const <MailAddress>[]).take(1)) a.email]);
  return (to, cc);
}

String _withoutTag(String email) => email.trim().toLowerCase().replaceFirst(RegExp(r'\+[^@]*(?=@)'), '');

/// Whether "Reply to all" reaches anyone "Reply" doesn't.
bool hasOthers(MimeMessage m, String me, {Set<String> own = const {}}) {
  final (one, _) = replyRecipients(m, me, own: own);
  final (to, cc) = replyRecipients(m, me, all: true, own: own);
  return {...to, ...cc}.difference(one.toSet()).isNotEmpty;
}

/// Readable text for a message: the plain part, or the HTML part flattened.
String messageText(MimeMessage m) => messageSpans(m).map((s) => s.text).join();

/// The same text as [messageText], with the links and addresses in it.
List<MailSpan> messageSpans(MimeMessage m) => _spans(_pieces(m));

List<MailSpan> _spans(List<(String, bool)> pieces) => [
  for (final (i, (source, html)) in pieces.indexed) ...[
    if (i > 0) const MailSpan('\n\n'),
    ...html ? htmlToSpans(source) : findLinks(source.replaceAll('\r\n', '\n').trim()),
  ],
];

/// The words of [m] in reading order, each with whether it is HTML. An email can have several: some apps start a new
/// one after every picture.
List<(String, bool)> _pieces(MimeMessage m) {
  final named = <(String, bool)>[];
  List<(String, bool)> look(MimePart part, bool root) {
    final type = part.mediaType;
    if (type.isMessage && !root) return const [];
    if (part.parts case final parts? when parts.isNotEmpty) {
      final each = [for (final p in parts) look(p, false)];
      if (type.sub != MediaSubtype.multipartAlternative) return [for (final e in each) ...e];
      // The same words twice: plain when there is any, or else the last, which is the fullest.
      return each.where((e) => e.any((x) => !x.$2)).firstOrNull ??
          each.where((e) => e.isNotEmpty).lastOrNull ??
          const [];
    }
    final html = type.sub == MediaSubtype.textHtml;
    if (!html && type.sub != MediaSubtype.textPlain) return const [];
    if (!root && part.getHeaderContentDisposition()?.disposition == ContentDisposition.attachment) return const [];
    final text = _textOf(part);
    if (text.trim().isEmpty) return const [];
    if (!root && _hasName(part)) {
      // Shown as a file, unless there is nothing else to read.
      named.add((text, html));
      return const [];
    }
    return [(text, html)];
  }

  final found = look(m, true);
  return found.isEmpty ? named.take(1).toList() : found;
}

bool _hasName(MimePart part) {
  try {
    return part.decodeFileName()?.trim().isNotEmpty ?? false;
  } catch (_) {
    return false;
  }
}

/// The text of [part]. What is written in a way nobody knows still shows its plain letters.
String _textOf(MimePart part) {
  try {
    return part.decodeContentText() ?? '';
  } catch (_) {
    try {
      return latin1.decode(part.decodeContentBinary() ?? const [], allowInvalid: true);
    } catch (_) {
      return '';
    }
  }
}

final _id = RegExp(r'<[^<>\s]{1,900}>');

/// The names of emails (Message-ID) in a header, in order. Only the last hundred count: more is an attempt to be slow.
List<String> idsIn(String? header) {
  if (header == null || header.isEmpty) return const [];
  final all = [for (final m in _id.allMatches(header)) m[0]!];
  return all.length > 100 ? all.sublist(all.length - 100) : all;
}

/// What makes an answer to [m] show up in the same conversation for whoever gets it: the email it answers, and the
/// ones before that. Null when [m] has no name to refer to.
({String inReplyTo, String references})? answerHeaders(MimeMessage m) {
  final id = idsIn(m.getHeaderValue('message-id')).firstOrNull;
  if (id == null) return null;
  var before = idsIn(m.getHeaderValue('references'));
  if (before.isEmpty) before = idsIn(m.getHeaderValue('in-reply-to')).take(1).toList();
  before = [...before.where((x) => x != id)];
  // A long history makes a line some servers refuse. The first one and the latest are what counts.
  if (before.length > 12) before = [before.first, ...before.sublist(before.length - 11)];
  return (inReplyTo: id, references: [...before, id].join(' '));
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

final _aTag = RegExp(
  r'<a(?:\s[^>]*?)?\shref\s*=\s*("[^"]*"|'
  "'[^']*'"
  r'|[^\s>]+)[^>]*>',
  caseSensitive: false,
);
final _tagName = RegExp(r'/?[a-z][a-z0-9]*', caseSensitive: false);
final _quotes = RegExp('^["\']|["\']\$');

/// Takes the tags out in one pass. Patterns over the whole text went through all of it again for every tag that was
/// never closed, which one crafted email could use to freeze Ember.
String _withoutTags(String html, List<Uri?> links) {
  final out = StringBuffer();
  final neverClosed = <String>{};
  var at = 0;
  while (true) {
    final open = html.indexOf('<', at);
    final close = open < 0 ? -1 : html.indexOf('>', open + 1);
    if (close < 0) break;
    out.write(html.substring(at, open));
    if (html.startsWith('<!--', open) && !neverClosed.contains('-->')) {
      final end = html.indexOf('-->', open + 4);
      if (end >= 0) {
        at = end + 3;
        continue;
      }
      neverClosed.add('-->');
    }
    final name = _tagName.matchAsPrefix(html, open + 1)?[0]?.toLowerCase();
    if (name == null && !html.startsWith(RegExp(r'[!?/]'), open + 1)) {
      // "5 < 6" is a sentence, not a tag.
      out.write('<');
      at = open + 1;
      continue;
    }
    at = close + 1;
    switch (name) {
      case 'style' || 'script' || 'head' when !neverClosed.contains(name):
        final end = RegExp('</$name\\s*>', caseSensitive: false).allMatches(html, at).firstOrNull;
        end == null ? neverClosed.add(name!) : at = end.end;
      case 'a':
        final m = _aTag.matchAsPrefix(html, open);
        if (m == null) break;
        links.add(_safeLink(decodeEntities(m[1]!.replaceAll(_quotes, ''))));
        out.write('$_open${links.length - 1}$_mid');
        at = m.end;
      case '/a':
        out.write(_close);
      case 'li':
        out.write('• ');
      case 'br' || '/p' || '/div' || '/tr' || '/li' || '/table' || '/h1' || '/h2' || '/h3' || '/h4' || '/h5' || '/h6':
        out.write('\n');
    }
  }
  out.write(html.substring(at));
  return out.toString();
}

List<MailSpan> htmlToSpans(String html) {
  final links = <Uri?>[];
  var s = _withoutTags(html.replaceAll(RegExp('[$_open$_mid$_close]'), ''), links);
  s = decodeEntities(s)
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      // Space at the edge of a link goes outside it, so lines trim as if the link were not there.
      .replaceAllMapped(RegExp('($_open\\d+$_mid)(\\s+)'), (m) => '${m[2]}${m[1]}')
      .replaceAllMapped(RegExp('(\\s+)($_close?)'), (m) => '${m[2]}${m[1]}')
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
    // A link that was never closed ends where the next one starts.
    var end = s.indexOf(_open, m.end);
    if (end < 0) end = s.length;
    final closed = s.substring(m.end, end).indexOf(_close);
    if (closed >= 0) end = m.end + closed;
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
  r'(?:https?://|www\.)[^\s<>"]+|[\p{L}\p{N}._%+-]{1,64}@[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)+',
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

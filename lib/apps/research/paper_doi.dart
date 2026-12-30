/// Pure-Dart helpers for normalizing DOIs, looking up metadata on Crossref,
/// and matching duplicate papers by DOI.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/db/database.dart';
import 'paper_bibtex.dart' show paperAuthorName;
import 'research_store.dart';

/// User-Agent sent to Crossref: generic on purpose, no personal details.
const crossrefUserAgent = 'Ember';

/// Plain user-facing error from a Crossref lookup.
class CrossrefException implements Exception {
  const CrossrefException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Paper details parsed from a Crossref work record.
class PaperMetadata {
  const PaperMetadata({
    required this.doi,
    this.title = '',
    this.authors = '',
    this.year = '',
    this.venue = '',
    this.type = '',
  });

  final String doi;
  final String title;
  final String authors;
  final String year;
  final String venue;
  final String type;

  /// Canonical https://doi.org/... link for Ember's `link` field.
  String get link => doiUrl(doi);
}

final _doiInText = RegExp(
  r'(?:doi:\s*|(?:https?://)?(?:www\.)?(?:dx\.)?doi\.org/)?(10\.\d{4,9}(?:/|%2f)\S+)',
  caseSensitive: false,
);
final _publisherPage = RegExp(r'https?://(?!(?:www\.|dx\.)?doi\.org)\S*$', caseSensitive: false);
final _afterDoi = RegExp(r'(?:\.pdf|/(?:full|fulltext|abstract|pdf|epdf|html))$', caseSensitive: false);
final _doiShape = RegExp(r'^10\.\d{4,9}/\S+$');
final _htmlTag = RegExp(r'<[^>]*>');
final _htmlEntity = RegExp(r'&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);');
final _multiSpace = RegExp(r'\s+');

/// Extracts a clean DOI from a bare DOI, `doi:...`, a `doi.org` link, or text
/// containing one (including `<https://doi.org/...>`, `?query`, `#fragment`,
/// and older SICI DOIs containing balanced `<...>` or `(...)`).
/// Returns `null` if [raw] does not contain a valid DOI.
String? normalizeDoi(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return null;

  final match = _doiInText.firstMatch(text);
  if (match == null) return null;
  text = match.group(1)!.trim();
  // On a publisher's own page more can follow the DOI: .../10.1007/s11661-020-05700-1.pdf
  final onPage = _publisherPage.hasMatch(raw.trim().substring(0, match.end - match.group(1)!.length));

  // Strip query string and fragment before decoding percent-escapes.
  final qIdx = text.indexOf('?');
  if (qIdx >= 0) text = text.substring(0, qIdx);
  final hIdx = text.indexOf('#');
  if (hIdx >= 0) text = text.substring(0, hIdx);

  // Decode percent-encoded slashes/chars if copied from a browser URL bar.
  if (text.contains('%')) {
    try {
      text = Uri.decodeComponent(text);
    } catch (_) {}
  }

  // Trim trailing punctuation; only strip >, ), ] when unbalanced so old DOIs
  // like 10.1002/(SICI)...<1661::AID-SIM968>3.0.CO;2-2 stay intact.
  while (text.isNotEmpty) {
    final last = text[text.length - 1];
    if (last == '.' || last == ',' || last == ';' || last == ':' || last == '"' || last == "'") {
      text = text.substring(0, text.length - 1);
      continue;
    }
    if (last == '>' && _count(text, '>') > _count(text, '<')) {
      text = text.substring(0, text.length - 1);
      continue;
    }
    if (last == ')' && _count(text, ')') > _count(text, '(')) {
      text = text.substring(0, text.length - 1);
      continue;
    }
    if (last == ']' && _count(text, ']') > _count(text, '[')) {
      text = text.substring(0, text.length - 1);
      continue;
    }
    break;
  }

  text = text.trim();
  if (onPage) text = text.replaceFirst(_afterDoi, '');
  if (!_doiShape.hasMatch(text)) return null;
  return text;
}

int _count(String s, String ch) {
  var n = 0;
  for (var i = 0; i < s.length; i++) {
    if (s[i] == ch) n++;
  }
  return n;
}

/// Lowercased DOI used for duplicate comparison (ignores case and doi.org prefix).
String? doiKey(String raw) => normalizeDoi(raw)?.toLowerCase();

/// Builds the canonical `https://doi.org/<doi>` URL.
String doiUrl(String doi) => 'https://doi.org/$doi';

/// Finds an existing paper row whose `link` (or `doi`) matches [rawDoi].
/// If [excludeId] is set, that row is ignored (useful when editing an existing paper).
ResearchItem? findPaperByDoi(Iterable<ResearchItem> papers, String rawDoi, {int? excludeId}) {
  final target = doiKey(rawDoi);
  if (target == null) return null;
  for (final paper in papers) {
    if (paper.section != 'papers') continue;
    if (excludeId != null && paper.id == excludeId) continue;
    final fields = researchFields(paper);
    final link = '${fields['link'] ?? ''}';
    if (doiKey(link) == target) return paper;
    final doi = '${fields['doi'] ?? ''}';
    if (doi.isNotEmpty && doiKey(doi) == target) return paper;
  }
  return null;
}

const _namedEntities = <String, String>{
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': ' ',
  'ndash': '\u2013',
  'mdash': '\u2014',
  'minus': '\u2212',
  'lsquo': '\u2018',
  'rsquo': '\u2019',
  'ldquo': '\u201C',
  'rdquo': '\u201D',
  'hellip': '\u2026',
  'times': '\u00D7',
  'deg': '\u00B0',
  'plusmn': '\u00B1',
  'micro': '\u00B5',
  'alpha': '\u03B1',
  'beta': '\u03B2',
  'gamma': '\u03B3',
  'delta': '\u03B4',
  'epsilon': '\u03B5',
  'theta': '\u03B8',
  'lambda': '\u03BB',
  'mu': '\u03BC',
  'pi': '\u03C0',
  'sigma': '\u03C3',
  'omega': '\u03C9',
  'Delta': '\u0394',
  'Omega': '\u03A9',
  'Sigma': '\u03A3',
};

/// Removes HTML / JATS tags, decodes common entities, and collapses whitespace.
String cleanCrossrefText(String raw) {
  if (raw.isEmpty) return '';
  var text = raw.replaceAll(_htmlTag, '');
  text = text.replaceAllMapped(_htmlEntity, (m) {
    final entity = m.group(1)!;
    if (entity.startsWith('#x') || entity.startsWith('#X')) {
      final code = int.tryParse(entity.substring(2), radix: 16);
      return code != null && code > 0 && code <= 0x10FFFF ? String.fromCharCode(code) : m.group(0)!;
    }
    if (entity.startsWith('#')) {
      final code = int.tryParse(entity.substring(1));
      return code != null && code > 0 && code <= 0x10FFFF ? String.fromCharCode(code) : m.group(0)!;
    }
    return _namedEntities[entity] ?? m.group(0)!;
  });
  return text.replaceAll(_multiSpace, ' ').trim();
}

String _firstString(Object? value) {
  if (value is String) return cleanCrossrefText(value);
  if (value is List) {
    for (final item in value) {
      if (item is String && item.trim().isNotEmpty) return cleanCrossrefText(item);
    }
  }
  return '';
}

String _extractAuthors(Object? raw) {
  if (raw is! List) return '';
  final names = <String>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final given = '${item['given'] ?? ''}'.trim();
    final family = '${item['family'] ?? ''}'.trim();
    final org = '${item['name'] ?? ''}'.trim();
    if (given.isNotEmpty || family.isNotEmpty) {
      names.add(cleanCrossrefText([given, family].where((p) => p.isNotEmpty).join(' ')));
    } else if (org.isNotEmpty) {
      names.add(paperAuthorName(cleanCrossrefText(org)));
    }
  }
  final all = names.where((n) => n.isNotEmpty).toList();
  return all.join(all.any((n) => !n.startsWith('{') && n.contains(',')) ? '; ' : ', ');
}

String _extractYear(Map<String, dynamic> msg) {
  for (final key in const ['published-print', 'published-online', 'published', 'issued', 'created']) {
    final block = msg[key];
    if (block is! Map) continue;
    final parts = block['date-parts'];
    if (parts is List && parts.isNotEmpty) {
      final first = parts.first;
      if (first is List && first.isNotEmpty && first.first != null) {
        final y = int.tryParse('${first.first}');
        if (y != null && y >= 1000 && y <= 2999) return '$y';
      }
    }
  }
  return '';
}

/// Parses a decoded Crossref `/works/{doi}` JSON object into [PaperMetadata].
PaperMetadata parseCrossrefWork(Map<String, dynamic> json, {String? fallbackDoi}) {
  final msg = json['message'];
  if (msg is! Map) {
    throw const CrossrefException('Crossref returned an unexpected answer for that DOI.');
  }
  final map = msg.cast<String, dynamic>();
  final doiRaw = '${map['DOI'] ?? fallbackDoi ?? ''}'.trim();
  final doi = normalizeDoi(doiRaw) ?? doiRaw;
  if (doi.isEmpty) {
    throw const CrossrefException('Crossref returned an unexpected answer for that DOI.');
  }
  return PaperMetadata(
    doi: doi,
    title: _firstString(map['title']),
    authors: _extractAuthors(map['author']),
    year: _extractYear(map),
    venue: _firstString(map['container-title']),
    type: '${map['type'] ?? ''}'.trim(),
  );
}

/// Fetches metadata for [rawDoi] from Crossref.
/// Sends only the generic `User-Agent: Ember` header (no email or personal data).
Future<PaperMetadata> fetchCrossrefPaper(
  String rawDoi, {
  http.Client? client,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final doi = normalizeDoi(rawDoi);
  if (doi == null) {
    throw const CrossrefException('Enter a valid DOI (for example 10.1000/182) or a doi.org link.');
  }
  final url = Uri.parse('https://api.crossref.org/works/${Uri.encodeComponent(doi)}');
  final ownsClient = client == null;
  final httpClient = client ?? http.Client();
  try {
    final res = await httpClient
        .get(url, headers: const {'User-Agent': crossrefUserAgent, 'Accept': 'application/json'})
        .timeout(timeout);
    if (res.statusCode == 404) {
      throw const CrossrefException('That DOI was not found on Crossref.');
    }
    if (res.statusCode == 429 || res.statusCode >= 500) {
      throw const CrossrefException('Crossref is busy right now. Try again in a moment.');
    }
    if (res.statusCode != 200) {
      throw const CrossrefException('Crossref returned an unexpected answer for that DOI.');
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
    if (decoded is! Map) {
      throw const CrossrefException('Crossref returned an unexpected answer for that DOI.');
    }
    return parseCrossrefWork(decoded.cast<String, dynamic>(), fallbackDoi: doi);
  } on CrossrefException {
    rethrow;
  } on SocketException {
    throw const CrossrefException('No connection. Check your internet and try again.');
  } on TimeoutException {
    throw const CrossrefException('Crossref took too long to answer. Try again.');
  } on http.ClientException {
    throw const CrossrefException('Could not reach Crossref. Check your connection and try again.');
  } on FormatException {
    throw const CrossrefException('Crossref returned an unexpected answer for that DOI.');
  } finally {
    if (ownsClient) httpClient.close();
  }
}

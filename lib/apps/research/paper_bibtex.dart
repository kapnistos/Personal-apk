/// Pure-Dart BibTeX exporter and importer for Research Papers.
///
/// Keeps Greek letters and accents as UTF-8, escapes BibTeX special characters,
/// builds stable unique citation keys (e.g. `smith2024title`), and ignores
/// `@string`, `@preamble` and `@comment` blocks on import.
library;

import '../../core/db/database.dart';
import 'paper_doi.dart';
import 'research_store.dart';

/// A single parsed BibTeX entry converted into Ember's paper field map.
class BibtexEntry {
  const BibtexEntry({required this.entryType, required this.citeKey, required this.fields});

  final String entryType;
  final String citeKey;

  /// Paper fields matching `research_schema.dart`'s `papers` section.
  final Map<String, dynamic> fields;

  String get title => '${fields['title'] ?? ''}'.trim();
  String get doi => doiKey('${fields['link'] ?? ''}') ?? '';
}

/// Result of parsing a `.bib` file or pasted BibTeX text.
class BibtexParseResult {
  const BibtexParseResult({required this.entries, this.skipped = 0});

  final List<BibtexEntry> entries;

  /// Number of malformed entry blocks that could not be read.
  final int skipped;
}

/// Preview shown before importing BibTeX into Papers.
class BibtexImportPreview {
  const BibtexImportPreview({required this.newEntries, required this.duplicateCount, required this.skippedCount});

  final List<BibtexEntry> newEntries;
  final int duplicateCount;
  final int skippedCount;

  int get totalRead => newEntries.length + duplicateCount;
}

final _conferencePattern = RegExp(
  r'\b(proceedings|proc\.?|conference|conf\.?|symposium|workshop|congress|colloquium|inproceedings|annual meeting)\b',
  caseSensitive: false,
);

/// Chooses `article`, `inproceedings` or `misc` from a paper's fields.
String bibtexEntryType(Map<String, dynamic> fields) {
  final rawType = '${fields['type'] ?? ''}'.toLowerCase();
  if (rawType.contains('proceedings') || rawType.contains('conference')) return 'inproceedings';
  if (rawType.contains('journal') || rawType.contains('article')) return 'article';
  final venue = '${fields['venue'] ?? ''}'.trim();
  if (venue.isEmpty) return 'misc';
  if (_conferencePattern.hasMatch(venue)) return 'inproceedings';
  return 'article';
}

/// Escapes BibTeX special characters while preserving UTF-8 (accents, Greek, etc.).
String escapeBibtex(String input) {
  if (input.isEmpty) return '';
  final buf = StringBuffer();
  for (var i = 0; i < input.length; i++) {
    final ch = input[i];
    switch (ch) {
      case r'\':
        buf.write(r'\textbackslash{}');
      case '{':
        buf.write(r'\{');
      case '}':
        buf.write(r'\}');
      case '&':
        buf.write(r'\&');
      case '%':
        buf.write(r'\%');
      case r'$':
        buf.write(r'\$');
      case '#':
        buf.write(r'\#');
      case '_':
        buf.write(r'\_');
      case '~':
        buf.write(r'\textasciitilde{}');
      case '^':
        buf.write(r'\textasciicircum{}');
      default:
        buf.write(ch);
    }
  }
  return buf.toString();
}

const _accentsToAscii = <String, String>{
  'à': 'a',
  'á': 'a',
  'â': 'a',
  'ã': 'a',
  'ä': 'a',
  'å': 'a',
  'æ': 'ae',
  'ç': 'c',
  'è': 'e',
  'é': 'e',
  'ê': 'e',
  'ë': 'e',
  'ì': 'i',
  'í': 'i',
  'î': 'i',
  'ï': 'i',
  'ñ': 'n',
  'ò': 'o',
  'ó': 'o',
  'ô': 'o',
  'õ': 'o',
  'ö': 'o',
  'ø': 'o',
  'ù': 'u',
  'ú': 'u',
  'û': 'u',
  'ü': 'u',
  'ý': 'y',
  'ÿ': 'y',
  'ß': 'ss',
  'š': 's',
  'ž': 'z',
  'č': 'c',
  'ć': 'c',
  'ł': 'l',
  'ń': 'n',
  'ś': 's',
  'ź': 'z',
  'ż': 'z',
  'ά': 'a',
  'έ': 'e',
  'ή': 'i',
  'ί': 'i',
  'ό': 'o',
  'ύ': 'u',
  'ώ': 'o',
  'α': 'a',
  'β': 'b',
  'γ': 'g',
  'δ': 'd',
  'ε': 'e',
  'ζ': 'z',
  'η': 'i',
  'θ': 'th',
  'ι': 'i',
  'κ': 'k',
  'λ': 'l',
  'μ': 'm',
  'ν': 'n',
  'ξ': 'x',
  'ο': 'o',
  'π': 'p',
  'ρ': 'r',
  'σ': 's',
  'ς': 's',
  'τ': 't',
  'υ': 'u',
  'φ': 'f',
  'χ': 'ch',
  'ψ': 'ps',
  'ω': 'o',
};

String _asciiSlug(String raw) {
  final lower = raw.toLowerCase();
  final buf = StringBuffer();
  for (var i = 0; i < lower.length; i++) {
    final ch = lower[i];
    final mapped = _accentsToAscii[ch] ?? ch;
    if (RegExp(r'[a-z0-9]').hasMatch(mapped)) buf.write(mapped);
  }
  return buf.toString();
}

const _stopWords = {'a', 'an', 'the', 'of', 'in', 'on', 'for', 'and', 'to', 'with', 'by', 'from', 'at'};

/// Builds a stable citation key such as `smith2024title`.
/// Pass [usedKeys] to guarantee uniqueness across a batch.
String makeBibtexKey(Map<String, dynamic> fields, {Set<String>? usedKeys}) {
  final authors = '${fields['authors'] ?? ''}'.trim();
  String authorPart = 'anon';
  if (authors.isNotEmpty) {
    final firstAuthor = authors.split(RegExp(r'\s+and\s+|,|;', caseSensitive: false)).first.trim();
    final tokens = firstAuthor.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    if (tokens.isNotEmpty) {
      // "Alice Smith" -> "smith"; "A. Smith" -> "smith".
      authorPart = _asciiSlug(tokens.last);
    }
    if (authorPart.isEmpty) authorPart = 'anon';
  }

  final yearRaw = '${fields['year'] ?? ''}'.trim();
  final yearMatch = RegExp(r'\d{4}').firstMatch(yearRaw);
  final yearPart = yearMatch?.group(0) ?? '';

  final title = '${fields['title'] ?? ''}'.trim();
  String titlePart = 'paper';
  if (title.isNotEmpty) {
    final words = title.split(RegExp(r'[^a-zA-Z0-9\u00C0-\u024F\u0370-\u03FF]+')).where((w) => w.isNotEmpty);
    for (final w in words) {
      final slug = _asciiSlug(w);
      if (slug.isEmpty) continue;
      if (!_stopWords.contains(slug)) {
        titlePart = slug;
        break;
      }
      if (titlePart == 'paper') titlePart = slug;
    }
  }

  final base = '$authorPart$yearPart$titlePart';
  if (usedKeys == null) return base;
  if (usedKeys.add(base)) return base;
  var n = 2;
  while (!usedKeys.add('$base$n')) {
    n++;
  }
  return '$base$n';
}

/// Converts Ember's author string (e.g. `"A. Smith, B. Jones"`) to BibTeX `" and "`.
String _authorsToBibtex(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return '';
  if (RegExp(r'\s+and\s+', caseSensitive: false).hasMatch(text)) return text;
  if (text.contains(';')) {
    return text.split(';').map((p) => p.trim()).where((p) => p.isNotEmpty).join(' and ');
  }
  // If every comma-separated part contains a space, treat them as separate "First Last" authors.
  final parts = text.split(',').map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
  if (parts.length > 1 && parts.every((p) => p.contains(' '))) {
    return parts.join(' and ');
  }
  return text;
}

/// Formats a single paper's fields as a BibTeX entry string.
String paperFieldsToBibtex(Map<String, dynamic> fields, {Set<String>? usedKeys}) {
  final type = bibtexEntryType(fields);
  final key = makeBibtexKey(fields, usedKeys: usedKeys);
  final out = <String>[];

  void add(String name, String value, {bool escape = true}) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;
    out.add('  $name = {${escape ? escapeBibtex(trimmed) : trimmed}}');
  }

  add('title', '${fields['title'] ?? ''}');
  add('author', _authorsToBibtex('${fields['authors'] ?? ''}'));
  final year = '${fields['year'] ?? ''}'.trim();
  final yearMatch = RegExp(r'\d{4}').firstMatch(year);
  if (yearMatch != null) {
    out.add('  year = {${yearMatch.group(0)}}');
  } else if (year.isNotEmpty) {
    add('year', year);
  }

  final venue = '${fields['venue'] ?? ''}'.trim();
  if (venue.isNotEmpty) {
    final venueField = switch (type) {
      'inproceedings' => 'booktitle',
      'article' => 'journal',
      _ => 'howpublished',
    };
    add(venueField, venue);
  }

  final link = '${fields['link'] ?? ''}'.trim();
  final doi = normalizeDoi(link);
  if (doi != null) {
    add('doi', doi, escape: false);
  } else if (link.isNotEmpty) {
    add('url', link, escape: false);
  }

  add('keywords', '${fields['tags'] ?? ''}');
  add('abstract', '${fields['abstract'] ?? ''}');
  add('note', '${fields['notes'] ?? ''}');

  return '@$type{$key,\n${out.join(',\n')}\n}';
}

/// Formats one [ResearchItem] paper as BibTeX.
String paperToBibtex(ResearchItem paper, {Set<String>? usedKeys}) =>
    paperFieldsToBibtex(researchFields(paper), usedKeys: usedKeys);

/// Exports multiple papers into a single UTF-8 `.bib` string with unique stable keys.
String exportPapersToBibtex(Iterable<ResearchItem> papers) {
  final usedKeys = <String>{};
  final entries = [
    for (final p in papers)
      if (p.section == 'papers') paperToBibtex(p, usedKeys: usedKeys),
  ];
  return entries.isEmpty ? '' : '${entries.join('\n\n')}\n';
}

/// Parses a `.bib` file or pasted BibTeX string without throwing on malformed input.
BibtexParseResult parseBibtex(String input) {
  final entries = <BibtexEntry>[];
  var skipped = 0;
  var i = 0;
  final n = input.length;

  while (i < n) {
    final at = input.indexOf('@', i);
    if (at < 0) break;
    i = at + 1;

    final typeStart = i;
    while (i < n && RegExp(r'[a-zA-Z0-9_:-]').hasMatch(input[i])) {
      i++;
    }
    final rawType = input.substring(typeStart, i).trim().toLowerCase();
    if (rawType.isEmpty) continue;

    while (i < n && _isSpace(input[i])) {
      i++;
    }
    if (i >= n || (input[i] != '{' && input[i] != '(')) {
      continue;
    }
    final open = input[i];
    final close = open == '{' ? '}' : ')';
    final bodyEnd = _findMatchingClose(input, i, open, close);
    if (bodyEnd < 0) {
      skipped++;
      break;
    }
    final body = input.substring(i + 1, bodyEnd);
    i = bodyEnd + 1;

    // Ignore @string, @preamble, @comment blocks.
    if (rawType == 'string' || rawType == 'preamble' || rawType == 'comment') {
      continue;
    }

    final entry = _parseEntryBody(rawType, body);
    if (entry == null) {
      skipped++;
    } else {
      entries.add(entry);
    }
  }

  return BibtexParseResult(entries: entries, skipped: skipped);
}

int _findMatchingClose(String s, int start, String open, String close) {
  var depth = 0;
  var inQuotes = false;
  for (var i = start; i < s.length; i++) {
    final ch = s[i];
    if (ch == r'\' && i + 1 < s.length) {
      i++;
      continue;
    }
    if (ch == '"' && depth == 1 && open != '"') {
      inQuotes = !inQuotes;
      continue;
    }
    if (inQuotes) continue;
    if (ch == open) {
      depth++;
    } else if (ch == close) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

bool _isSpace(String ch) => ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r';

BibtexEntry? _parseEntryBody(String entryType, String body) {
  final comma = body.indexOf(',');
  if (comma < 0) return null;
  final citeKey = body.substring(0, comma).trim();
  final rawFields = <String, String>{};

  var i = comma + 1;
  final n = body.length;
  while (i < n) {
    while (i < n && (_isSpace(body[i]) || body[i] == ',')) {
      i++;
    }
    if (i >= n) break;

    final nameStart = i;
    while (i < n && RegExp(r'[a-zA-Z0-9_:-]').hasMatch(body[i])) {
      i++;
    }
    final name = body.substring(nameStart, i).trim().toLowerCase();
    while (i < n && _isSpace(body[i])) {
      i++;
    }
    if (name.isEmpty || i >= n || body[i] != '=') {
      // Skip until next comma to recover cleanly.
      final next = body.indexOf(',', i);
      if (next < 0) break;
      i = next + 1;
      continue;
    }
    i++; // consume '='
    final (value, nextPos) = _readFieldValue(body, i);
    i = nextPos;
    if (value != null) {
      rawFields[name] = value;
    }
  }

  final title = _cleanBibtexValue(rawFields['title'] ?? '');
  final doiRaw = _cleanBibtexValue(rawFields['doi'] ?? '', unescapeLatex: false);
  final urlRaw = _cleanBibtexValue(rawFields['url'] ?? '', unescapeLatex: false);
  final normalizedDoi = normalizeDoi(doiRaw) ?? normalizeDoi(urlRaw);

  // Skip entries that have neither a title nor a DOI.
  if (title.isEmpty && normalizedDoi == null) return null;

  final authorRaw = _cleanBibtexValue(rawFields['author'] ?? '');
  final authors = authorRaw
      .split(RegExp(r'\s+and\s+', caseSensitive: false))
      .map((a) => a.trim())
      .where((a) => a.isNotEmpty)
      .join(', ');

  final yearRaw = _cleanBibtexValue(rawFields['year'] ?? rawFields['date'] ?? '');
  final yearMatch = RegExp(r'\d{4}').firstMatch(yearRaw);
  final yearStr = yearMatch?.group(0) ?? yearRaw;
  final Object yearValue = int.tryParse(yearStr) ?? yearStr;

  final venue = _cleanBibtexValue(
    rawFields['journal'] ??
        rawFields['journaltitle'] ??
        rawFields['booktitle'] ??
        rawFields['howpublished'] ??
        rawFields['publisher'] ??
        '',
  );

  final link = normalizedDoi != null ? doiUrl(normalizedDoi) : urlRaw;
  final tags = _cleanBibtexValue(rawFields['keywords'] ?? '');
  final abstractText = _cleanBibtexValue(rawFields['abstract'] ?? '');
  final notes = _cleanBibtexValue(rawFields['note'] ?? '');

  final fields = <String, dynamic>{
    'title': title.isEmpty ? normalizedDoi! : title,
    if (authors.isNotEmpty) 'authors': authors,
    if (yearStr.isNotEmpty) 'year': yearValue,
    if (venue.isNotEmpty) 'venue': venue,
    if (link.isNotEmpty) 'link': link,
    'importance': 'Useful',
    'status': 'To read',
    if (tags.isNotEmpty) 'tags': tags,
    if (notes.isNotEmpty) 'notes': notes,
    if (abstractText.isNotEmpty) 'abstract': abstractText,
  };

  return BibtexEntry(entryType: entryType, citeKey: citeKey, fields: fields);
}

(String?, int) _readFieldValue(String s, int start) {
  final parts = <String>[];
  var i = start;
  final n = s.length;
  while (i < n) {
    while (i < n && _isSpace(s[i])) {
      i++;
    }
    if (i >= n) break;
    final ch = s[i];
    if (ch == '{') {
      final end = _findMatchingClose(s, i, '{', '}');
      if (end < 0) return (null, n);
      parts.add(s.substring(i + 1, end));
      i = end + 1;
    } else if (ch == '"') {
      final buf = StringBuffer();
      i++;
      var braceDepth = 0;
      while (i < n) {
        final c = s[i];
        if (c == r'\' && i + 1 < n) {
          buf.write(c);
          buf.write(s[i + 1]);
          i += 2;
          continue;
        }
        if (c == '{') {
          braceDepth++;
        } else if (c == '}' && braceDepth > 0) {
          braceDepth--;
        } else if (c == '"' && braceDepth == 0) {
          i++;
          break;
        }
        buf.write(c);
        i++;
      }
      parts.add(buf.toString());
    } else {
      final valStart = i;
      while (i < n && s[i] != ',' && s[i] != '#' && !_isSpace(s[i])) {
        i++;
      }
      final bare = s.substring(valStart, i).trim();
      if (bare.isNotEmpty) parts.add(bare);
    }

    while (i < n && _isSpace(s[i])) {
      i++;
    }
    if (i < n && s[i] == '#') {
      i++;
      continue;
    }
    break;
  }
  return (parts.join(), i);
}

const _acuteMap = {
  'a': 'á',
  'e': 'é',
  'i': 'í',
  'o': 'ó',
  'u': 'ú',
  'y': 'ý',
  'c': 'ć',
  'n': 'ń',
  's': 'ś',
  'z': 'ź',
  'A': 'Á',
  'E': 'É',
  'I': 'Í',
  'O': 'Ó',
  'U': 'Ú',
  'Y': 'Ý',
  'C': 'Ć',
  'N': 'Ń',
  'S': 'Ś',
  'Z': 'Ź',
};
const _graveMap = {'a': 'à', 'e': 'è', 'i': 'ì', 'o': 'ò', 'u': 'ù', 'A': 'À', 'E': 'È', 'I': 'Ì', 'O': 'Ò', 'U': 'Ù'};
const _umlautMap = {
  'a': 'ä',
  'e': 'ë',
  'i': 'ï',
  'o': 'ö',
  'u': 'ü',
  'y': 'ÿ',
  'A': 'Ä',
  'E': 'Ë',
  'I': 'Ï',
  'O': 'Ö',
  'U': 'Ü',
  'Y': 'Ÿ',
};
const _circMap = {'a': 'â', 'e': 'ê', 'i': 'î', 'o': 'ô', 'u': 'û', 'A': 'Â', 'E': 'Ê', 'I': 'Î', 'O': 'Ô', 'U': 'Û'};
const _tildeMap = {'a': 'ã', 'n': 'ñ', 'o': 'õ', 'A': 'Ã', 'N': 'Ñ', 'O': 'Õ'};
const _cedillaMap = {'c': 'ç', 'C': 'Ç', 's': 'ş', 'S': 'Ş'};
const _caronMap = {'c': 'č', 's': 'š', 'z': 'ž', 'C': 'Č', 'S': 'Š', 'Z': 'Ž'};

String _applyAccent(String cmd, String ch) => switch (cmd) {
  "'" => _acuteMap[ch] ?? ch,
  '`' => _graveMap[ch] ?? ch,
  '"' => _umlautMap[ch] ?? ch,
  '^' => _circMap[ch] ?? ch,
  '~' => _tildeMap[ch] ?? ch,
  'c' => _cedillaMap[ch] ?? ch,
  'v' => _caronMap[ch] ?? ch,
  _ => ch,
};

String _cleanBibtexValue(String raw, {bool unescapeLatex = true}) {
  if (raw.isEmpty) return '';
  var text = raw;
  if (unescapeLatex) {
    text = text.replaceAll(r'\textbackslash{}', '\u0000BS\u0000');
    text = text.replaceAll(r'\textasciitilde{}', '~');
    text = text.replaceAll(r'\textasciicircum{}', '^');
    // Accent commands like {\'e}, \'{e}, \'e.
    text = text.replaceAllMapped(
      RegExp(
        r"\\(['`"
        r'"^~cv])\{?([a-zA-Z])\}?',
      ),
      (m) {
        return _applyAccent(m.group(1)!, m.group(2)!);
      },
    );
    text = text
        .replaceAll(r'\aa', 'å')
        .replaceAll(r'\AA', 'Å')
        .replaceAll(r'\ss', 'ß')
        .replaceAll(r'\o', 'ø')
        .replaceAll(r'\O', 'Ø')
        .replaceAll(r'\l', 'ł')
        .replaceAll(r'\L', 'Ł')
        .replaceAll(r'\&', '&')
        .replaceAll(r'\%', '%')
        .replaceAll(r'\$', r'$')
        .replaceAll(r'\#', '#')
        .replaceAll(r'\_', '_')
        .replaceAll(r'\{', '\u0000LB\u0000')
        .replaceAll(r'\}', '\u0000RB\u0000');
    // Remove protective BibTeX braces.
    text = text.replaceAll('{', '').replaceAll('}', '');
    text = text.replaceAll('\u0000BS\u0000', r'\').replaceAll('\u0000LB\u0000', '{').replaceAll('\u0000RB\u0000', '}');
  }
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _titleYearKey(Map<String, dynamic> fields) {
  final title = '${fields['title'] ?? ''}'
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9\u00C0-\u024F\u0370-\u03FF]+'), ' ')
      .trim();
  final year = '${fields['year'] ?? ''}'.trim();
  return '$title|$year';
}

/// Compares parsed BibTeX entries against [existingPapers] and returns what is
/// new versus already present (by normalized DOI, or by normalized title + year).
BibtexImportPreview previewBibtexImport(String input, Iterable<ResearchItem> existingPapers) {
  final parsed = parseBibtex(input);
  final seenDois = <String>{};
  final seenTitleYears = <String>{};

  for (final p in existingPapers) {
    if (p.section != 'papers') continue;
    final f = researchFields(p);
    final doi = doiKey('${f['link'] ?? ''}') ?? doiKey('${f['doi'] ?? ''}');
    if (doi != null) seenDois.add(doi);
    final ty = _titleYearKey(f);
    if (ty != '|') seenTitleYears.add(ty);
  }

  final newEntries = <BibtexEntry>[];
  var duplicates = 0;

  for (final entry in parsed.entries) {
    final doi = entry.doi.isNotEmpty ? entry.doi : null;
    final ty = _titleYearKey(entry.fields);
    final isDup = (doi != null && seenDois.contains(doi)) || (doi == null && ty != '|' && seenTitleYears.contains(ty));
    if (isDup) {
      duplicates++;
      continue;
    }
    if (doi != null) seenDois.add(doi);
    if (ty != '|') seenTitleYears.add(ty);
    newEntries.add(entry);
  }

  return BibtexImportPreview(newEntries: newEntries, duplicateCount: duplicates, skippedCount: parsed.skipped);
}

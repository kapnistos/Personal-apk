/// Pure-Dart BibTeX exporter and importer for Research Papers.
///
/// Keeps Greek letters and accents as UTF-8, escapes BibTeX special characters
/// (preserving balanced `$...$` math and using `\textbraceleft{}` /
/// `\textbraceright{}` for literal braces), builds stable unique citation keys
/// independent of list sorting/status/importance, expands `@string` definitions,
/// and ignores `@preamble` and `@comment` blocks on import.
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

// Pre-compiled patterns (never constructed inside loops or per character).
final _conferencePattern = RegExp(
  r'\b(proceedings|proc\.?|conference|conf\.?|symposium|workshop|congress|colloquium|inproceedings|annual meeting)\b',
  caseSensitive: false,
);
final _asciiAlnum = RegExp(r'[a-z0-9]');
final _yearDigits = RegExp(r'\d{4}');
final _digit = RegExp(r'\d');
final _nonWordKey = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final _multiSpace = RegExp(r'\s+');
final _initialsPattern = RegExp(r'^(\p{Lu}\.[\s-]?){1,4}$|^\p{Lu}{1,2}$|^\p{Lu}([\s-]\p{Lu}){1,3}$', unicode: true);
final _andOrAmpersand = RegExp(r'\s+(?:and|&)\s+', caseSensitive: false);
final _leadingAnd = RegExp(r'^(?:and|&)\s+', caseSensitive: false);
final _etAl = RegExp(r'^(.*?)[\s,]*\bet\.?\s+al\.?$', caseSensitive: false);
final _lowercaseWord = RegExp(r'^\p{Ll}', unicode: true);
final _afterCompanyOrJunior = RegExp(
  r'^(inc|ltd|llc|gmbh|corp|co|plc|ag|sa|s\.a|nv|n\.v|bv|b\.v|jr|sr|ii|iii|iv)\.?$',
  caseSensitive: false,
);
final _formatCommand = RegExp(
  r'\\(?:emph|text|textit|textbf|textrm|textsf|texttt|textsc|textsl|textsuperscript|textsubscript|mathrm|mathit|mathbf|'
  r'mbox|ensuremath|ce)\s*(?=\{)',
);
final _unknownCommand = RegExp(r'\\[a-zA-Z]+(?=\{)');

/// Small words that belong to a name.
const _nameParticles = {
  'van',
  'der',
  'den',
  'de',
  'von',
  'la',
  'le',
  'da',
  'di',
  'du',
  'del',
  'della',
  'dos',
  'ter',
  'ten',
  'el',
  'al',
  'bin', //
  'zu', 'zur', 'af', 'av', "'t",
};
final _andSplit = RegExp(r'\s+and\s+', caseSensitive: false);
final _entryTypeChar = RegExp(r'[a-zA-Z0-9_:-]');
final _usableCiteKey = RegExp(r'^[a-zA-Z0-9:._\-/+]+$');
final _latexAccentBraceOrBare = RegExp(
  r"\\(['`"
  r'"^~=])(?:\{([a-zA-Z])\}|([a-zA-Z])(?![a-zA-Z]))',
);
final _latexCVAccent = RegExp(r'\\([cv])(?:\{([a-zA-Z])\}|\s+([a-zA-Z])(?![a-zA-Z]))');
final _latexCommandWord = RegExp(r'\\([a-zA-Z]+)(?![a-zA-Z])(?:\{\})?');
final _nextLineAt = RegExp(r'\r?\n\s*@');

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

/// Escapes BibTeX special characters while preserving UTF-8 (accents, Greek, etc.)
/// and leaving balanced `$...$` maths unescaped.
/// Literal braces become `\textbraceleft{}` / `\textbraceright{}` because BibTeX
/// still counts `{` and `}` after a backslash.
String escapeBibtex(String input) {
  if (input.isEmpty) return '';
  final buf = StringBuffer();
  var i = 0;
  final n = input.length;
  while (i < n) {
    final ch = input[i];
    if (ch == r'$') {
      final close = _findClosingDollar(input, i + 1);
      if (close >= 0) {
        buf.write(input.substring(i, close + 1));
        i = close + 1;
        continue;
      }
      buf.write(r'\$');
      i++;
      continue;
    }
    _writeEscapedChar(buf, ch);
    i++;
  }
  return buf.toString();
}

/// Where the maths that opens just before [start] ends, or -1 when that `$` is only a dollar. Maths starts and ends
/// against its own text and no digit follows it, so "$5 and $10" is money.
int _findClosingDollar(String s, int start) {
  if (start >= s.length || _isSpace(s[start])) return -1;
  var depth = 0;
  for (var i = start; i < s.length; i++) {
    final ch = s[i];
    if (ch == r'\' && i + 1 < s.length) {
      i++;
    } else if (ch == '{') {
      depth++;
    } else if (ch == '}') {
      // Braces that don't match would break the whole file.
      if (--depth < 0) return -1;
    } else if (ch == r'$' && depth == 0 && i > start && !_isSpace(s[i - 1])) {
      return i + 1 < s.length && _digit.hasMatch(s[i + 1]) ? -1 : i;
    }
  }
  return -1;
}

void _writeEscapedChar(StringBuffer buf, String ch) {
  switch (ch) {
    case r'\':
      buf.write(r'\textbackslash{}');
    case '{':
      buf.write(r'\textbraceleft{}');
    case '}':
      buf.write(r'\textbraceright{}');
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

/// Percent-encodes `{` and `}` in `url` / `doi` values so BibTeX brace counting
/// cannot break.
String _escapeBibtexUrlOrDoi(String input) => input.replaceAll('{', '%7B').replaceAll('}', '%7D');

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
    if (_asciiAlnum.hasMatch(mapped)) buf.write(mapped);
  }
  return buf.toString();
}

const _stopWords = {'a', 'an', 'the', 'of', 'in', 'on', 'for', 'and', 'to', 'with', 'by', 'from', 'at'};

/// Deterministic 4-hex-digit FNV-1a hash of [s] for stable collision suffixes.
String _shortStableHash(String s) {
  var hash = 0x811c9dc5;
  for (var i = 0; i < s.length; i++) {
    hash ^= s.codeUnitAt(i);
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return (hash & 0xFFFF).toRadixString(16).padLeft(4, '0');
}

/// Builds the base citation key such as `smith2024title` for a paper's fields.
String makeBibtexKey(Map<String, dynamic> fields) {
  final authors = '${fields['authors'] ?? ''}'.trim();
  String authorPart = 'anon';
  if (authors.isNotEmpty) {
    final first = splitPaperAuthors(authors).firstOrNull ?? '';
    // "Smith, J." has the surname in front, "J. Smith" and "Smith J" have it where no initials are.
    final name = first.startsWith('{') ? first : first.split(',').first;
    final tokens = name.split(_multiSpace).where((t) => t.isNotEmpty).toList();
    while (tokens.length > 1 && _initialsPattern.hasMatch(tokens.last)) {
      tokens.removeLast();
    }
    if (tokens.isNotEmpty) authorPart = _asciiSlug(tokens.last);
    if (authorPart.isEmpty) authorPart = 'anon';
  }

  final yearRaw = '${fields['year'] ?? ''}'.trim();
  final yearMatch = _yearDigits.firstMatch(yearRaw);
  final yearPart = yearMatch?.group(0) ?? '';

  final title = '${fields['title'] ?? ''}'.trim();
  String titlePart = 'paper';
  if (title.isNotEmpty) {
    final words = title.split(_nonWordKey).where((w) => w.isNotEmpty);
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

  return '$authorPart$yearPart$titlePart';
}

/// Returns `true` if [key] is a safe BibTeX citation key worth storing.
bool isUsableCiteKey(String key) => key.isNotEmpty && _usableCiteKey.hasMatch(key);

/// Resolves permanent, unique citation keys for every paper in [allPapers].
///
/// Rules:
/// - Papers that already have a usable stored `citeKey` keep it.
/// - If two papers share the same stored `citeKey` (e.g. from two devices),
///   the oldest (`createdAt`, then `gid`, then `id`) keeps it and the other gets a new one.
/// - Papers without a stored key get one from [makeBibtexKey], unique among all keys.
///
/// Returns `(keysById, changedIds)` where `changedIds` lists rows that need their
/// `citeKey` written back to `data`.
(Map<int, String>, Set<int>) resolveBibtexKeys(Iterable<ResearchItem> allPapers, {Map<int, String>? gids}) {
  final papers =
      [
        for (final p in allPapers)
          if (p.section == 'papers') p,
      ]..sort((a, b) {
        final cmpTime = a.createdAt.compareTo(b.createdAt);
        if (cmpTime != 0) return cmpTime;
        final gidA = gids?[a.id] ?? '';
        final gidB = gids?[b.id] ?? '';
        final cmpGid = gidA.compareTo(gidB);
        if (cmpGid != 0) return cmpGid;
        return a.id.compareTo(b.id);
      });

  final result = <int, String>{};
  final used = <String>{};
  final changed = <int>{};
  final unassigned = <ResearchItem>[];
  final storedById = <int, String>{};

  // Pass 1: oldest owner of each usable stored citeKey keeps it.
  for (final p in papers) {
    final stored = '${researchFields(p)['citeKey'] ?? ''}'.trim();
    storedById[p.id] = stored;
    if (isUsableCiteKey(stored) && used.add(stored)) {
      result[p.id] = stored;
    } else {
      unassigned.add(p);
    }
  }

  // Pass 2: assign fresh unique keys to papers without one (or in conflict).
  for (final p in unassigned) {
    final base = makeBibtexKey(researchFields(p));
    String candidate;
    if (used.add(base)) {
      candidate = base;
    } else {
      final gid = gids?[p.id];
      final seed = (gid != null && gid.isNotEmpty) ? gid : 'id:${p.id}';
      candidate = '${base}_${_shortStableHash(seed)}';
      var bump = 2;
      while (!used.add(candidate)) {
        candidate = '${base}_${_shortStableHash('$seed:$bump')}';
        bump++;
      }
    }
    result[p.id] = candidate;
    if (candidate != storedById[p.id]) changed.add(p.id);
  }

  return (result, changed);
}

/// Computes stable, unique citation keys for every paper in [allPapers].
Map<int, String> stableBibtexKeys(Iterable<ResearchItem> allPapers, {Map<int, String>? gids}) =>
    resolveBibtexKeys(allPapers, gids: gids).$1;

/// Computes a unique key for an unsaved paper without modifying any stored keys.
String computeUnsavedCiteKey(
  Map<String, dynamic> fields,
  Iterable<ResearchItem> existingPapers, {
  Map<int, String>? gids,
}) {
  final used = stableBibtexKeys(existingPapers, gids: gids).values.toSet();
  final base = makeBibtexKey(fields);
  if (!used.contains(base)) return base;
  var n = 2;
  while (used.contains('${base}_$n')) {
    n++;
  }
  return '${base}_$n';
}

/// The people in Ember's `authors` text, as people write them: "A. Smith, B. Jones and C. Lee", "Smith, J., Jones, B.",
/// "Smith, Alice; Jones, Bob". An organisation with a comma or "and" in its name can stand in braces; "et al." comes
/// back as "others", which BibTeX knows.
List<String> splitPaperAuthors(String raw) {
  final bySemicolon = _splitTopLevel(raw, ';');
  final pieces = bySemicolon.length > 1 ? bySemicolon : _splitTopLevel(raw, ',');
  // "Example, Inc." or "Smith, Jr." alone is one organisation or person, not two.
  if (bySemicolon.length == 1 && pieces.length == 2 && _afterCompanyOrJunior.hasMatch(pieces[1].trim())) {
    return [raw.trim()];
  }
  final people = <String>[];
  for (final piece in pieces) {
    var text = piece.trim().replaceFirst(_leadingAnd, '');
    if (text.isEmpty) continue;
    if (_isWhollyBraced(text)) {
      people.add(text);
      continue;
    }
    final others = _etAl.firstMatch(text);
    if (others != null) text = others[1]!.trim();
    if (text.isNotEmpty) {
      people.addAll(_isOrganisation(text) ? [text] : text.split(_andOrAmpersand).map((p) => p.trim()));
    }
    if (others != null) people.add('others');
  }
  // Surname, initials, surname, initials.
  if (bySemicolon.length == 1 && people.length.isEven) {
    final pairs = [
      for (var i = 0; i + 1 < people.length; i += 2)
        if (!_initialsPattern.hasMatch(people[i]) && _initialsPattern.hasMatch(people[i + 1]))
          '${people[i]}, ${people[i + 1]}',
    ];
    if (pairs.length * 2 == people.length) return pairs;
  }
  return people;
}

/// Whether [name] holds a small word that no name of a person has: "Society for Materials and Testing".
bool _isOrganisation(String name) => name
    .split(_multiSpace)
    .any((w) => _lowercaseWord.hasMatch(w) && w != 'and' && w != 'others' && !_nameParticles.contains(w));

List<String> _splitTopLevel(String s, String mark) {
  final out = <String>[];
  var depth = 0, start = 0;
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    if (ch == '{') depth++;
    if (ch == '}' && depth > 0) depth--;
    if (ch == mark && depth == 0) {
      out.add(s.substring(start, i));
      start = i + 1;
    }
  }
  return out..add(s.substring(start));
}

/// [name] for a list of authors, in braces when it would otherwise be read as more than one.
String paperAuthorName(String name) {
  final alone = splitPaperAuthors(name);
  return alone.length == 1 && alone.first == name ? name : '{$name}';
}

/// Converts Ember's `authors` text into BibTeX names with ` and ` between them. What is no person goes in braces, so
/// BibTeX leaves it whole.
String authorsToBibtex(String raw) => splitPaperAuthors(raw)
    .map((person) {
      if (_isWhollyBraced(person)) return '{${escapeBibtex(person.substring(1, person.length - 1).trim())}}';
      final parts = person.split(',').map((p) => p.trim()).toList();
      final whole =
          _isOrganisation(person) || parts.length > 2 || parts.length == 2 && _afterCompanyOrJunior.hasMatch(parts[1]);
      return whole ? '{${escapeBibtex(person)}}' : escapeBibtex(person);
    })
    .join(' and ');

/// Formats a single paper's fields as a BibTeX entry string.
String paperFieldsToBibtex(Map<String, dynamic> fields, {String? citeKey}) {
  final type = bibtexEntryType(fields);
  final key = (citeKey != null && citeKey.isNotEmpty) ? citeKey : makeBibtexKey(fields);
  final out = <String>[];

  void addRaw(String name, String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;
    out.add('  $name = {$trimmed}');
  }

  void add(String name, String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;
    addRaw(name, escapeBibtex(trimmed));
  }

  add('title', '${fields['title'] ?? ''}');
  addRaw('author', authorsToBibtex('${fields['authors'] ?? ''}'));
  final year = '${fields['year'] ?? ''}'.trim();
  final yearMatch = _yearDigits.firstMatch(year);
  if (yearMatch != null) {
    addRaw('year', yearMatch.group(0)!);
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
    addRaw('doi', _escapeBibtexUrlOrDoi(doi));
  } else if (link.isNotEmpty) {
    addRaw('url', _escapeBibtexUrlOrDoi(link));
  }

  add('keywords', '${fields['tags'] ?? ''}');
  add('abstract', '${fields['abstract'] ?? ''}');
  add('note', '${fields['notes'] ?? ''}');

  return '@$type{$key,\n${out.join(',\n')}\n}';
}

/// Formats one [ResearchItem] paper as BibTeX using the stable key from [allPapers].
String paperToBibtex(ResearchItem paper, {Iterable<ResearchItem>? allPapers, Map<int, String>? gids, String? citeKey}) {
  final key = citeKey ?? (allPapers != null ? stableBibtexKeys(allPapers, gids: gids)[paper.id] : null);
  return paperFieldsToBibtex(researchFields(paper), citeKey: key);
}

/// Exports [papers] into a single UTF-8 `.bib` string with stable unique keys
/// derived from [allPapers] (defaults to [papers]).
String exportPapersToBibtex(
  Iterable<ResearchItem> papers, {
  Iterable<ResearchItem>? allPapers,
  Map<int, String>? gids,
}) {
  final keys = stableBibtexKeys(allPapers ?? papers, gids: gids);
  final entries = [
    for (final p in papers)
      if (p.section == 'papers') paperFieldsToBibtex(researchFields(p), citeKey: keys[p.id]),
  ];
  return entries.isEmpty ? '' : '${entries.join('\n\n')}\n';
}

/// Parses a `.bib` file or pasted BibTeX string without throwing on malformed input.
BibtexParseResult parseBibtex(String input) {
  // Strip UTF-8 BOM if present.
  final text = input.startsWith('\uFEFF') ? input.substring(1) : input;
  final entries = <BibtexEntry>[];
  final strings = <String, String>{};
  var skipped = 0;
  var i = 0;
  final n = text.length;

  while (i < n) {
    final at = text.indexOf('@', i);
    if (at < 0) break;
    i = at + 1;

    final typeStart = i;
    while (i < n && _entryTypeChar.hasMatch(text[i])) {
      i++;
    }
    final rawType = text.substring(typeStart, i).trim().toLowerCase();
    if (rawType.isEmpty) continue;

    while (i < n && _isSpace(text[i])) {
      i++;
    }
    if (i >= n || (text[i] != '{' && text[i] != '(')) {
      continue;
    }
    final open = text[i];
    final close = open == '{' ? '}' : ')';
    final bodyEnd = _findEntryClose(text, i, open, close);
    if (bodyEnd < 0) {
      // Unclosed entry: skip it and recover at the next line starting with '@'.
      skipped++;
      final nextAt = _nextLineAt.firstMatch(text.substring(i + 1));
      if (nextAt == null) break;
      i = i + 1 + nextAt.start;
      continue;
    }
    final body = text.substring(i + 1, bodyEnd);
    i = bodyEnd + 1;

    if (rawType == 'preamble' || rawType == 'comment') {
      continue;
    }
    if (rawType == 'string') {
      _parseStringDef(body, strings);
      continue;
    }

    final entry = _parseEntryBody(rawType, body, strings);
    if (entry == null) {
      skipped++;
    } else {
      entries.add(entry);
    }
  }

  return BibtexParseResult(entries: entries, skipped: skipped);
}

void _parseStringDef(String body, Map<String, String> strings) {
  final eq = body.indexOf('=');
  if (eq < 0) return;
  final key = body.substring(0, eq).trim().toLowerCase();
  if (key.isEmpty) return;
  final (value, _) = _readFieldValue(body, eq + 1, strings);
  if (value != null) {
    strings[key] = value;
  }
}

/// Matches `{...}` or `(...)` purely by nesting depth. Quotes are ordinary
/// characters inside braces so `title = {A 5" wafer}` parses intact.
int _findMatchingClose(String s, int start, String open, String close) {
  var depth = 0;
  for (var i = start; i < s.length; i++) {
    final ch = s[i];
    if (ch == r'\' && i + 1 < s.length) {
      i++;
      continue;
    }
    if (ch == open) {
      depth++;
    } else if (ch == close) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// Finds the end of a BibTeX `@type{...}` or `@type(...)` entry body.
/// Inside `{...}` field values, quotes are ordinary characters.
/// Inside `"..."` field values, braces nest and quotes inside braces are ordinary.
int _findEntryClose(String s, int start, String open, String close) {
  var depth = 1;
  var inQuotes = false;
  var quoteBraceDepth = 0;
  for (var i = start + 1; i < s.length; i++) {
    final ch = s[i];
    if (ch == r'\' && i + 1 < s.length) {
      i++;
      continue;
    }
    if (inQuotes) {
      if (ch == '{') {
        quoteBraceDepth++;
      } else if (ch == '}' && quoteBraceDepth > 0) {
        quoteBraceDepth--;
      } else if (ch == '"' && quoteBraceDepth == 0) {
        inQuotes = false;
      }
      continue;
    }
    if (depth == 1 && ch == '"') {
      inQuotes = true;
      quoteBraceDepth = 0;
      continue;
    }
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

BibtexEntry? _parseEntryBody(String entryType, String body, Map<String, String> strings) {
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
    while (i < n && _entryTypeChar.hasMatch(body[i])) {
      i++;
    }
    final name = body.substring(nameStart, i).trim().toLowerCase();
    while (i < n && _isSpace(body[i])) {
      i++;
    }
    if (name.isEmpty || i >= n || body[i] != '=') {
      final next = body.indexOf(',', i);
      if (next < 0) break;
      i = next + 1;
      continue;
    }
    i++; // consume '='
    final (value, nextPos) = _readFieldValue(body, i, strings);
    i = nextPos;
    if (value != null) {
      rawFields[name] = value;
    }
  }

  final title = _cleanBibtexValue(rawFields['title'] ?? '');
  final doiRaw = _cleanBibtexValue(rawFields['doi'] ?? '', unescapeLatex: false);
  final urlRaw = _cleanBibtexValue(rawFields['url'] ?? '', unescapeLatex: false);
  final normalizedDoi = normalizeDoi(doiRaw) ?? normalizeDoi(urlRaw);

  if (title.isEmpty && normalizedDoi == null) return null;

  final authors = _parseBibtexAuthors(rawFields['author'] ?? '');

  final yearRaw = _cleanBibtexValue(rawFields['year'] ?? rawFields['date'] ?? '');
  final yearMatch = _yearDigits.firstMatch(yearRaw);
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
    if (isUsableCiteKey(citeKey)) 'citeKey': citeKey,
  };

  return BibtexEntry(entryType: entryType, citeKey: citeKey, fields: fields);
}

/// Splits a BibTeX `author` value on top-level ` and ` (outside braces),
/// turns `Last, First` / `von Last, Jr, First` into `First Last` / `First von Last, Jr`,
/// keeps wholly braced names as organisations, and joins with `, ` (or `; ` if any
/// resulting name still contains a comma).
String _parseBibtexAuthors(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';

  final chunks = _splitTopLevelAnd(trimmed);
  final names = <String>[];
  for (final chunk in chunks) {
    final c = chunk.trim();
    if (c.isEmpty) continue;
    if (_isWhollyBraced(c)) {
      final org = _cleanBibtexValue(c.substring(1, c.length - 1));
      if (org.isNotEmpty) names.add(org.contains(',') ? org : paperAuthorName(org));
      continue;
    }
    final cleaned = _cleanBibtexValue(c);
    if (cleaned.isEmpty) continue;
    names.add(cleaned == 'others' ? 'et al.' : _flipBibtexName(cleaned));
  }

  if (names.isEmpty) return '';
  final hasComma = names.any((n) => n.contains(','));
  return names.join(hasComma ? '; ' : ', ');
}

bool _isWhollyBraced(String s) {
  if (s.length < 2 || !s.startsWith('{') || !s.endsWith('}')) return false;
  return _findMatchingClose(s, 0, '{', '}') == s.length - 1;
}

List<String> _splitTopLevelAnd(String s) {
  final out = <String>[];
  var depth = 0;
  var start = 0;
  final n = s.length;
  for (var i = 0; i < n; i++) {
    final ch = s[i];
    if (ch == r'\' && i + 1 < n) {
      i++;
      continue;
    }
    if (ch == '{') {
      depth++;
    } else if (ch == '}' && depth > 0) {
      depth--;
    } else if (depth == 0 && (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r')) {
      final m = _andSplit.matchAsPrefix(s, i);
      if (m != null) {
        out.add(s.substring(start, i));
        i = m.end - 1;
        start = m.end;
      }
    }
  }
  out.add(s.substring(start));
  return out;
}

String _flipBibtexName(String name) {
  final parts = name.split(',').map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
  if (parts.length == 2) {
    // "Last, First" -> "First Last"
    return '${parts[1]} ${parts[0]}'.trim();
  }
  if (parts.length == 3) {
    // "von Last, Jr, First" -> "First von Last, Jr"
    return '${parts[2]} ${parts[0]}, ${parts[1]}'.trim();
  }
  return name;
}

(String?, int) _readFieldValue(String s, int start, Map<String, String> strings) {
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
      if (bare.isNotEmpty) {
        final resolved = strings[bare.toLowerCase()];
        parts.add(resolved ?? bare);
      }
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
const _macronMap = {'a': 'ā', 'e': 'ē', 'i': 'ī', 'o': 'ō', 'u': 'ū', 'A': 'Ā', 'E': 'Ē', 'I': 'Ī', 'O': 'Ō', 'U': 'Ū'};
const _cedillaMap = {'c': 'ç', 'C': 'Ç', 's': 'ş', 'S': 'Ş'};
const _caronMap = {'c': 'č', 's': 'š', 'z': 'ž', 'C': 'Č', 'S': 'Š', 'Z': 'Ž'};

const _latexWordCommands = <String, String>{
  'aa': 'å',
  'AA': 'Å',
  'ss': 'ß',
  'o': 'ø',
  'O': 'Ø',
  'l': 'ł',
  'L': 'Ł',
  'cdot': '·',
  'times': '×',
  'pm': '±',
  'deg': '°',
  'alpha': 'α',
  'beta': 'β',
  'gamma': 'γ',
  'delta': 'δ',
  'epsilon': 'ε',
  'varepsilon': 'ε',
  'zeta': 'ζ',
  'eta': 'η',
  'theta': 'θ',
  'vartheta': 'θ',
  'iota': 'ι',
  'kappa': 'κ',
  'lambda': 'λ',
  'mu': 'μ',
  'nu': 'ν',
  'xi': 'ξ',
  'pi': 'π',
  'rho': 'ρ',
  'sigma': 'σ',
  'varsigma': 'ς',
  'tau': 'τ',
  'upsilon': 'υ',
  'phi': 'φ',
  'varphi': 'φ',
  'chi': 'χ',
  'psi': 'ψ',
  'omega': 'ω',
  'Gamma': 'Γ',
  'Delta': 'Δ',
  'Theta': 'Θ',
  'Lambda': 'Λ',
  'Xi': 'Ξ',
  'Pi': 'Π',
  'Sigma': 'Σ',
  'Upsilon': 'Υ',
  'Phi': 'Φ',
  'Psi': 'Ψ',
  'Omega': 'Ω',
  'textbackslash': r'\',
  'textbraceleft': '{',
  'textbraceright': '}',
  'textasciitilde': '~',
  'textasciicircum': '^',
};

String _applyAccent(String cmd, String ch) => switch (cmd) {
  "'" => _acuteMap[ch] ?? ch,
  '`' => _graveMap[ch] ?? ch,
  '"' => _umlautMap[ch] ?? ch,
  '^' => _circMap[ch] ?? ch,
  '~' => _tildeMap[ch] ?? ch,
  '=' => _macronMap[ch] ?? ch,
  'c' => _cedillaMap[ch] ?? ch,
  'v' => _caronMap[ch] ?? ch,
  _ => ch,
};

const _bsMark = '\u0000BS\u0000';
const _lbMark = '\u0000LB\u0000';
const _rbMark = '\u0000RB\u0000';

String _cleanBibtexValue(String raw, {bool unescapeLatex = true}) {
  if (raw.isEmpty) return '';
  var text = raw;
  final maths = <String>[];
  if (unescapeLatex) {
    // 0. Maths stays exactly as it was written: the thesis needs it like that.
    final kept = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      if (text[i] == r'\' && i + 1 < text.length) {
        kept.write(text.substring(i, i + 2));
        i++;
        continue;
      }
      final end = text[i] == r'$' ? _findClosingDollar(text, i + 1) : -1;
      if (end < 0) {
        kept.write(text[i]);
        continue;
      }
      kept.write('\u0000M${maths.length}\u0000');
      maths.add(text.substring(i, end + 1));
      i = end;
    }
    text = kept.toString().replaceAll(_formatCommand, '');
    // 1. \c and \v only when written with {x} or a space before the letter
    //    (so \cdot and \vec{x} are never damaged).
    text = text.replaceAllMapped(_latexCVAccent, (m) {
      final ch = m.group(2) ?? m.group(3)!;
      return _applyAccent(m.group(1)!, ch);
    });
    // 2. Symbol accents like {\'e}, \'{e}, \'e.
    text = text.replaceAllMapped(_latexAccentBraceOrBare, (m) {
      final ch = m.group(2) ?? m.group(3)!;
      return _applyAccent(m.group(1)!, ch);
    });
    // 3. Word commands only when NOT followed by another letter (protects \omega, \lambda, etc.).
    text = text.replaceAllMapped(_latexCommandWord, (m) {
      final cmd = m.group(1)!;
      final mapped = _latexWordCommands[cmd];
      if (mapped == null) return m.group(0)!;
      if (mapped == r'\') return _bsMark;
      if (mapped == '{') return _lbMark;
      if (mapped == '}') return _rbMark;
      return mapped;
    });
    // 4. Single-char escaped punctuation.
    text = text
        .replaceAll(r'\&', '&')
        .replaceAll(r'\%', '%')
        .replaceAll(r'\$', r'$')
        .replaceAll(r'\#', '#')
        .replaceAll(r'\_', '_')
        .replaceAll(r'\{', _lbMark)
        .replaceAll(r'\}', _rbMark);
    // 5. A command nobody knows here keeps its braces, or its name and what is in it run together.
    for (var m = _unknownCommand.firstMatch(text); m != null;) {
      final close = _findMatchingClose(text, m.end, '{', '}');
      if (close < 0) break;
      text =
          '${text.substring(0, m.end)}$_lbMark${text.substring(m.end + 1, close)}$_rbMark${text.substring(close + 1)}';
      m = _unknownCommand.firstMatch(text);
    }
    // 6. Remove protective BibTeX braces.
    text = text.replaceAll('{', '').replaceAll('}', '');
    text = text.replaceAll(_bsMark, r'\').replaceAll(_lbMark, '{').replaceAll(_rbMark, '}');
    for (final (i, m) in maths.indexed) {
      text = text.replaceFirst('\u0000M$i\u0000', m);
    }
  }
  return text.replaceAll(_multiSpace, ' ').trim();
}

String _titleYearKey(Map<String, dynamic> fields) {
  final title = '${fields['title'] ?? ''}'.toLowerCase().replaceAll(_nonWordKey, ' ').trim();
  final year = '${fields['year'] ?? ''}'.trim();
  return '$title|$year';
}

/// Compares parsed BibTeX entries against [existingPapers] (already decoded to maps)
/// so this function is safe to run inside `Isolate.run` for large `.bib` files.
BibtexImportPreview previewBibtexImportFromMaps(String input, List<Map<String, dynamic>> existingMaps) {
  final parsed = parseBibtex(input);
  final seenDois = <String>{};
  final seenTitleYears = <String>{};
  final seenTitleYearsWithoutDoi = <String>{};

  for (final f in existingMaps) {
    final doi = doiKey('${f['link'] ?? ''}') ?? doiKey('${f['doi'] ?? ''}');
    final ty = _titleYearKey(f);
    if (doi != null) {
      seenDois.add(doi);
    } else if (ty != '|') {
      seenTitleYearsWithoutDoi.add(ty);
    }
    if (ty != '|') seenTitleYears.add(ty);
  }

  final newEntries = <BibtexEntry>[];
  var duplicates = 0;

  for (final entry in parsed.entries) {
    final doi = entry.doi.isNotEmpty ? entry.doi : null;
    final ty = _titleYearKey(entry.fields);
    final isDup = doi != null
        ? (seenDois.contains(doi) || (ty != '|' && seenTitleYearsWithoutDoi.contains(ty)))
        : (ty != '|' && seenTitleYears.contains(ty));
    if (isDup) {
      duplicates++;
      continue;
    }
    if (doi != null) {
      seenDois.add(doi);
    } else if (ty != '|') {
      seenTitleYearsWithoutDoi.add(ty);
    }
    if (ty != '|') seenTitleYears.add(ty);
    newEntries.add(entry);
  }

  return BibtexImportPreview(newEntries: newEntries, duplicateCount: duplicates, skippedCount: parsed.skipped);
}

/// Compares parsed BibTeX entries against [existingPapers] and returns what is
/// new versus already present (by normalized DOI, or by Unicode-aware title + year,
/// including matching a paper with a DOI against the same title+year without one).
BibtexImportPreview previewBibtexImport(String input, Iterable<ResearchItem> existingPapers) {
  final maps = [
    for (final p in existingPapers)
      if (p.section == 'papers') researchFields(p),
  ];
  return previewBibtexImportFromMaps(input, maps);
}

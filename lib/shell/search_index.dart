import '../core/fold.dart';

/// One row as Search compares it: its words folded once, then looked at on every keystroke.
class IndexedRow {
  IndexedRow(this.id, String title, String rest, {this.later = false}) : title = foldText(title), rest = foldText(rest);

  final int id;

  /// What the row is called.
  final String title;

  /// Everything else it can be found by.
  final String rest;

  /// Done, archived or over: found too, but after the others.
  final bool later;

  /// How well the row fits [words] (folded): 0 when its name begins with them, 1 when each begins a word of its name,
  /// 2 when they are all in its name, 3 when the rest is needed, and null when one is missing.
  int? rank(List<String> words) {
    var inTitle = true, starts = true;
    for (final w in words) {
      if (starts && !_startsWord(title, w)) starts = false;
      if (inTitle && !starts && !title.contains(w)) inTitle = false;
      if (!inTitle && !title.contains(w) && !rest.contains(w)) return null;
    }
    if (!inTitle) return 3;
    if (!starts) return 2;
    return title.startsWith(words.first) ? 0 : 1;
  }

  static bool _startsWord(String text, String w) {
    for (var i = text.indexOf(w); i >= 0; i = text.indexOf(w, i + 1)) {
      if (i == 0 || !_inWord(text.codeUnitAt(i - 1))) return true;
    }
    return false;
  }

  /// Folded text has only small letters; anything past ASCII counts as a letter.
  static bool _inWord(int c) => (c >= 0x61 && c <= 0x7a) || (c >= 0x30 && c <= 0x39) || c >= 0x80;
}

/// The words of a query. Every one has to be found, in any order.
List<String> searchWords(String query) => [
  for (final w in foldText(query).split(RegExp(r'\s+')))
    if (w.isNotEmpty) w,
];

/// The ids of the rows that hold every word, best first. Rows that fit equally well keep the order they came in; with
/// [ranked] off (payments, where the newest matters most) all of them do.
List<int> findRows(List<IndexedRow> rows, List<String> words, {bool ranked = true}) {
  if (words.isEmpty) return const [];
  final found = List.generate(8, (_) => <int>[]);
  for (final r in rows) {
    final rank = r.rank(words);
    if (rank != null) found[ranked ? rank + (r.later ? 4 : 0) : 0].add(r.id);
  }
  return [for (final f in found) ...f];
}

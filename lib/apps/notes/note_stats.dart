/// Lightweight reading and checklist statistics for a note.
typedef NoteStats = ({int words, int readMinutes, int checksDone, int checksTotal});

final _checkLine = RegExp(r'^(\s*)[-*] \[( |x|X)\] ?(.*)$');
final _wordPattern = RegExp(r'\S+');

/// Average reading speed in words per minute.
const _wordsPerMinute = 200;

/// Computes word count, estimated reading time in minutes, and checklist progress
/// from a note's [title] and [body].
NoteStats computeNoteStats(String title, String body) {
  var checksDone = 0;
  var checksTotal = 0;
  final textParts = <String>[if (title.trim().isNotEmpty) title];

  for (final line in body.split('\n')) {
    final m = _checkLine.firstMatch(line);
    if (m != null) {
      checksTotal++;
      if (m[2]!.toLowerCase() == 'x') checksDone++;
      if (m[3]!.trim().isNotEmpty) textParts.add(m[3]!);
    } else if (line.trim().isNotEmpty) {
      textParts.add(line);
    }
  }

  final words = textParts.isEmpty ? 0 : _wordPattern.allMatches(textParts.join(' ')).length;
  final readMinutes = words == 0 ? 0 : (words / _wordsPerMinute).ceil();

  return (words: words, readMinutes: readMinutes, checksDone: checksDone, checksTotal: checksTotal);
}

/// Formats [stats] as a calm, single-line summary such as
/// `'142 words · 1 min read · 2/4 done'`, or `''` when the note is empty.
String formatNoteStats(NoteStats stats) {
  if (stats.words == 0 && stats.checksTotal == 0) return '';
  final parts = <String>[
    if (stats.words > 0) '${stats.words} ${stats.words == 1 ? 'word' : 'words'}',
    if (stats.readMinutes > 0) '${stats.readMinutes} min read',
    if (stats.checksTotal > 0) '${stats.checksDone} of ${stats.checksTotal} done',
  ];
  return parts.join(' · ');
}

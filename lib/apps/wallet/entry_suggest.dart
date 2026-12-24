import 'package:drift/drift.dart' show Variable;

import '../../core/db/database.dart';
import '../../core/format.dart';
import 'bank_import.dart' show normalizeText;

/// A place or person the wallet already knows, and how it was filed the last time.
class KnownNote {
  const KnownNote({
    required this.note,
    required this.kind,
    required this.category,
    required this.account,
    required this.count,
  });
  final String note;
  final EntryKind kind;
  final String category;
  final String account;
  final int count;
}

/// The notes of the past year, each with the category and account of its latest entry, most used first.
Future<List<KnownNote>> knownNotes(AppDatabase db, {DateTime? now}) async {
  // With one max(), SQLite takes the other columns from that newest row.
  final rows = await db
      .customSelect(
        'SELECT trim(note) AS n, kind, category, account, count(*) AS c, max(date) AS d FROM entries '
        "WHERE trim(note) <> '' AND kind <> 'transfer' AND date >= ? GROUP BY lower(trim(note)) "
        'ORDER BY c DESC, d DESC LIMIT 1000',
        variables: [Variable<DateTime>(addMonths(dateOnly(now ?? DateTime.now()), -12))],
      )
      .get();
  return [
    for (final r in rows)
      if (EntryKind.values.asNameMap()[r.read<String>('kind')] case final kind?)
        KnownNote(
          note: r.read<String>('n'),
          kind: kind,
          category: r.read<String>('category'),
          account: r.read<String>('account'),
          count: r.read<int>('c'),
        ),
  ];
}

/// The ones in [known] with a word that starts like [typed], names that start with it first. Nothing for an
/// empty field or a name that is written out already.
List<KnownNote> suggestNotes(List<KnownNote> known, String typed, {int limit = 3}) {
  final q = normalizeText(typed.trim());
  if (q.isEmpty) return const [];
  final starts = <KnownNote>[], inside = <KnownNote>[];
  for (final k in known) {
    final n = normalizeText(k.note);
    if (n == q) return const [];
    if (n.startsWith(q)) {
      starts.add(k);
    } else if (n.contains(' $q')) {
      inside.add(k);
    }
  }
  return [...starts, ...inside].take(limit).toList();
}

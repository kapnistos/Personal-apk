import 'package:drift/drift.dart';

import '../../core/db/database.dart';
import '../../core/finance/categorize.dart';

/// What [changeCategory] did, so one tap can put it back.
class CategoryChange {
  const CategoryChange._(this._before, this._ruleId, this._ruleBefore);

  /// The entries as they were, the picked one first.
  final List<Entry> _before;
  final int? _ruleId;

  /// The rule as it was, or null when it is new.
  final CategoryRule? _ruleBefore;

  /// How many other entries changed along with the picked one.
  int get others => _before.length - 1;

  Future<void> undo(AppDatabase db) => db.transaction(() async {
    for (final e in _before) {
      // Only what was changed: a note edited in the meantime stays.
      await (db.update(db.entries)..where((x) => x.id.equals(e.id))).write(
        EntriesCompanion(category: Value(e.category), kind: Value(e.kind), categoryLocked: Value(e.categoryLocked)),
      );
    }
    final rule = _ruleBefore, id = _ruleId;
    if (rule != null) {
      await db.update(db.categoryRules).replace(rule);
    } else if (id != null) {
      await (db.delete(db.categoryRules)..where((r) => r.id.equals(id))).go();
    }
  });
}

/// Files [entry] under [category] by hand. With [learnAs] set, a rule is saved for that name and every
/// entry it matches (except ones filed by hand) follows.
Future<CategoryChange> changeCategory(
  AppDatabase db,
  Entry entry, {
  required String category,
  required EntryKind kind,
  String learnAs = '',
}) => db.transaction(() async {
  final entries = {for (final e in await db.select(db.entries).get()) e.id: e};
  final rules = {for (final r in await db.select(db.categoryRules).get()) r.id: r};
  await (db.update(db.entries)..where((e) => e.id.equals(entry.id))).write(
    EntriesCompanion(category: Value(category), kind: Value(kind), categoryLocked: const Value(true)),
  );
  int? ruleId;
  if (learnAs.trim().isNotEmpty) {
    ruleId = (await learnCategoryRule(db, merchant: learnAs, category: category, kind: kind.name)).ruleId;
  }
  final now = await db.select(db.entries).get();
  return CategoryChange._(
    [
      entries[entry.id] ?? entry,
      for (final e in now)
        if (e.id != entry.id)
          if (entries[e.id] case final was? when was.category != e.category || was.kind != e.kind) was,
    ],
    ruleId,
    rules[ruleId],
  );
});

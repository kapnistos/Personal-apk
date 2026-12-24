import 'package:drift/drift.dart';

import '../../apps/wallet/bank_import.dart' show guessKind, guessCategory, normalizeText;
import '../db/database.dart';

/// Decides kind and category for a synced transaction: the person's own rules first
/// (highest priority, then the longest match), then Hub's built-in guesses.
/// An entry whose category was picked by hand (categoryLocked) is never touched.
class Categorizer {
  Categorizer(this.rules);

  final List<CategoryRule> rules;

  /// Each rule with its pattern made comparable once: learning a rule goes over every transaction there is.
  late final _patterns = [
    for (final r in rules)
      if (normalizeText(r.pattern.trim()) case final p when p.isNotEmpty) (r, p),
  ];

  static Future<Categorizer> load(AppDatabase db) async => Categorizer(await db.select(db.categoryRules).get());

  CategoryRule? match({required String description, required String counterparty, String iban = ''}) {
    final d = normalizeText(description);
    final c = normalizeText(counterparty);
    final i = iban.replaceAll(' ', '').toUpperCase();
    CategoryRule? best;
    for (final (r, p) in _patterns) {
      final hit = switch (r.field) {
        'counterparty' => c.contains(p),
        'iban' => i.isNotEmpty && i == r.pattern.trim().replaceAll(' ', '').toUpperCase(),
        _ => d.contains(p) || c.contains(p),
      };
      if (!hit) continue;
      if (best == null ||
          r.priority > best.priority ||
          (r.priority == best.priority && r.pattern.length > best.pattern.length)) {
        best = r;
      }
    }
    return best;
  }

  /// Kind and category for a signed amount (negative = money out).
  (EntryKind, String) classify({
    required String description,
    required String counterparty,
    required int signedCents,
    String iban = '',
  }) {
    final text = '$counterparty $description'.trim();
    final rule = match(description: description, counterparty: counterparty, iban: iban);
    final guessed = guessKind(text, signedCents);
    if (rule != null) {
      final kind = EntryKind.values.where((k) => k.name == rule.kind).firstOrNull ?? guessed;
      return (kind, rule.category);
    }
    return (guessed, guessCategory(text, guessed));
  }
}

/// Summary of learning a categorization rule from a merchant override.
class CategoryRuleLearnResult {
  const CategoryRuleLearnResult({required this.ruleId, required this.updatedCount});

  final int? ruleId;
  final int updatedCount;
}

/// Creates or updates a [CategoryRules] row for [merchant] -> [category], and
/// optionally re-categorizes matching unlocked entries (never overwriting
/// entries where `categoryLocked` is true).
Future<CategoryRuleLearnResult> learnCategoryRule(
  AppDatabase db, {
  required String merchant,
  required String category,
  String? kind,
  String field = 'any',
  int priority = 10,
  bool recategorizeExisting = true,
}) async {
  final pattern = merchant.trim();
  final cleanCategory = category.trim();
  if (pattern.isEmpty || cleanCategory.isEmpty) {
    return const CategoryRuleLearnResult(ruleId: null, updatedCount: 0);
  }

  final normPattern = normalizeText(pattern);
  late int ruleId;
  var updatedCount = 0;

  await db.transaction(() async {
    final existingAll = await (db.select(db.categoryRules)..where((r) => r.field.equals(field))).get();
    final existing = existingAll.where((r) => normalizeText(r.pattern.trim()) == normPattern).firstOrNull;

    if (existing != null) {
      ruleId = existing.id;
      await (db.update(db.categoryRules)..where((r) => r.id.equals(ruleId))).write(
        CategoryRulesCompanion(
          pattern: Value(pattern),
          category: Value(cleanCategory),
          kind: kind == null ? const Value.absent() : Value(kind),
          priority: Value(priority > existing.priority ? priority : existing.priority),
          fromOverride: const Value(true),
        ),
      );
    } else {
      ruleId = await db
          .into(db.categoryRules)
          .insert(
            CategoryRulesCompanion.insert(
              field: Value(field),
              pattern: pattern,
              category: cleanCategory,
              kind: Value(kind),
              priority: Value(priority),
              fromOverride: const Value(true),
            ),
          );
    }

    if (!recategorizeExisting) return;

    final categorizer = await Categorizer.load(db);
    final unlocked = await (db.select(db.entries)..where((e) => e.categoryLocked.equals(false))).get();
    final overrideKind = kind == null ? null : EntryKind.values.where((k) => k.name == kind).firstOrNull;

    for (final e in unlocked) {
      final matched = categorizer.match(description: e.note, counterparty: e.counterparty);
      if (matched == null || matched.id != ruleId) continue;
      final targetKind = overrideKind ?? e.kind;
      if (e.category == cleanCategory && e.kind == targetKind) continue;
      await (db.update(db.entries)..where((x) => x.id.equals(e.id))).write(
        EntriesCompanion(category: Value(cleanCategory), kind: Value(targetKind)),
      );
      updatedCount++;
    }
  });

  return CategoryRuleLearnResult(ruleId: ruleId, updatedCount: updatedCount);
}

import '../../apps/wallet/bank_import.dart' show guessKind, guessCategory;
import '../db/database.dart';

/// Decides kind and category for a synced transaction: the person's own rules first
/// (highest priority, then the longest match), then Hub's built-in guesses.
/// An entry whose category was picked by hand (categoryLocked) is never touched.
class Categorizer {
  Categorizer(this.rules);

  final List<CategoryRule> rules;

  static Future<Categorizer> load(AppDatabase db) async => Categorizer(await db.select(db.categoryRules).get());

  CategoryRule? match({required String description, required String counterparty, String iban = ''}) {
    final d = description.toLowerCase();
    final c = counterparty.toLowerCase();
    final i = iban.replaceAll(' ', '').toUpperCase();
    CategoryRule? best;
    for (final r in rules) {
      final p = r.pattern.trim().toLowerCase();
      if (p.isEmpty) continue;
      final hit = switch (r.field) {
        'counterparty' => c.contains(p),
        'iban' => i.isNotEmpty && i == p.replaceAll(' ', '').toUpperCase(),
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

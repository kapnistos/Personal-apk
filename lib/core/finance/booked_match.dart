import '../db/database.dart';
import '../format.dart';
import 'transfers.dart';

/// Tells whether a payment Ember booked for a recurring payment and one the bank reports are the same one.
/// When in doubt they are not: two lines for one payment can be seen and deleted, a hidden payment can't.

/// How many days a bank can be earlier or later than the planned day (a weekend and a holiday).
const bookedDaysApart = 3;

/// Whether an entry of [kind] moves money the same way as a bank payment of [signedCents]. A transfer does not say
/// which way it went; it counts as going out, unless the bank too says it is [ownTransfer].
bool sameWay(EntryKind kind, int signedCents, {bool ownTransfer = false}) => switch (kind) {
  EntryKind.income => signedCents > 0,
  EntryKind.transfer => signedCents < 0 || ownTransfer,
  _ => signedCents < 0,
};

/// Within a tenth, or half a euro for small ones: prices go up a little, and other currencies move.
bool closeAmount(int planned, int real) {
  final apart = (planned - real).abs();
  return apart <= 50 && apart * 3 <= planned || apart * 10 <= planned;
}

const _generic = {
  'abonnement', 'account', 'family', 'membership', 'monthly', 'payment', 'plan', 'premium', 'student', //
  'subscription', 'yearly',
};

/// Whether every telling word of [name] is in [bankText], what the bank says about the payment.
bool namesMatch(String name, String bankText) {
  final all = normalizeEntryDescription(name).split(' ').where((w) => w.isNotEmpty).toList();
  if (all.isEmpty) return false;
  final telling = all.where((w) => !_generic.contains(w)).toList();
  final text = normalizeEntryDescription(bankText);
  final words = text.split(' ');
  final joined = text.replaceAll(' ', '');
  final looked = telling.isEmpty ? all : telling;
  if (looked.join().length >= 6 && joined.contains(looked.join())) return true;
  return looked.every(
    (w) => words.contains(w) || w.length >= 4 && (words.any((x) => x.startsWith(w)) || joined.contains(w)),
  );
}

/// Whether a payment planned for [day] as [name] is the one the bank has on [bankDay].
bool isBookedPayment({
  required String name,
  required EntryKind kind,
  required int cents,
  required DateTime day,
  required String bankText,
  required int bankCents,
  required DateTime bankDay,
}) =>
    daysBetween(dateOnly(day), dateOnly(bankDay)).abs() <= bookedDaysApart &&
    sameWay(kind, bankCents) &&
    closeAmount(cents, bankCents.abs()) &&
    namesMatch(name, bankText);

import '../db/database.dart';
import '../format.dart';

/// In which money the wallet counts, and how money from outside gets there.
///
/// The rule: every amount Ember adds up, compares or shows as yours (`entries.amount_cents`, `accounts.balance_cents`,
/// budgets, goals, recurring payments, holdings) is in one currency, the one chosen in Settings ([walletCurrency]).
/// Nobody has to convert while drawing or adding up.
///
/// * What comes from outside in another currency (a bank, the broker, a file) is converted once, as it comes in, with the
///   ECB rate of its day. An entry keeps what the bank said beside it: `original_cents` in `currency`. Without
///   `original_cents` nothing was converted, and `amount_cents` is in `currency`.
/// * Synced balances per day, and everything about the broker, stay in the currency of that account. They are brought to
///   the wallet's with the balance they belong to ([snapshotsInWallet], [brokerFactor]).
/// * Someone who chooses another currency keeps the numbers they typed, with the new sign; currency_change.dart converts
///   what came from outside, from what the bank said, so going back gives exactly what was there.
/// * No rate means no amount: it waits, or is left out and the page says so. It is never shown as if it were converted.
///
/// For a wallet in euro all of this is what Ember always did: nothing is written, not even which currency it is.
Future<String> walletCurrency(AppDatabase db) async =>
    (await (db.select(db.settings)..where((s) => s.key.equals('currency'))).getSingleOrNull())?.value ?? 'EUR';

/// What the amounts from outside were last converted into. Empty for a wallet that was always in euro. Syncs along with
/// the amounts it is about.
const walletConvertedKey = 'wallet.convertedTo';

/// How many cents of the wallet one cent of the broker's own currency is, by the balance of its account. Null when that
/// can't be told. 1 when they are the same, which needs no balance.
double? brokerFactor(Iterable<Account> accounts, PortfolioSnapshot? latest, String wallet) {
  if (latest == null || latest.currency == wallet) return 1;
  final total = latest.cashCents + latest.investedValueCents;
  final a = accounts.where((a) => a.provider == latest.provider && a.balanceAt != null).firstOrNull;
  if (a == null || total == 0 || a.balanceCents == 0) return null;
  return a.balanceCents / total;
}

/// [cents] without the part [currency] has no coins for: a yen has no cents.
int wholeCoins(int cents, String currency) {
  final step = coinStep(currency);
  return step == 1 ? cents : (cents / step).round() * step;
}

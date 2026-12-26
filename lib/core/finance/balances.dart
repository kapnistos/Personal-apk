import '../db/database.dart';
import '../format.dart';
import 'fx.dart' show dayKey;
import 'wallet_currency.dart' show wholeCoins;

/// Balance history per account and net worth over time, worked out from what the database holds:
/// synced end-of-day balances where there are some, otherwise the current balance walked back
/// through the account's entries. Pure functions, no database, so the pages can compute once per
/// data change and tests can check the sums.

/// One way money moved on an account: [delta] is signed (money in is positive).
typedef BalanceMove = ({DateTime date, int delta});

/// The signed effect of [e] on its account. Transfers have no direction stored, so they count as 0,
/// the same as everywhere else in the wallet.
int entryDelta(Entry e) => switch (e.kind) {
  EntryKind.income => e.amountCents,
  EntryKind.transfer => 0,
  _ => -e.amountCents,
};

/// Every calendar day from [from] to [to], both included.
List<DateTime> daysFrom(DateTime from, DateTime to) {
  final out = <DateTime>[];
  final n = daysBetween(from, to);
  for (var i = 0; i <= n; i++) {
    out.add(DateTime(from.year, from.month, from.day + i));
  }
  return out;
}

/// End-of-day balances from [from] to [to] (inclusive), walking back from [balanceNow] as it stood at
/// [now]. A snapshot on a day (keyed yyyy-mm-dd) replaces the walked value and the walk carries on
/// from it, so a synced balance always wins over a sum of entries. Days before [knownFrom] are null:
/// nothing is known about them.
List<int?> dailyBalances({
  required DateTime from,
  required DateTime to,
  required int balanceNow,
  required DateTime now,
  Iterable<BalanceMove> moves = const [],
  Map<String, int> snapshots = const {},
  DateTime? knownFrom,
}) {
  final first = dateOnly(from);
  final last = dateOnly(to);
  if (last.isBefore(first)) return const [];
  final endOfLast = DateTime(last.year, last.month, last.day + 1);
  final perDay = <String, int>{};
  var running = balanceNow;
  for (final m in moves) {
    if (m.date.isAfter(now)) continue; // planned, not happened yet
    if (!m.date.isBefore(endOfLast)) {
      running -= m.delta;
    } else {
      final k = dayKey(m.date);
      perDay[k] = (perDay[k] ?? 0) + m.delta;
    }
  }
  final days = daysFrom(first, last);
  final out = List<int?>.filled(days.length, null);
  final start = knownFrom == null ? null : dateOnly(knownFrom);
  final today = dateOnly(now);
  for (var i = days.length - 1; i >= 0; i--) {
    final d = days[i];
    final k = dayKey(d);
    // Today's balance is the one passed in; a sync earlier today may already be out of date.
    final snap = d == today ? null : snapshots[k];
    if (snap != null) running = snap;
    if (start != null && d.isBefore(start)) break;
    out[i] = running;
    running -= perDay[k] ?? 0;
  }
  return out;
}

/// Known values carried forward over the days with none (a broker synced on some days only).
/// Days before the first value are null.
List<int?> carryForward(DateTime from, DateTime to, Map<String, int> values) {
  final days = daysFrom(dateOnly(from), dateOnly(to));
  final out = List<int?>.filled(days.length, null);
  // The last value before [from] still holds on [from].
  int? running;
  String? best;
  final firstKey = dayKey(days.isEmpty ? from : days.first);
  for (final e in values.entries) {
    if (e.key.compareTo(firstKey) < 0 && (best == null || e.key.compareTo(best) > 0)) {
      best = e.key;
      running = e.value;
    }
  }
  for (var i = 0; i < days.length; i++) {
    final v = values[dayKey(days[i])];
    if (v != null) running = v;
    out[i] = running;
  }
  return out;
}

/// Synced balances of [account] by day, in [wallet], the wallet's currency (see wallet_currency.dart). Snapshots are
/// stored in the account's own currency while its balance is in the wallet's; foreign ones are scaled by today's ratio,
/// and left out while there is no balance to tell it by.
Map<String, int> snapshotsInWallet(Account account, Iterable<BalanceSnapshot> all, String wallet) {
  final mine = [
    for (final s in all)
      if (s.account.trim().toLowerCase() == account.name.trim().toLowerCase()) s,
  ]..sort((a, b) => a.day.compareTo(b.day));
  if (mine.isEmpty) return const {};
  final foreign = mine.any((s) => s.currency != wallet);
  final latest = mine.last;
  final ratio = foreign && latest.cents != 0 && account.balanceAt != null && latest.currency != wallet
      ? account.balanceCents / latest.cents
      : null;
  return {
    for (final s in mine)
      if (s.currency == wallet)
        s.day: s.cents
      else if (ratio != null)
        s.day: wholeCoins((s.cents * ratio).round(), wallet)
      else if (wallet == 'EUR')
        s.day: s.cents,
  };
}

/// The earliest day anything is known about an account.
DateTime? firstKnownDay(Account account, Iterable<BalanceMove> moves, Map<String, int> snapshots) {
  DateTime? first = account.balanceAt == null ? null : dateOnly(account.balanceAt!);
  for (final m in moves) {
    if (first == null || m.date.isBefore(first)) first = dateOnly(m.date);
  }
  for (final k in snapshots.keys) {
    final d = DateTime.tryParse(k);
    if (d != null && (first == null || d.isBefore(first))) first = d;
  }
  return first;
}

/// The balance now: the last set or synced balance plus every entry booked after it.
int currentBalance(Account account, Iterable<BalanceMove> moves, DateTime now) {
  var b = account.balanceCents;
  final at = account.balanceAt;
  if (at == null) return b;
  for (final m in moves) {
    if (m.date.isAfter(at) && !m.date.isAfter(now)) b += m.delta;
  }
  return b;
}

bool isInvestmentAccount(Account a) => a.kind == 'broker';

bool _sameAccount(String entryAccount, Account a) => entryAccount.trim().toLowerCase() == a.name.trim().toLowerCase();

/// One account's balance from [from] to today.
class AccountHistory {
  AccountHistory._(this.account, this.from, this.values, this.balance, this.knownFrom, this.hasBalance);

  factory AccountHistory.of(
    Account account, {
    required Iterable<Entry> entries,
    Iterable<BalanceSnapshot> snapshots = const [],
    required DateTime from,
    required DateTime now,
    required String currency,
  }) {
    final moves = [
      for (final e in entries)
        if (_sameAccount(e.account, account)) (date: e.date, delta: entryDelta(e)),
    ];
    final snaps = snapshotsInWallet(account, snapshots, currency);
    final balance = currentBalance(account, moves, now);
    final known = firstKnownDay(account, moves, snaps);
    final values = dailyBalances(
      from: from,
      to: now,
      balanceNow: balance,
      now: now,
      moves: moves,
      snapshots: snaps,
      knownFrom: known,
    );
    return AccountHistory._(
      account,
      dateOnly(from),
      values,
      balance,
      known,
      account.balanceAt != null || snaps.isNotEmpty,
    );
  }

  final Account account;
  final DateTime from;

  /// One value per day from [from] to today; null before anything is known.
  final List<int?> values;
  final int balance;
  final DateTime? knownFrom;

  /// False when no balance was ever set or synced: the walk then has nothing to start from.
  final bool hasBalance;
}

/// Net worth per day, split into cash (bank accounts, cards and money set aside) and investments
/// (broker accounts and holdings kept by hand).
class NetWorthSeries {
  const NetWorthSeries({required this.from, required this.cash, required this.investments});
  final DateTime from;
  final List<int> cash;
  final List<int> investments;

  int get length => cash.length;
  bool get isEmpty => cash.isEmpty;
  int total(int i) => cash[i] + investments[i];
  int get latest => isEmpty ? 0 : total(length - 1);
  DateTime dayAt(int i) => DateTime(from.year, from.month, from.day + i);

  /// The total at the end of [day], or null when the series does not reach back that far.
  int? at(DateTime day) {
    final i = daysBetween(from, day);
    if (i < 0 || i >= length) return null;
    return total(i);
  }

  /// The last [days] days (or all of it when [days] is null).
  NetWorthSeries tail(int? days) {
    if (days == null || days >= length) return this;
    final start = length - days;
    return NetWorthSeries(from: dayAt(start), cash: cash.sublist(start), investments: investments.sublist(start));
  }
}

/// Net worth from [from] to [now]. Savings moves count on the day they were made (money set aside
/// for something already bought is left out, as on the Savings tab). Hand-kept holdings have no
/// price history, so their value today is counted on every day.
NetWorthSeries netWorthSeries({
  required List<Account> accounts,
  required List<Entry> entries,
  List<BalanceSnapshot> snapshots = const [],
  List<SavingsMove> moves = const [],
  Set<int> boughtGoals = const {},
  List<Holding> holdings = const [],
  required DateTime from,
  required DateTime now,
  required String currency,
}) {
  final days = daysBetween(from, now) + 1;
  if (days <= 0) return NetWorthSeries(from: dateOnly(from), cash: const [], investments: const []);
  final cash = List<int>.filled(days, 0);
  final inv = List<int>.filled(days, 0);
  final byAccount = <String, List<Entry>>{};
  for (final e in entries) {
    (byAccount[e.account.trim().toLowerCase()] ??= []).add(e);
  }
  for (final a in accounts) {
    final h = AccountHistory.of(
      a,
      entries: byAccount[a.name.trim().toLowerCase()] ?? const [],
      snapshots: snapshots,
      from: from,
      now: now,
      currency: currency,
    );
    if (!h.hasBalance) continue;
    final target = isInvestmentAccount(a) ? inv : cash;
    for (var i = 0; i < days && i < h.values.length; i++) {
      target[i] += h.values[i] ?? 0;
    }
  }
  final saved = dailyBalances(
    from: from,
    to: now,
    balanceNow: moves.where((m) => !boughtGoals.contains(m.goalId)).fold(0, (t, m) => t + m.amountCents),
    now: now,
    moves: [
      for (final m in moves)
        if (!boughtGoals.contains(m.goalId)) (date: m.date, delta: m.amountCents),
    ],
  );
  for (var i = 0; i < days; i++) {
    cash[i] += saved[i] ?? 0;
  }
  final held = holdings.fold<int>(0, (t, h) => t + (h.units * h.price * 100).round());
  if (held != 0) {
    for (var i = 0; i < days; i++) {
      inv[i] += held;
    }
  }
  return NetWorthSeries(from: dateOnly(from), cash: cash, investments: inv);
}

/// The earliest day any account, savings move or snapshot knows about, no further back than [cap].
DateTime historyStart({
  required List<Account> accounts,
  required List<Entry> entries,
  List<BalanceSnapshot> snapshots = const [],
  List<SavingsMove> moves = const [],
  required DateTime now,
  DateTime? cap,
}) {
  var first = dateOnly(now);
  void see(DateTime d) {
    if (d.isBefore(first)) first = dateOnly(d);
  }

  for (final e in entries) {
    if (!e.date.isAfter(now)) see(e.date);
  }
  for (final a in accounts) {
    if (a.balanceAt != null) see(a.balanceAt!);
  }
  for (final s in snapshots) {
    final d = DateTime.tryParse(s.day);
    if (d != null) see(d);
  }
  for (final m in moves) {
    if (!m.date.isAfter(now)) see(m.date);
  }
  if (cap != null && first.isBefore(cap)) return dateOnly(cap);
  return first;
}

/// Money in, money out and the net on [entries] from [from] up to [now].
({int moneyIn, int moneyOut, int net}) inOutSince(Iterable<Entry> entries, DateTime from, DateTime now) {
  var i = 0;
  var o = 0;
  for (final e in entries) {
    if (e.date.isBefore(from) || e.date.isAfter(now)) continue;
    final d = entryDelta(e);
    if (d > 0) i += d;
    if (d < 0) o -= d;
  }
  return (moneyIn: i, moneyOut: o, net: i - o);
}

import 'dart:convert';
import 'dart:math' as math;

import '../db/database.dart';
import '../format.dart';
import 'returns.dart' show snapshotTimeWeightedReturn;
import 'own_transfers.dart';
import 'transfers.dart' show normalizeEntryDescription;
import 'your_share.dart';

/// Raw AppSettings key storing per-category monthly budgets as a JSON map of `{category: cents}`.
const categoryBudgetsKey = 'wallet.categoryBudgets';

/// Threshold alert state for a category budget.
enum BudgetAlert { none, warn80, over100 }

/// Returns [BudgetAlert.over100] when spent >= limit, [BudgetAlert.warn80] when >= 80%,
/// or [BudgetAlert.none] otherwise (including when limit <= 0).
BudgetAlert budgetAlertLevel(int spentCents, int limitCents) {
  if (limitCents <= 0) return BudgetAlert.none;
  if (spentCents >= limitCents) return BudgetAlert.over100;
  if (spentCents * 100 >= limitCents * 80) return BudgetAlert.warn80;
  return BudgetAlert.none;
}

/// Parses [raw] JSON into `{category: monthlyCents}`. Invalid entries are ignored.
Map<String, int> parseCategoryBudgets(String? raw) {
  if (raw == null || raw.trim().isEmpty) return {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return {};
    final out = <String, int>{};
    for (final entry in decoded.entries) {
      final key = '${entry.key}'.trim();
      final val = entry.value;
      final cents = val is int ? val : (val is num ? val.round() : int.tryParse('$val'));
      if (key.isNotEmpty && cents != null && cents > 0) {
        out[key] = cents;
      }
    }
    return out;
  } catch (_) {
    return {};
  }
}

/// Serializes positive category budgets into a deterministic JSON string for [AppSettings].
String encodeCategoryBudgets(Map<String, int> budgets) {
  final keys = budgets.keys.where((k) => k.trim().isNotEmpty && (budgets[k] ?? 0) > 0).toList()..sort();
  final clean = <String, int>{for (final k in keys) k.trim(): budgets[k]!};
  return jsonEncode(clean);
}

/// Merges the `budgets` table with `wallet.categoryBudgets` from `AppSettings` (settings win on conflict).
Map<String, int> mergeCategoryBudgets(Map<String, int> fromSettings, List<Budget> fromTable) {
  final merged = <String, int>{
    for (final b in fromTable)
      if (b.monthlyCents > 0) b.category: b.monthlyCents,
  };
  for (final e in fromSettings.entries) {
    if (e.value > 0) merged[e.key] = e.value;
  }
  return merged;
}

enum RecurringCadence { weekly, monthly, yearly }

extension RecurringCadenceX on RecurringCadence {
  String get label => switch (this) {
    RecurringCadence.weekly => 'Weekly',
    RecurringCadence.monthly => 'Monthly',
    RecurringCadence.yearly => 'Yearly',
  };
}

/// A merchant pattern detected as recurring from historical transactions.
class DetectedRecurring {
  const DetectedRecurring({
    required this.merchant,
    required this.category,
    required this.kind,
    required this.averageCents,
    required this.cadence,
    required this.periodMonths,
    required this.occurrences,
    required this.lastDate,
    required this.nextExpectedDate,
    required this.account,
  });

  final String merchant;
  final String category;
  final EntryKind kind;
  final int averageCents;
  final RecurringCadence cadence;
  final int periodMonths;
  final int occurrences;
  final DateTime lastDate;
  final DateTime nextExpectedDate;
  final String account;
}

/// The mean amount and the rhythm of [sorted] payments (oldest first), or null when they do not form a pattern.
(int, RecurringCadence)? _patternOf(List<Entry> sorted) {
  final totalCents = sorted.fold<int>(0, (sum, e) => sum + e.amountCents);
  final avgCents = (totalCents / sorted.length).round();
  if (avgCents <= 0) return null;
  if (sorted.any((e) => (e.amountCents - avgCents).abs() > avgCents * 0.10)) return null;

  final intervals = <int>[];
  for (var i = 1; i < sorted.length; i++) {
    final diff = daysBetween(sorted[i - 1].date, sorted[i].date);
    if (diff > 0) intervals.add(diff);
  }
  if (intervals.isEmpty) return null;

  final avgInterval = intervals.reduce((a, b) => a + b) / intervals.length;
  if (avgInterval >= 5 && avgInterval <= 9 && intervals.every((d) => d >= 4 && d <= 10)) {
    return (avgCents, RecurringCadence.weekly);
  }
  if (avgInterval >= 24 && avgInterval <= 36 && intervals.every((d) => d >= 20 && d <= 40)) {
    return (avgCents, RecurringCadence.monthly);
  }
  if (avgInterval >= 345 && avgInterval <= 385 && intervals.every((d) => d >= 330 && d <= 395)) {
    return (avgCents, RecurringCadence.yearly);
  }
  return null;
}

/// The latest payments of [sorted] that are about a month apart and within a tenth of the last amount.
List<Entry> _latestRun(List<Entry> sorted) {
  final cents = sorted.last.amountCents;
  var from = sorted.length - 1;
  while (from > 0) {
    final e = sorted[from - 1];
    final gap = daysBetween(e.date, sorted[from].date);
    if (gap < 20 || gap > 40 || (e.amountCents - cents).abs() * 10 > cents) break;
    from--;
  }
  return sorted.sublist(from);
}

/// Detects merchants recurring at ~weekly, ~monthly, or ~yearly intervals
/// (>= 2 occurrences on distinct dates with amounts within 10% of the group mean).
///
/// A bill whose price went up, or that skipped a month long ago, does not fit as a whole. Then its latest payments
/// count when at least three in a row fit.
List<DetectedRecurring> detectRecurringPayments(List<Entry> entries) {
  final groups = <String, List<Entry>>{};
  final displayNames = <String, String>{};

  for (final e in entries) {
    if (e.kind == EntryKind.transfer || e.amountCents <= 0) continue;
    final rawMerchant = e.counterparty.trim().isNotEmpty ? e.counterparty.trim() : e.note.trim();
    if (rawMerchant.isEmpty) continue;
    final norm = normalizeEntryDescription(rawMerchant);
    if (norm.isEmpty) continue;
    final dir = e.kind == EntryKind.income ? 'in' : 'out';
    final key = '$dir:$norm';
    displayNames.putIfAbsent(key, () => rawMerchant);
    (groups[key] ??= []).add(e);
  }

  final out = <DetectedRecurring>[];
  for (final MapEntry(key: key, value: group) in groups.entries) {
    if (group.length < 2) continue;
    var sorted = List<Entry>.from(group)..sort((a, b) => a.date.compareTo(b.date));

    var pattern = _patternOf(sorted);
    if (pattern == null) {
      sorted = _latestRun(sorted);
      if (sorted.length < 3) continue;
      pattern = _patternOf(sorted);
    }
    if (pattern == null) continue;
    final (avgCents, cadence) = pattern;

    final last = sorted.last;
    final nextExpected = switch (cadence) {
      RecurringCadence.weekly => addDays(last.date, 7),
      RecurringCadence.monthly => addMonths(last.date, 1),
      RecurringCadence.yearly => addMonths(last.date, 12),
    };
    final periodMonths = switch (cadence) {
      RecurringCadence.weekly => 0,
      RecurringCadence.monthly => 1,
      RecurringCadence.yearly => 12,
    };

    out.add(
      DetectedRecurring(
        merchant: displayNames[key]!,
        category: last.category,
        kind: last.kind,
        averageCents: avgCents,
        cadence: cadence,
        periodMonths: periodMonths,
        occurrences: sorted.length,
        lastDate: last.date,
        nextExpectedDate: nextExpected,
        account: last.account,
      ),
    );
  }

  out.sort((a, b) {
    final c = b.averageCents.compareTo(a.averageCents);
    return c != 0 ? c : a.merchant.toLowerCase().compareTo(b.merchant.toLowerCase());
  });
  return out;
}

/// One projected month in [buildCashFlowForecast].
class CashFlowForecastMonth {
  const CashFlowForecastMonth({
    required this.month,
    required this.projectedIncomeCents,
    required this.recurringBillsCents,
    required this.discretionarySpendCents,
    required this.projectedEndingBalanceCents,
  });

  final DateTime month;
  final int projectedIncomeCents;
  final int recurringBillsCents;
  final int discretionarySpendCents;
  final int projectedEndingBalanceCents;

  int get netCashFlowCents => projectedIncomeCents - recurringBillsCents - discretionarySpendCents;
}

/// Tells whether an entry, which came from the bank rather than from the recurring item, is a payment of one of the
/// active outgoing [subs]: the same name and, unless it is filed as a subscription, an amount within a tenth.
bool Function(Entry e) paymentMatcher(List<Subscription> subs) {
  final names = [
    for (final s in subs)
      if (s.active && s.kind != EntryKind.income && s.kind != EntryKind.transfer)
        if (normalizeEntryDescription(s.name) case final n when n.length >= 3) (' $n ', s.amountCents),
  ];
  return (e) {
    if (names.isEmpty) return false;
    final text = ' ${normalizeEntryDescription('${e.counterparty} ${e.note}')} ';
    return names.any(
      (n) => (e.kind == EntryKind.subscription || (e.amountCents - n.$2).abs() * 10 <= n.$2) && text.contains(n.$1),
    );
  };
}

/// Projects 1–[months] ahead using active [recurring] items for scheduled income/bills
/// and up to 3 recent full months of [entries] (excluding own-account transfers) for the usual other
/// spending (and fallback income when no recurring income is configured). The running month is only
/// averaged when there is no full one yet: half a month would make every forecast too low.
///
/// [currentBalanceCents] is what is there now. What is still to come this month (bills, income and
/// the usual spending for the days left) is taken off it before the first forecast month starts.
List<CashFlowForecastMonth> buildCashFlowForecast(
  List<Entry> entries,
  List<Subscription> recurring, {
  int months = 3,
  int currentBalanceCents = 0,
  DateTime? now,
}) {
  final count = months.clamp(1, 12);
  final ref = now ?? DateTime.now();
  final firstForecastMonth = DateTime(ref.year, ref.month + 1);

  final transferIds = ownTransferIds(entries);
  final histByMonth = <DateTime, List<Entry>>{};
  for (final e in entries) {
    if (e.kind == EntryKind.transfer || transferIds.contains(e.id)) continue;
    final m = DateTime(e.date.year, e.date.month);
    if (!m.isBefore(firstForecastMonth) || e.date.isAfter(ref)) continue;
    (histByMonth[m] ??= []).add(e);
  }

  final recentMonths = histByMonth.keys.toList()..sort((a, b) => b.compareTo(a));
  final thisMonth = DateTime(ref.year, ref.month);
  final full = recentMonths.where((m) => m.isBefore(thisMonth)).take(3).toList();
  final windowMonths = full.isEmpty ? recentMonths : full;
  final activeRecurring = recurring.where((s) => s.active).toList();
  final paysKept = paymentMatcher(activeRecurring);
  var histIncomeTotal = 0;
  var histDiscretionaryTotal = 0;
  for (final m in windowMonths) {
    for (final e in histByMonth[m]!) {
      if (e.kind == EntryKind.income) {
        histIncomeTotal += countedCents(e);
      } else if (e.subscriptionId == null && !paysKept(e)) {
        // A subscription nobody keeps as a recurring item is still money that goes out every month.
        histDiscretionaryTotal += countedCents(e);
      }
    }
  }
  final monthDivisor = windowMonths.isEmpty ? 1 : windowMonths.length;
  final avgHistIncome = (histIncomeTotal / monthDivisor).round();
  final avgDiscretionary = (histDiscretionaryTotal / monthDivisor).round();

  final hasRecurringIncome = activeRecurring.any((s) => s.kind == EntryKind.income);

  /// Recurring income and bills due from [mStart] up to [mEnd].
  (int, int) due(DateTime mStart, DateTime mEnd) {
    var recurringIncome = 0;
    var recurringBills = 0;

    for (final s in activeRecurring) {
      if (s.kind == EntryKind.transfer) continue;
      final period = s.periodMonths < 1 ? 1 : s.periodMonths;
      final next = dateOnly(s.nextDate);
      // From the date itself each time, so the 31st does not become the 28th for good after February.
      for (var step = 0; step < 600; step++) {
        final d = addMonths(next, period * step);
        if (!d.isBefore(mEnd)) break;
        if (d.isBefore(mStart)) continue;
        if (s.kind == EntryKind.income) {
          recurringIncome += s.amountCents;
        } else {
          recurringBills += s.amountCents;
        }
      }
    }
    return (recurringIncome, recurringBills);
  }

  final today = dateOnly(ref);
  final (restIncome, restBills) = due(today, firstForecastMonth);
  final daysInMonth = daysBetween(thisMonth, firstForecastMonth);
  final restUsual = avgDiscretionary * (daysInMonth - ref.day) ~/ daysInMonth;
  var restExtra = 0;
  if (!hasRecurringIncome && full.isNotEmpty) {
    final got = (histByMonth[thisMonth] ?? const <Entry>[])
        .where((e) => e.kind == EntryKind.income)
        .fold<int>(0, (t, e) => t + countedCents(e));
    restExtra = math.max(0, avgHistIncome - got);
  }
  var runningBalance = currentBalanceCents + restIncome + restExtra - restBills - restUsual;
  final out = <CashFlowForecastMonth>[];

  for (var i = 0; i < count; i++) {
    final mStart = DateTime(firstForecastMonth.year, firstForecastMonth.month + i);
    final (recurringIncome, recurringBills) = due(mStart, DateTime(mStart.year, mStart.month + 1));

    final projectedIncome = hasRecurringIncome ? recurringIncome : avgHistIncome;
    runningBalance += projectedIncome - recurringBills - avgDiscretionary;
    out.add(
      CashFlowForecastMonth(
        month: mStart,
        projectedIncomeCents: projectedIncome,
        recurringBillsCents: recurringBills,
        discretionarySpendCents: avgDiscretionary,
        projectedEndingBalanceCents: runningBalance,
      ),
    );
  }

  return out;
}

/// Time-weighted return over the synced days, net of deposits and withdrawals. Kept for the MCP
/// server and older callers; the one implementation lives in returns.dart.
///
/// Returns `null` when fewer than 2 snapshots exist or no valid sub-period can be formed.
double? computeTimeWeightedReturn(List<PortfolioSnapshot> snapshots, List<InvestActivityData> activities) =>
    snapshotTimeWeightedReturn(snapshots, activities);

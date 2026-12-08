import 'dart:convert';

import '../db/database.dart';
import '../format.dart';
import 'fx.dart' show dayKey;
import 'transfers.dart';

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

/// Detects merchants recurring at ~weekly, ~monthly, or ~yearly intervals
/// (>= 2 occurrences on distinct dates with amounts within 10% of the group mean).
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
    final sorted = List<Entry>.from(group)..sort((a, b) => a.date.compareTo(b.date));

    final totalCents = sorted.fold<int>(0, (sum, e) => sum + e.amountCents);
    final avgCents = (totalCents / sorted.length).round();
    if (avgCents <= 0) continue;
    final withinTolerance = sorted.every((e) => (e.amountCents - avgCents).abs() <= avgCents * 0.10);
    if (!withinTolerance) continue;

    final intervals = <int>[];
    for (var i = 1; i < sorted.length; i++) {
      final diff = daysBetween(dateOnly(sorted[i - 1].date), dateOnly(sorted[i].date));
      if (diff > 0) intervals.add(diff);
    }
    if (intervals.isEmpty) continue;

    final avgInterval = intervals.reduce((a, b) => a + b) / intervals.length;
    RecurringCadence? cadence;
    if (avgInterval >= 5 && avgInterval <= 9 && intervals.every((d) => d >= 4 && d <= 10)) {
      cadence = RecurringCadence.weekly;
    } else if (avgInterval >= 24 && avgInterval <= 36 && intervals.every((d) => d >= 20 && d <= 40)) {
      cadence = RecurringCadence.monthly;
    } else if (avgInterval >= 345 && avgInterval <= 385 && intervals.every((d) => d >= 330 && d <= 395)) {
      cadence = RecurringCadence.yearly;
    }
    if (cadence == null) continue;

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

/// Projects 1–[months] ahead using active [recurring] items for scheduled income/bills
/// and up to 3 recent historical months of [entries] (excluding own-account transfers)
/// for discretionary spend (and fallback income when no recurring income is configured).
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

  final transferIds = detectTransfers(entries).matchedIds;
  final histByMonth = <DateTime, List<Entry>>{};
  for (final e in entries) {
    if (e.kind == EntryKind.transfer || transferIds.contains(e.id)) continue;
    final m = DateTime(e.date.year, e.date.month);
    if (!m.isBefore(firstForecastMonth)) continue;
    (histByMonth[m] ??= []).add(e);
  }

  final recentMonths = histByMonth.keys.toList()..sort((a, b) => b.compareTo(a));
  final windowMonths = recentMonths.take(3).toList();
  var histIncomeTotal = 0;
  var histDiscretionaryTotal = 0;
  for (final m in windowMonths) {
    for (final e in histByMonth[m]!) {
      if (e.kind == EntryKind.income) {
        histIncomeTotal += e.amountCents;
      } else if ((e.kind == EntryKind.expense || e.kind == EntryKind.tax) && e.subscriptionId == null) {
        histDiscretionaryTotal += e.amountCents;
      }
    }
  }
  final monthDivisor = windowMonths.isEmpty ? 1 : windowMonths.length;
  final avgHistIncome = (histIncomeTotal / monthDivisor).round();
  final avgDiscretionary = (histDiscretionaryTotal / monthDivisor).round();

  final activeRecurring = recurring.where((s) => s.active).toList();
  final hasRecurringIncome = activeRecurring.any((s) => s.kind == EntryKind.income);

  var runningBalance = currentBalanceCents;
  final out = <CashFlowForecastMonth>[];

  for (var i = 0; i < count; i++) {
    final mStart = DateTime(firstForecastMonth.year, firstForecastMonth.month + i);
    final mEnd = DateTime(mStart.year, mStart.month + 1);
    var recurringIncome = 0;
    var recurringBills = 0;

    for (final s in activeRecurring) {
      if (s.kind == EntryKind.transfer) continue;
      final period = s.periodMonths < 1 ? 1 : s.periodMonths;
      var d = dateOnly(s.nextDate);
      for (var step = 0; step < 600 && d.isBefore(mStart); step++) {
        d = addMonths(d, period);
      }
      for (var step = 0; step < 32 && d.isBefore(mEnd); step++) {
        if (!d.isBefore(mStart)) {
          if (s.kind == EntryKind.income) {
            recurringIncome += s.amountCents;
          } else {
            recurringBills += s.amountCents;
          }
        }
        d = addMonths(d, period);
      }
    }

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

/// Computes sub-period Time-Weighted Return (TWR) from [PortfolioSnapshot] history
/// and external cash flows (`deposit` / `withdrawal`) in [InvestActivityData].
///
/// Returns `null` when fewer than 2 snapshots exist or no valid sub-period can be formed.
double? computeTimeWeightedReturn(List<PortfolioSnapshot> snapshots, List<InvestActivityData> activities) {
  if (snapshots.length < 2) return null;

  final byDay = <String, PortfolioSnapshot>{};
  for (final s in snapshots) {
    byDay[s.day] = s;
  }
  if (byDay.length < 2) return null;

  final orderedDays = byDay.keys.toList()..sort();
  final flowsByDay = <String, int>{};
  for (final a in activities) {
    if (a.kind != 'deposit' && a.kind != 'withdrawal') continue;
    final d = dayKey(a.date);
    flowsByDay[d] = (flowsByDay[d] ?? 0) + a.amountCents;
  }

  var cumulative = 1.0;
  var periods = 0;
  for (var i = 1; i < orderedDays.length; i++) {
    final prev = byDay[orderedDays[i - 1]]!;
    final curr = byDay[orderedDays[i]]!;
    final prevValue = prev.cashCents + prev.investedValueCents;
    final currValue = curr.cashCents + curr.investedValueCents;
    if (prevValue <= 0) continue;

    var periodCashFlow = 0;
    for (final entry in flowsByDay.entries) {
      if (entry.key.compareTo(prev.day) > 0 && entry.key.compareTo(curr.day) <= 0) {
        periodCashFlow += entry.value;
      }
    }

    final factor = (currValue - periodCashFlow) / prevValue;
    if (factor <= 0) continue;
    cumulative *= factor;
    periods++;
  }

  if (periods == 0) return null;
  return cumulative - 1.0;
}

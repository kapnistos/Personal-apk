import 'dart:math' as math;

import '../db/database.dart';
import '../format.dart';
import 'balances.dart' show NetWorthSeries;
import 'forecast.dart' show detectRecurringPayments;
import 'returns.dart' show dayOf, dividendIncome, externalFlowKinds;
import 'spending_insights.dart' show isSpending, merchantKey, merchantName;
import 'transfers.dart' show normalizeEntryDescription;
import 'your_share.dart';

/// A month in one page, like a bank's monthly statement summary: what came in and went out,
/// how that compares with last month and the months before, where the money went, budgets,
/// net worth and investments over the month, and a few plain highlights.
///
/// Pure: the page loads the rows once and hands them in, tests build them by hand.

DateTime _monthOf(DateTime d) => DateTime(d.year, d.month);
int _monthIndex(DateTime d) => d.year * 12 + d.month - 1;
int _daysIn(DateTime month) => DateTime(month.year, month.month + 1, 0).day;

/// The month a report opens on: last month during the first week, when it has only just closed,
/// otherwise the running one.
DateTime defaultReportMonth(DateTime now) =>
    now.day <= 7 ? DateTime(now.year, now.month - 1) : DateTime(now.year, now.month);

/// Money in and out over one month.
class MonthFlow {
  const MonthFlow({required this.month, required this.moneyIn, required this.moneyOut});
  final DateTime month;
  final int moneyIn;
  final int moneyOut;
  int get net => moneyIn - moneyOut;
}

/// One category's spending this month against last month and the usual month.
class CategoryChange {
  const CategoryChange({
    required this.category,
    required this.cents,
    required this.count,
    required this.previousCents,
    required this.averageCents,
  });
  final String category;
  final int cents;
  final int count;
  final int previousCents;

  /// Average over the months before that the data covers (up to three); null without any.
  final int? averageCents;

  int get change => cents - previousCents;
}

/// A merchant's total for the month.
class MerchantTotal {
  const MerchantTotal({required this.key, required this.name, required this.cents, required this.count});
  final String key;
  final String name;
  final int cents;
  final int count;
}

/// A monthly budget and what was spent against it.
class BudgetResult {
  const BudgetResult({required this.category, required this.budgetCents, required this.spentCents});
  final String category;
  final int budgetCents;
  final int spentCents;
  bool get kept => spentCents <= budgetCents;
  int get left => budgetCents - spentCents;
}

class MonthlyReport {
  MonthlyReport._({
    required this.month,
    required this.complete,
    required this.daysCounted,
    required this.current,
    required this.previous,
    required this.average,
    required this.history,
    required this.categories,
    required this.merchants,
    required this.biggest,
    required this.transactions,
    required this.purchases,
    required this.noSpendDays,
    required this.recurringCents,
    required this.recurringCount,
    required this.budgets,
    required this.netWorthStart,
    required this.netWorthEnd,
    required this.investStart,
    required this.investEnd,
    required this.investContributions,
    required this.dividendsCents,
    required this.dividendCount,
    required this.currency,
  });

  /// How many months the in-and-out chart covers, ending with the report's month.
  static const historyMonths = 6;

  /// Builds the report for [month].
  ///
  /// [entries] should reach back at least [historyMonths] months; older ones only help find
  /// recurring payments. [excludeIds] are detected transfer pairs. [netWorth] is a series that
  /// covers the month (from the day before it starts), [activity] the broker's activity.
  factory MonthlyReport.compute({
    required List<Entry> entries,
    required DateTime month,
    required DateTime now,
    Set<int> excludeIds = const {},
    List<Budget> budgets = const [],
    NetWorthSeries? netWorth,
    List<InvestActivityData> activity = const [],
    String currency = 'EUR',
  }) {
    final m = _monthOf(month);
    final mi = _monthIndex(m);
    final days = _daysIn(m);
    final thisMonth = _monthOf(now);
    final complete = m.isBefore(thisMonth);
    final daysCounted = complete ? days : (m == thisMonth ? math.min(now.day, days) : 0);

    // Only what has happened so far: entries dated after today are planned, not money in or out yet.
    final tomorrow = addDays(dateOnly(now), 1);
    final booked = [
      for (final e in entries)
        if (e.date.isBefore(tomorrow)) e,
    ];

    // Money in and out per month for the chart and the comparisons.
    final ins = <int, int>{};
    final outs = <int, int>{};
    var firstIndex = mi;
    final inMonth = <Entry>[];
    for (final e in booked) {
      if (excludeIds.contains(e.id) || e.kind == EntryKind.transfer) continue;
      final idx = _monthIndex(e.date);
      if (idx > mi) continue;
      firstIndex = math.min(firstIndex, idx);
      if (e.kind == EntryKind.income) {
        ins[idx] = (ins[idx] ?? 0) + countedCents(e);
      } else if (isSpending(e)) {
        outs[idx] = (outs[idx] ?? 0) + countedCents(e);
      }
      if (idx == mi) inMonth.add(e);
    }
    MonthFlow flow(int idx) =>
        MonthFlow(month: DateTime(idx ~/ 12, idx % 12 + 1), moneyIn: ins[idx] ?? 0, moneyOut: outs[idx] ?? 0);
    final history = [for (var i = historyMonths - 1; i >= 0; i--) flow(mi - i)];
    final current = flow(mi);
    final previous = mi - 1 >= firstIndex ? flow(mi - 1) : null;
    final back = math.min(3, mi - firstIndex);
    MonthFlow? average;
    if (back > 0) {
      var i = 0, o = 0;
      for (var k = 1; k <= back; k++) {
        i += ins[mi - k] ?? 0;
        o += outs[mi - k] ?? 0;
      }
      average = MonthFlow(month: m, moneyIn: (i / back).round(), moneyOut: (o / back).round());
    }

    // Spending in the month, by category and by merchant.
    final spending = inMonth.where(isSpending).toList();
    final byCat = <String, (int, int)>{};
    final byMerchant = <String, (String, int, int)>{};
    final daily = List<int>.filled(days, 0);
    for (final e in spending) {
      final (c, k) = byCat[e.category] ?? (0, 0);
      byCat[e.category] = (c + countedCents(e), k + 1);
      final key = merchantKey(e);
      if (key.isNotEmpty) {
        final (n, cents, count) = byMerchant[key] ?? (merchantName(e), 0, 0);
        byMerchant[key] = (n, cents + countedCents(e), count + 1);
      }
      daily[e.date.day - 1] += countedCents(e);
    }
    final prevCat = <String, int>{};
    final usualCat = <String, int>{};
    for (final e in booked) {
      if (!isSpending(e) || excludeIds.contains(e.id)) continue;
      final ago = mi - _monthIndex(e.date);
      if (ago == 1) prevCat.update(e.category, (v) => v + countedCents(e), ifAbsent: () => countedCents(e));
      if (ago >= 1 && ago <= back) {
        usualCat.update(e.category, (v) => v + countedCents(e), ifAbsent: () => countedCents(e));
      }
    }
    final categories = [
      for (final MapEntry(:key, :value) in byCat.entries)
        CategoryChange(
          category: key,
          cents: value.$1,
          count: value.$2,
          previousCents: prevCat[key] ?? 0,
          averageCents: back == 0 ? null : ((usualCat[key] ?? 0) / back).round(),
        ),
    ]..sort((a, b) => b.cents.compareTo(a.cents));
    final merchants = [
      for (final MapEntry(:key, :value) in byMerchant.entries)
        MerchantTotal(key: key, name: value.$1, cents: value.$2, count: value.$3),
    ]..sort((a, b) => b.cents.compareTo(a.cents));
    Entry? biggest;
    for (final e in spending) {
      if (biggest == null || countedCents(e) > countedCents(biggest)) biggest = e;
    }
    final noSpend = daily.take(daysCounted).where((c) => c == 0).length;

    // Recurring: booked subscriptions plus payments that repeat on their own.
    final repeating = {
      for (final r in detectRecurringPayments(booked))
        if (r.kind != EntryKind.income) normalizeEntryDescription(r.merchant),
    };
    var recurring = 0, recurringCount = 0;
    for (final e in spending) {
      if (e.subscriptionId != null || e.kind == EntryKind.subscription || repeating.contains(merchantKey(e))) {
        recurring += countedCents(e);
        recurringCount++;
      }
    }

    final budgetResults = [
      for (final b in budgets)
        if (b.monthlyCents > 0)
          BudgetResult(category: b.category, budgetCents: b.monthlyCents, spentCents: byCat[b.category]?.$1 ?? 0),
    ]..sort((a, b) => (a.left).compareTo(b.left));

    // Net worth and investments from the end of the month before to the end of this one (or today).
    final start = DateTime(m.year, m.month, 0);
    final endDay = complete ? DateTime(m.year, m.month, days) : dateOnly(now);
    int? worthAt(DateTime d) => netWorth?.at(d);
    int? investAt(DateTime d) {
      final s = netWorth;
      if (s == null) return null;
      final i = daysBetween(s.from, d);
      return i < 0 || i >= s.length ? null : s.investments[i];
    }

    final worthStart = m.isAfter(thisMonth) ? null : worthAt(start);
    final worthEnd = m.isAfter(thisMonth) ? null : worthAt(endDay);
    var contributions = 0;
    for (final a in activity) {
      if (externalFlowKinds.contains(a.kind) && _monthIndex(dayOf(a.date)) == mi) contributions += a.amountCents;
    }
    final dividends = activity.where((a) => a.kind == 'dividend' && _monthIndex(dayOf(a.date)) == mi).toList();
    final dividendCents = dividendIncome(dividends, now: now).byMonth[m] ?? 0;

    return MonthlyReport._(
      month: m,
      complete: complete,
      daysCounted: daysCounted,
      current: current,
      previous: previous,
      average: average,
      history: List.unmodifiable(history),
      categories: List.unmodifiable(categories),
      merchants: List.unmodifiable(merchants),
      biggest: biggest,
      transactions: inMonth.length,
      purchases: spending.length,
      noSpendDays: noSpend,
      recurringCents: recurring,
      recurringCount: recurringCount,
      budgets: List.unmodifiable(budgetResults),
      netWorthStart: worthStart,
      netWorthEnd: worthEnd,
      investStart: worthStart == null ? null : investAt(start),
      investEnd: worthEnd == null ? null : investAt(endDay),
      investContributions: contributions,
      dividendsCents: dividendCents,
      dividendCount: dividends.length,
      currency: currency,
    );
  }

  final DateTime month;

  /// True once the month has ended.
  final bool complete;

  /// Days of the month that have started (all of them once it has ended).
  final int daysCounted;
  final MonthFlow current;

  /// Last month; null when the data starts this month.
  final MonthFlow? previous;

  /// The average of up to three months before; null without any.
  final MonthFlow? average;

  /// [historyMonths] months, oldest first, ending with this one.
  final List<MonthFlow> history;

  /// Every category spent on, largest first.
  final List<CategoryChange> categories;

  /// Every merchant paid, largest first.
  final List<MerchantTotal> merchants;
  final Entry? biggest;

  /// Entries in the month, transfers left out.
  final int transactions;

  /// Of those, the ones that were money spent.
  final int purchases;
  final int noSpendDays;
  final int recurringCents;
  final int recurringCount;

  /// Budgets, the tightest first.
  final List<BudgetResult> budgets;
  final int? netWorthStart;
  final int? netWorthEnd;
  final int? investStart;
  final int? investEnd;

  /// Deposits less withdrawals to the broker during the month.
  final int investContributions;
  final int dividendsCents;
  final int dividendCount;

  /// The currency amounts are shown in.
  final String currency;

  /// Up to four plain sentences about the month, most useful first. Worked out on each call (it is
  /// cheap) so the amounts in them follow the hide switch.
  List<String> get highlights => _highlights(this, currency);

  int get moneyIn => current.moneyIn;
  int get moneyOut => current.moneyOut;
  int get net => current.net;
  bool get isEmpty => transactions == 0;

  /// Share of income kept, 0..1 (negative when more went out); null without income.
  double? get savingsRate => moneyIn <= 0 ? null : net / moneyIn;

  List<CategoryChange> get topCategories => categories.take(5).toList(growable: false);
  List<MerchantTotal> get topMerchants => merchants.take(5).toList(growable: false);
  int get budgetsKept => budgets.where((b) => b.kept).length;
  int get budgetsBroken => budgets.length - budgetsKept;

  int? get netWorthChange => netWorthStart == null || netWorthEnd == null ? null : netWorthEnd! - netWorthStart!;
  int? get investChange => investStart == null || investEnd == null ? null : investEnd! - investStart!;

  /// What the investments did on their own: the change less money put in or taken out.
  int? get investGrowth => investChange == null ? null : investChange! - investContributions;

  /// Spending against last month as a fraction (0.1 = 10% more); null without last month's.
  double? get outVsPrevious => _ratio(moneyOut, previous?.moneyOut);
  double? get outVsAverage => _ratio(moneyOut, average?.moneyOut);
  double? get inVsPrevious => _ratio(moneyIn, previous?.moneyIn);
  double? get inVsAverage => _ratio(moneyIn, average?.moneyIn);

  static double? _ratio(int now, int? before) => before == null || before <= 0 ? null : (now - before) / before;

  /// A short plain-text summary, for pasting into a message. Amounts follow the hide switch.
  String shareText(String monthName) {
    final b = StringBuffer('$monthName summary\n');
    b.writeln('Money in: ${money(moneyIn, currency)}');
    b.writeln('Money out: ${money(moneyOut, currency)}');
    b.writeln('Net: ${money(net, currency, signed: true)}');
    final rate = savingsRate;
    if (rate != null) b.writeln('Savings rate: ${percent(rate)}');
    if (topCategories.isNotEmpty) {
      b.writeln(
        'Top categories: ${topCategories.take(3).map((c) => '${c.category} ${money(c.cents, currency)}').join(', ')}',
      );
    }
    if (budgets.isNotEmpty) b.writeln('Budgets kept: $budgetsKept of ${budgets.length}');
    final worth = netWorthChange;
    if (worth != null) b.writeln('Net worth: ${money(worth, currency, signed: true)}');
    if (dividendsCents > 0) b.writeln('Dividends: ${money(dividendsCents, currency)}');
    for (final h in highlights) {
      b.writeln('- $h');
    }
    return b.toString().trimRight();
  }
}

/// A fraction as a whole percentage: 0.234 -> "23%".
String percent(double r) => '${(r * 100).round()}%';

List<String> _highlights(MonthlyReport r, String currency) {
  final out = <String>[];
  if (r.isEmpty) return out;
  final rate = r.savingsRate;
  if (rate != null) {
    if (rate >= 0.005) {
      out.add('You kept ${percent(rate)} of what came in');
    } else if (r.net < 0) {
      out.add('${money(-r.net, currency)} more went out than came in');
    }
  }
  final vsAvg = r.outVsAverage;
  if (r.complete && vsAvg != null && vsAvg.abs() >= 0.05) {
    out.add(
      vsAvg < 0
          ? 'Spending was ${percent(-vsAvg)} below your recent average'
          : 'Spending was ${percent(vsAvg)} above your recent average',
    );
  }
  // The category that moved the most against last month.
  CategoryChange? moved;
  if (r.previous != null) {
    for (final c in r.categories) {
      if (c.change.abs() < 2000) continue;
      // Part of a month is always below a whole one; only "already up" says something then.
      if (!r.complete && c.change < 0) continue;
      if (moved == null || c.change.abs() > moved.change.abs()) moved = c;
    }
  }
  if (moved != null) {
    out.add(
      moved.change > 0
          ? '${moved.category} up ${money(moved.change, currency)} on last month'
          : '${moved.category} down ${money(-moved.change, currency)} on last month',
    );
  }
  if (r.budgets.isNotEmpty) {
    if (r.budgetsBroken == 0) {
      out.add(
        r.complete
            ? (r.budgets.length == 1 ? 'Your budget held' : 'All ${r.budgets.length} budgets held')
            : (r.budgets.length == 1 ? 'Your budget holds so far' : 'All ${r.budgets.length} budgets hold so far'),
      );
    } else {
      out.add('${r.budgetsBroken} of ${r.budgets.length} budgets went over');
    }
  }
  if (r.dividendsCents > 0) out.add('${money(r.dividendsCents, currency)} in dividends');
  if (r.daysCounted >= 7 && r.noSpendDays >= 3) out.add('${r.noSpendDays} days without spending');
  return out.take(4).toList();
}

import 'dart:math' as math;

import '../db/database.dart';
import '../format.dart';
import 'transfers.dart' show normalizeEntryDescription;
import 'your_share.dart';

/// Pure spending analytics behind the wallet's Insights, category and merchant pages:
/// month-to-date pace against last month, category shares, merchants, weekdays, a daily
/// calendar, the biggest purchases, what looks unusual, and a few plain-language highlights.
///
/// Money out is expense, subscription and tax. Income and transfers never count, and
/// callers can pass the ids of detected transfer pairs in `excludeIds`.

/// True for entries that are money spent.
bool isSpending(Entry e) => e.kind == EntryKind.expense || e.kind == EntryKind.subscription || e.kind == EntryKind.tax;

/// The name a merchant goes by: the counterparty the bank reported, otherwise the note.
String merchantName(Entry e) {
  final c = e.counterparty.trim();
  return c.isNotEmpty ? c : e.note.trim();
}

/// A stable key for grouping one merchant's transactions; empty when there is no name.
String merchantKey(Entry e) => normalizeEntryDescription(merchantName(e));

DateTime _monthOf(DateTime d) => DateTime(d.year, d.month);
int _daysIn(DateTime month) => DateTime(month.year, month.month + 1, 0).day;
int _monthIndex(DateTime d) => d.year * 12 + d.month - 1;

/// Whole months between the earliest spending entry and [month] (exclusive), capped at [cap].
/// Keeps averages honest for someone who started using the app recently.
int _historyMonths(Iterable<Entry> spending, DateTime month, int cap) {
  var first = _monthIndex(month);
  for (final e in spending) {
    first = math.min(first, _monthIndex(e.date));
  }
  return math.min(cap, _monthIndex(month) - first);
}

/// One category's spending in a month and its part of the total.
class CategoryShare {
  const CategoryShare({required this.category, required this.cents, required this.count, required this.share});
  final String category;
  final int cents;
  final int count;

  /// 0..1 of the month's spending.
  final double share;

  /// True for the bucket that gathers the smaller categories.
  bool get isRest => category == restCategory;

  static const restCategory = '\u0000rest';
}

/// Everything known about one merchant over the entries given.
class MerchantStats {
  const MerchantStats({
    required this.key,
    required this.name,
    required this.total,
    required this.count,
    required this.firstSeen,
    required this.lastSeen,
    required this.monthly,
    required this.monthCents,
    required this.monthCount,
    required this.category,
  });

  final String key;

  /// The spelling seen most often.
  final String name;
  final int total;
  final int count;
  final DateTime firstSeen;
  final DateTime lastSeen;

  /// 12 monthly totals, oldest first, ending with the month in view.
  final List<int> monthly;

  /// Spent there in the month in view, and how many times.
  final int monthCents;
  final int monthCount;

  /// The category most of its transactions carry.
  final String category;

  int get average => count == 0 ? 0 : (total / count).round();
}

enum UnusualKind { category, merchant, transaction }

/// Something that stands out this month, with what is normal for it.
class UnusualItem {
  const UnusualItem({
    required this.kind,
    required this.label,
    required this.key,
    required this.cents,
    required this.usualCents,
    this.entry,
  });
  final UnusualKind kind;

  /// Category name, merchant name, or the transaction's description.
  final String label;

  /// Category name or merchant key, to open its page.
  final String key;
  final int cents;
  final int usualCents;
  final Entry? entry;

  double get ratio => usualCents <= 0 ? 0 : cents / usualCents;
}

/// A twelve-month view of one slice of spending (a category or a merchant).
class SpendHistory {
  const SpendHistory({required this.month, required this.monthly, required this.average, required this.entries});

  /// The month in view; the last bar.
  final DateTime month;

  /// 12 totals, oldest first.
  final List<int> monthly;

  /// Average of the months before [month] that the data covers; 0 without history.
  final int average;

  /// The slice's entries in all 12 months, newest first.
  final List<Entry> entries;

  int get monthCents => monthly.last;
  DateTime monthAt(int i) => DateTime(month.year, month.month - (monthly.length - 1 - i));
  List<Entry> entriesIn(DateTime m) =>
      entries.where((e) => e.date.year == m.year && e.date.month == m.month).toList(growable: false);
}

/// Builds a [SpendHistory] of the spending entries [test] accepts, for the 12 months up to [month].
SpendHistory spendHistory(
  List<Entry> entries,
  DateTime month,
  bool Function(Entry e) test, {
  Set<int> excludeIds = const {},
}) {
  final m = _monthOf(month);
  final end = _monthIndex(m);
  final monthly = List<int>.filled(12, 0);
  final picked = <Entry>[];
  final spending = <Entry>[];
  for (final e in entries) {
    if (!isSpending(e) || excludeIds.contains(e.id)) continue;
    spending.add(e);
    if (!test(e)) continue;
    final i = 11 - (end - _monthIndex(e.date));
    if (i < 0 || i > 11) continue;
    monthly[i] += countedCents(e);
    picked.add(e);
  }
  picked.sort((a, b) => b.date.compareTo(a.date));
  final months = _historyMonths(spending, m, 11);
  final before = months == 0 ? 0 : monthly.sublist(11 - months, 11).fold<int>(0, (a, b) => a + b);
  return SpendHistory(
    month: m,
    monthly: List.unmodifiable(monthly),
    average: months == 0 ? 0 : (before / months).round(),
    entries: List.unmodifiable(picked),
  );
}

/// Stats for the merchant with [key] over all [entries], with 12 months ending at [month].
MerchantStats? merchantStats(List<Entry> entries, String key, DateTime month, {Set<int> excludeIds = const {}}) {
  final all = [
    for (final e in entries)
      if (isSpending(e) && !excludeIds.contains(e.id) && merchantKey(e) == key) e,
  ];
  return all.isEmpty ? null : _merchant(key, all, _monthOf(month));
}

MerchantStats _merchant(String key, List<Entry> all, DateTime month) {
  final end = _monthIndex(month);
  final monthly = List<int>.filled(12, 0);
  final names = <String, int>{};
  final cats = <String, int>{};
  var total = 0;
  var first = all.first.date, last = all.first.date;
  for (final e in all) {
    total += countedCents(e);
    if (e.date.isBefore(first)) first = e.date;
    if (e.date.isAfter(last)) last = e.date;
    final i = 11 - (end - _monthIndex(e.date));
    if (i >= 0 && i <= 11) monthly[i] += countedCents(e);
    names.update(merchantName(e), (v) => v + 1, ifAbsent: () => 1);
    cats.update(e.category, (v) => v + 1, ifAbsent: () => 1);
  }
  String most(Map<String, int> m) => (m.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key;
  final inMonth = all.where((e) => _monthIndex(e.date) == end);
  return MerchantStats(
    key: key,
    name: most(names),
    total: total,
    count: all.length,
    firstSeen: first,
    lastSeen: last,
    monthly: List.unmodifiable(monthly),
    monthCents: inMonth.fold(0, (a, e) => a + countedCents(e)),
    monthCount: inMonth.length,
    category: most(cats),
  );
}

int _median(List<int> xs) {
  final s = [...xs]..sort();
  final n = s.length;
  return n.isOdd ? s[n ~/ 2] : ((s[n ~/ 2 - 1] + s[n ~/ 2]) / 2).round();
}

String _pct(double r) => '${(r * 100).round()}%';

/// Spending insights for one month, computed once from the entries around it
/// (the page loads about 13 months so the three-month averages have data).
class SpendingInsights {
  SpendingInsights._({
    required this.month,
    required this.daysSoFar,
    required this.cumulative,
    required this.lastCumulative,
    required this.daily,
    required this.categories,
    required this.merchants,
    required this.byWeekday,
    required this.biggest,
    required this.unusual,
    required this.highlights,
    required this.monthEntries,
    required this.noSpendDays,
  });

  /// How many slices the donut shows before the rest goes to "Other".
  static const topCategories = 5;

  factory SpendingInsights.compute(
    List<Entry> entries,
    DateTime month, {
    DateTime? now,
    Set<int> excludeIds = const {},
    String currency = 'EUR',
  }) {
    final n = now ?? DateTime.now();
    final m = _monthOf(month);
    final prev = DateTime(m.year, m.month - 1);
    final days = _daysIn(m);
    final prevDays = _daysIn(prev);
    final mi = _monthIndex(m);
    final current = _monthOf(n);
    final soFar = m.isAfter(current) ? 0 : (m == current ? math.min(n.day, days) : days);

    final spending = <Entry>[];
    final inMonth = <Entry>[];
    final daily = List<int>.filled(days, 0);
    final prevDaily = List<int>.filled(prevDays, 0);
    // Dated after today is planned, not spent: counted here, rent for the 28th made a category larger than the total.
    final tomorrow = addDays(dateOnly(n), 1);
    for (final e in entries) {
      if (!isSpending(e) || excludeIds.contains(e.id) || !e.date.isBefore(tomorrow)) continue;
      spending.add(e);
      final idx = _monthIndex(e.date);
      if (idx == mi) {
        inMonth.add(e);
        daily[e.date.day - 1] += countedCents(e);
      } else if (idx == mi - 1) {
        prevDaily[e.date.day - 1] += countedCents(e);
      }
    }
    inMonth.sort((a, b) => b.date.compareTo(a.date));

    List<int> running(List<int> xs, int len) {
      final out = <int>[];
      var sum = 0;
      for (var i = 0; i < len; i++) {
        sum += xs[i];
        out.add(sum);
      }
      return out;
    }

    final cumulative = running(daily, soFar);
    final lastCumulative = running(prevDaily, prevDays);
    final total = cumulative.isEmpty ? 0 : cumulative.last;

    // Categories, largest first.
    final byCat = <String, (int, int)>{};
    for (final e in inMonth) {
      final (c, k) = byCat[e.category] ?? (0, 0);
      byCat[e.category] = (c + countedCents(e), k + 1);
    }
    final categories = [
      for (final MapEntry(:key, :value) in byCat.entries)
        CategoryShare(category: key, cents: value.$1, count: value.$2, share: total == 0 ? 0 : value.$1 / total),
    ]..sort((a, b) => b.cents.compareTo(a.cents));

    // Weekdays, Monday first.
    final byWeekday = List<int>.filled(7, 0);
    for (final e in inMonth) {
      byWeekday[e.date.weekday - 1] += countedCents(e);
    }

    // Merchants seen this month, with their full history from the entries given.
    final byMerchant = <String, List<Entry>>{};
    for (final e in spending) {
      final k = merchantKey(e);
      if (k.isEmpty) continue;
      (byMerchant[k] ??= []).add(e);
    }
    final monthKeys = {for (final e in inMonth) merchantKey(e)}..remove('');
    final merchants = [for (final k in monthKeys) _merchant(k, byMerchant[k]!, m)]
      ..sort((a, b) => b.monthCents.compareTo(a.monthCents));

    final biggest = [...inMonth]..sort((a, b) => countedCents(b).compareTo(countedCents(a)));

    // What is usual: the three months before this one that the data covers.
    final history = _historyMonths(spending, m, 3);
    final catUsual = <String, int>{};
    final merchUsual = <String, int>{};
    for (final e in spending) {
      final back = mi - _monthIndex(e.date);
      if (back < 1 || back > history) continue;
      catUsual.update(e.category, (v) => v + countedCents(e), ifAbsent: () => countedCents(e));
      final k = merchantKey(e);
      if (k.isNotEmpty) merchUsual.update(k, (v) => v + countedCents(e), ifAbsent: () => countedCents(e));
    }
    int usual(Map<String, int> sums, String k) => history == 0 ? 0 : ((sums[k] ?? 0) / history).round();
    bool well(int cents, int avg) => avg > 0 && cents >= avg * 1.5 && cents - avg >= 2000;

    final unusual = <UnusualItem>[];
    for (final c in categories) {
      final avg = usual(catUsual, c.category);
      if (well(c.cents, avg)) {
        unusual.add(
          UnusualItem(kind: UnusualKind.category, label: c.category, key: c.category, cents: c.cents, usualCents: avg),
        );
      }
    }
    for (final s in merchants) {
      final avg = usual(merchUsual, s.key);
      if (well(s.monthCents, avg)) {
        unusual.add(
          UnusualItem(kind: UnusualKind.merchant, label: s.name, key: s.key, cents: s.monthCents, usualCents: avg),
        );
      }
    }
    // A single payment more than three times what that merchant usually charges.
    for (final e in inMonth) {
      final k = merchantKey(e);
      if (k.isEmpty) continue;
      final others = [
        for (final o in byMerchant[k]!)
          if (o.id != e.id && o.date.isBefore(e.date)) countedCents(o),
      ];
      if (others.length < 2) continue;
      final typical = _median(others);
      if (typical > 0 && countedCents(e) > typical * 3 && countedCents(e) - typical >= 1000) {
        unusual.add(
          UnusualItem(
            kind: UnusualKind.transaction,
            label: merchantName(e),
            key: k,
            cents: countedCents(e),
            usualCents: typical,
            entry: e,
          ),
        );
      }
    }
    unusual.sort((a, b) => (b.cents - b.usualCents).compareTo(a.cents - a.usualCents));

    final noSpend = daily.take(soFar).where((c) => c == 0).length;

    // Plain-language highlights, most useful first.
    final highlights = <String>[];
    final finished = soFar == days;
    if (soFar > 0 && lastCumulative.isNotEmpty) {
      final same = lastCumulative[math.min(soFar, prevDays) - 1];
      final gap = total - same;
      if (same > 0 && gap.abs() >= 1000) {
        final when = finished ? 'than last month' : 'than by this day last month';
        highlights.add(
          gap < 0 ? '${money(-gap, currency)} less spent $when' : '${money(gap, currency)} more spent $when',
        );
      }
    }
    if (history > 0) {
      // Compare a finished month both ways; a running month can only be "already above".
      CategoryShare? best;
      double bestDelta = 0;
      int bestAvg = 0;
      for (final c in categories.take(6)) {
        final avg = usual(catUsual, c.category);
        if (avg < 1000) continue;
        final delta = (c.cents - avg) / avg;
        if (!finished && delta <= 0) continue;
        if (delta.abs() >= 0.15 && delta.abs() > bestDelta.abs()) {
          best = c;
          bestDelta = delta;
          bestAvg = avg;
        }
      }
      if (best != null && bestAvg > 0) {
        final verb = best.category.endsWith('s') ? 'are' : 'is';
        final how = bestDelta < 0
            ? '${_pct(-bestDelta)} lower than your usual month'
            : finished
            ? '${_pct(bestDelta)} higher than your usual month'
            : 'already ${_pct(bestDelta)} above your usual month';
        highlights.add('${best.category} $verb $how');
      }
    }
    if (categories.isNotEmpty && categories.first.share >= 0.3 && categories.length > 1) {
      highlights.add('${categories.first.category} took ${_pct(categories.first.share)} of your spending');
    }
    if (inMonth.length >= 5) {
      var top = 0;
      for (var i = 1; i < 7; i++) {
        if (byWeekday[i] > byWeekday[top]) top = i;
      }
      const names = ['Mondays', 'Tuesdays', 'Wednesdays', 'Thursdays', 'Fridays', 'Saturdays', 'Sundays'];
      if (byWeekday[top] > 0 && byWeekday[top] >= total * 0.25) {
        highlights.add('${names[top]} were your biggest spending day');
      }
    }
    if (soFar >= 7 && noSpend > 0) {
      highlights.add('$noSpend ${noSpend == 1 ? 'day' : 'days'} without spending${finished ? '' : ' so far'}');
    }
    if (history > 0) {
      final fresh = merchants.where((s) => !s.firstSeen.isBefore(m)).length;
      if (fresh >= 2) highlights.add('$fresh places you had not paid before');
    }

    return SpendingInsights._(
      month: m,
      daysSoFar: soFar,
      cumulative: List.unmodifiable(cumulative),
      lastCumulative: List.unmodifiable(lastCumulative),
      daily: List.unmodifiable(daily),
      categories: List.unmodifiable(categories),
      merchants: List.unmodifiable(merchants),
      byWeekday: List.unmodifiable(byWeekday),
      biggest: List.unmodifiable(biggest.take(5)),
      unusual: List.unmodifiable(unusual.take(6)),
      highlights: List.unmodifiable(highlights.take(4)),
      monthEntries: List.unmodifiable(inMonth),
      noSpendDays: noSpend,
    );
  }

  final DateTime month;

  /// Days of the month that have started (all of them for a past month).
  final int daysSoFar;

  /// Running total for each day so far, index 0 being the 1st.
  final List<int> cumulative;

  /// Last month's running total for every one of its days.
  final List<int> lastCumulative;

  /// Spent on each day of the month.
  final List<int> daily;
  final List<CategoryShare> categories;

  /// Merchants paid this month, most spent first.
  final List<MerchantStats> merchants;

  /// Totals per weekday, Monday first.
  final List<int> byWeekday;
  final List<Entry> biggest;
  final List<UnusualItem> unusual;
  final List<String> highlights;

  /// This month's spending entries, newest first.
  final List<Entry> monthEntries;
  final int noSpendDays;

  int get daysInMonth => daily.length;
  int get spent => cumulative.isEmpty ? 0 : cumulative.last;
  bool get isEmpty => monthEntries.isEmpty;

  /// Last month's running total at the same day of the month (its last day if shorter).
  int get lastSameDay =>
      lastCumulative.isEmpty || daysSoFar == 0 ? 0 : lastCumulative[math.min(daysSoFar, lastCumulative.length) - 1];

  /// Weekday of the 1st, Monday = 0, for laying out the calendar.
  int get firstWeekday => month.weekday - 1;

  /// The largest categories, then one "Other" slice for the rest.
  List<CategoryShare> topShares([int top = topCategories]) {
    if (categories.length <= top + 1) return categories;
    final head = categories.take(top).toList();
    final rest = categories.skip(top);
    final cents = rest.fold<int>(0, (a, c) => a + c.cents);
    final count = rest.fold<int>(0, (a, c) => a + c.count);
    return [
      ...head,
      CategoryShare(
        category: CategoryShare.restCategory,
        cents: cents,
        count: count,
        share: spent == 0 ? 0 : cents / spent,
      ),
    ];
  }

  /// The spending entries on day [day] (1-based) of the month.
  List<Entry> onDay(int day) => monthEntries.where((e) => e.date.day == day).toList(growable: false);
}

/// Compact money for chart labels: "€1.2k" past a thousand.
String shortMoney(int cents, String currency) {
  if (hideMoneyAmounts) return '••••';
  final v = cents.abs() / 100;
  if (v < 1000) return money(cents, currency).replaceAll(RegExp(r'[.,]00$'), '');
  final sym = currencySymbol(currency);
  final k = v / 1000;
  return '${cents < 0 ? '-' : ''}$sym${k >= 10 ? k.round() : k.toStringAsFixed(1)}k';
}

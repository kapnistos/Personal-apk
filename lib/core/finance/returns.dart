import 'dart:math' as math;

import '../db/database.dart';
import '../format.dart' show addDays, addMonths, daysBetween;

/// How a broker account has done: time-weighted return, what was put in against what it grew by,
/// dividend income, where the money sits and how each holding got where it is. Pure functions over
/// what the Trading 212 sync stores (`portfolio_snapshots`, `invest_activity`, `broker_positions`);
/// nothing here touches the database.
///
/// All amounts are cents in the account currency. Days are local calendar days.

/// The account's value at the end of [day]: cash plus what the positions were worth.
class ValuePoint {
  const ValuePoint(this.day, this.cents, {this.approximate = false});
  final DateTime day;
  final int cents;

  /// Rebuilt from trades rather than reported by the broker.
  final bool approximate;

  @override
  String toString() => 'ValuePoint(${day.year}-${day.month}-${day.day}, $cents${approximate ? ', approx' : ''})';
}

/// Money that came into the account from outside (positive) or left it (negative).
class CashFlow {
  const CashFlow(this.day, this.cents);
  final DateTime day;
  final int cents;
}

/// Kinds that move money across the account's edge. Dividends and interest are earned inside it,
/// so they count as return, not as flows.
const externalFlowKinds = {'deposit', 'withdrawal'};

/// The local calendar day of [t]. The broker sends UTC times; a trade at 23:30 UTC is the next
/// day in Amsterdam.
DateTime dayOf(DateTime t) {
  final l = t.isUtc ? t.toLocal() : t;
  return DateTime(l.year, l.month, l.day);
}

List<CashFlow> externalFlows(Iterable<InvestActivityData> activity) => [
  for (final a in activity)
    if (externalFlowKinds.contains(a.kind)) CashFlow(dayOf(a.date), a.amountCents),
]..sort((a, b) => a.day.compareTo(b.day));

/// One point per synced day, oldest first.
List<ValuePoint> snapshotValues(Iterable<PortfolioSnapshot> snapshots) {
  final byDay = <String, PortfolioSnapshot>{for (final s in snapshots) s.day: s};
  final out = [for (final s in byDay.values) ValuePoint(DateTime.parse(s.day), s.cashCents + s.investedValueCents)];
  return out..sort((a, b) => a.day.compareTo(b.day));
}

/// More than this in one step is no ordinary day on the market.
const _ordinaryMove = 0.05;

/// [flows] with a deposit or withdrawal that came after its day's last sync moved to the next day.
///
/// The value stored for a day is from the last sync of that day. Money put in later that day is not in it, and
/// counting it there reads as the money vanishing: €1,000 added to €1,000 would be a return of -100%.
///
/// The market moves too, and a loss must never be explained away. So the value has to show it twice: it did not move
/// by the flow on the day itself, and it did by the next point, both clearly. The flow is only moved, never dropped, so the return
/// over both days stays what it was.
///
/// Flows on the last day stay: nothing is known after it yet. [points] are oldest first.
List<CashFlow> settleFlows(List<ValuePoint> points, List<CashFlow> flows) {
  if (points.length < 2 || flows.isEmpty) return flows;
  final perDay = <DateTime, int>{};
  for (final f in flows) {
    perDay[f.day] = (perDay[f.day] ?? 0) + f.cents;
  }
  // What came in after [a] up to and including [b].
  int between(DateTime a, DateTime b) =>
      perDay.entries.where((e) => e.key.isAfter(a) && !e.key.isAfter(b)).fold(0, (s, e) => s + e.value);
  final late = <DateTime>{};
  for (var i = 0; i < points.length - 1; i++) {
    final p = points[i], next = points[i + 1];
    final net = perDay[p.day];
    if (net == null || net == 0 || p.approximate) continue;
    // Close enough to say so: what is left over is at most a quarter of the money itself.
    bool clear(int rest) => rest.abs() * 4 <= net.abs();
    final after = next.cents - p.cents - between(p.day, next.day);
    // The next day's own money may be late as well.
    final nextNet = perDay[next.day] ?? 0;
    final arrives = clear(after - net) || clear(after + nextNet - net);
    final bool missing;
    if (i > 0 && !points[i - 1].approximate) {
      final before = points[i - 1];
      final known = between(before.day, p.day) - net + (late.contains(before.day) ? perDay[before.day]! : 0);
      missing = clear(p.cents - before.cents - known) && arrives;
    } else {
      // The very first sync has no day before it, and what happened on it is not part of any return: moving money out
      // of it does change the total. Only when no ordinary day can explain the step.
      missing = arrives && math.min(after.abs(), (after + nextNet).abs()) > p.cents * _ordinaryMove;
    }
    if (missing) late.add(p.day);
  }
  if (late.isEmpty) return flows;
  return [for (final f in flows) late.contains(f.day) ? CashFlow(addDays(f.day, 1), f.cents) : f]
    ..sort((a, b) => a.day.compareTo(b.day));
}

/// Return between two points, net of the flows dated after [a] up to and including [b].
///
/// Convention: a point is the value at the end of its day, after that day's deposits and
/// withdrawals. So a flow on [a]'s day is already in [a] and belongs to the period before; a flow
/// on [b]'s day is in [b] and is taken as arriving at the end of this period (weight 0). Over a gap
/// of several days, a flow in between is weighted by the share of the gap it was invested for
/// (Modified Dietz). With daily points this is the plain (V1 − F) / V0 − 1.
///
/// Null when nothing was invested at the start (an empty account, or the gap before a first
/// deposit), since a return on nothing has no meaning.
double? subPeriodReturn(ValuePoint a, ValuePoint b, List<CashFlow> flows) {
  final span = daysBetween(a.day, b.day);
  if (span <= 0) return null;
  var net = 0;
  var weighted = 0.0;
  for (final f in flows) {
    final k = daysBetween(a.day, f.day);
    if (k <= 0 || k > span) continue;
    net += f.cents;
    weighted += f.cents * (span - k) / span;
  }
  final base = a.cents + weighted;
  if (base <= 0) return null;
  return (b.cents - a.cents - net) / base;
}

/// Time-weighted return over [points]: each gap's return, chained. Deposits and withdrawals do not
/// move it, only how the money did while it was in. Gaps with nothing invested are skipped.
/// Null with fewer than two points or when no gap had money in it.
double? timeWeightedReturn(List<ValuePoint> points, List<CashFlow> flows) {
  if (points.length < 2) return null;
  final sorted = [...flows]..sort((a, b) => a.day.compareTo(b.day));
  var growth = 1.0;
  var any = false;
  var at = 0;
  for (var i = 1; i < points.length; i++) {
    // Only the flows of this gap: years of daily points times every deposit adds up.
    while (at < sorted.length && !sorted[at].day.isAfter(points[i - 1].day)) {
      at++;
    }
    final start = at;
    while (at < sorted.length && !sorted[at].day.isAfter(points[i].day)) {
      at++;
    }
    final r = subPeriodReturn(points[i - 1], points[i], sorted.sublist(start, at));
    if (r == null) continue;
    growth *= 1 + r;
    any = true;
  }
  return any ? growth - 1 : null;
}

/// Time-weighted return over the synced days only (no rebuilt history), for callers that hold the
/// raw rows.
double? snapshotTimeWeightedReturn(Iterable<PortfolioSnapshot> snapshots, Iterable<InvestActivityData> activity) {
  final points = snapshotValues(snapshots);
  return timeWeightedReturn(points, settleFlows(points, externalFlows(activity)));
}

/// Account currency per unit, from a trade's amount (so no exchange rate is needed), or the
/// instrument price when the broker sent no amount.
double _unitCents(InvestActivityData a) => a.amountCents != 0 ? a.amountCents.abs() / a.quantity : a.price * 100;

bool _isTrade(InvestActivityData a) => (a.kind == 'buy' || a.kind == 'sell') && a.ticker.isNotEmpty && a.quantity > 0;

/// The account's value at each month-end before [before], rebuilt from activity: every ticker's
/// quantity held times the last price it traded at on or before that day, plus the cash all the
/// activity left behind. Starts with a zero point the day before the first activity.
///
/// It only knows trade prices, not market prices in between, so every point is approximate.
List<ValuePoint> approximateHistory(Iterable<InvestActivityData> activity, DateTime before) {
  final acts = activity.toList()..sort((a, b) => a.date.compareTo(b.date));
  if (acts.isEmpty) return const [];
  final first = dayOf(acts.first.date);
  final end = dayOf(before);
  if (!first.isBefore(end)) return const [];
  final out = [ValuePoint(DateTime(first.year, first.month, first.day - 1), 0, approximate: true)];
  final held = <String, double>{};
  final unit = <String, double>{};
  var cash = 0;
  var i = 0;
  for (var m = DateTime(first.year, first.month + 1, 0); m.isBefore(end); m = DateTime(m.year, m.month + 2, 0)) {
    for (; i < acts.length && !dayOf(acts[i].date).isAfter(m); i++) {
      final a = acts[i];
      cash += a.amountCents;
      if (!_isTrade(a)) continue;
      held[a.ticker] = (held[a.ticker] ?? 0) + (a.kind == 'buy' ? a.quantity : -a.quantity);
      unit[a.ticker] = _unitCents(a);
    }
    var invested = 0.0;
    for (final MapEntry(key: t, value: q) in held.entries) {
      if (q > 1e-9) invested += q * (unit[t] ?? 0);
    }
    out.add(ValuePoint(m, math.max(0, cash) + invested.round(), approximate: true));
  }
  return out;
}

/// Everything known about the account's value over time: rebuilt month-ends before the first
/// sync, then one point per synced day.
class ValueHistory {
  const ValueHistory({required this.points, required this.flows, this.firstSync});
  final List<ValuePoint> points;
  final List<CashFlow> flows;

  /// The first day the app synced; before it the history is rebuilt from trades.
  final DateTime? firstSync;

  bool get hasApproximate => points.any((p) => p.approximate);

  factory ValueHistory.of(Iterable<PortfolioSnapshot> snapshots, Iterable<InvestActivityData> activity) {
    final real = snapshotValues(snapshots);
    final firstSync = real.isEmpty ? null : real.first.day;
    final before = firstSync ?? DateTime.now().add(const Duration(days: 1));
    final points = [...approximateHistory(activity, before), ...real];
    return ValueHistory(points: points, flows: settleFlows(points, externalFlows(activity)), firstSync: firstSync);
  }

  /// Net deposits up to the end of [day].
  int netDepositsAt(DateTime day) => flows.where((f) => !f.day.isAfter(day)).fold(0, (s, f) => s + f.cents);
}

enum ReturnPeriod {
  month('1M'),
  quarter('3M'),
  ytd('YTD'),
  year('1Y'),
  all('All');

  const ReturnPeriod(this.label);
  final String label;

  /// The day whose closing value the period is measured from; null for all of it.
  ///
  /// Clamped to the month's last day: a month before 31 March is 28 February, not 3 March.
  DateTime? start(DateTime now) => switch (this) {
    ReturnPeriod.month => addMonths(dayOf(now), -1),
    ReturnPeriod.quarter => addMonths(dayOf(now), -3),
    ReturnPeriod.ytd => DateTime(now.year, 1, 0),
    ReturnPeriod.year => addMonths(dayOf(now), -12),
    ReturnPeriod.all => null,
  };
}

/// The points that cover a period: the last one on or before [start] (so the period is measured
/// from a known value), then every later one. When nothing is that old, it starts at the oldest.
List<ValuePoint> pointsSince(List<ValuePoint> points, DateTime? start) {
  if (start == null) return points;
  final s = dayOf(start);
  final at = points.lastIndexWhere((p) => !p.day.isAfter(s));
  return at < 0 ? points : points.sublist(at);
}

class PeriodReturn {
  const PeriodReturn({
    required this.period,
    required this.points,
    required this.netDeposits,
    required this.twr,
    required this.gainCents,
    required this.approximate,
  });
  final ReturnPeriod period;
  final List<ValuePoint> points;

  /// Net deposits so far at each of [points].
  final List<int> netDeposits;

  /// Null when there is not enough history yet.
  final double? twr;

  /// Change in value less money put in or taken out over the period.
  final int gainCents;

  /// Part of the period is rebuilt from trades.
  final bool approximate;

  DateTime? get from => points.isEmpty ? null : points.first.day;
  DateTime? get to => points.isEmpty ? null : points.last.day;
}

PeriodReturn periodReturn(ValueHistory h, ReturnPeriod period, {DateTime? now}) {
  final pts = pointsSince(h.points, period.start(now ?? DateTime.now()));
  var gain = 0;
  if (pts.length > 1) {
    final flowed = h.flows
        .where((f) => f.day.isAfter(pts.first.day) && !f.day.isAfter(pts.last.day))
        .fold(0, (s, f) => s + f.cents);
    gain = pts.last.cents - pts.first.cents - flowed;
  }
  return PeriodReturn(
    period: period,
    points: pts,
    netDeposits: [for (final p in pts) h.netDepositsAt(p.day)],
    twr: timeWeightedReturn(pts, h.flows),
    gainCents: gain,
    approximate: pts.length > 1 && pts.any((p) => p.approximate),
  );
}

/// What was put in against what it grew into, and where the growth came from.
class GrowthSplit {
  const GrowthSplit({
    required this.valueCents,
    required this.netDeposits,
    required this.unrealised,
    required this.realised,
    required this.dividends,
    required this.interest,
    required this.fees,
  });
  final int valueCents;

  /// Deposits less withdrawals.
  final int netDeposits;
  final int unrealised;
  final int realised;
  final int dividends;
  final int interest;

  /// Fees and taxes paid, as a negative number.
  final int fees;

  int get growth => valueCents - netDeposits;

  /// What the parts do not explain: currency moves on cash, rounding, activity the broker did
  /// not report.
  int get other => growth - unrealised - realised - dividends - interest - fees;
}

/// [valueCents] is cash plus positions now. [realisedCents] is the broker's own total when known,
/// otherwise the sells' realised results are added up.
GrowthSplit growthSplit({
  required int valueCents,
  required int unrealisedCents,
  int? realisedCents,
  required Iterable<InvestActivityData> activity,
}) {
  int sum(bool Function(InvestActivityData) test) => activity.where(test).fold(0, (s, a) => s + a.amountCents);
  final tradeFees = activity.where((a) => a.kind != 'fee').fold(0, (s, a) => s + a.feeCents.abs());
  return GrowthSplit(
    valueCents: valueCents,
    netDeposits: sum((a) => externalFlowKinds.contains(a.kind)),
    unrealised: unrealisedCents,
    realised: realisedCents ?? activity.fold(0, (s, a) => s + (a.realisedCents ?? 0)),
    dividends: sum((a) => a.kind == 'dividend'),
    interest: sum((a) => a.kind == 'interest'),
    fees: sum((a) => a.kind == 'fee') - tradeFees,
  );
}

class DividendIncome {
  const DividendIncome({
    required this.byMonth,
    required this.byYear,
    required this.trailing12,
    required this.total,
    required this.payments,
  });

  /// Keyed by the first of the month.
  final Map<DateTime, int> byMonth;
  final Map<int, int> byYear;

  /// Paid in the twelve months up to now.
  final int trailing12;

  /// Paid since the account opened.
  final int total;

  /// Every dividend, newest first.
  final List<InvestActivityData> payments;

  bool get isEmpty => payments.isEmpty;

  /// The [n] calendar months up to and including [now]'s, oldest first, with what each paid.
  List<(DateTime, int)> lastMonths(DateTime now, [int n = 12]) => [
    for (var i = n - 1; i >= 0; i--)
      (DateTime(now.year, now.month - i), byMonth[DateTime(now.year, now.month - i)] ?? 0),
  ];

  /// Years with income, newest first.
  List<(int, int)> get years => [for (final y in byYear.keys.toList()..sort((a, b) => b.compareTo(a))) (y, byYear[y]!)];
}

DividendIncome dividendIncome(Iterable<InvestActivityData> activity, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final since = DateTime(n.year, n.month - 12, n.day);
  final byMonth = <DateTime, int>{};
  final byYear = <int, int>{};
  var trailing = 0;
  var total = 0;
  final payments = activity.where((a) => a.kind == 'dividend').toList()..sort((a, b) => b.date.compareTo(a.date));
  for (final a in payments) {
    final d = dayOf(a.date);
    final m = DateTime(d.year, d.month);
    byMonth[m] = (byMonth[m] ?? 0) + a.amountCents;
    byYear[d.year] = (byYear[d.year] ?? 0) + a.amountCents;
    total += a.amountCents;
    if (d.isAfter(since) && !d.isAfter(n)) trailing += a.amountCents;
  }
  return DividendIncome(byMonth: byMonth, byYear: byYear, trailing12: trailing, total: total, payments: payments);
}

/// Dividends from one holding, with what it cost and is worth now when it is still held.
class HoldingDividends {
  const HoldingDividends({
    required this.ticker,
    required this.name,
    required this.total,
    required this.trailing12,
    required this.costCents,
    required this.valueCents,
  });
  final String ticker;
  final String name;
  final int total;
  final int trailing12;

  /// Zero when it is no longer held.
  final int costCents;
  final int valueCents;

  /// Last twelve months' dividends over what the shares cost; null when nothing is held.
  double? get yieldOnCost => costCents > 0 ? trailing12 / costCents : null;

  /// Last twelve months' dividends over what the shares are worth now.
  double? get currentYield => valueCents > 0 ? trailing12 / valueCents : null;
}

/// Per holding, largest total first. Dividends without a ticker are grouped under an empty one.
List<HoldingDividends> dividendsByHolding(
  Iterable<InvestActivityData> activity,
  Iterable<BrokerPosition> positions, {
  DateTime? now,
}) {
  final n = now ?? DateTime.now();
  final since = DateTime(n.year, n.month - 12, n.day);
  final held = {for (final p in positions) p.ticker: p};
  final total = <String, int>{};
  final trailing = <String, int>{};
  final names = <String, String>{};
  for (final a in activity.where((a) => a.kind == 'dividend')) {
    total[a.ticker] = (total[a.ticker] ?? 0) + a.amountCents;
    final d = dayOf(a.date);
    if (d.isAfter(since) && !d.isAfter(n)) trailing[a.ticker] = (trailing[a.ticker] ?? 0) + a.amountCents;
    if (a.name.isNotEmpty) names[a.ticker] = a.name;
  }
  final out = [
    for (final t in total.keys)
      HoldingDividends(
        ticker: t,
        name: _nameOf(held[t]?.name ?? names[t] ?? '', t),
        total: total[t]!,
        trailing12: trailing[t] ?? 0,
        costCents: held[t]?.costCents ?? 0,
        valueCents: held[t]?.valueCents ?? 0,
      ),
  ];
  return out..sort((a, b) => b.total.compareTo(a.total));
}

String _nameOf(String name, String ticker) =>
    name.isNotEmpty ? name : (ticker.isEmpty ? 'Unknown holding' : shortTicker(ticker));

/// One part of a split: what it is called, what it is worth and its share of the whole (0–1).
class Slice {
  const Slice(this.label, this.cents, this.share);
  final String label;
  final int cents;
  final double share;

  @override
  String toString() => 'Slice($label, $cents, ${share.toStringAsFixed(3)})';
}

/// Largest first; slices worth nothing are left out.
List<Slice> slices(Map<String, int> parts) {
  final total = parts.values.where((v) => v > 0).fold(0, (s, v) => s + v);
  if (total == 0) return const [];
  final out = [
    for (final MapEntry(key: k, value: v) in parts.entries)
      if (v > 0) Slice(k, v, v / total),
  ];
  return out..sort((a, b) => b.cents.compareTo(a.cents));
}

/// Keeps the [n] largest and adds the rest up as "Other".
List<Slice> topSlices(List<Slice> all, int n) {
  if (all.length <= n) return all;
  final rest = all.skip(n - 1);
  return [
    ...all.take(n - 1),
    Slice('Other', rest.fold(0, (s, x) => s + x.cents), rest.fold(0.0, (s, x) => s + x.share)),
  ];
}

Map<String, int> _sumBy(Iterable<BrokerPosition> positions, String Function(BrokerPosition) key) {
  final out = <String, int>{};
  for (final p in positions) {
    out.update(key(p), (v) => v + p.valueCents, ifAbsent: () => p.valueCents);
  }
  return out;
}

/// "VWCE_EQ" -> "VWCE", "AAPL_US_EQ" -> "AAPL"
String shortTicker(String ticker) => ticker.split('_').first;

/// The name to show for a position.
String positionName(BrokerPosition p) => _nameOf(p.name, p.ticker);

List<Slice> allocationByAsset(Iterable<BrokerPosition> positions) => slices(_sumBy(positions, positionName));

List<Slice> allocationByCurrency(Iterable<BrokerPosition> positions) =>
    slices(_sumBy(positions, (p) => p.currency.toUpperCase()));

List<Slice> allocationByType(Iterable<BrokerPosition> positions) =>
    slices(_sumBy(positions, (p) => guessAssetType(p.name, p.ticker)));

final _fundWords = RegExp(
  r'\bETFs?\b|UCITS|iShares|Vanguard|MSCI|S&P|Xtrackers|Amundi|SPDR|Lyxor|\bETC\b',
  caseSensitive: false,
);

/// "ETF" or "Stock", from words in the name. The broker does not say, so a fund with a plain name
/// counts as a stock.
String guessAssetType(String name, String ticker) => _fundWords.hasMatch('$name $ticker') ? 'ETF' : 'Stock';

/// One holding's value and cost over time.
class PositionHistory {
  const PositionHistory({required this.points, required this.cost, required this.complete});

  /// Value at each point; all but the last (today, from the broker) are rebuilt from trades.
  final List<ValuePoint> points;

  /// What the shares held at each point cost (average cost), aligned with [points].
  final List<int> cost;

  /// The trades add up to the quantity held now. When false, some trades are older than the
  /// history the broker returned and the early part of the line is too low.
  final bool complete;

  bool get approximate => points.any((p) => p.approximate);
}

/// [position]'s history rebuilt from its trades: at each trade day and month-end, the quantity
/// held times the last price it traded at, then today's value as the broker reports it. The
/// portfolio snapshots only hold account totals, so they cannot place a single holding; between
/// trades the line is approximate.
PositionHistory positionHistory(Iterable<InvestActivityData> activity, BrokerPosition position, {DateTime? now}) {
  final end = dayOf(now ?? DateTime.now());
  final trades = activity.where((a) => a.ticker == position.ticker && _isTrade(a)).toList()
    ..sort((a, b) => a.date.compareTo(b.date));
  final points = <ValuePoint>[];
  final cost = <int>[];
  var held = 0.0;
  if (trades.isNotEmpty && dayOf(trades.first.date).isBefore(end)) {
    final first = dayOf(trades.first.date);
    points.add(ValuePoint(DateTime(first.year, first.month, first.day - 1), 0, approximate: true));
    cost.add(0);
    final checks = <DateTime>{
      for (final t in trades) dayOf(t.date),
      for (var m = DateTime(first.year, first.month + 1, 0); m.isBefore(end); m = DateTime(m.year, m.month + 2, 0)) m,
    }.where((d) => d.isBefore(end)).toList()..sort();
    var unit = 0.0, basis = 0.0;
    var i = 0;
    for (final c in checks) {
      for (; i < trades.length && !dayOf(trades[i].date).isAfter(c); i++) {
        final t = trades[i];
        if (t.kind == 'buy') {
          held += t.quantity;
          basis += t.amountCents != 0 ? t.amountCents.abs() : t.quantity * t.price * 100;
        } else if (held > 1e-9) {
          basis -= basis * math.min(1, t.quantity / held);
          held -= t.quantity;
        }
        if (held <= 1e-9) held = basis = 0;
        unit = _unitCents(t);
      }
      points.add(ValuePoint(c, (held * unit).round(), approximate: true));
      cost.add(basis.round());
    }
  }
  // Trades on the closing day count toward completeness too.
  for (final t in trades.where((t) => !dayOf(t.date).isBefore(end))) {
    held += t.kind == 'buy' ? t.quantity : -t.quantity;
  }
  points.add(ValuePoint(end, position.valueCents));
  cost.add(position.costCents);
  final complete = (held - position.quantity).abs() <= math.max(1e-6, position.quantity.abs() * 1e-4);
  return PositionHistory(points: points, cost: cost, complete: complete);
}

/// The trades and dividends of one holding, newest first.
List<InvestActivityData> positionActivity(Iterable<InvestActivityData> activity, String ticker) =>
    activity.where((a) => a.ticker == ticker && (a.kind == 'buy' || a.kind == 'sell' || a.kind == 'dividend')).toList()
      ..sort((a, b) => b.date.compareTo(a.date));

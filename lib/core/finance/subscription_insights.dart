import 'dart:convert';

import 'package:drift/drift.dart' show QueryRow;

import '../db/database.dart';
import '../format.dart';
import 'forecast.dart' show DetectedRecurring, RecurringCadence;
import 'planner.dart' show detectedNotInSubscriptions;
import 'transfers.dart' show normalizeEntryDescription;

/// A look over the recurring items, the way a bank's "fixed costs" screen does it: what they cost
/// per month and per year, which went up in price, which have not been charged for a while, what
/// renews soon and which repeating payments are not kept yet.
///
/// Pure: rows and a clock in, numbers out. The Recurring screen computes it once per data change.

/// Raw setting: free trials as JSON `{subscription gid (or local id): end date ISO}`.
const trialsKey = 'wallet.trials';

/// Raw setting: repeating payments the person said are not subscriptions, as a JSON list of
/// normalised names.
const hiddenRecurringKey = 'wallet.recurring.hidden';

/// Average days in a month, for turning a billing period into days.
const _daysPerMonth = 30.44;

bool isOutgoingKind(EntryKind k) => k != EntryKind.income && k != EntryKind.transfer;

int _period(Subscription s) => s.periodMonths < 1 ? 1 : s.periodMonths;

/// What one item costs per month, spread over its billing period.
int monthlyEquivalent(Subscription s) => (s.amountCents / _period(s)).round();

/// What one item costs per year.
int yearlyEquivalent(Subscription s) => (s.amountCents * 12 / _period(s)).round();

// Trials.

Map<String, DateTime> parseTrials(String? raw) {
  if (raw == null || raw.trim().isEmpty) return {};
  try {
    final m = jsonDecode(raw);
    if (m is! Map) return {};
    return {
      for (final e in m.entries)
        if (DateTime.tryParse('${e.value}') case final d?) '${e.key}': dateOnly(d),
    };
  } catch (_) {
    return {};
  }
}

String encodeTrials(Map<String, DateTime> trials) {
  final keys = trials.keys.toList()..sort();
  return jsonEncode({for (final k in keys) k: dateOnly(trials[k]!).toIso8601String()});
}

/// The synced id of each recurring item, by local id. The sync layer adds the column; without it
/// this is empty and trials are kept by local id.
Future<Map<int, String>> subscriptionGids(AppDatabase db) async {
  try {
    return _gidMap(await db.customSelect('SELECT id, gid FROM subscriptions').get());
  } catch (_) {
    return const {};
  }
}

/// [subscriptionGids], again whenever the recurring items change.
Stream<Map<int, String>> watchSubscriptionGids(AppDatabase db) => db
    .customSelect('SELECT id, gid FROM subscriptions', readsFrom: {db.subscriptions})
    .watch()
    .map(_gidMap)
    .handleError((Object _) {});

Map<int, String> _gidMap(List<QueryRow> rows) => {
  for (final r in rows)
    if (r.read<String?>('gid') case final g? when g.isNotEmpty) r.read<int>('id'): g,
};

/// The trial end of item [id], looked up by its synced id first and its local id second.
DateTime? trialEndFor(int id, String? gid, Map<String, DateTime> trials) =>
    (gid == null ? null : trials[gid]) ?? trials['$id'];

/// [trials] with the end of item [id] set to [end], or removed when [end] is null.
Map<String, DateTime> withTrial(Map<String, DateTime> trials, int id, String? gid, DateTime? end) {
  final next = Map<String, DateTime>.from(trials)
    ..remove('$id')
    ..remove(gid);
  if (end != null) next[gid ?? '$id'] = dateOnly(end);
  return next;
}

/// Trial end per item id, for the items that have one.
Map<int, DateTime> trialEndsById(List<Subscription> subs, Map<int, String> gids, Map<String, DateTime> trials) {
  if (trials.isEmpty) return const {};
  return {for (final s in subs) s.id: ?trialEndFor(s.id, gids[s.id], trials)};
}

Set<String> parseHiddenRecurring(String? raw) {
  if (raw == null || raw.trim().isEmpty) return {};
  try {
    final l = jsonDecode(raw);
    return l is List ? {for (final x in l) '$x'} : {};
  } catch (_) {
    return {};
  }
}

String encodeHiddenRecurring(Set<String> names) => jsonEncode(names.toList()..sort());

/// The key a found payment is hidden by.
String hiddenKeyOf(DetectedRecurring d) => normalizeEntryDescription(d.merchant);

// Costs.

class CategoryCost {
  const CategoryCost(this.category, this.monthlyCents, this.count);
  final String category;
  final int monthlyCents;
  final int count;
}

class RecurringCosts {
  const RecurringCosts({
    required this.monthlyCents,
    required this.yearlyCents,
    required this.count,
    required this.byCategory,
    required this.incomeMonthlyCents,
  });

  /// Active outgoing items, each spread over its period.
  final int monthlyCents;
  final int yearlyCents;
  final int count;

  /// Largest first.
  final List<CategoryCost> byCategory;
  final int incomeMonthlyCents;
}

/// Totals over the active items. Items on a free trial are left out: they cost nothing yet.
RecurringCosts recurringCosts(List<Subscription> subs, {Set<int> onTrial = const {}}) {
  var monthly = 0, yearly = 0, count = 0, income = 0;
  final cat = <String, int>{}, catCount = <String, int>{};
  for (final s in subs) {
    if (!s.active || s.kind == EntryKind.transfer) continue;
    if (s.kind == EntryKind.income) {
      income += monthlyEquivalent(s);
      continue;
    }
    if (onTrial.contains(s.id)) continue;
    final m = monthlyEquivalent(s);
    monthly += m;
    yearly += yearlyEquivalent(s);
    count++;
    cat[s.category] = (cat[s.category] ?? 0) + m;
    catCount[s.category] = (catCount[s.category] ?? 0) + 1;
  }
  final byCategory = [for (final c in cat.keys) CategoryCost(c, cat[c]!, catCount[c]!)]
    ..sort((a, b) {
      final d = b.monthlyCents.compareTo(a.monthlyCents);
      return d != 0 ? d : a.category.compareTo(b.category);
    });
  return RecurringCosts(
    monthlyCents: monthly,
    yearlyCents: yearly,
    count: count,
    byCategory: byCategory,
    incomeMonthlyCents: income,
  );
}

// Price history.

class PricePoint {
  const PricePoint(this.date, this.cents);
  final DateTime date;
  final int cents;
}

class PriceRise {
  const PriceRise({required this.date, required this.oldCents, required this.newCents});
  final DateTime date;
  final int oldCents;
  final int newCents;
  int get diffCents => newCents - oldCents;

  /// Percent up, e.g. 12.5.
  double get percent => oldCents <= 0 ? 0 : diffCents * 100 / oldCents;
}

/// Both already through [normalizeEntryDescription].
bool _sameName(String x, String y) {
  if (x.isEmpty || y.isEmpty) return false;
  if (x == y) return true;
  return (x.length >= 4 && y.contains(x)) || (y.length >= 4 && x.contains(y));
}

/// Bank or hand-entered payments that look like item [s] by name or counterparty. Payments Ember
/// booked itself from the item are not included.
List<Entry> matchingPayments(Subscription s, List<Entry> entries) => _matching(s, _named(entries));

typedef _Named = ({Entry entry, String who, String note});

/// The payments that could belong to an item, oldest first, with their names made comparable once: a year of
/// payments is held against every item.
List<_Named> _named(List<Entry> entries) => [
  for (final e in entries)
    if (e.subscriptionId == null && isOutgoingKind(e.kind) && e.amountCents > 0)
      (entry: e, who: normalizeEntryDescription(e.counterparty), note: normalizeEntryDescription(e.note)),
]..sort((a, b) => a.entry.date.compareTo(b.entry.date));

List<Entry> _matching(Subscription s, List<_Named> payments) {
  final name = normalizeEntryDescription(s.name);
  return [
    for (final p in payments)
      if (_sameName(name, p.who) || _sameName(name, p.note)) p.entry,
  ];
}

/// What item [s] was charged over time, oldest first. Real payments are used when there are any;
/// otherwise the payments booked from the item.
List<PricePoint> priceHistory(Subscription s, List<Entry> entries) =>
    _priceHistory(s, entries, matchingPayments(s, entries));

List<PricePoint> _priceHistory(Subscription s, List<Entry> entries, List<Entry> seen) {
  var list = seen;
  if (list.isEmpty) {
    list = [
      for (final e in entries)
        if (e.subscriptionId == s.id) e,
    ]..sort((a, b) => a.date.compareTo(b.date));
  }
  return [for (final e in list) PricePoint(dateOnly(e.date), e.amountCents)];
}

/// Each time the price went up by at least 1%, oldest first.
List<PriceRise> priceRises(List<PricePoint> history) {
  final out = <PriceRise>[];
  for (var i = 1; i < history.length; i++) {
    final a = history[i - 1].cents, b = history[i].cents;
    if (b > a && (b - a) * 100 >= a) out.add(PriceRise(date: history[i].date, oldCents: a, newCents: b));
  }
  return out;
}

// The whole picture.

class RaisedPrice {
  const RaisedPrice(this.sub, this.rise);
  final Subscription sub;
  final PriceRise rise;
}

class QuietSubscription {
  const QuietSubscription(this.sub, this.lastSeen, this.days);
  final Subscription sub;
  final DateTime lastSeen;

  /// Days since the last payment.
  final int days;
}

class Renewal {
  const Renewal(this.sub, this.date, {this.trialEnds = false});
  final Subscription sub;
  final DateTime date;

  /// The free trial ends on [date]; the first payment follows.
  final bool trialEnds;
}

class SubscriptionInsights {
  const SubscriptionInsights({
    required this.costs,
    required this.renewals,
    required this.raised,
    required this.quiet,
    required this.found,
    required this.history,
    required this.trialEnds,
  });

  final RecurringCosts costs;

  /// The next payment of each active outgoing item in the coming 30 days, and trials ending then.
  final List<Renewal> renewals;

  /// Items whose price went up in the past year, latest rise each, newest first.
  final List<RaisedPrice> raised;

  /// Kept items with no payment for over one and a half periods. Maybe cancelled.
  final List<QuietSubscription> quiet;

  /// Repeating payments found in the bank history that are not kept yet.
  final List<DetectedRecurring> found;

  /// Price history per item id.
  final Map<int, List<PricePoint>> history;

  /// Trial end per item id.
  final Map<int, DateTime> trialEnds;

  static const empty = SubscriptionInsights(
    costs: RecurringCosts(monthlyCents: 0, yearlyCents: 0, count: 0, byCategory: [], incomeMonthlyCents: 0),
    renewals: [],
    raised: [],
    quiet: [],
    found: [],
    history: {},
    trialEnds: {},
  );
}

/// Works out everything on the Recurring screen. [entries] should hold about a year of payments.
SubscriptionInsights buildSubscriptionInsights({
  required List<Subscription> subs,
  required List<Entry> entries,
  required DateTime now,
  Map<String, DateTime> trials = const {},
  Map<int, String> gids = const {},
  Set<String> hidden = const {},
  int days = 30,
}) {
  final today = dateOnly(now);
  final end = addDays(today, days);
  final trialEnds = trialEndsById(subs, gids, trials);
  final costs = recurringCosts(
    subs,
    onTrial: {
      for (final e in trialEnds.entries)
        if (!e.value.isBefore(today)) e.key,
    },
  );

  final renewals = <Renewal>[];
  final raised = <RaisedPrice>[];
  final quiet = <QuietSubscription>[];
  final history = <int, List<PricePoint>>{};
  final yearAgo = addMonths(today, -12);
  final payments = _named(entries);

  for (final s in subs) {
    if (!isOutgoingKind(s.kind)) continue;
    final seen = _matching(s, payments);
    final points = _priceHistory(s, entries, seen);
    if (points.isNotEmpty) history[s.id] = points;
    if (!s.active) continue;

    final trialEnd = trialEnds[s.id];
    if (trialEnd != null && !trialEnd.isBefore(today) && trialEnd.isBefore(end)) {
      renewals.add(Renewal(s, trialEnd, trialEnds: true));
    } else {
      final next = dateOnly(s.nextDate);
      var d = next;
      for (var i = 1; i < 400 && d.isBefore(today); i++) {
        d = addMonths(next, _period(s) * i);
      }
      if (d.isBefore(end)) renewals.add(Renewal(s, d));
    }

    final rises = priceRises(points);
    if (rises.isNotEmpty && !rises.last.date.isBefore(yearAgo)) raised.add(RaisedPrice(s, rises.last));

    // Only items seen in real payments before can go quiet; hand-kept ones never had any.
    if (seen.isNotEmpty && trialEnd == null) {
      final last = dateOnly(seen.last.date);
      final since = daysBetween(last, today);
      if (since > _period(s) * _daysPerMonth * 1.5) quiet.add(QuietSubscription(s, last, since));
    }
  }
  renewals.sort((a, b) => a.date.compareTo(b.date));
  raised.sort((a, b) => b.rise.date.compareTo(a.rise.date));
  quiet.sort((a, b) => b.days.compareTo(a.days));

  final found = [
    for (final d in detectedNotInSubscriptions(entries, subs))
      if (isOutgoingKind(d.kind) &&
          d.cadence != RecurringCadence.weekly &&
          !hidden.contains(hiddenKeyOf(d)) &&
          // Still going: the last one is no older than one and a half periods.
          daysBetween(dateOnly(d.lastDate), today) <= d.periodMonths * _daysPerMonth * 1.5)
        d,
  ];

  return SubscriptionInsights(
    costs: costs,
    renewals: renewals,
    raised: raised,
    quiet: quiet,
    found: found,
    history: history,
    trialEnds: trialEnds,
  );
}

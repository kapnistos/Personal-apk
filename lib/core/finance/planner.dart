import '../db/database.dart';
import '../format.dart';
import 'booked_match.dart' show bookedDaysApart;
import 'forecast.dart';
import 'own_transfers.dart';
import 'transfers.dart' show normalizeEntryDescription;
import 'your_share.dart';

/// Planning ahead: when the next salary lands, what is due before then, and how much is left to spend.
///
/// Everything here is pure: it takes rows and a clock and returns numbers, so screens compute it once
/// per data change and tests can pin every case.

/// Raw AppSettings key: cents the person wants kept aside until payday (savings they plan to make).
const planKeepAsideKey = 'money.plan.keep';

/// +1 for money in, -1 for money out, 0 for moves between own accounts.
int _sign(EntryKind k) => switch (k) {
  EntryKind.income => 1,
  EntryKind.transfer => 0,
  _ => -1,
};

/// The next salary (or other main income), found from recurring items or from history.
class Payday {
  const Payday({required this.next, required this.name, required this.amountCents, required this.dayOfMonth, this.sub});

  /// The date the money is expected, at midnight.
  final DateTime next;
  final String name;
  final int amountCents;

  /// The usual day of the month it comes in.
  final int dayOfMonth;

  /// Set when it comes from a recurring item the person keeps.
  final Subscription? sub;
}

/// Moves [d] forward by [months] (or a week when [months] is 0) until it is on or after [today].
///
/// [first] is the first step that counts: 1 when [d] itself has already happened.
DateTime _rollForward(DateTime d, int months, DateTime today, {int first = 0}) {
  final start = dateOnly(d);
  // Counted from the start, not from the last step: the 31st is the 31st again after February.
  DateTime at(int i) => months <= 0 ? addDays(start, 7 * i) : addMonths(start, months * i);
  var i = first;
  while (i < 1200 && at(i).isBefore(today)) {
    i++;
  }
  return at(i);
}

bool _sameThing(String a, String b) {
  final x = normalizeEntryDescription(a), y = normalizeEntryDescription(b);
  if (x.isEmpty || y.isEmpty) return false;
  if (x == y) return true;
  return (x.length >= 4 && y.contains(x)) || (y.length >= 4 && x.contains(y));
}

/// Recurring patterns in [entries] that are not already kept as recurring items in [subs].
/// Entries booked from a recurring item are left out before looking.
List<DetectedRecurring> detectedNotInSubscriptions(List<Entry> entries, List<Subscription> subs) {
  final loose = [
    for (final e in entries)
      if (e.subscriptionId == null) e,
  ];
  return [
    for (final d in detectRecurringPayments(loose))
      if (!subs.any((s) => _sameThing(s.name, d.merchant))) d,
  ];
}

/// The largest recurring income and when it next comes in. Null when there is none.
///
/// Looks at active income items first, then income patterns found in [entries], then the last
/// "Salary" entry of the past 45 days (assumed to repeat a month later).
Payday? detectPayday({
  required List<Entry> entries,
  required List<Subscription> subs,
  required DateTime now,
  List<DetectedRecurring>? detected,
}) {
  final today = dateOnly(now);
  final candidates = <Payday>[];
  for (final s in subs) {
    if (!s.active || s.kind != EntryKind.income || s.amountCents <= 0) continue;
    final period = s.periodMonths < 1 ? 1 : s.periodMonths;
    // A yearly bonus is not a payday.
    if (period > 1) continue;
    final next = _rollForward(s.nextDate, period, today);
    candidates.add(Payday(next: next, name: s.name, amountCents: s.amountCents, dayOfMonth: s.nextDate.day, sub: s));
  }
  for (final d in detected ?? detectedNotInSubscriptions(entries, subs)) {
    if (d.kind != EntryKind.income || d.cadence != RecurringCadence.monthly) continue;
    // Stopped coming: the last one is more than two months old.
    if (daysBetween(dateOnly(d.lastDate), today) > 70) continue;
    final next = _rollForward(d.lastDate, 1, today, first: 1);
    candidates.add(Payday(next: next, name: d.merchant, amountCents: d.averageCents, dayOfMonth: d.lastDate.day));
  }
  if (candidates.isEmpty) {
    Entry? last;
    for (final e in entries) {
      if (e.kind != EntryKind.income || e.category != 'Salary') continue;
      final age = daysBetween(dateOnly(e.date), today);
      if (age < 0 || age > 45) continue;
      if (last == null || e.date.isAfter(last.date)) last = e;
    }
    if (last == null) return null;
    final name = last.counterparty.trim().isNotEmpty
        ? last.counterparty.trim()
        : (last.note.trim().isNotEmpty ? last.note.trim() : 'Salary');
    return Payday(
      next: _rollForward(last.date, 1, today, first: 1),
      name: name,
      amountCents: last.amountCents,
      dayOfMonth: last.date.day,
    );
  }
  candidates.sort((a, b) {
    final c = b.amountCents.compareTo(a.amountCents);
    if (c != 0) return c;
    // Same amount: a kept item before a guess, then the sooner one.
    if ((a.sub == null) != (b.sub == null)) return a.sub == null ? 1 : -1;
    return a.next.compareTo(b.next);
  });
  return candidates.first;
}

/// One payment or income expected on a day.
class UpcomingPayment {
  const UpcomingPayment({
    required this.date,
    required this.name,
    required this.amountCents,
    required this.kind,
    required this.account,
    this.sub,
  });

  final DateTime date;
  final String name;

  /// Always positive; [kind] says the direction.
  final int amountCents;
  final EntryKind kind;
  final String account;

  /// The recurring item it comes from; null when it was found in the history.
  final Subscription? sub;

  bool get isIncome => kind == EntryKind.income;
  bool get detected => sub == null;

  /// Signed: positive in, negative out.
  int get signedCents => _sign(kind) * amountCents;

  /// Stable across runs: the item and the day.
  String get key => '${sub != null ? 'sub${sub!.id}' : normalizeEntryDescription(name)}:${dayKeyOf(date)}';
}

/// yyyy-mm-dd of [d].
String dayKeyOf(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// What comes in and goes out from today through the next [days] days, soonest first: active recurring
/// items on their dates, plus recurring patterns from the history that are not kept as items yet.
List<UpcomingPayment> upcomingPayments({
  required List<Entry> entries,
  required List<Subscription> subs,
  required DateTime now,
  int days = 30,
  List<DetectedRecurring>? detected,
}) {
  final today = dateOnly(now);
  final end = addDays(today, days);
  final out = <UpcomingPayment>[];
  for (final s in subs) {
    if (!s.active || s.kind == EntryKind.transfer || s.amountCents <= 0) continue;
    final period = s.periodMonths < 1 ? 1 : s.periodMonths;
    var d = dateOnly(s.nextDate);
    for (var i = 0; i < 1200 && d.isBefore(end); i++) {
      if (!d.isBefore(today)) {
        out.add(
          UpcomingPayment(date: d, name: s.name, amountCents: s.amountCents, kind: s.kind, account: s.account, sub: s),
        );
      }
      d = addMonths(dateOnly(s.nextDate), period * (i + 1));
    }
  }
  for (final r in detected ?? detectedNotInSubscriptions(entries, subs)) {
    final step = switch (r.cadence) {
      RecurringCadence.weekly => 0,
      RecurringCadence.monthly => 1,
      RecurringCadence.yearly => 12,
    };
    // Stale: more than two periods without it.
    final maxAge = switch (r.cadence) {
      RecurringCadence.weekly => 21,
      RecurringCadence.monthly => 70,
      RecurringCadence.yearly => 760,
    };
    if (daysBetween(dateOnly(r.lastDate), today) > maxAge) continue;
    final last = dateOnly(r.lastDate);
    DateTime at(int i) => step == 0 ? addDays(last, 7 * i) : addMonths(last, step * i);
    void add(DateTime day) => out.add(
      UpcomingPayment(date: day, name: r.merchant, amountCents: r.averageCents, kind: r.kind, account: r.account),
    );
    // Expected a day or so ago and not seen yet (a weekend, a slow bank): the bill is still to come, so it is not
    // free to spend.
    if (r.kind != EntryKind.income && at(1).isBefore(today) && !at(1).isBefore(addDays(today, -bookedDaysApart))) {
      add(today);
    }
    var i = 1;
    while (i < 1200 && at(i).isBefore(today)) {
      i++;
    }
    for (var n = 0; n < 10 && at(i).isBefore(end); n++, i++) {
      add(at(i));
    }
  }
  out.sort((a, b) {
    final c = a.date.compareTo(b.date);
    if (c != 0) return c;
    return b.amountCents.compareTo(a.amountCents);
  });
  return out;
}

/// What a non-broker account with a known balance holds at [now]: the balance set on it plus
/// every entry booked to it since.
int spendableBalance(List<Account> accounts, List<Entry> entries, DateTime now) {
  var total = 0;
  final byName = <String, Account>{
    for (final a in accounts)
      if (a.balanceAt != null && a.kind != 'broker') a.name.trim().toLowerCase(): a,
  };
  for (final a in byName.values) {
    total += a.balanceCents;
  }
  for (final e in entries) {
    final a = byName[e.account.trim().toLowerCase()];
    if (a == null) continue;
    if (e.date.isAfter(a.balanceAt!) && !e.date.isAfter(now)) total += _sign(e.kind) * e.amountCents;
  }
  return total;
}

/// Everyday spending per day over the last [days] days: expenses and taxes that are not booked from
/// a recurring item and not a move between own accounts.
///
/// Bills the plan already counts on their own day are left out too: payments of the kept items [subs] that came in
/// through the bank, and the patterns in [detected]. Rent would otherwise go off twice.
int usualDailySpend(
  List<Entry> entries,
  DateTime now, {
  int days = 90,
  List<Subscription> subs = const [],
  List<DetectedRecurring> detected = const [],
}) {
  final paysKept = paymentMatcher(subs);
  final found = {
    for (final d in detected)
      if (d.kind != EntryKind.income) normalizeEntryDescription(d.merchant),
  };
  final today = dateOnly(now);
  final from = addDays(today, -days);
  final transferIds = ownTransferIds(entries);
  var total = 0;
  DateTime? first;
  for (final e in entries) {
    if (e.date.isBefore(from) || !e.date.isBefore(today)) continue;
    if (e.kind != EntryKind.expense && e.kind != EntryKind.tax) continue;
    if (e.subscriptionId != null || transferIds.contains(e.id)) continue;
    if (first == null || e.date.isBefore(first)) first = e.date;
    final who = e.counterparty.trim().isNotEmpty ? e.counterparty : e.note;
    if (found.contains(normalizeEntryDescription(who)) || paysKept(e)) continue;
    total += countedCents(e);
  }
  if (first == null) return 0;
  // A short history counts over the days it covers, at least two weeks.
  final span = daysBetween(dateOnly(first), today).clamp(14, days);
  return (total / span).round();
}

/// The plan until the next payday (or the end of the month when there is no payday).
class PaydayPlan {
  const PaydayPlan({
    required this.today,
    required this.payday,
    required this.until,
    required this.balanceCents,
    required this.hasBalance,
    required this.billsBeforeCents,
    required this.incomeBeforeCents,
    required this.keepAsideCents,
    required this.usualDailyCents,
    required this.upcoming,
    required this.curve,
  });

  final DateTime today;
  final Payday? payday;

  /// The day the plan runs to: payday, or the first of next month.
  final DateTime until;

  /// The salary is expected today. The plan then runs on to the first of next month.
  bool get paydayToday => payday != null && payday!.next == today;

  /// What the everyday accounts hold now.
  final int balanceCents;

  /// False when no account has a balance set; the figures then start from zero.
  final bool hasBalance;

  /// Recurring payments still to leave before [until].
  final int billsBeforeCents;

  /// Other income expected before [until] (not counted as spendable).
  final int incomeBeforeCents;
  final int keepAsideCents;

  /// Typical everyday spending per day, used for the projected balance.
  final int usualDailyCents;

  /// The next 30 days.
  final List<UpcomingPayment> upcoming;

  /// Projected balance at the end of each day from today to the day before [until], spending like usual.
  final List<int> curve;

  /// Left to spend until payday: balance, less bills before then, less what is kept aside.
  int get safeCents => balanceCents - billsBeforeCents - keepAsideCents;

  /// Days left, today included, before [until].
  int get daysLeft => daysBetween(today, until).clamp(1, 400);

  /// Per day, never below zero.
  int get perDayCents => safeCents <= 0 ? 0 : safeCents ~/ daysLeft;

  /// The balance just before payday lands, if spending goes as usual.
  int get projectedOnPaydayCents => curve.isEmpty ? balanceCents : curve.last;

  /// Items due before [until].
  Iterable<UpcomingPayment> get beforePayday => upcoming.where((u) => u.date.isBefore(until));
}

/// Builds the plan. [entries] should cover the last year or so.
PaydayPlan buildPaydayPlan({
  required List<Account> accounts,
  required List<Entry> entries,
  required List<Subscription> subs,
  required DateTime now,
  int keepAsideCents = 0,
}) {
  final today = dateOnly(now);
  final detected = detectedNotInSubscriptions(entries, subs);
  final payday = detectPayday(entries: entries, subs: subs, now: now, detected: detected);
  final upcoming = upcomingPayments(entries: entries, subs: subs, now: now, detected: detected);
  final until = payday != null && payday.next.isAfter(today) ? payday.next : DateTime(today.year, today.month + 1);
  final balance = spendableBalance(accounts, entries, now);
  final hasBalance = accounts.any((a) => a.balanceAt != null && a.kind != 'broker');

  var bills = 0, income = 0;
  final byDay = <int, int>{};
  for (final u in upcoming) {
    if (!u.date.isBefore(until)) continue;
    // Payday's own money is not spendable before it lands.
    if (payday != null && u.isIncome && dateOnly(u.date) == payday.next) continue;
    if (u.isIncome) {
      income += u.amountCents;
    } else {
      bills += u.amountCents;
    }
    final i = daysBetween(today, u.date);
    byDay[i] = (byDay[i] ?? 0) + u.signedCents;
  }

  final daily = usualDailySpend(entries, now, subs: subs, detected: detected);
  final days = daysBetween(today, until).clamp(1, 400);
  final curve = <int>[];
  var running = balance;
  for (var i = 0; i < days; i++) {
    running += (byDay[i] ?? 0) - daily;
    curve.add(running);
  }

  return PaydayPlan(
    today: today,
    payday: payday,
    until: until,
    balanceCents: balance,
    hasBalance: hasBalance,
    billsBeforeCents: bills,
    incomeBeforeCents: income,
    keepAsideCents: keepAsideCents < 0 ? 0 : keepAsideCents,
    usualDailyCents: daily,
    upcoming: upcoming,
    curve: curve,
  );
}

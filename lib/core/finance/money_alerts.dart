import 'dart:convert';

import 'package:drift/drift.dart' show ComparableExpr;
import 'package:flutter/foundation.dart' show debugPrint;

import '../automations.dart' show AutomationSettings;
import '../db/database.dart';
import '../format.dart';
import '../notification_ids.dart';
import '../reminders.dart';
import 'bank_consent.dart';
import 'forecast.dart'
    show BudgetAlert, budgetAlertLevel, categoryBudgetsKey, mergeCategoryBudgets, parseCategoryBudgets;
import 'planner.dart';
import 'subscription_insights.dart' show parseTrials, subscriptionGids, trialEndsById, trialsKey;
import 'own_transfers.dart';
import 'transfers.dart' show normalizeEntryDescription;
import 'your_share.dart';

/// Money alerts, in the spirit of a bank app's push messages: a large payment, an account running low,
/// a bill due tomorrow, a budget at 80% or over, a recurring payment that changed its price, a free
/// trial about to end (two days before and on the day, under the bills switch), a bank's access
/// about to end (a week before and the day before; always on, since missing it stops the syncing).
///
/// They are worked out after each finance sync (and when the Plan ahead screen asks), kept in a short
/// in-app list and, the first time each one appears, shown as a notification.

/// Raw key: the switches and thresholds, as JSON.
const moneyAlertsKey = 'money.alerts';

/// Raw key: the in-app list, newest first, at most [moneyAlertsLogMax].
const moneyAlertsLogKey = 'money.alerts.log';

/// Raw key: ids already raised, so nothing is said twice.
const moneyAlertsSeenKey = 'money.alerts.seen';

const moneyAlertsLogMax = 100;
const _seenMax = 600;

enum MoneyAlertKind { large, low, bill, budget, change, trial, consent }

class MoneyAlertSettings {
  const MoneyAlertSettings({
    this.large = true,
    this.low = true,
    this.bills = true,
    this.budgets = true,
    this.changes = true,
    this.largeCents = 25000,
    this.lowCents = 10000,
  });

  final bool large;
  final bool low;
  final bool bills;
  final bool budgets;
  final bool changes;

  /// A payment or income at least this big is "large".
  final int largeCents;

  /// An account below this is "low".
  final int lowCents;

  factory MoneyAlertSettings.parse(String? raw) {
    const d = MoneyAlertSettings();
    if (raw == null || raw.trim().isEmpty) return d;
    try {
      final m = jsonDecode(raw);
      if (m is! Map) return d;
      bool b(String k, bool def) => m[k] is bool ? m[k] as bool : def;
      int c(String k, int def) {
        final v = m[k];
        final n = v is num ? v.round() : int.tryParse('$v');
        return n == null || n < 0 ? def : n;
      }

      return MoneyAlertSettings(
        large: b('large', d.large),
        low: b('low', d.low),
        bills: b('bills', d.bills),
        budgets: b('budgets', d.budgets),
        changes: b('changes', d.changes),
        largeCents: c('largeCents', d.largeCents),
        lowCents: c('lowCents', d.lowCents),
      );
    } catch (_) {
      return d;
    }
  }

  String encode() => jsonEncode({
    'large': large,
    'low': low,
    'bills': bills,
    'budgets': budgets,
    'changes': changes,
    'largeCents': largeCents,
    'lowCents': lowCents,
  });

  MoneyAlertSettings copyWith({
    bool? large,
    bool? low,
    bool? bills,
    bool? budgets,
    bool? changes,
    int? largeCents,
    int? lowCents,
  }) => MoneyAlertSettings(
    large: large ?? this.large,
    low: low ?? this.low,
    bills: bills ?? this.bills,
    budgets: budgets ?? this.budgets,
    changes: changes ?? this.changes,
    largeCents: largeCents ?? this.largeCents,
    lowCents: lowCents ?? this.lowCents,
  );
}

class MoneyAlert {
  const MoneyAlert({
    required this.id,
    required this.time,
    required this.kind,
    required this.title,
    required this.text,
    this.read = false,
  });

  /// Stable: the same thing always gets the same id.
  final String id;
  final DateTime time;
  final MoneyAlertKind kind;

  /// Short, for the notification title.
  final String title;
  final String text;
  final bool read;

  MoneyAlert markRead() => MoneyAlert(id: id, time: time, kind: kind, title: title, text: text, read: true);

  Map<String, Object> toJson() => {
    'id': id,
    'time': time.toIso8601String(),
    'kind': kind.name,
    'title': title,
    'text': text,
    'read': read,
  };

  static MoneyAlert? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], time = DateTime.tryParse('${j['time']}'), text = j['text'];
    if (id is! String || time == null || text is! String) return null;
    return MoneyAlert(
      id: id,
      time: time,
      kind: MoneyAlertKind.values.asNameMap()['${j['kind']}'] ?? MoneyAlertKind.large,
      title: j['title'] is String ? j['title'] as String : text,
      text: text,
      read: j['read'] == true,
    );
  }
}

List<MoneyAlert> parseAlertLog(String? raw) {
  if (raw == null || raw.isEmpty) return [];
  try {
    final l = jsonDecode(raw);
    if (l is! List) return [];
    return [for (final j in l) ?MoneyAlert.fromJson(j)];
  } catch (_) {
    return [];
  }
}

String encodeAlertLog(List<MoneyAlert> log) => jsonEncode([for (final a in log) a.toJson()]);

List<String> parseSeen(String? raw) {
  if (raw == null || raw.isEmpty) return [];
  try {
    final l = jsonDecode(raw);
    return l is List ? [for (final x in l) '$x'] : [];
  } catch (_) {
    return [];
  }
}

String _pct(int spent, int limit) => '${(spent * 100 / limit).floor()}%';

/// Everything worth saying right now, each with a stable id. Pure; [apply] decides what is new.
List<MoneyAlert> evaluateMoneyAlerts({
  required MoneyAlertSettings settings,
  required List<Account> accounts,
  required List<Entry> entries,
  required List<Subscription> subs,
  required Map<String, int> budgets,
  required DateTime now,
  String currency = 'EUR',
  List<UpcomingPayment>? upcoming,
  Map<int, DateTime> trialEnds = const {},
  List<FinConnection> connections = const [],
}) {
  final today = dateOnly(now);
  String m(int c) => money(c, currency);
  final out = <MoneyAlert>[];
  // A look over the whole year, so only once and only when a rule needs it.
  late final own = ownTransferIds(entries);

  if (settings.large && settings.largeCents > 0) {
    final from = addDays(today, -2);
    for (final e in entries) {
      if (e.kind == EntryKind.transfer || own.contains(e.id) || e.amountCents < settings.largeCents) continue;
      if (e.date.isBefore(from) || e.date.isAfter(now)) continue;
      final who = e.counterparty.trim().isNotEmpty ? e.counterparty.trim() : e.note.trim();
      final incoming = e.kind == EntryKind.income;
      out.add(
        MoneyAlert(
          id: 'large:${e.importKey ?? e.id}',
          time: now,
          kind: MoneyAlertKind.large,
          title: incoming ? 'Large payment in' : 'Large payment',
          text: incoming
              ? '${m(e.amountCents)} came in${who.isEmpty ? '' : ' from $who'}'
              : '${m(e.amountCents)} went out${who.isEmpty ? '' : ' to $who'}',
        ),
      );
    }
  }

  if (settings.low && settings.lowCents > 0) {
    for (final a in accounts) {
      if (a.balanceAt == null || a.kind == 'broker') continue;
      final balance = spendableBalance([a], entries, now);
      if (balance >= settings.lowCents) continue;
      out.add(
        MoneyAlert(
          id: 'low:${a.id}',
          time: now,
          kind: MoneyAlertKind.low,
          title: '${a.name} is running low',
          text: '${a.name} is at ${m(balance)}, below ${m(settings.lowCents)}',
        ),
      );
    }
  }

  if (settings.bills) {
    final tomorrow = addDays(today, 1);
    for (final u in upcoming ?? upcomingPayments(entries: entries, subs: subs, now: now, days: 2)) {
      if (u.isIncome || dateOnly(u.date) != tomorrow) continue;
      out.add(
        MoneyAlert(
          id: 'bill:${u.key}',
          time: now,
          kind: MoneyAlertKind.bill,
          title: 'Due tomorrow',
          text: '${u.name}, ${m(u.amountCents)}${u.account.isEmpty ? '' : ' from ${u.account}'}',
        ),
      );
    }
  }

  if (settings.bills && trialEnds.isNotEmpty) {
    for (final s in subs) {
      final end = trialEnds[s.id];
      if (end == null || !s.active) continue;
      final left = daysBetween(today, dateOnly(end));
      // Checks run after each sync, not at a set hour, so "two days before" also covers the day after.
      if (left < 0 || left > 2) continue;
      final day = '${end.year}-${end.month.toString().padLeft(2, '0')}-${end.day.toString().padLeft(2, '0')}';
      out.add(
        MoneyAlert(
          id: '${left == 0 ? 'trial0' : 'trial2'}:${s.id}:$day',
          time: now,
          kind: MoneyAlertKind.trial,
          title: left == 0 ? 'Free trial ends today' : 'Free trial ends ${left == 1 ? 'tomorrow' : 'in 2 days'}',
          text: left == 0
              ? '${s.name} starts charging ${m(s.amountCents)}. Cancel today if you do not want it.'
              : '${s.name} will charge ${m(s.amountCents)} after the trial. Cancel before then if you do not want it.',
        ),
      );
    }
  }

  for (final c in connections) {
    if (c.validUntil == null || c.status == 'expired') continue;
    final left = consentDaysLeft(c, now);
    // Checks run after each sync, not at a set hour: the week-before alert covers 7 down to 2 days,
    // the day-before one 1 and 0, each said once per consent (its end date is in the id).
    if (left < 0 || left > consentWarnDays) continue;
    final soon = left <= 1;
    final end = dateOnly(c.validUntil!.toLocal());
    final day = '${end.year}-${end.month.toString().padLeft(2, '0')}-${end.day.toString().padLeft(2, '0')}';
    out.add(
      MoneyAlert(
        id: '${soon ? 'consent1' : 'consent7'}:${c.id}:$day',
        time: now,
        kind: MoneyAlertKind.consent,
        title: bankAccessEndsText(c.institution, left),
        text: 'Reconnect on your computer in Wallet → Connections to keep ${c.institution} syncing.',
      ),
    );
  }

  if (settings.budgets && budgets.isNotEmpty) {
    final month = DateTime(today.year, today.month);
    final monthKey = '${month.year}-${month.month.toString().padLeft(2, '0')}';
    final spent = <String, int>{};
    for (final e in entries) {
      if (_isOut(e.kind) && !own.contains(e.id) && !e.date.isBefore(month) && !e.date.isAfter(now)) {
        spent[e.category] = (spent[e.category] ?? 0) + countedCents(e);
      }
    }
    final cats = budgets.keys.toList()..sort();
    for (final c in cats) {
      final limit = budgets[c]!;
      final s = spent[c] ?? 0;
      switch (budgetAlertLevel(s, limit)) {
        case BudgetAlert.over100:
          out.add(
            MoneyAlert(
              id: 'budget100:$c:$monthKey',
              time: now,
              kind: MoneyAlertKind.budget,
              title: 'Over budget',
              text: '$c: ${m(s)} of ${m(limit)} this month',
            ),
          );
        case BudgetAlert.warn80:
          out.add(
            MoneyAlert(
              id: 'budget80:$c:$monthKey',
              time: now,
              kind: MoneyAlertKind.budget,
              title: '$c budget ${_pct(s, limit)} used',
              text: '$c: ${m(s)} of ${m(limit)} this month',
            ),
          );
        case BudgetAlert.none:
          break;
      }
    }
  }

  if (settings.changes) {
    final from = addDays(today, -45);
    final recent = [
      for (final e in entries)
        if (e.subscriptionId == null && _isOut(e.kind) && !e.date.isBefore(from) && !e.date.isAfter(now))
          (e, normalizeEntryDescription(e.counterparty.trim().isNotEmpty ? e.counterparty : e.note)),
    ];
    for (final s in subs) {
      if (!s.active || s.kind == EntryKind.income || s.kind == EntryKind.transfer) continue;
      final name = normalizeEntryDescription(s.name);
      if (name.length < 3) continue;
      Entry? last;
      for (final (e, who) in recent) {
        if (who.isEmpty || !(who == name || who.contains(name))) continue;
        if (last == null || e.date.isAfter(last.date)) last = e;
      }
      if (last == null) continue;
      final diff = last.amountCents - s.amountCents;
      if (diff.abs() < 50 || diff.abs() * 100 < s.amountCents) continue;
      out.add(
        MoneyAlert(
          id: 'change:${s.id}:${last.importKey ?? last.id}',
          time: now,
          kind: MoneyAlertKind.change,
          title: diff > 0 ? '${s.name} costs more' : '${s.name} costs less',
          text: '${s.name} charged ${m(last.amountCents)}, it was ${m(s.amountCents)}',
        ),
      );
    }
  }
  return out;
}

bool _isOut(EntryKind k) => k == EntryKind.expense || k == EntryKind.subscription || k == EntryKind.tax;

/// The outcome of [applyAlerts].
class AlertUpdate {
  const AlertUpdate(this.log, this.seen, this.fresh);

  /// Newest first, at most [moneyAlertsLogMax].
  final List<MoneyAlert> log;
  final List<String> seen;

  /// Alerts raised for the first time in this run.
  final List<MoneyAlert> fresh;
}

/// Adds the alerts not raised before to [log]. A low-balance alert is forgotten once the account
/// is back above the line, so the next dip is told again.
AlertUpdate applyAlerts(List<MoneyAlert> log, List<String> seen, List<MoneyAlert> candidates) {
  final seenSet = seen.toSet();
  final fresh = <MoneyAlert>[];
  for (final a in candidates) {
    if (seenSet.contains(a.id) || fresh.any((f) => f.id == a.id)) continue;
    fresh.add(a);
  }
  final activeLow = {
    for (final a in candidates)
      if (a.kind == MoneyAlertKind.low) a.id,
  };
  final nextSeen = [
    for (final id in seen)
      if (!id.startsWith('low:') || activeLow.contains(id)) id,
    for (final a in fresh) a.id,
  ];
  final trimmedSeen = nextSeen.length > _seenMax ? nextSeen.sublist(nextSeen.length - _seenMax) : nextSeen;
  final nextLog = [...fresh.reversed, ...log];
  return AlertUpdate(
    nextLog.length > moneyAlertsLogMax ? nextLog.sublist(0, moneyAlertsLogMax) : nextLog,
    trimmedSeen,
    fresh,
  );
}

/// A notification id for an alert, stable and clear of the ids reminders use.
int alertNotificationId(String id) {
  var h = 0x811c9dc5;
  for (final c in id.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0x7fffffff;
  }
  return moneyAlertIds + h % 90000;
}

/// Works out the alerts, stores the new ones and shows each as a notification. Returns the new ones.
///
/// The very first run only records what is already true, without notifications, so turning
/// this on does not bring a flood.
Future<List<MoneyAlert>> checkMoneyAlerts(AppDatabase db, {DateTime? now, bool notify = true}) async {
  final n = now ?? DateTime.now();
  final raw = await db.readSettings();
  final settings = MoneyAlertSettings.parse(raw[moneyAlertsKey]);
  final accounts = await db.select(db.accounts).get();
  final from = DateTime(n.year - 1, n.month, n.day);
  final entries = await (db.select(db.entries)..where((e) => e.date.isBiggerOrEqualValue(from))).get();
  final subs = await db.select(db.subscriptions).get();
  final budgetRows = await db.select(db.budgets).get();
  final budgets = mergeCategoryBudgets(parseCategoryBudgets(raw[categoryBudgetsKey]), budgetRows);
  final trials = parseTrials(raw[trialsKey]);
  final gids = trials.isEmpty ? const <int, String>{} : await subscriptionGids(db);
  await ownTransfersReady();
  final candidates = evaluateMoneyAlerts(
    settings: settings,
    accounts: accounts,
    entries: entries,
    subs: subs,
    budgets: budgets,
    now: n,
    currency: raw['currency'] ?? 'EUR',
    trialEnds: trialEndsById(subs, gids, trials),
    connections: await db.select(db.finConnections).get(),
  );
  final firstRun = raw[moneyAlertsSeenKey] == null;
  final update = applyAlerts(parseAlertLog(raw[moneyAlertsLogKey]), parseSeen(raw[moneyAlertsSeenKey]), candidates);
  await db.writeSetting(moneyAlertsSeenKey, jsonEncode(update.seen));
  if (update.fresh.isNotEmpty) await db.writeSetting(moneyAlertsLogKey, encodeAlertLog(update.log));
  if (notify && !firstRun && update.fresh.isNotEmpty) {
    // Bill reminders for kept recurring items already come from the automations the evening before.
    final billsCovered = AutomationSettings(raw).bills;
    for (final a in update.fresh) {
      if (a.kind == MoneyAlertKind.bill && billsCovered && a.id.startsWith('bill:sub')) continue;
      try {
        await Reminders.instance.showNow(alertNotificationId(a.id), a.title, a.text);
      } catch (e) {
        debugPrint('money alert: $e');
      }
    }
  }
  return update.fresh;
}

/// Marks one alert (or every alert, when [id] is null) as read.
Future<void> markAlertsRead(AppDatabase db, {String? id}) async {
  final raw = await db.readSettings();
  final log = parseAlertLog(raw[moneyAlertsLogKey]);
  final next = [for (final a in log) (id == null || a.id == id) && !a.read ? a.markRead() : a];
  await db.writeSetting(moneyAlertsLogKey, encodeAlertLog(next));
}

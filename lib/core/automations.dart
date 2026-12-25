import 'dart:convert';

import '../apps/calendar/calendar_model.dart' show expand;
import '../apps/wallet/accounts_page.dart' show AccountState;
import '../apps/wallet/wallet_model.dart';
import '../apps/weather/weather_service.dart' show Forecast, WeatherService;
import 'db/database.dart';
import 'finance/own_transfers.dart' show ownTransfersReady;
import 'finance/planner.dart' show buildPaydayPlan, planKeepAsideKey;
import 'format.dart';
import 'morning_brief.dart';
import 'notification_ids.dart';
import 'reminder_queue.dart';
import 'settings.dart';
import 'weekly_review.dart';

/// A notification an automation wants to show at a set time.
class PlannedNote {
  const PlannedNote(this.id, this.at, this.title, this.body, this.payload);
  final int id;
  final DateTime at;
  final String title;
  final String body;
  final String payload;

  @override
  String toString() => '$at $title: $body';
}

/// The automations and their settings (raw keys "auto.*").
class AutomationSettings {
  AutomationSettings(Map<String, String> raw)
    : briefing = _time(raw['auto.briefing'] ?? '07:30'),
      evening = _time(raw['auto.evening'] ?? 'off'),
      bills = (raw['auto.bills'] ?? 'on') == 'on',
      lowBalanceCents = raw['auto.lowBalance'] == 'off' ? null : int.tryParse(raw['auto.lowBalance'] ?? '') ?? 10000,
      weekly = (raw['auto.weekly'] ?? 'on') == 'on',
      overdue = (raw['auto.overdue'] ?? 'on') == 'on',
      habits = (raw['auto.habits'] ?? 'on') == 'on',
      backup = (raw['auto.backup'] ?? 'on') == 'on',
      quiet = quietHours(raw['auto.quiet'] ?? defaultQuietHours);

  /// Morning briefing time (hour, minute), or null when off.
  final (int, int)? briefing;

  /// End of day summary time, or null when off (the default).
  final (int, int)? evening;
  final bool bills;
  final int? lowBalanceCents;
  final bool weekly;
  final bool overdue;
  final bool habits;
  final bool backup;

  /// Quiet hours (start, end), or null when off. Alerts that would land inside wait until the end; reminders
  /// you set on a task for a time of your choosing still ring.
  final ((int, int), (int, int))? quiet;

  static (int, int)? _time(String v) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(v);
    return m == null ? null : (int.parse(m[1]!), int.parse(m[2]!));
  }
}

/// Quiet hours unless the owner changes them: nothing but your own task reminders between 22:00 and 07:00.
const defaultQuietHours = '22:00-07:00';

/// Reads "22:00-07:00"; "off" or anything else is null.
((int, int), (int, int))? quietHours(String v) {
  final m = RegExp(r'^(\d{1,2}):(\d{2})-(\d{1,2}):(\d{2})$').firstMatch(v.trim());
  if (m == null) return null;
  final a = (int.parse(m[1]!), int.parse(m[2]!)), b = (int.parse(m[3]!), int.parse(m[4]!));
  if (a.$1 > 23 || b.$1 > 23 || a.$2 > 59 || b.$2 > 59 || a == b) return null;
  return (a, b);
}

/// [at], or the end of the quiet hours when it falls inside them. Windows can cross midnight (22:00-07:00).
DateTime afterQuietHours(DateTime at, ((int, int), (int, int))? quiet) {
  if (quiet == null) return at;
  final (start, end) = quiet;
  final m = at.hour * 60 + at.minute, s = start.$1 * 60 + start.$2, e = end.$1 * 60 + end.$2;
  final inside = s < e ? (m >= s && m < e) : (m >= s || m < e);
  if (!inside) return at;
  // The end on the same morning, or the next one when it's still evening.
  final nextDay = s > e && m >= s;
  return DateTime(at.year, at.month, at.day + (nextDay ? 1 : 0), end.$1, end.$2);
}

/// Raw key: when each low-balance warning rings or rang, as JSON {card, day and payment: milliseconds}, so a payment
/// is warned about once and not again every morning until it leaves.
const lowBalanceSaidKey = 'auto.lowBalance.said';

Map<String, int> _readSaid(String? raw) {
  try {
    final j = jsonDecode(raw ?? '{}');
    return j is Map
        ? {
            for (final e in j.entries)
              if (e.value is int) '${e.key}': e.value as int,
          }
        : {};
  } catch (_) {
    return {};
  }
}

/// The automation settings as one string, to tell when any of them changed.
String automationSignature(AppSettings s) => [
  ...[
    'briefing',
    'evening',
    'bills',
    'lowBalance',
    'weekly',
    'overdue',
    'habits',
    'quiet',
    'brief',
    for (final k in briefPieces) 'brief.$k',
    'review',
    'review.day',
  ].map((k) => s.raw('auto.$k')),
  // The morning brief and the weekly review leave money out while amounts are hidden.
  s.raw(hideAmountsKey),
  // The weekly review's week follows the calendar's.
  s.raw('calendar.firstDay'),
].join('|');

String _hm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

/// An amount in a notification: whole when it is whole.
String _amount(int cents, String currency) {
  final v = cents.abs() / 100;
  final whole = v == v.roundToDouble();
  if (currency == 'EUR') return '€${whole ? v.toStringAsFixed(0) : v.toStringAsFixed(2)}';
  final text = money(cents.abs(), currency, forceShow: true);
  return whole ? text.replaceFirst(RegExp(r'[.,]00(?!\d)'), '') : text;
}

/// Every automation notification for the next week, worked out from what is in
/// the database right now. Reminders reschedules them whenever data changes.
///
/// [forecast] gives the morning brief a forecast already loaded for a place, without going online; by default
/// the one Weather and Home loaded last.
Future<List<PlannedNote>> planAutomations(
  AppDatabase db, {
  DateTime? now,
  Forecast? Function(double lat, double lon)? forecast,
}) async {
  final n = now ?? DateTime.now();
  final today = dateOnly(n);
  final raw = await db.readSettings();
  final s = AutomationSettings(raw);
  final brief = BriefSettings(raw);
  final out = <PlannedNote>[];
  // Anyone can read a notification on a locked phone, so hidden amounts stay out of all of them.
  final hidden = raw[hideAmountsKey] == 'on';
  final currency = raw['currency'] ?? 'EUR';

  final subs = (await db.watchSubscriptions().first).where((x) => x.active).toList();
  final todos = await db.watchTodos().first;
  final cals = {for (final c in await db.watchCalendars().first) c.id: c};
  final events = await db.watchEventsBetween(today, addDays(today, 9)).first;
  final occ = expand(events, cals, today, addDays(today, 9));
  final apps = await db.watchApplications().first;
  final habits = await db.watchHabits().first;
  final checks = await db.habitChecksSince(today);
  final done = {for (final c in checks) '${c.habitId}:${c.day}'};

  bool habitDue(Habit h, DateTime d) => h.days.length == 7 && h.days[d.weekday - 1] == '1';

  // The morning brief: one short line at the chosen time, after quiet hours. It takes the place of the briefing.
  final bt = brief.time;
  if (bt != null) {
    final times = briefTimes(n, bt, s.quiet);
    final cities = brief.weather ? await db.watchCities().first : const <City>[];
    final cityId = int.tryParse(raw['weather.city'] ?? '');
    final city = cities.where((c) => c.id == cityId).firstOrNull ?? cities.firstOrNull;
    final f = city == null ? null : (forecast ?? WeatherService.instance.lastKnown)(city.latitude, city.longitude);
    final unit = TempUnit.values.asNameMap()[raw['tempUnit']] ?? TempUnit.celsius;
    // Left to spend changes with every payment, so only the next brief, within a day, says it.
    int? safe;
    if (brief.money && !hidden && times.isNotEmpty && times.first.difference(n) <= const Duration(hours: 24)) {
      final accounts = await db.watchAccounts().first;
      if (accounts.any((a) => a.balanceAt != null && a.kind != 'broker')) {
        await ownTransfersReady();
        safe = buildPaydayPlan(
          accounts: accounts,
          entries: await db.entriesFrom(DateTime(n.year - 1, n.month, n.day)),
          subs: await db.watchSubscriptions().first,
          now: n,
          keepAsideCents: int.tryParse(raw[planKeepAsideKey] ?? '') ?? 0,
        ).safeCents;
      }
    }
    for (final (i, at) in times.indexed) {
      final day = dateOnly(at);
      final o = brief.event ? briefEvent(occ, at) : null;
      final open = todos.where((t) => !t.done && t.due != null);
      out.add(
        PlannedNote(
          briefIds + i,
          at,
          briefTitle(at),
          briefText(
            at: at,
            weather: brief.weather ? briefWeather(f, at, unit) : null,
            event: o == null ? null : (title: o.event.title, start: o.start, allDay: o.allDay),
            dueToday: brief.tasks ? open.where((t) => dateOnly(t.due!) == day).length : 0,
            overdue: brief.tasks ? open.where((t) => dateOnly(t.due!).isBefore(day)).length : 0,
            safeCents: i == 0 ? safe : null,
            currency: currency,
            hideAmounts: hidden,
          ),
          'today',
        ),
      );
    }
  }

  // The weekly review: what the week brought, on the chosen day and time, after quiet hours. It takes the place of
  // the week ahead.
  final review = ReviewSettings(raw);
  final rt = review.time;
  if (rt != null) {
    final at = nextReviewTime(n, review.day, rt, s.quiet);
    final r = await loadWeekReview(db, at: at, now: n);
    out.add(
      PlannedNote(
        weeklyReviewId,
        at,
        reviewTitle,
        reviewLine(
          r,
          // Card payments come in without Ember seeing them, so only a review within a day names the spending.
          money: at.difference(n) <= const Duration(hours: 24),
          hideAmounts: hidden,
          currency: currency,
        ),
        'review',
      ),
    );
  }

  // Morning briefing: what the day holds, at the chosen time, for the next 7 days.
  final b = bt == null ? s.briefing : null;
  if (b != null) {
    for (var i = 0; i < 7; i++) {
      final day = addDays(today, i);
      final at = DateTime(day.year, day.month, day.day, b.$1, b.$2);
      if (!at.isAfter(n)) continue;
      final next = addDays(day, 1);
      final dayEvents = occ.where((o) => o.touches(day)).toList()..sort((a, b) => a.start.compareTo(b.start));
      final dayTasks = todos
          .where(
            (t) =>
                !t.done &&
                ((t.due != null && dateOnly(t.due!) == day) || (t.remindAt != null && dateOnly(t.remindAt!) == day)),
          )
          .length;
      final overdue = i == 0 ? todos.where((t) => !t.done && t.due != null && t.due!.isBefore(day)).length : 0;
      final bills = subs.where((x) => x.kind.sign < 0 && daysBetween(day, x.nextDate) == 0).toList();
      final income = subs.where((x) => x.kind.sign > 0 && daysBetween(day, x.nextDate) == 0).toList();
      final deadlines = apps
          .where((a) => (a.status == 'wishlist' || a.status == 'preparing') && a.deadline != null)
          .where((a) => daysBetween(day, a.deadline!) >= 0 && daysBetween(day, a.deadline!) <= 2)
          .toList();
      final habitCount = habits.where((h) => habitDue(h, day)).length;
      final timed = dayEvents.where((o) => !o.allDay && o.start.isBefore(next)).toList();
      final parts = <String>[
        if (dayEvents.isEmpty) 'No events',
        if (dayEvents.isNotEmpty)
          '${dayEvents.length} ${dayEvents.length == 1 ? 'event' : 'events'}'
              '${timed.isEmpty ? '' : ', first ${_hm(timed.first.start)} ${timed.first.event.title}'}',
        if (dayTasks > 0) '$dayTasks ${dayTasks == 1 ? 'task' : 'tasks'}',
        if (overdue > 0) '$overdue overdue',
        for (final x in bills) hidden ? '${x.name} due' : '${x.name} ${_amount(x.amountCents, currency)} due',
        for (final x in income) hidden ? '${x.name} comes in' : '${x.name} +${_amount(x.amountCents, currency)}',
        for (final a in deadlines) 'apply to ${a.company} by ${dayInSentence(a.deadline!, now: day)}',
        if (habitCount > 0) '$habitCount ${habitCount == 1 ? 'habit' : 'habits'}',
      ];
      out.add(PlannedNote(briefingIds + i, at, 'Your ${i == 0 ? 'day' : _weekday(day)}', parts.join(' · '), 'today'));
    }
  }

  // End of day: what got done and spent today, and a look at tomorrow.
  final e = s.evening;
  if (e != null) {
    await ownTransfersReady();
    final spentToday = MonthSummary(
      (await db.watchEntries(today, addDays(today, 1)).first).where((x) => !x.date.isAfter(n)).toList(),
    ).out;
    final doneToday = todos.where((t) => t.done && t.completedAt != null && dateOnly(t.completedAt!) == today).length;
    final habitsDue = habits.where((h) => habitDue(h, today)).toList();
    final habitsDone = habitsDue.where((h) => done.contains('${h.id}:${AppDatabase.dayKey(today)}')).length;
    for (var i = 0; i < 7; i++) {
      final day = addDays(today, i);
      final at = DateTime(day.year, day.month, day.day, e.$1, e.$2);
      if (!at.isAfter(n)) continue;
      final next = addDays(day, 1);
      final nextEvents = occ.where((o) => o.touches(next)).toList()..sort((a, b) => a.start.compareTo(b.start));
      final nextTimed = nextEvents.where((o) => !o.allDay && !o.start.isBefore(next)).toList();
      final nextTasks = todos.where((t) => !t.done && t.due != null && dateOnly(t.due!) == next).length;
      final nextBills = subs.where((x) => x.kind.sign < 0 && daysBetween(next, x.nextDate) == 0).toList();
      final parts = <String>[
        // Only today's own numbers are known now; later days are refreshed when Hub next runs.
        if (i == 0) ...[
          if (doneToday > 0) '$doneToday ${doneToday == 1 ? 'task' : 'tasks'} done',
          if (!hidden) spentToday > 0 ? 'spent ${_amount(spentToday, currency)}' : 'nothing spent',
          if (habitsDue.isNotEmpty) '$habitsDone of ${habitsDue.length} habits',
        ],
        nextEvents.isEmpty
            ? 'nothing in the calendar tomorrow'
            : 'tomorrow ${nextEvents.length} ${nextEvents.length == 1 ? 'event' : 'events'}'
                  '${nextTimed.isEmpty ? '' : ', first ${_hm(nextTimed.first.start)} ${nextTimed.first.event.title}'}',
        if (nextTasks > 0) '$nextTasks ${nextTasks == 1 ? 'task' : 'tasks'} due tomorrow',
        for (final x in nextBills)
          hidden ? '${x.name} tomorrow' : '${x.name} ${_amount(x.amountCents, currency)} tomorrow',
      ];
      final body = parts.join(' · ');
      out.add(
        PlannedNote(
          eveningIds + i,
          at,
          i == 0 ? 'Your day in short' : 'End of ${_weekday(day)}',
          '${body[0].toUpperCase()}${body.substring(1)}',
          'today',
        ),
      );
    }
  }

  // The evening before a payment leaves.
  if (s.bills) {
    var i = 0;
    for (final x in subs.where((x) => x.kind.sign < 0)) {
      final eve = addDays(dateOnly(x.nextDate), -1);
      // Held here and not only when it is scheduled: a schedule made again during quiet hours must keep it.
      final at = afterQuietHours(DateTime(eve.year, eve.month, eve.day, 18), s.quiet);
      if (!at.isAfter(n) || at.isAfter(addDays(n, 8))) continue;
      final day = dateOnly(at) == eve ? 'Tomorrow' : 'Today';
      out.add(
        PlannedNote(
          billIds + i++,
          at,
          hidden ? '$day: ${x.name}' : '$day: ${x.name} ${_amount(x.amountCents, currency)}',
          x.account.isEmpty ? 'Recurring payment' : 'From ${x.account}',
          'wallet',
        ),
      );
    }
  }

  // A warning two days before a card would drop below the threshold.
  final low = s.lowBalanceCents;
  if (low != null) {
    final said = _readSaid(raw[lowBalanceSaidKey]), saidBefore = jsonEncode(said);
    final accounts = (await db.watchAccounts().first).where((a) => a.balanceAt != null).toList();
    var i = 0;
    for (final a in accounts) {
      final entries = await db.watchAccountEntries(a.name).first;
      final state = AccountState(a, entries, subs, now: n);
      var balance = state.balance;
      // Walk this card's recurring money over the next five weeks.
      final moves = <(DateTime, int, String)>[];
      for (final x in state.recurring) {
        var d = x.nextDate;
        while (d.isBefore(addDays(today, 35))) {
          if (!d.isBefore(today)) moves.add((d, x.kind.sign * x.amountCents, x.name));
          d = addMonths(d, x.periodMonths);
        }
      }
      moves.sort((p, q) => p.$1.compareTo(q.$1));
      for (final (d, cents, name) in moves) {
        balance += cents;
        if (balance < low) {
          final key = '${a.id}|${AppDatabase.dayKey(d)}|$name';
          final before = said[key];
          var at = afterQuietHours(DateTime(d.year, d.month, d.day - 2, 9), s.quiet);
          if (!at.isAfter(n)) {
            // Found out late: the next morning, once.
            if (before != null && before <= n.millisecondsSinceEpoch) break;
            at = n.hour < 9 ? DateTime(n.year, n.month, n.day, 9) : DateTime(n.year, n.month, n.day + 1, 9);
            at = afterQuietHours(at, s.quiet);
            if (!at.isBefore(d)) break; // Already past; nothing useful to say.
          }
          said[key] = at.millisecondsSinceEpoch;
          out.add(
            PlannedNote(
              lowBalanceIds + i++,
              at,
              '${a.name} may run low',
              'After $name on ${dayInSentence(d, now: dateOnly(at))}'
                  '${hidden ? '' : ' it would be at ${balance < 0 ? '-' : ''}${_amount(balance, currency)}'}',
              'wallet',
            ),
          );
          break;
        }
      }
    }
    // Two months is well past any payment these were about.
    final old = addDays(n, -60).millisecondsSinceEpoch;
    said.removeWhere((_, at) => at < old);
    if (jsonEncode(said) != saidBefore) await db.writeSetting(lowBalanceSaidKey, jsonEncode(said));
  }

  // Sunday evening: the week ahead, and what this week cost.
  if (s.weekly && rt == null) {
    var sunday = addDays(today, (7 - today.weekday) % 7);
    var at = DateTime(sunday.year, sunday.month, sunday.day, 19);
    if (!at.isAfter(n)) {
      sunday = addDays(sunday, 7);
      at = DateTime(sunday.year, sunday.month, sunday.day, 19);
    }
    final weekStart = addDays(sunday, -6);
    final spentEntries = await db.watchEntries(weekStart, addDays(sunday, 1)).first;
    await ownTransfersReady();
    final spent = MonthSummary(spentEntries.where((e) => !e.date.isAfter(n)).toList()).out;
    final mon = addDays(sunday, 1);
    final nextWeekEvents = await db.watchEventsBetween(mon, addDays(mon, 7)).first;
    final eventsAhead = expand(nextWeekEvents, cals, mon, addDays(mon, 7)).length;
    final tasksAhead = todos
        .where((t) => !t.done && t.due != null && !t.due!.isBefore(mon) && t.due!.isBefore(addDays(mon, 7)))
        .length;
    final billsAhead = subs
        .where((x) => x.kind.sign < 0 && !x.nextDate.isBefore(mon) && x.nextDate.isBefore(addDays(mon, 7)))
        .fold<int>(0, (t, x) => t + x.amountCents);
    out.add(
      PlannedNote(
        weekAheadId,
        at,
        'Your week ahead',
        [
          '$eventsAhead ${eventsAhead == 1 ? 'event' : 'events'}',
          '$tasksAhead ${tasksAhead == 1 ? 'task' : 'tasks'} due',
          if (billsAhead > 0 && !hidden) '${_amount(billsAhead, currency)} in bills',
          if (spent > 0 && !hidden) 'spent ${_amount(spent, currency)} so far this week',
        ].join(' · '),
        'today',
      ),
    );
  }

  // 20:00 nudge while tasks are overdue, also on the days Ember is not opened.
  if (s.overdue) {
    // From yesterday: quiet hours that begin before 20:00 hold its nudge until this morning.
    var i = 0;
    for (var d = -1; d < 7 && i < 7; d++) {
      final day = addDays(today, d);
      final at = afterQuietHours(DateTime(day.year, day.month, day.day, 20), s.quiet);
      if (!at.isAfter(n)) continue;
      final late = todos.where((t) => !t.done && t.due != null && t.due!.isBefore(day)).toList();
      final id = overdueId + i++;
      if (late.isEmpty) continue;
      out.add(
        PlannedNote(
          id,
          at,
          '${late.length} overdue ${late.length == 1 ? 'task' : 'tasks'}',
          late.take(3).map((t) => t.title).join(', '),
          'todo',
        ),
      );
    }
  }

  // Habit reminders on the days they apply, unless already done.
  if (s.habits) {
    for (final h in habits) {
      final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(h.remindAt);
      if (m == null) continue;
      for (var d = 0; d < 7; d++) {
        final day = addDays(today, d);
        final at = DateTime(day.year, day.month, day.day, int.parse(m[1]!), int.parse(m[2]!));
        if (!at.isAfter(n) || !habitDue(h, day) || done.contains('${h.id}:${AppDatabase.dayKey(day)}')) continue;
        out.add(
          PlannedNote(habitNotificationId(h.id, day.weekday), at, h.name, habitReminderText, habitPayload(h.id, day)),
        );
      }
    }
  }
  return out;
}

String _weekday(DateTime d) =>
    const ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'][d.weekday - 1];

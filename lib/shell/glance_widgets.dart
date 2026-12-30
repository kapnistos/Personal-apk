import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../apps/calendar/calendar_model.dart';
import '../apps/wallet/insights.dart' show SpendPace, monthSpendPlan, spentSoFar, spendTargetKey;
import '../core/db/database.dart';
import '../core/finance/forecast.dart' show DetectedRecurring;
import '../core/finance/planner.dart';
import '../core/format.dart';
import '../core/settings.dart';

/// What the "Left to spend", "Upcoming payments", "Pinned note" and "Agenda" home screen widgets show. It travels with
/// the lines of the Today widget (today_widget.dart), which leaves it out while the app lock is on; GlanceWidgets.kt
/// draws it.
///
/// Days go as "2026-12-28" and times as milliseconds, and Android writes "Today" or "Tomorrow" itself, so the widgets
/// stay right for days when Ember stays closed.
Future<Map<String, Object?>> buildGlanceWidgets(AppDatabase db, Map<String, String> settings, DateTime now) async {
  final currency = settings['currency'] ?? 'EUR';
  final hidden = settings[hideAmountsKey] == 'on';
  final entries = await db.select(db.entries).get();
  final subs = await db.select(db.subscriptions).get();
  return {
    'spend': _spend(entries, subs, settings, now, (c) => _whole(c, currency, hidden: hidden)),
    'bills': _bills(entries, subs, now, (c) => _exact(c, currency, hidden: hidden)),
    'note': await _note(db),
    'agenda': await _agenda(db, now),
  };
}

/// How far ahead the payments go. The widget says so when there are none.
@visibleForTesting
const billDays = 30;

/// How far ahead the agenda goes: the week it shows, and a week more for when Ember stays closed.
@visibleForTesting
const agendaDays = 14;

/// More than fits on a home screen.
@visibleForTesting
const maxGlance = 40;

/// About what a widget as big as the screen can hold.
@visibleForTesting
const maxNote = 1500;

String _whole(int cents, String currency, {required bool hidden}) =>
    hidden ? '••••' : NumberFormat.simpleCurrency(name: currency, decimalDigits: 0).format(cents / 100);

String _exact(int cents, String currency, {required bool hidden}) =>
    hidden ? '••••' : NumberFormat.simpleCurrency(name: currency).format(cents / 100);

/// This month against the spending target, worked out as in Wallet and on the Today widget. Without a target it is what
/// was spent so far.
Map<String, Object?> _spend(
  List<Entry> entries,
  List<Subscription> subs,
  Map<String, String> settings,
  DateTime now,
  String Function(int cents) amount,
) {
  final month = DateTime(now.year, now.month), end = DateTime(now.year, now.month + 1);
  final mine = entries.where((e) => !e.date.isBefore(month) && e.date.isBefore(end)).toList();
  final day = dayKeyOf(now);
  final target = int.tryParse(settings[spendTargetKey] ?? '');
  if (target == null || target <= 0) {
    return {
      'day': day,
      'big': amount(spentSoFar(mine, now)),
      'sub': 'spent this month',
      'hint': 'No monthly target set',
    };
  }
  final plan = monthSpendPlan(target: target, monthEntries: mine, subs: subs, now: now);
  return {
    'day': day,
    'big': amount(plan.left.abs()),
    'sub': plan.over ? 'over your target' : 'left to spend',
    // Only right on the day it was worked out.
    'today': plan.over
        ? null
        : plan.daysLeft == 1
        ? 'Last day of the month'
        : '${amount(plan.perDay)} a day · ${plan.daysLeft} days',
    'hint': switch (plan.pace) {
      SpendPace.over => 'Bills still to come are counted',
      SpendPace.ahead => 'Faster than planned',
      SpendPace.onTrack => 'On track',
      SpendPace.under => 'Slower than planned',
    },
    'warn': plan.pace == SpendPace.over || plan.pace == SpendPace.ahead,
    // How much of the target is gone, bills to come included.
    'used': (plan.usedFraction * 100).round(),
  };
}

/// The payments found in the history that are not kept as recurring ones. Finding them reads the whole wallet, and most
/// changes (a note, a task) are not in it, so what was found stays until the wallet changes.
List<DetectedRecurring> _detected(List<Entry> entries, List<Subscription> subs) {
  final last = _lastDetected;
  if (last != null && listEquals(last.entries, entries) && listEquals(last.subs, subs)) return last.found;
  final found = detectedNotInSubscriptions(entries, subs);
  _lastDetected = (entries: entries, subs: subs, found: found);
  return found;
}

({List<Entry> entries, List<Subscription> subs, List<DetectedRecurring> found})? _lastDetected;

/// What goes out in the next [billDays] days, soonest first, as on Wallet's planner, and all of it together.
Map<String, Object?> _bills(
  List<Entry> entries,
  List<Subscription> subs,
  DateTime now,
  String Function(int cents) amount,
) {
  final out = upcomingPayments(
    entries: entries,
    subs: subs,
    now: now,
    days: billDays,
    detected: _detected(entries, subs),
  ).where((u) => !u.isIncome).toList();
  return {
    'day': dayKeyOf(now),
    'sum': out.isEmpty ? '' : '${amount(out.fold(0, (t, u) => t + u.amountCents))} in $billDays days',
    'rows': [
      for (final u in out.take(maxGlance)) {'t': u.name, 's': amount(u.amountCents), 'day': dayKeyOf(u.date)},
    ],
  };
}

/// The first pinned note, in the order of the Notes page: the one edited last.
Future<Map<String, Object?>> _note(AppDatabase db) async {
  final note = (await db.watchNotes().first).where((n) => n.pinned).firstOrNull;
  if (note == null) return const {};
  final body = noteForWidget(note.body);
  final title = note.title.trim();
  return {'id': note.id, 't': title.isEmpty ? 'Pinned note' : title, 'b': body.isEmpty ? 'Nothing in it yet' : body};
}

final _check = RegExp(r'^(\s*)[-*] \[( |x|X)\] ?(.*)$');
final _bullet = RegExp(r'^(\s*)[-*] (.*)$');

/// The words of a note without its marks: checklist lines get a box, and list lines a dot.
@visibleForTesting
String noteForWidget(String body) {
  final out = StringBuffer();
  for (final line in body.trim().split('\n')) {
    if (out.length > maxNote) break;
    if (out.isNotEmpty) out.write('\n');
    if (_check.firstMatch(line) case final m?) {
      out.write('${m[1]}${m[2] == ' ' ? '☐' : '☑'} ${m[3]}');
    } else if (_bullet.firstMatch(line) case final m?) {
      out.write('${m[1]}• ${m[2]}');
    } else {
      out.write(line.trimRight());
    }
  }
  final text = out.toString();
  if (text.length <= maxNote) return text;
  // Not through the middle of an emoji.
  final cut = text.codeUnitAt(maxNote - 1) & 0xFC00 == 0xD800 ? maxNote - 1 : maxNote;
  return '${text.substring(0, cut).trimRight()}…';
}

/// Every day from today with what is on it. An event over more days is there once for each of them.
Future<List<Map<String, Object?>>> _agenda(AppDatabase db, DateTime now) async {
  final from = dateOnly(now), to = addDays(from, agendaDays);
  final cals = {for (final c in await db.allCalendars().get()) c.id: c};
  final occ = expand(await db.eventsBetween(from, to).get(), cals, from, to);
  final out = <Map<String, Object?>>[];
  for (var day = from; day.isBefore(to) && out.length < maxGlance; day = addDays(day, 1)) {
    final next = addDays(day, 1);
    for (final o in onDay(occ, day)) {
      if (out.length >= maxGlance) break;
      // Only its first line: a timetable may put a whole address under the name.
      final title = o.event.title.trim().split('\n').first.trim();
      final whole = o.allDay || (!o.start.isAfter(day) && !o.end.isBefore(next));
      out.add({
        't': title.isEmpty ? 'Event' : title,
        's': whole
            ? 'All day'
            : o.start.isBefore(day)
            ? 'Until ${DateFormat.Hm().format(o.end)}'
            : DateFormat.Hm().format(o.start),
        'day': dayKeyOf(day),
        // Gone from the widget from then on.
        'end': (whole || o.end.isAfter(next) ? next : o.end).millisecondsSinceEpoch,
        'c': o.color.toARGB32() | 0xFF000000,
      });
    }
  }
  return out;
}

/// "Wake me before my first event": one alarm that follows the calendar. It is worked out again whenever the alarm
/// schedule is made (Ember opens, goes to the background, or an event changes), so it needs no upkeep.
///
/// Kept in this device's settings like the other alarms: it rings where it was switched on.
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/repeat.dart';
import 'alarms.dart';

const wakeKey = 'clock.wake';

/// How long before the first event it can ring, in minutes.
const wakeLeads = [30, 45, 60, 75, 90, 120, 150, 180];

class WakeSettings {
  const WakeSettings({
    this.on = false,
    this.lead = 90,
    this.earliest = 6 * 60,
    this.latest = 10 * 60,
    this.days = 0x7f,
    this.calendars,
  });

  final bool on;

  /// Minutes before the event.
  final int lead;

  /// Minutes after midnight: it never rings outside these.
  final int earliest;
  final int latest;

  /// Bit 0 = Monday … bit 6 = Sunday.
  final int days;

  /// The calendars that count, hidden or not; null for every calendar that shows.
  final Set<int>? calendars;

  bool wakesOn(int weekday) => days & (1 << (weekday - 1)) != 0;

  static WakeSettings parse(String? raw) {
    const d = WakeSettings();
    try {
      final j = jsonDecode(raw ?? '');
      if (j is! Map) return d;
      int number(String key, int or, int max) => switch (j[key]) {
        final int v when v >= 0 && v <= max => v,
        _ => or,
      };
      final from = number('from', d.earliest, 1439), to = number('to', d.latest, 1439);
      return WakeSettings(
        on: j['on'] == true,
        lead: number('lead', d.lead, 720),
        earliest: from <= to ? from : to,
        latest: from <= to ? to : from,
        days: number('days', d.days, 0x7f),
        calendars: j['cals'] is List ? (j['cals'] as List).whereType<int>().toSet() : null,
      );
    } catch (_) {
      return d;
    }
  }

  String write() => jsonEncode({
    'on': on,
    'lead': lead,
    'from': earliest,
    'to': latest,
    'days': days,
    if (calendars != null) 'cals': [...calendars!]..sort(),
  });
}

/// What happens on one morning.
class WakeDay {
  const WakeDay(this.day, {this.at, this.event, this.start, this.limit = 0, this.tooEarly});
  final DateTime day;

  /// When it rings, or null when nothing rings that day.
  final DateTime? at;

  /// The event it rings for.
  final Event? event;
  final DateTime? start;

  /// -1 when it was held to the earliest time, 1 when brought forward to the latest, 0 for exactly the lead.
  final int limit;

  /// When an event starts at or before the earliest time, so it cannot be woken for.
  final (Event, DateTime)? tooEarly;
}

/// The mornings from today on, one per day it is on for, up to [alarmHorizonDays] ahead.
Future<List<WakeDay>> wakeDays(AppDatabase db, WakeSettings w, DateTime now) async {
  final today = dateOnly(now), until = addDays(today, alarmHorizonDays);
  final cals =
      w.calendars ??
      {
        for (final c in await db.allCalendars().get())
          if (c.visible) c.id,
      };
  final rows =
      await (db.select(db.events)..where(
            (e) =>
                e.calendarId.isIn(cals) &
                e.allDay.equals(false) &
                e.start.isSmallerThanValue(until) &
                (e.end.isBiggerOrEqualValue(today) | e.repeat.equals('none').not()),
          ))
          .get();
  final byDay = <DateTime, List<(Event, DateTime)>>{};
  for (final e in rows) {
    for (final start in occurrences(e, today, until)) {
      // One that began the day before is not something to get up for.
      if (!start.isBefore(today)) (byDay[dateOnly(start)] ??= []).add((e, start));
    }
  }
  final out = <WakeDay>[];
  for (var i = 0; i < alarmHorizonDays; i++) {
    final day = addDays(today, i);
    if (!w.wakesOn(day.weekday)) continue;
    DateTime clock(int m) => DateTime(day.year, day.month, day.day, m ~/ 60, m % 60);
    final earliest = clock(w.earliest), latest = clock(w.latest);
    final list = (byDay[day] ?? [])..sort((a, b) => a.$2.compareTo(b.$2));
    final early = list.where((x) => !x.$2.isAfter(earliest)).firstOrNull;
    final first = list.where((x) => x.$2.isAfter(earliest)).firstOrNull;
    if (first == null) {
      out.add(WakeDay(day, tooEarly: early));
      continue;
    }
    final wanted = first.$2.subtract(Duration(minutes: w.lead));
    final limit = wanted.isBefore(earliest) ? -1 : (wanted.isAfter(latest) ? 1 : 0);
    out.add(
      WakeDay(
        day,
        at: limit < 0 ? earliest : (limit > 0 ? latest : wanted),
        event: first.$1,
        start: first.$2,
        limit: limit,
        tooEarly: early,
      ),
    );
  }
  return out;
}

/// The rings to schedule; none while it is off.
Future<List<PlannedRing>> planWake(AppDatabase db, Map<String, String> settings, DateTime now) async {
  final w = WakeSettings.parse(settings[wakeKey]);
  if (!w.on) return const [];
  return [
    for (final d in await wakeDays(db, w, now))
      if (d.at != null && d.at!.isAfter(now))
        PlannedRing(
          // The same day keeps its id, so tomorrow's never takes the place of one that rings now.
          wakeIds + DateTime.utc(d.day.year, d.day.month, d.day.day).millisecondsSinceEpoch ~/ 86400000 % wakeSlots,
          d.at!,
          '${DateFormat.Hm().format(d.start!)} ${d.event!.title}',
          'Your first event today',
          'alarm:$wakeAlarmId',
        ),
  ];
}

/// [wakeDays] again whenever an event or calendar changes.
Stream<List<WakeDay>> watchWakeDays(AppDatabase db, WakeSettings w) => db
    .customSelect('SELECT 1', readsFrom: {db.events, db.calendars})
    .watch()
    .asyncMap((_) => wakeDays(db, w, DateTime.now()));

/// "1 h 30 min".
String wakeLeadLabel(int m) => m < 60 ? '$m min' : (m % 60 == 0 ? '${m ~/ 60} h' : '${m ~/ 60} h ${m % 60} min');

/// What the Clock page says: when it rings next and why, or why it does not.
({String title, String why}) describeWake(List<WakeDay> days, WakeSettings w, DateTime now) {
  String hm(DateTime d) => DateFormat.Hm().format(d);
  String on(DateTime d) => switch (friendlyDay(d, now: now)) {
    'Today' => 'today',
    'Tomorrow' => 'tomorrow',
    final other => 'on $other',
  };
  String clock(int m) => '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
  if (w.days == 0) return (title: 'Never rings', why: 'No weekday is chosen.');
  if (w.calendars?.isEmpty ?? false) return (title: 'Never rings', why: 'No calendar is chosen.');
  // Mornings still to come: today counts until its latest time has passed.
  final open = [
    for (final d in days)
      if (d.at != null
          ? d.at!.isAfter(now)
          : DateTime(d.day.year, d.day.month, d.day.day, w.latest ~/ 60, w.latest % 60).isAfter(now))
        d,
  ];
  final next = open.where((d) => d.at != null).firstOrNull;
  String missed(WakeDay d) => d.tooEarly == null
      ? ''
      : ' ${d.tooEarly!.$1.title} at ${hm(d.tooEarly!.$2)} is not counted: it starts before your earliest time, '
            '${clock(w.earliest)}.';
  // Tomorrow's silence is worth saying even when a later day rings.
  final quiet = open.firstOrNull;
  final silent = quiet == null || quiet.at != null
      ? ''
      : 'Nothing rings ${on(quiet.day)}: no event to get up for.${missed(quiet)} ';
  // An event put in, or moved, too late to be woken for; or simply the alarm that rang this morning.
  final gone = days
      .where((d) => d.at != null && !d.at!.isAfter(now) && d.start!.isAfter(now))
      .map((d) => 'The time for ${d.event!.title} at ${hm(d.start!)} today, ${hm(d.at!)}, has passed. ')
      .join();
  if (next == null) {
    return (
      title: 'Nothing to ring for',
      why: gone.isNotEmpty
          ? '$gone$silent'.trim()
          : silent.isEmpty
          ? 'No event with a time in the coming two weeks.'
          : silent.trim(),
    );
  }
  final event = '${next.event!.title} at ${hm(next.start!)}';
  final why = switch (next.limit) {
    < 0 => '$event is less than ${wakeLeadLabel(w.lead)} after your earliest time, so it rings at that time.',
    > 0 => 'Your latest time. The first event, $event, would allow longer.',
    _ => '${wakeLeadLabel(w.lead)} before $event.',
  };
  return (title: '${friendlyDay(next.day, now: now)} at ${hm(next.at!)}', why: '$gone$silent$why${missed(next)}');
}

/// The alarm of any kind that rings next: your own, a snoozed one or the one before your first event.
Future<PlannedRing?> nextRing(AppDatabase db, DateTime now) async {
  final settings = await db.readSettings();
  final all = [...planAlarms(settings, now).where((r) => r.payload != 'timer'), ...await planWake(db, settings, now)];
  return all.isEmpty ? null : all.reduce((a, b) => b.at.isBefore(a.at) ? b : a);
}

/// [nextRing] again whenever an alarm, event or calendar changes.
Stream<PlannedRing?> watchNextRing(AppDatabase db) => db
    .customSelect('SELECT 1', readsFrom: {db.events, db.calendars, db.settings})
    .watch()
    .asyncMap((_) => nextRing(db, DateTime.now()));

/// "Next alarm tomorrow at 07:30, in 9 h 30 min".
String describeRing(PlannedRing? r, DateTime now) => r == null
    ? 'No alarm will ring'
    : 'Next alarm ${dayInSentence(r.at, now: now)} at ${DateFormat.Hm().format(r.at)}, ${ringsIn(r.at, now)}';

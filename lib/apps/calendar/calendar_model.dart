import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/repeat.dart';

export '../../core/repeat.dart' show describeRepeat, repeatLabels;

/// One concrete appearance of an event (repeating events have many).
class Occurrence {
  Occurrence(this.event, this.start, this.end, this.color);
  final Event event;
  final DateTime start;
  final DateTime end;
  final Color color;

  bool get allDay => event.allDay;

  /// True if this occurrence covers any part of [day].
  bool touches(DateTime day) => _in(_bounds(day));

  bool _in((DateTime, DateTime) day) {
    final (d0, d1) = day;
    if (end == start) return !start.isBefore(d0) && start.isBefore(d1);
    return start.isBefore(d1) && end.isAfter(d0);
  }

  /// When [day] begins and ends. Finding that out is slow (summer time), so for many occurrences it is done once: see
  /// [onDay] and [placesIn].
  static (DateTime, DateTime) _bounds(DateTime day) {
    final d0 = dateOnly(day);
    return (d0, addDays(d0, 1));
  }
}

/// Those of [occ] that cover any part of [day], as [Occurrence.touches] says, in the same order.
List<Occurrence> onDay(Iterable<Occurrence> occ, DateTime day) {
  final bounds = Occurrence._bounds(day);
  return [
    for (final o in occ)
      if (o._in(bounds)) o,
  ];
}

/// For each of [occ] the first and last of [days] it is on, or (-1, -1) for none.
List<(int, int)> placesIn(List<DateTime> days, List<Occurrence> occ) {
  final bounds = [for (final d in days) Occurrence._bounds(d)];
  return [for (final o in occ) (bounds.indexWhere(o._in), bounds.lastIndexWhere(o._in))];
}

List<Occurrence> expand(List<Event> events, Map<int, Calendar> calendars, DateTime from, DateTime to) {
  final out = <Occurrence>[];
  for (final e in events) {
    final cal = calendars[e.calendarId];
    if (cal == null || !cal.visible) continue;
    for (final (start, end) in occurrenceTimes(e, from, to)) {
      out.add(Occurrence(e, start, end, Color(e.color ?? cal.color)));
    }
  }
  out.sort((a, b) {
    if (a.allDay != b.allDay) return a.allDay ? -1 : 1;
    final c = a.start.compareTo(b.start);
    return c != 0 ? c : b.end.compareTo(a.end);
  });
  return out;
}

/// First day shown in a month grid.
DateTime monthGridStart(DateTime month, {int firstDay = DateTime.monday}) =>
    weekStart(DateTime(month.year, month.month), firstDay: firstDay);

DateTime weekStart(DateTime d, {int firstDay = DateTime.monday}) =>
    addDays(dateOnly(d), -((d.weekday - firstDay + 7) % 7));

/// How many weeks a month touches: four to six.
int weeksIn(DateTime month, {int firstDay = DateTime.monday}) =>
    (daysBetween(monthGridStart(month, firstDay: firstDay), DateTime(month.year, month.month + 1)) + 6) ~/ 7;

/// The ISO number of the week [d] is in: the week with the year's first Thursday is week 1.
int weekNumber(DateTime d) {
  final thursday = addDays(dateOnly(d), 4 - d.weekday);
  return daysBetween(DateTime(thursday.year), thursday) ~/ 7 + 1;
}

/// Places timed occurrences of one day side by side when they overlap.
/// Returns (occurrence, column, columnCount).
List<(Occurrence, int, int)> layoutDay(List<Occurrence> timed) {
  final sorted = [...timed]..sort((a, b) => a.start.compareTo(b.start));
  final result = <(Occurrence, int, int)>[];
  var cluster = <(Occurrence, int)>[];
  var columnsEnd = <DateTime>[];
  DateTime? clusterEnd;

  void flush() {
    final n = columnsEnd.length;
    for (final (o, col) in cluster) {
      result.add((o, col, n));
    }
    cluster = [];
    columnsEnd = [];
    clusterEnd = null;
  }

  for (final o in sorted) {
    // Very short events still take 20 minutes of space so they stay tappable.
    final end = o.end.difference(o.start).inMinutes < 20 ? o.start.add(const Duration(minutes: 20)) : o.end;
    if (clusterEnd != null && !o.start.isBefore(clusterEnd!)) flush();
    var col = columnsEnd.indexWhere((e) => !o.start.isBefore(e));
    if (col == -1) {
      col = columnsEnd.length;
      columnsEnd.add(end);
    } else {
      columnsEnd[col] = end;
    }
    cluster.add((o, col));
    if (clusterEnd == null || end.isAfter(clusterEnd!)) clusterEnd = end;
  }
  flush();
  return result;
}

const reminderOptions = <int?, String>{
  null: 'No notification',
  0: 'At start time',
  5: '5 minutes before',
  10: '10 minutes before',
  15: '15 minutes before',
  30: '30 minutes before',
  60: '1 hour before',
  1440: '1 day before',
  // For all-day events, which start at midnight.
  -540: 'On the day at 9:00',
  900: 'The day before at 9:00',
  9540: 'A week before at 9:00',
};

/// What [calendarColors] are called, in the same order.
const calendarColorNames = ['Blue', 'Green', 'Terracotta', 'Purple', 'Amber', 'Pink', 'Teal', 'Stone'];
const calendarColors = [0xFF3A78C9, 0xFF1F7A5A, 0xFFC0563F, 0xFF6650AE, 0xFFCF9418, 0xFFB5487A, 0xFF2D8C9E, 0xFF6F6A60];

/// Where a new event starts: the next full hour today, or 9:00 on any other day.
DateTime defaultEventStart(DateTime selectedDay, DateTime now) {
  final day = dateOnly(selectedDay);
  if (day != dateOnly(now)) return DateTime(day.year, day.month, day.day, 9);
  return DateTime(now.year, now.month, now.day, now.hour + 1);
}

/// Times for an all-day event that becomes a timed one in the editor: its first day, at the next full hour
/// when that day is today and 9:00 otherwise, for an hour.
(DateTime, DateTime) timesAfterAllDayOff(DateTime start, DateTime end, DateTime now) {
  if (end.isAfter(start) && (start.hour != 0 || start.minute != 0)) {
    return (start, end);
  }
  final s = defaultEventStart(start, now);
  return (s, s.add(const Duration(hours: 1)));
}

const _allDayOnly = {-540, 900, 9540};
const _allDayReminders = {-540, 900, 1440, 9540};

/// Notification choices that make sense for a timed or an all-day event.
Map<int?, String> reminderChoices({required bool allDay}) => {
  for (final e in reminderOptions.entries)
    if (e.key == null || (allDay ? _allDayReminders.contains(e.key) : !_allDayOnly.contains(e.key))) e.key: e.value,
};

/// Keeps the reminder sensible when an event switches between timed and all-day:
/// "15 minutes before" an all-day event would ring at 23:45 the evening before.
int? reminderAfterAllDayToggle(int? current, {required bool allDay}) {
  if (current == null) return null;
  if (reminderChoices(allDay: allDay).containsKey(current)) return current;
  return allDay ? -540 : 15;
}

/// When there is next room for something of [length], at [start] or later that day. Null when the day is full.
DateTime? nextFree(Iterable<Occurrence> busy, DateTime start, Duration length) {
  var at = start;
  final timed = busy.where((o) => !o.allDay && o.end.isAfter(o.start)).toList()
    ..sort((a, b) => a.start.compareTo(b.start));
  for (final o in timed) {
    if (!o.end.isAfter(at)) continue;
    if (!o.start.isBefore(at.add(length))) break;
    at = o.end;
  }
  return dateOnly(at) == dateOnly(start) ? at : null;
}

/// The time line for [o] as it shows on [day]: "10:00 – 11:00", "All day",
/// "Day 2 of 3", or "Until 02:00" / "From 22:00" for a timed event that crosses midnight.
String timeOnDay(Occurrence o, DateTime day) {
  final d = dateOnly(day);
  String hm(DateTime t) => DateFormat.Hm().format(t);
  final startDay = dateOnly(o.start);
  final lastDay = o.end.isAfter(o.start) ? dateOnly(o.end.subtract(const Duration(seconds: 1))) : startDay;
  if (o.allDay) {
    final total = daysBetween(startDay, lastDay) + 1;
    if (total <= 1) return 'All day';
    return 'Day ${daysBetween(startDay, d) + 1} of $total';
  }
  if (startDay == lastDay) return o.end.isAfter(o.start) ? '${hm(o.start)} – ${hm(o.end)}' : hm(o.start);
  if (d == startDay) return 'From ${hm(o.start)}';
  if (d == lastDay) return 'Until ${hm(o.end)}';
  return 'All day';
}

/// A short "how soon" note for the event sheet: "Now", "In 20 min", "In 3 h", "Tomorrow".
/// Null once the event is over or when it is a week or more away.
String? startsIn(Occurrence o, DateTime now) {
  if (!o.end.isAfter(now)) return null;
  if (!o.start.isAfter(now)) return o.allDay ? 'Today' : 'Now';
  final days = daysBetween(dateOnly(now), dateOnly(o.start));
  if (days == 0) {
    if (o.allDay) return 'Today';
    final m = (o.start.difference(now).inSeconds / 60).ceil();
    if (m < 60) return 'In $m min';
    final h = m ~/ 60, rest = m % 60;
    return rest == 0 || h >= 3 ? 'In $h h' : 'In $h h $rest min';
  }
  if (days == 1) return 'Tomorrow';
  if (days < 7) return 'In $days days';
  return null;
}

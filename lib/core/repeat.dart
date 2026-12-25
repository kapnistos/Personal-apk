import 'package:intl/intl.dart';

import 'db/database.dart';
import 'format.dart';

/// How often something repeats, written the way every calendar writes it (an RRULE, RFC 5545):
/// `FREQ=WEEKLY;BYDAY=TU,TH;UNTIL=20270630`. Weeks start on Monday.
class RepeatRule {
  const RepeatRule({
    this.freq = 'DAILY',
    this.interval = 1,
    this.count,
    this.until,
    this.days = const [],
    this.monthDays = const [],
    this.months = const [],
    this.positions = const [],
  });

  /// DAILY, WEEKLY, MONTHLY or YEARLY.
  final String freq;
  final int interval;

  /// How many times in all, or the last moment it may start. Null means it goes on.
  final int? count;
  final DateTime? until;

  /// Weekdays (1 is Monday) and which one in the month: 0 each, 1 the first, -1 the last.
  final List<(int, int)> days;

  /// Days of the month; -1 is the last.
  final List<int> monthDays;
  final List<int> months;

  /// Which of a month's days count, when [days] gives several: -1 with the five working days is the last working day.
  final List<int> positions;

  static final _prefix = RegExp('^RRULE:', caseSensitive: false);
  static final _day = RegExp(r'^([+-]?\d+)?([A-Z]{2})$');
  static final _stamp = RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$');
  static const _names = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];

  /// Null when [text] is no rule. Anything in it this class does not know is left out.
  static RepeatRule? parse(String? text) {
    if (text == null || text.trim().isEmpty) return null;
    final parts = {
      for (final kv in text.trim().replaceFirst(_prefix, '').split(';'))
        if (kv.contains('=')) kv.split('=')[0].trim().toUpperCase(): kv.split('=')[1].trim().toUpperCase(),
    };
    final freq = parts['FREQ'] ?? 'DAILY';
    if (!const ['DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'].contains(freq)) return null;
    List<int> numbers(String key) => [for (final n in (parts[key] ?? '').split(',')) ?int.tryParse(n)];
    final every = int.tryParse(parts['INTERVAL'] ?? '1') ?? 1;
    return RepeatRule(
      freq: freq,
      interval: every < 1 ? 1 : every,
      count: int.tryParse(parts['COUNT'] ?? ''),
      until: _until(parts['UNTIL']),
      days: [
        for (final d in (parts['BYDAY'] ?? '').split(','))
          if (_day.firstMatch(d) case final m? when _names.contains(m[2]))
            (int.parse(m[1] ?? '0'), _names.indexOf(m[2]!) + 1),
      ],
      monthDays: numbers('BYMONTHDAY'),
      months: numbers('BYMONTH'),
      positions: numbers('BYSETPOS'),
    );
  }

  static DateTime? _until(String? s) {
    final m = _stamp.firstMatch(s ?? '');
    if (m == null) return null;
    int g(int i) => int.parse(m[i] ?? '0');
    // A date alone means that whole day.
    if (m[4] == null) return DateTime(g(1), g(2), g(3), 23, 59, 59);
    return m[7] == null
        ? DateTime(g(1), g(2), g(3), g(4), g(5), g(6))
        : DateTime.utc(g(1), g(2), g(3), g(4), g(5), g(6)).toLocal();
  }

  RepeatRule ending({int? count, DateTime? until}) => RepeatRule(
    freq: freq,
    interval: interval,
    count: count,
    until: until,
    days: days,
    monthDays: monthDays,
    months: months,
    positions: positions,
  );

  /// The same rule for a series moved by [by] days: "every Tuesday" follows to Wednesday.
  RepeatRule movedBy(int by, DateTime start) {
    if (by == 0) return this;
    // The last day moves along, or the last date of the series would fall off.
    final until = this.until == null ? null : addDays(this.until!, by);
    if (freq == 'WEEKLY') {
      final moved = [for (final (n, d) in days) (n, (d - 1 + by) % 7 + 1)]..sort((a, b) => a.$2.compareTo(b.$2));
      return RepeatRule(freq: freq, interval: interval, count: count, until: until, days: moved, months: months);
    }
    final to = addDays(start, by);
    if (freq == 'DAILY') return ending(count: count, until: until);
    return RepeatRule(
      freq: freq,
      interval: interval,
      count: count,
      until: until,
      days: days.isEmpty || positions.isNotEmpty ? days : [nthWeekday(to)],
      monthDays: monthDays.isEmpty ? const [] : [to.day],
      months: months.isEmpty ? const [] : [to.month],
      positions: positions,
    );
  }

  /// Which weekday of its month [d] is: the second Tuesday, or the last one when there is no next.
  static (int, int) nthWeekday(DateTime d) => (isLastWeekday(d) ? -1 : (d.day - 1) ~/ 7 + 1, d.weekday);

  static bool isLastWeekday(DateTime d) => DateTime(d.year, d.month, d.day + 7).month != d.month;

  /// The end of the rule alone, for the plain repeats ("weekly") that have no other use for one.
  String get endPart => [
    if (count != null) 'COUNT=$count',
    if (until != null) 'UNTIL=${DateFormat("yyyyMMdd'T'HHmmss").format(until!)}',
  ].join(';');

  @override
  String toString() => [
    'FREQ=$freq',
    if (interval > 1) 'INTERVAL=$interval',
    if (days.isNotEmpty) 'BYDAY=${[for (final (n, d) in days) '${n == 0 ? '' : n}${_names[d - 1]}'].join(',')}',
    if (monthDays.isNotEmpty) 'BYMONTHDAY=${monthDays.join(',')}',
    if (months.isNotEmpty) 'BYMONTH=${months.join(',')}',
    if (positions.isNotEmpty) 'BYSETPOS=${positions.join(',')}',
    if (endPart.isNotEmpty) endPart,
  ].join(';');

  /// The starts from [from] up to [to], for a series that began at [start]. The first one is always [start]'s own
  /// period; days before [start] do not count. With times in UTC it counts on a clock without summer time, which is how
  /// a series is followed on the clock of another time zone.
  Iterable<DateTime> starts(DateTime start, DateTime from, DateTime to) sync* {
    final last = until;
    // The days are counted in UTC and only become a time on this device's clock when they may be asked for: looking up
    // summer time for each of them was most of the work of opening the Calendar.
    DateTime real(DateTime w) => start.isUtc ? w : DateTime(w.year, w.month, w.day, w.hour, w.minute, w.second);
    // No clock is a whole day away from UTC, so further apart than that the order is known without looking.
    int compare(DateTime w, DateTime t) {
      final apart = w.millisecondsSinceEpoch - t.millisecondsSinceEpoch;
      return apart.abs() > Duration.millisecondsPerDay ? apart : real(w).compareTo(t);
    }

    final day0 = DateTime.utc(start.year, start.month, start.day);
    // Straight to the neighbourhood of [from], unless the times have to be counted.
    final skip = count != null || !from.isAfter(start)
        ? 0
        : switch (freq) {
            'DAILY' => daysBetween(day0, from) ~/ interval - 1,
            'WEEKLY' => daysBetween(day0, from) ~/ (7 * interval) - 1,
            'MONTHLY' => ((from.year - start.year) * 12 + from.month - start.month) ~/ interval - 1,
            _ => (from.year - start.year) ~/ interval - 1,
          };
    final week = days.isEmpty ? [day0.weekday] : ({for (final (_, d) in days) d}.toList()..sort());
    final inYear = months.isEmpty ? [day0.month] : ([...months]..sort());
    var made = 0;
    var i = skip < 0 ? 0 : skip;
    for (var steps = 0; steps < 5000; steps++, i++) {
      final DateTime period;
      final List<DateTime> batch;
      switch (freq) {
        case 'WEEKLY':
          period = DateTime.utc(day0.year, day0.month, day0.day - (day0.weekday - 1) + 7 * interval * i);
          batch = [for (final d in week) DateTime.utc(period.year, period.month, period.day + d - 1)];
        case 'MONTHLY':
          period = DateTime.utc(day0.year, day0.month + interval * i);
          batch = _inMonth(period, day0.day);
        case 'YEARLY':
          period = DateTime.utc(day0.year + interval * i);
          batch = [for (final m in inYear) ..._inMonth(DateTime.utc(period.year, m), day0.day)];
        default:
          period = DateTime.utc(day0.year, day0.month, day0.day + interval * i);
          batch = days.isEmpty || days.any((d) => d.$2 == period.weekday) ? [period] : const [];
      }
      if (compare(period, to) >= 0 || last != null && compare(period, last) > 0) return;
      for (final d in batch) {
        if (freq != 'YEARLY' && months.isNotEmpty && !months.contains(d.month)) continue;
        final s = DateTime.utc(d.year, d.month, d.day, start.hour, start.minute, start.second);
        if (compare(s, start) < 0) continue;
        if (compare(s, to) >= 0 || last != null && compare(s, last) > 0) return;
        if (count != null && made >= count!) return;
        made++;
        if (compare(s, from) >= 0) yield real(s);
      }
    }
  }

  /// The days of [month] (in UTC) this rule picks.
  List<DateTime> _inMonth(DateTime month, int ownDay) {
    final size = DateTime.utc(month.year, month.month + 1, 0).day;
    Iterable<int> picked = [for (var d = 1; d <= size; d++) d];
    if (days.isEmpty && monthDays.isEmpty) {
      // A month without that day is left out, as every calendar does.
      picked = picked.where((d) => d == ownDay);
    }
    if (monthDays.isNotEmpty) picked = picked.where((d) => monthDays.contains(d) || monthDays.contains(d - size - 1));
    if (days.isNotEmpty) {
      picked = picked.where((d) {
        final wd = DateTime.utc(month.year, month.month, d).weekday;
        return days.any((x) => x.$2 == wd && (x.$1 == 0 || x.$1 == (d - 1) ~/ 7 + 1 || x.$1 == -((size - d) ~/ 7 + 1)));
      });
    }
    final all = [for (final d in picked) DateTime.utc(month.year, month.month, d)];
    if (positions.isEmpty) return all;
    return [
      for (final (i, d) in all.indexed)
        if (positions.contains(i + 1) || positions.contains(i - all.length)) d,
    ];
  }

  static const _ordinals = {1: 'first', 2: 'second', 3: 'third', 4: 'fourth', 5: 'fifth', -1: 'last'};
  static String _dayName(int d) => DateFormat.EEEE().format(DateTime(2024, 1, d));
  static String _and(List<String> s) =>
      s.length < 2 ? s.join() : '${s.sublist(0, s.length - 1).join(', ')} and ${s.last}';

  /// "Every 2 weeks on Tue and Thu".
  String describe() {
    final unit = switch (freq) {
      'DAILY' => 'day',
      'WEEKLY' => 'week',
      'MONTHLY' => 'month',
      _ => 'year',
    };
    final each = days.map((d) => d.$2).toSet();
    final workdays = each.length == 5 && each.every((d) => d < 6);
    if (freq == 'WEEKLY' && interval == 1 && workdays) return 'Every weekday${describeEnd()}';
    final on = switch (freq) {
      _ when days.isEmpty && monthDays.isEmpty => '',
      'WEEKLY' when each.length == 1 => ' on ${_dayName(each.first)}',
      'WEEKLY' || 'DAILY' => ' on ${_and([for (final d in each) _dayName(d).substring(0, 3)])}',
      _ when monthDays.isNotEmpty =>
        ' on ${monthDays.first == -1 ? 'the last day' : 'day ${_and([for (final d in monthDays) '$d'])}'}',
      _ when positions.isNotEmpty =>
        ' on the ${_ordinals[positions.first] ?? '${positions.first}.'} '
            '${workdays ? 'weekday' : _and([for (final d in each) _dayName(d)])}',
      _ => ' on the ${_and([for (final (n, d) in days) '${_ordinals[n] ?? '$n.'} ${_dayName(d)}'])}',
    };
    return 'Every ${interval == 1 ? unit : '$interval ${unit}s'}$on${describeEnd()}';
  }

  String describeEnd() {
    if (count != null) return ', $count ${count == 1 ? 'time' : 'times'}';
    if (until != null) return ', until ${DateFormat('d MMM y').format(until!)}';
    return '';
  }
}

/// [e] with its whole days on this phone's own clock. An all-day event is kept as the moment its day began where it was
/// made; an hour further west that is 23:00 the evening before, and it would show on two days.
Event atHome(Event e) {
  if (!e.allDay || e.start == dateOnly(e.start)) return e;
  // Noon is as far from both midnights: it stays on its own day, as for one made in Amsterdam and seen in Auckland.
  DateTime nearest(DateTime d) => dateOnly(d.add(const Duration(hours: 11, minutes: 59)));
  return e.copyWith(start: nearest(e.start), end: nearest(e.end));
}

/// When the occurrence of [e] starting at [start] ends. All-day events last whole days, also across a clock change.
DateTime occurrenceEnd(Event e, DateTime start) {
  if (!e.allDay) return start.add(e.end.difference(e.start));
  final home = atHome(e);
  return addDays(start, daysBetween(home.start, home.end));
}

/// A start as it is kept in [Event.skips]: to the minute, on the clock.
String skipKey(DateTime start) {
  // By hand: a DateFormat for every date of every series is a good part of opening a month.
  String two(int n) => n.toString().padLeft(2, '0');
  return '${start.year.toString().padLeft(4, '0')}${two(start.month)}${two(start.day)}'
      'T${two(start.hour)}${two(start.minute)}';
}

Set<String> skipsOf(Event e) => {
  for (final s in (e.skips ?? '').split(','))
    if (s.isNotEmpty) s,
};

/// Start times of [e] that fall in [from, to), expanding repeats and leaving out the dates taken out of the series.
List<DateTime> occurrences(Event e, DateTime from, DateTime to) => [
  for (final (start, _) in occurrenceTimes(e, from, to)) start,
];

/// [occurrences], each with when it ends (see [occurrenceEnd]).
List<(DateTime, DateTime)> occurrenceTimes(Event e, DateTime from, DateTime to) {
  e = atHome(e);
  final length = e.end.difference(e.start);
  final days = e.allDay ? daysBetween(e.start, e.end) : 0;
  final out = <(DateTime, DateTime)>[];
  void add(DateTime start) {
    final end = e.allDay ? addDays(start, days) : start.add(length);
    if (end.isAfter(from) || (length == Duration.zero && !start.isBefore(from))) out.add((start, end));
  }

  if (e.repeat == 'none') {
    if (e.start.isBefore(to)) add(e.start);
    return out;
  }
  // By day: no series has two on one day, and in another time zone the hour is a different one.
  final skips = {for (final s in skipsOf(e)) s.split('T').first};
  bool skipped(DateTime s) => skips.isNotEmpty && skips.contains(skipKey(s).substring(0, 8));
  final rule = RepeatRule.parse(e.rule);
  if (e.repeat == 'custom') {
    if (rule == null) {
      if (e.start.isBefore(to)) add(e.start);
      return out;
    }
    for (final s in rule.starts(e.start, from.subtract(length + const Duration(hours: 2)), to)) {
      if (!skipped(s)) add(s);
    }
    return out;
  }
  // Jump close to [from] so old daily or weekly events don't need thousands of steps.
  final gap = daysBetween(e.start, from) - length.inDays - 1;
  var i = switch (e.repeat) {
    'daily' when gap > 0 => gap,
    'weekly' when gap > 0 => gap ~/ 7,
    'biweekly' when gap > 0 => gap ~/ 14,
    'monthly' when gap > 31 => gap ~/ 31,
    'yearly' when gap > 366 => gap ~/ 366,
    _ => 0,
  };
  DateTime? nth(int n) => switch (e.repeat) {
    'daily' => DateTime(e.start.year, e.start.month, e.start.day + n, e.start.hour, e.start.minute),
    'weekly' => DateTime(e.start.year, e.start.month, e.start.day + 7 * n, e.start.hour, e.start.minute),
    'biweekly' => DateTime(e.start.year, e.start.month, e.start.day + 14 * n, e.start.hour, e.start.minute),
    'monthly' => addMonths(e.start, n),
    'yearly' => addMonths(e.start, 12 * n),
    // A repeat from a newer version: at least its first time shows.
    _ => n == 0 ? e.start : null,
  };
  for (var steps = 0; steps < 1000; steps++, i++) {
    final start = nth(i);
    if (start == null || !start.isBefore(to)) break;
    if (rule?.count != null && i >= rule!.count!) break;
    if (rule?.until != null && start.isAfter(rule!.until!)) break;
    if (!skipped(start)) add(start);
  }
  return out;
}

const repeatLabels = {
  'none': 'Never',
  'daily': 'Every day',
  'weekly': 'Every week',
  'biweekly': 'Every 2 weeks',
  'monthly': 'Every month',
  'yearly': 'Every year',
};

/// "Every week", "Every month on the last Friday, until 30 Jun 2027".
String describeRepeat(String repeat, String? rule) {
  final r = RepeatRule.parse(rule);
  if (repeat == 'custom') return r?.describe() ?? repeatLabels['none']!;
  return '${repeatLabels[repeat] ?? repeat}${repeat == 'none' ? '' : r?.describeEnd() ?? ''}';
}

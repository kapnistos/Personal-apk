// Compares when events happen as it is worked out now with how it was until December 2026, on made-up calendars.
// Run by calendar_same_test.dart, also on its own with another TZ: a clock change is different in every country.
import 'dart:io';
import 'dart:math';

import 'package:hub/core/db/database.dart';
import 'package:hub/core/repeat.dart' as now;

import 'calendar_old.dart' as old;

/// Days around which clocks change somewhere, or a day is missing (Samoa, 30 December 2011).
final _odd = [
  DateTime(2011, 12, 30),
  DateTime(2018, 11, 4),
  DateTime(2024, 2, 29),
  DateTime(2025, 4, 25),
  DateTime(2026, 3, 8),
  DateTime(2026, 3, 29),
  DateTime(2026, 4, 5),
  DateTime(2026, 9, 6),
  DateTime(2026, 10, 25),
  DateTime(2026, 11, 1),
];

DateTime _moment(Random r) {
  final minute = r.nextInt(4) * 15;
  if (r.nextInt(3) > 0) {
    final d = _odd[r.nextInt(_odd.length)];
    return DateTime(d.year, d.month, d.day - 3 + r.nextInt(7), r.nextInt(24), minute);
  }
  return DateTime(2010 + r.nextInt(18), 1 + r.nextInt(12), 1 + r.nextInt(31), r.nextInt(24), minute, r.nextInt(2) * 7);
}

String _stamp(DateTime d, {bool time = true}) {
  String two(int n) => '$n'.padLeft(2, '0');
  return '${d.year}${two(d.month)}${two(d.day)}${time ? 'T${two(d.hour)}${two(d.minute)}00' : ''}';
}

String _rule(Random r, DateTime start) {
  String pick(List<String> l) => l[r.nextInt(l.length)];
  const days = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
  final freq = pick(['DAILY', 'WEEKLY', 'WEEKLY', 'MONTHLY', 'YEARLY']);
  final some = ([...days]..shuffle(r)).take(1 + r.nextInt(4)).toList();
  return [
    'FREQ=$freq',
    if (r.nextInt(3) == 0) 'INTERVAL=${1 + r.nextInt(5)}',
    if (freq == 'WEEKLY' && r.nextInt(3) > 0 || freq == 'DAILY' && r.nextInt(3) == 0) 'BYDAY=${some.join(',')}',
    if (freq == 'MONTHLY' || freq == 'YEARLY')
      ...switch (r.nextInt(5)) {
        0 => [
          'BYDAY=${pick(['1', '2', '-1', '5', ''])}${pick(days)}',
        ],
        1 => [
          'BYMONTHDAY=${pick(['1', '15', '29', '31', '-1', '10,-2'])}',
        ],
        2 => [
          'BYDAY=MO,TU,WE,TH,FR',
          'BYSETPOS=${pick(['1', '-1', '3'])}',
        ],
        _ => <String>[],
      },
    if (r.nextInt(6) == 0) 'BYMONTH=${pick(['3', '10', '3,10', '12,1,6'])}',
    ...switch (r.nextInt(6)) {
      0 => ['COUNT=${1 + r.nextInt(300)}'],
      1 => ['UNTIL=${_stamp(start.add(Duration(days: r.nextInt(900))), time: false)}'],
      2 => [
        'UNTIL=${_stamp(start.add(Duration(hours: r.nextInt(20000))))}${pick(['', 'Z'])}',
      ],
      _ => <String>[],
    },
  ].join(';');
}

Event madeUpEvent(Random r, int id) {
  final allDay = r.nextInt(3) == 0;
  var start = _moment(r);
  final DateTime end;
  if (allDay) {
    // Some were made in another time zone, where the day begins at another moment.
    start = DateTime(start.year, start.month, start.day, r.nextInt(4) == 0 ? r.nextInt(24) : 0);
    end = DateTime(start.year, start.month, start.day + r.nextInt(4), start.hour);
  } else {
    end = start.add(Duration(minutes: [0, 0, 15, 60, 90, 600, 1440, 4000][r.nextInt(8)]));
  }
  final repeat = const [
    'none',
    'daily',
    'weekly',
    'biweekly',
    'monthly',
    'yearly',
    'custom',
    'custom',
    'custom',
    'odd',
  ];
  final how = repeat[r.nextInt(repeat.length)];
  return Event(
    id: id,
    calendarId: 1,
    title: 'Event $id',
    location: '',
    notes: '',
    start: start,
    end: end,
    allDay: allDay,
    repeat: how,
    rule: how == 'custom'
        ? (r.nextInt(20) == 0 ? 'nonsense=1;FREQ=HOURLY' : _rule(r, start))
        : how != 'none' && r.nextInt(3) == 0
        ? (r.nextBool() ? 'COUNT=${1 + r.nextInt(60)}' : 'UNTIL=${_stamp(start.add(Duration(days: r.nextInt(700))))}')
        : null,
    skips: r.nextInt(3) == 0
        ? [for (var i = 0; i < 6; i++) _stamp(start.add(Duration(days: r.nextInt(60)))).substring(0, 13)].join(',')
        : null,
  );
}

/// How many occurrences were compared. Throws at the first difference.
int compareCalendars(int seed, {int events = 400}) {
  final r = Random(seed);
  var n = 0;
  for (var i = 0; i < events; i++) {
    final e = madeUpEvent(r, i);
    for (var k = 0; k < 6; k++) {
      final at = r.nextInt(3) == 0 ? e.start : _moment(r);
      final from = DateTime(at.year, at.month, at.day - r.nextInt(3), r.nextInt(5) == 0 ? r.nextInt(24) : 0);
      final to = DateTime(from.year, from.month, from.day + const [1, 3, 7, 42, 120, 366][k]);
      final was = [for (final s in old.occurrences(e, from, to)) (s, old.occurrenceEnd(e, s))];
      final got = now.occurrenceTimes(e, from, to);
      var same = was.length == got.length;
      for (var j = 0; same && j < was.length; j++) {
        same = was[j] == got[j] && !got[j].$1.isUtc && now.occurrenceEnd(e, got[j].$1) == got[j].$2;
      }
      if (!same) {
        throw StateError(
          'seed $seed, ${DateTime.now().timeZoneName}, ${e.start} to ${e.end}, all day ${e.allDay}, ${e.repeat} '
          '${e.rule}, skips ${e.skips}\nfrom $from to $to\nwas $was\nnow $got',
        );
      }
      n += was.length;
    }
    // On a clock without summer time, as a feed from another time zone is followed.
    final rule = now.RepeatRule.parse(e.rule), before = old.RepeatRule.parse(e.rule);
    if (rule != null && before != null) {
      final s = DateTime.utc(e.start.year, e.start.month, e.start.day, e.start.hour, e.start.minute);
      final from = s.add(Duration(days: r.nextInt(500))), to = from.add(const Duration(days: 200));
      final was = before.starts(s, from, to).toList(), got = rule.starts(s, from, to).toList();
      if ('$was' != '$got') throw StateError('seed $seed, UTC, ${e.rule} from $s\nwas $was\nnow $got');
    }
  }
  return n;
}

void main(List<String> args) {
  var n = 0;
  for (var seed = 0; seed < 5; seed++) {
    n += compareCalendars(seed);
  }
  stdout.writeln('${DateTime.now().timeZoneName}: $n the same');
}

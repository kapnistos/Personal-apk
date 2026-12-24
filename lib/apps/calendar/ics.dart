import 'package:timezone/timezone.dart' as tz;

import '../../core/format.dart';
import '../../core/repeat.dart';

/// One event from an iCalendar feed, already expanded to a single occurrence.
class IcsEvent {
  IcsEvent({
    required this.uid,
    required this.title,
    required this.start,
    required this.end,
    required this.allDay,
    this.location = '',
    this.notes = '',
  });

  final String uid;
  final String title;
  final DateTime start;
  final DateTime end;
  final bool allDay;
  final String location;
  final String notes;
}

/// Parses an .ics feed (Proton, Google, Outlook share links) and expands
/// repeating events inside [from, to). Times come back in local time.
List<IcsEvent> parseIcs(String text, {required DateTime from, required DateTime to}) {
  final raw = <_Raw>[];
  _Raw? current;
  // How deep inside parts of an event we are: an alarm (VALARM) has a title, a description and a uid of its own.
  var inside = 0;

  for (final line in _unfold(text)) {
    if (line == 'BEGIN:VEVENT') {
      current = _Raw();
      inside = 0;
      continue;
    }
    if (line == 'END:VEVENT') {
      if (current != null) raw.add(current);
      current = null;
      continue;
    }
    if (current == null) continue;
    if (line.startsWith('BEGIN:')) inside++;
    if (line.startsWith('END:') && inside > 0) {
      inside--;
      continue;
    }
    if (inside > 0) continue;
    final p = _Prop.parse(line);
    if (p == null) continue;
    switch (p.name) {
      case 'EXDATE':
        current.out.add(p);
      case 'RDATE':
        current.extra.add(p);
      default:
        current.props[p.name] = p;
    }
  }

  // Instances moved or cancelled by RECURRENCE-ID overrides, per UID.
  final overridden = <String, List<_Prop>>{};
  for (final e in raw) {
    final rid = e['RECURRENCE-ID'];
    if (rid != null) (overridden[e['UID']?.value ?? ''] ??= []).add(rid);
  }

  final events = <IcsEvent>[];
  for (final e in raw) {
    try {
      // Not added one by one: an event that breaks halfway is left out whole.
      events.addAll(_expand(e, overridden[e['UID']?.value ?? ''] ?? const [], from, to).toList());
    } on FormatException {
      // One unreadable event must not cost the whole calendar.
    } on RangeError {
      // A date that is cut short.
    }
  }
  return events;
}

/// An event as it stands in the feed.
class _Raw {
  final props = <String, _Prop>{};

  /// Dates taken out of the series (EXDATE) and added to it (RDATE).
  final out = <_Prop>[], extra = <_Prop>[];

  _Prop? operator [](String name) => props[name];
}

Iterable<IcsEvent> _expand(_Raw e, List<_Prop> overridden, DateTime from, DateTime to) sync* {
  final startProp = e['DTSTART'];
  if (startProp == null) return;
  if ((e['STATUS']?.value ?? '').toUpperCase() == 'CANCELLED') return;
  final (start, allDay) = _time(startProp);
  final length = switch ((e['DTEND'], e['DURATION'])) {
    (final end?, _) => _time(end).$1.difference(start),
    (_, final duration?) => _duration(duration.value),
    _ => allDay ? const Duration(days: 1) : Duration.zero,
  };
  // Whole days are counted as days: the day the clock changes has 23 or 25 hours.
  final days = switch (e['DTEND']) {
    final end? => daysBetween(start, _time(end).$1),
    _ => length.inDays,
  };
  DateTime endOf(DateTime s) =>
      allDay ? addDays(s, days < 1 ? 1 : days) : s.add(length.isNegative ? Duration.zero : length);

  final uid = e['UID']?.value ?? '${start.toIso8601String()}-${e['SUMMARY']?.value}';
  final title = _unescape(e['SUMMARY']?.value ?? '(No title)');
  final location = _unescape(e['LOCATION']?.value ?? '');
  final notes = _unescape(e['DESCRIPTION']?.value ?? '');
  IcsEvent make(DateTime s, String suffix) => IcsEvent(
    uid: '$uid$suffix',
    title: title,
    start: s,
    end: endOf(s),
    allDay: allDay,
    location: location,
    notes: notes,
  );

  final rrule = e['RRULE'];
  if (rrule == null && e.extra.isEmpty || e['RECURRENCE-ID'] != null) {
    if (endOf(start).isAfter(from) && start.isBefore(to)) {
      yield make(start, e['RECURRENCE-ID'] != null ? '@${start.toIso8601String()}' : '');
    }
    return;
  }

  // The series follows the clock of its own time zone: a meeting at nine in New York is an hour off here in the weeks
  // when only one of the two has summer time.
  final zone = allDay ? null : _zoneOf(startProp);
  final skip = <DateTime>{}, skipDays = <String>{};
  for (final p in [...e.out, ...overridden]) {
    for (final v in p.value.split(',')) {
      final (at, whole) = _parseStamp(v, p.params['TZID'], dateOnly: p.params['VALUE'] == 'DATE');
      // Some write a date alone for a timed event, others a time for a whole day.
      whole || allDay ? skipDays.add(v.trim().substring(0, 8)) : skip.add(at);
    }
  }
  final early = from.subtract(length + const Duration(hours: 2));
  final starts = {
    if (rrule == null) start else ..._startsIn(zone, rrule.value, start, early, to),
    for (final p in e.extra)
      for (final v in p.value.split(','))
        // A period is a start and an end.
        _parseStamp(v.split('/').first, p.params['TZID'], dateOnly: p.params['VALUE'] == 'DATE').$1,
  };
  for (final s in starts) {
    if (skip.contains(s) || skipDays.isNotEmpty && skipDays.contains(skipKey(_wall(s, zone)).substring(0, 8))) continue;
    if (endOf(s).isAfter(from) && s.isBefore(to)) yield make(s, '@${s.toIso8601String()}');
  }
}

/// The time on the clock in [zone] at [t], written as UTC so that no summer time of this device gets in between.
DateTime _wall(DateTime t, tz.Location? zone) {
  if (zone == null) return t;
  final w = tz.TZDateTime.from(t, zone);
  return DateTime.utc(w.year, w.month, w.day, w.hour, w.minute, w.second);
}

Iterable<DateTime> _startsIn(tz.Location? zone, String rule, DateTime start, DateTime from, DateTime to) {
  if (zone == null) return expandRule(rule, start, to, from: from);
  var r = RepeatRule.parse(rule);
  if (r == null) return [start];
  if (r.until case final until?) {
    final inUtc = RegExp(r'UNTIL=\d{8}T\d{4,6}Z', caseSensitive: false).hasMatch(rule);
    r = r.ending(
      count: r.count,
      until: inUtc
          ? _wall(until, zone)
          : DateTime.utc(until.year, until.month, until.day, until.hour, until.minute, until.second),
    );
  }
  return r
      .starts(_wall(start, zone), _wall(from, zone), _wall(to, zone))
      .map(
        (w) => DateTime.fromMillisecondsSinceEpoch(
          tz.TZDateTime(zone, w.year, w.month, w.day, w.hour, w.minute, w.second).millisecondsSinceEpoch,
        ),
      );
}

/// Start times generated by an RRULE, up to [until].
Iterable<DateTime> expandRule(String rule, DateTime start, DateTime until, {DateTime? from}) =>
    RepeatRule.parse(rule)?.starts(start, from ?? start, until) ?? [start];

List<String> _unfold(String text) => [
  // A line that starts with a space goes on where the one before stopped.
  for (final line in text.replaceAll('\r\n', '\n').replaceAll(RegExp('\n[ \t]'), '').split('\n'))
    if (line.isNotEmpty) line,
];

class _Prop {
  _Prop(this.name, this.params, this.value);
  final String name;
  final Map<String, String> params;
  final String value;

  static _Prop? parse(String line) {
    // The value starts at the first colon outside quotes.
    var inQuotes = false;
    var colon = -1;
    for (var i = 0; i < line.length; i++) {
      final c = line[i];
      if (c == '"') inQuotes = !inQuotes;
      if (c == ':' && !inQuotes) {
        colon = i;
        break;
      }
    }
    if (colon < 0) return null;
    final head = line.substring(0, colon).split(';');
    final params = <String, String>{};
    for (final p in head.skip(1)) {
      final eq = p.indexOf('=');
      if (eq > 0) params[p.substring(0, eq).toUpperCase()] = p.substring(eq + 1).replaceAll('"', '');
    }
    return _Prop(head.first.toUpperCase(), params, line.substring(colon + 1));
  }
}

(DateTime, bool) _time(_Prop p) => _parseStamp(p.value, p.params['TZID'], dateOnly: p.params['VALUE'] == 'DATE');

(DateTime, bool) _parseStamp(String v, String? tzid, {bool dateOnly = false}) {
  final s = v.trim();
  if (dateOnly || s.length == 8) {
    return (DateTime(int.parse(s.substring(0, 4)), int.parse(s.substring(4, 6)), int.parse(s.substring(6, 8))), true);
  }
  final y = int.parse(s.substring(0, 4)), mo = int.parse(s.substring(4, 6)), d = int.parse(s.substring(6, 8));
  final h = int.parse(s.substring(9, 11)), mi = int.parse(s.substring(11, 13));
  final sec = s.length >= 15 ? int.parse(s.substring(13, 15)) : 0;
  if (s.endsWith('Z')) return (DateTime.utc(y, mo, d, h, mi, sec).toLocal(), false);
  if (tzid != null) {
    final loc = _location(tzid);
    if (loc != null) {
      final t = tz.TZDateTime(loc, y, mo, d, h, mi, sec);
      return (DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch), false);
    }
  }
  return (DateTime(y, mo, d, h, mi, sec), false);
}

/// Null for an unknown zone (or zones not loaded): its times are read as the clock here.
tz.Location? _location(String tzid) {
  // Some write a path of their own in front: "/mozilla.org/20050126_1/Europe/Amsterdam".
  final parts = tzid.split('/');
  for (final name in [windowsZones[tzid] ?? tzid, if (parts.length > 2) parts.sublist(parts.length - 2).join('/')]) {
    try {
      return tz.getLocation(name);
    } catch (_) {
      // The next way to read it.
    }
  }
  return null;
}

tz.Location? _zoneOf(_Prop p) {
  if (p.value.trim().endsWith('Z')) return tz.UTC;
  final id = p.params['TZID'];
  return id == null ? null : _location(id);
}

/// Outlook writes the zone names of Windows, not the ones everybody else uses.
const windowsZones = {
  'W. Europe Standard Time': 'Europe/Amsterdam',
  'Romance Standard Time': 'Europe/Paris',
  'Central Europe Standard Time': 'Europe/Budapest',
  'Central European Standard Time': 'Europe/Warsaw',
  'GMT Standard Time': 'Europe/London',
  'Greenwich Standard Time': 'Atlantic/Reykjavik',
  'GTB Standard Time': 'Europe/Athens',
  'FLE Standard Time': 'Europe/Helsinki',
  'E. Europe Standard Time': 'Europe/Chisinau',
  'Turkey Standard Time': 'Europe/Istanbul',
  'Russian Standard Time': 'Europe/Moscow',
  'Israel Standard Time': 'Asia/Jerusalem',
  'Egypt Standard Time': 'Africa/Cairo',
  'South Africa Standard Time': 'Africa/Johannesburg',
  'Arabian Standard Time': 'Asia/Dubai',
  'Arab Standard Time': 'Asia/Riyadh',
  'India Standard Time': 'Asia/Kolkata',
  'China Standard Time': 'Asia/Shanghai',
  'Singapore Standard Time': 'Asia/Singapore',
  'Tokyo Standard Time': 'Asia/Tokyo',
  'Korea Standard Time': 'Asia/Seoul',
  'AUS Eastern Standard Time': 'Australia/Sydney',
  'New Zealand Standard Time': 'Pacific/Auckland',
  'E. South America Standard Time': 'America/Sao_Paulo',
  'Eastern Standard Time': 'America/New_York',
  'Central Standard Time': 'America/Chicago',
  'Mountain Standard Time': 'America/Denver',
  'Pacific Standard Time': 'America/Los_Angeles',
};

Duration _duration(String v) {
  final m = RegExp(r'P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?').firstMatch(v);
  if (m == null) return Duration.zero;
  int g(int i) => int.tryParse(m.group(i) ?? '') ?? 0;
  return Duration(days: g(1) * 7 + g(2), hours: g(3), minutes: g(4), seconds: g(5));
}

String _unescape(String s) => !s.contains(r'\')
    ? s
    // In one go, so that the "\\n" of "C:\\new" is a backslash and an n.
    : s.replaceAllMapped(RegExp(r'\\([nN,;\\])'), (m) => m[1] == 'n' || m[1] == 'N' ? '\n' : m[1]!);

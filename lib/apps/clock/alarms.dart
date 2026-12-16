/// Alarms, the kitchen timer and snoozes, kept in this device's settings (they are not synced: an
/// alarm rings on the phone you set it on, not on the laptop too).
///
/// Everything here is plain data so [planAlarms] can be tested without a phone.
library;

import 'dart:convert';

import '../../core/notification_ids.dart';

export '../../core/notification_ids.dart' show maxAlarmId, snoozeNotificationId, timerNotificationId;

/// Raw settings keys.
const alarmsKey = 'clock.alarms';
const timerKey = 'clock.timer';
const snoozeKey = 'clock.snooze';
const stopwatchKey = 'clock.stopwatch';

/// How long Snooze waits.
const snoozeMinutes = 9;

/// Notification ids: [alarmIds] + alarm id * [alarmSlots] + n for the next rings, one id for snooze and one for
/// the timer (all in core/notification_ids.dart).

/// How many days ahead repeating alarms are planned. The schedule is rebuilt on every start and after
/// every change, so two weeks is plenty.
const alarmHorizonDays = 14;

const weekdayLetters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
const weekdayShort = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

class Alarm {
  const Alarm({
    required this.id,
    required this.minutes,
    this.label = '',
    this.days = 0,
    this.on = true,
    this.onceAt,
    this.skipUntil,
  });

  final int id;

  /// Minutes after midnight.
  final int minutes;
  final String label;

  /// Bit 0 = Monday … bit 6 = Sunday. 0 rings once.
  final int days;
  final bool on;

  /// For a one-off alarm: the moment it rings (ms since epoch), worked out when it was switched on.
  final int? onceAt;

  /// A repeating alarm skips every ring before this moment ("Skip next").
  final int? skipUntil;

  int get hour => minutes ~/ 60;
  int get minute => minutes % 60;
  bool get repeats => days != 0;
  bool ringsOn(int weekday) => days & (1 << (weekday - 1)) != 0;

  String get time => '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  String get daysLabel {
    if (days == 0) return 'Once';
    if (days == 0x7f) return 'Every day';
    if (days == 0x1f) return 'Weekdays';
    if (days == 0x60) return 'Weekends';
    return [
      for (var d = 1; d <= 7; d++)
        if (ringsOn(d)) weekdayShort[d - 1],
    ].join(' ');
  }

  Alarm copyWith({
    int? minutes,
    String? label,
    int? days,
    bool? on,
    int? onceAt,
    int? skipUntil,
    bool clearSkip = false,
  }) => Alarm(
    id: id,
    minutes: minutes ?? this.minutes,
    label: label ?? this.label,
    days: days ?? this.days,
    on: on ?? this.on,
    onceAt: onceAt ?? this.onceAt,
    skipUntil: clearSkip ? null : (skipUntil ?? this.skipUntil),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'm': minutes,
    if (label.isNotEmpty) 'l': label,
    if (days != 0) 'd': days,
    'on': on,
    'once': ?onceAt,
    'skip': ?skipUntil,
  };

  static Alarm? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], m = j['m'];
    if (id is! int || m is! int || m < 0 || m >= 24 * 60) return null;
    return Alarm(
      id: id,
      minutes: m,
      label: j['l'] is String ? j['l'] as String : '',
      days: j['d'] is int ? (j['d'] as int) & 0x7f : 0,
      on: j['on'] != false,
      onceAt: j['once'] is int ? j['once'] as int : null,
      skipUntil: j['skip'] is int ? j['skip'] as int : null,
    );
  }

  /// The next time this alarm rings after [now], ignoring whether it is on. Null if it never will.
  DateTime? nextAfter(DateTime now, {bool honourSkip = true}) {
    if (!repeats) {
      final at = onceAt;
      if (at == null) return null;
      final t = DateTime.fromMillisecondsSinceEpoch(at);
      return t.isAfter(now) ? t : null;
    }
    final skip = honourSkip && skipUntil != null ? DateTime.fromMillisecondsSinceEpoch(skipUntil!) : null;
    for (var i = 0; i <= 14; i++) {
      final d = DateTime(now.year, now.month, now.day + i, hour, minute);
      if (!d.isAfter(now) || !ringsOn(d.weekday)) continue;
      if (skip != null && d.isBefore(skip)) continue;
      return d;
    }
    return null;
  }

  /// Whether it will ring at all.
  bool activeAt(DateTime now) => on && nextAfter(now) != null;
}

/// The first time [minutes] after midnight comes round after [now] (today or tomorrow).
DateTime nextClock(int minutes, DateTime now) {
  final today = DateTime(now.year, now.month, now.day, minutes ~/ 60, minutes % 60);
  return today.isAfter(now) ? today : DateTime(now.year, now.month, now.day + 1, minutes ~/ 60, minutes % 60);
}

List<Alarm> readAlarms(String? raw) {
  if (raw == null || raw.isEmpty) return [];
  try {
    final list = jsonDecode(raw);
    if (list is! List) return [];
    final out = <Alarm>[];
    final seen = <int>{};
    for (final j in list) {
      final a = Alarm.fromJson(j);
      if (a != null && a.id > 0 && a.id <= maxAlarmId && seen.add(a.id)) out.add(a);
    }
    out.sort((a, b) => a.minutes.compareTo(b.minutes));
    return out;
  } catch (_) {
    return [];
  }
}

String writeAlarms(List<Alarm> alarms) => jsonEncode([for (final a in alarms) a.toJson()]);

/// An id no alarm uses yet.
int freeAlarmId(List<Alarm> alarms) {
  final used = {for (final a in alarms) a.id};
  for (var i = 1; i <= maxAlarmId; i++) {
    if (!used.contains(i)) return i;
  }
  throw StateError('Too many alarms');
}

/// A new or edited alarm, switched on, with its one-off time worked out from [now].
Alarm armed(Alarm a, DateTime now) =>
    a.copyWith(on: true, onceAt: a.repeats ? null : nextClock(a.minutes, now).millisecondsSinceEpoch, clearSkip: true);

/// A running countdown: when it ends and what it is for.
class ClockTimer {
  const ClockTimer({required this.endsAt, required this.total, this.label = '', this.pausedLeft});
  final int endsAt;
  final int total;
  final String label;

  /// Milliseconds left while paused; null while running.
  final int? pausedLeft;

  bool get paused => pausedLeft != null;
  Duration left(DateTime now) =>
      Duration(milliseconds: pausedLeft ?? (endsAt - now.millisecondsSinceEpoch).clamp(0, 1 << 40));

  Map<String, Object?> toJson() => {'end': endsAt, 'total': total, if (label.isNotEmpty) 'l': label, 'p': ?pausedLeft};

  static ClockTimer? parse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final j = jsonDecode(raw);
      if (j is! Map || j['end'] is! int || j['total'] is! int) return null;
      return ClockTimer(
        endsAt: j['end'] as int,
        total: j['total'] as int,
        label: j['l'] is String ? j['l'] as String : '',
        pausedLeft: j['p'] is int ? j['p'] as int : null,
      );
    } catch (_) {
      return null;
    }
  }
}

/// One alarm-style notification to ring.
class PlannedRing {
  const PlannedRing(this.id, this.at, this.title, this.body, this.payload);
  final int id;
  final DateTime at;
  final String title;
  final String body;
  final String payload;
}

/// Every ring for the next [alarmHorizonDays] days, from the raw settings.
List<PlannedRing> planAlarms(Map<String, String> settings, DateTime now) {
  final out = <PlannedRing>[];
  final horizon = now.add(const Duration(days: alarmHorizonDays));
  for (final a in readAlarms(settings[alarmsKey])) {
    if (!a.on) continue;
    final title = a.label.isEmpty ? 'Alarm' : a.label;
    var from = now;
    for (var n = 0; n < 20; n++) {
      final at = a.nextAfter(from);
      if (at == null || at.isAfter(horizon)) break;
      out.add(PlannedRing(alarmIds + a.id * alarmSlots + n, at, title, a.time, 'alarm:${a.id}'));
      if (!a.repeats) break;
      from = at;
    }
  }
  final snooze = _snooze(settings[snoozeKey]);
  if (snooze != null && snooze.$1.isAfter(now)) {
    out.add(PlannedRing(snoozeNotificationId, snooze.$1, snooze.$2, 'Snoozed', 'alarm:snooze'));
  }
  final t = ClockTimer.parse(settings[timerKey]);
  if (t != null && !t.paused) {
    final at = DateTime.fromMillisecondsSinceEpoch(t.endsAt);
    if (at.isAfter(now)) {
      out.add(PlannedRing(timerNotificationId, at, t.label.isEmpty ? 'Time is up' : t.label, 'Timer done', 'timer'));
    }
  }
  return out;
}

(DateTime, String)? _snooze(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final j = jsonDecode(raw);
    if (j is! Map || j['at'] is! int) return null;
    return (DateTime.fromMillisecondsSinceEpoch(j['at'] as int), j['l'] is String ? j['l'] as String : 'Alarm');
  } catch (_) {
    return null;
  }
}

String snoozeJson(DateTime at, String label) => jsonEncode({'at': at.millisecondsSinceEpoch, 'l': label});

/// "in 7 h 12 min", "in 25 min", "in under a minute".
String ringsIn(DateTime at, DateTime now) {
  final m = at.difference(now).inMinutes;
  if (m < 1) return 'in under a minute';
  final d = m ~/ (24 * 60), h = (m % (24 * 60)) ~/ 60, min = m % 60;
  if (d > 0) return 'in $d d${h > 0 ? ' $h h' : ''}';
  if (h > 0) return 'in $h h${min > 0 ? ' $min min' : ''}';
  return 'in $min min';
}

/// "1:05:09" or "05:09" for a countdown or stopwatch.
String clockText(Duration d, {bool tenths = false}) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  final base = h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  return tenths ? '$base.${(d.inMilliseconds % 1000) ~/ 100}' : base;
}

import 'package:intl/intl.dart';

import '../apps/calendar/calendar_model.dart' show Occurrence;
import '../apps/weather/weather_service.dart' show Forecast, WeatherCode;
import 'automations.dart' show afterQuietHours;
import 'format.dart';
import 'notification_ids.dart';
import 'settings.dart' show TempUnit;

/// The morning brief: one quiet notification at a time you pick, in one short line, for example
/// "12°, rain from 14:00 · Lecture at 09:00 · 3 tasks due · €42 left to spend".
///
/// The text is worked out whenever the reminder schedule is rebuilt (the app opens, goes to the background, data
/// changes, or a background sync ran, when that is on) and handed to the system to show later.
/// Pieces that would be stale by then (weather, money) are left out rather than guessed.

/// Raw key: "off" (the default) or the time, "07:30".
const briefKey = 'auto.brief';

/// The time offered when the brief is switched on.
const briefSuggestedTime = '07:30';

/// The pieces, each with its own switch ("auto.brief.weather" and so on, on unless "off").
const briefPieces = ['weather', 'event', 'tasks', 'money'];

/// Notification ids for the next seven briefs (see notification_ids.dart).
const briefIdBase = briefIds;

class BriefSettings {
  BriefSettings(Map<String, String> raw)
    : time = _time(raw[briefKey] ?? 'off'),
      weather = raw['$briefKey.weather'] != 'off',
      event = raw['$briefKey.event'] != 'off',
      tasks = raw['$briefKey.tasks'] != 'off',
      money = raw['$briefKey.money'] != 'off';

  /// (hour, minute), or null when the brief is off.
  final (int, int)? time;
  final bool weather;
  final bool event;
  final bool tasks;
  final bool money;

  static (int, int)? _time(String v) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(v.trim());
    if (m == null) return null;
    final h = int.parse(m[1]!), min = int.parse(m[2]!);
    return h > 23 || min > 59 ? null : (h, min);
  }
}

/// When the next [days] briefs come: [time] on each day from today, moved to the end of [quiet] hours when it
/// falls inside them, and only times after [now]. Built from calendar days, so a change to or from summer time
/// keeps the wall-clock time.
List<DateTime> briefTimes(DateTime now, (int, int) time, ((int, int), (int, int))? quiet, {int days = 7}) {
  final today = dateOnly(now);
  final out = <DateTime>[];
  for (var i = 0; i < days; i++) {
    final day = addDays(today, i);
    final at = afterQuietHours(DateTime(day.year, day.month, day.day, time.$1, time.$2), quiet);
    if (at.isAfter(now) && !out.contains(at)) out.add(at);
  }
  return out;
}

/// The weather piece: the temperature at the brief's hour and what the sky does for the rest of the day.
class BriefWeather {
  const BriefWeather({required this.temperature, required this.sky, this.rainFrom, this.snow = false});

  /// Already in the person's unit, rounded.
  final int temperature;

  /// "partly cloudy".
  final String sky;

  /// The first hour with rain (or snow when [snow]) likely, from the brief's hour until the evening.
  final DateTime? rainFrom;
  final bool snow;
}

bool _rainy(int code) => (code >= 51 && code <= 67) || (code >= 80 && code <= 82) || code >= 95;
bool _snowy(int code) => (code >= 71 && code <= 77) || code == 85 || code == 86;

/// The weather for a brief at [at], from a forecast loaded earlier. Null when there is no forecast, it is more
/// than a day old, or its hours don't reach [at]: then the brief goes without weather instead of guessing.
BriefWeather? briefWeather(Forecast? f, DateTime at, TempUnit unit) {
  if (f == null || at.difference(f.fetchedAt) > const Duration(hours: 24)) return null;
  final hour = DateTime(at.year, at.month, at.day, at.hour);
  final now = f.hours.where((h) => h.time == hour).firstOrNull;
  if (now == null) return null;
  final c = now.temperature;
  final t = (unit == TempUnit.celsius ? c : c * 9 / 5 + 32).round();
  final later = f.hours.where((h) => !h.time.isBefore(hour) && dateOnly(h.time) == dateOnly(at) && h.time.hour <= 21);
  final wet = later.where((h) => (_rainy(h.code) || _snowy(h.code)) && h.rainChance >= 50).firstOrNull;
  return BriefWeather(
    temperature: t,
    sky: WeatherCode.label(now.code).toLowerCase(),
    rainFrom: wet?.time,
    snow: wet != null && _snowy(wet.code),
  );
}

/// The first event worth naming for a brief at [at] on its day: the first timed one that has not ended yet,
/// else the first all-day one.
Occurrence? briefEvent(List<Occurrence> occ, DateTime at) {
  final day = dateOnly(at);
  final today = occ.where((o) => o.touches(day)).toList()..sort((a, b) => a.start.compareTo(b.start));
  return today.where((o) => !o.allDay && dateOnly(o.start) == day && o.end.isAfter(at)).firstOrNull ??
      today.where((o) => o.allDay).firstOrNull;
}

String _hm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

String _plural(int n, String one) => '$n ${n == 1 ? one : '${one}s'}';

/// The brief's one line. A piece that is null (switched off, or nothing to say) is left out; money is left out
/// when amounts are hidden.
String briefText({
  required DateTime at,
  BriefWeather? weather,
  ({String title, DateTime start, bool allDay})? event,
  int dueToday = 0,
  int overdue = 0,
  int? safeCents,
  String currency = 'EUR',
  bool hideAmounts = false,
}) {
  final parts = <String>[];
  if (weather != null) {
    final r = weather.rainFrom;
    final what = weather.snow ? 'snow' : 'rain';
    parts.add(
      '${weather.temperature}°, ${r == null ? weather.sky : (r.hour == at.hour ? what : '$what from ${_hm(r)}')}',
    );
  }
  if (event != null) {
    var title = event.title.trim().isEmpty ? 'An event' : event.title.trim();
    if (title.length > 40) title = '${title.substring(0, 39)}…';
    parts.add(event.allDay ? '$title all day' : '$title at ${_hm(event.start)}');
  }
  if (dueToday > 0) {
    parts.add('${_plural(dueToday, 'task')} due${overdue > 0 ? ', $overdue overdue' : ''}');
  } else if (overdue > 0) {
    parts.add('$overdue overdue ${overdue == 1 ? 'task' : 'tasks'}');
  }
  if (safeCents != null && !hideAmounts) {
    if (safeCents <= 0) {
      parts.add('nothing left to spend');
    } else {
      final f = NumberFormat.simpleCurrency(name: currency, decimalDigits: 0);
      parts.add('${f.format(safeCents ~/ 100)} left to spend');
    }
  }
  if (parts.isEmpty) return 'Nothing planned today';
  final s = parts.join(' · ');
  return '${s[0].toUpperCase()}${s.substring(1)}';
}

/// The brief's title.
String briefTitle(DateTime at) => at.hour < 12 ? 'Good morning' : 'Your day';

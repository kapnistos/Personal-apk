import 'dart:math' as math;

import 'weather_service.dart';

/// A stretch of time from [at] until the next one, and whether it is wet.
typedef _Step = ({DateTime at, bool wet});

/// Builds a calm, one-line plain-English summary of what is left of today's
/// weather from [now] through 22:00. Returns null when there are no remaining
/// daytime hours to summarize (for example late at night or with an empty list).
///
/// For the time [rain] covers it decides what is wet and when, so this never says "Dry until 13:00" above a radar that
/// has rain at 10:55. The hours of [hourly] tell the rest.
String? buildDayOutlook(List<HourForecast> hourly, DateTime now, {Nowcast? rain}) {
  if (hourly.isEmpty || now.hour >= 22) return null;

  bool today(DateTime t) => t.year == now.year && t.month == now.month && t.day == now.day && t.hour <= 22;
  final remaining = hourly.where((h) => today(h.time) && h.time.hour >= now.hour).toList()
    ..sort((a, b) => a.time.compareTo(b.time));
  if (remaining.isEmpty) return null;

  final near = rain?.upcoming(now);
  final until = near == null || near.points.isEmpty ? null : near.end;
  final steps = <_Step>[
    if (until != null)
      for (final p in near!.points)
        if (today(p.time)) (at: p.time, wet: p.mmPerHour >= RainLevel.wet),
    for (final h in remaining)
      if (until == null)
        (at: h.time, wet: _isWet(h))
      else if (h.time.add(const Duration(hours: 1)).isAfter(until) && today(until))
        (at: h.time.isBefore(until) ? until : h.time, wet: _isWet(h)),
  ];
  if (steps.isEmpty) return null;

  // Whole hours between two moments, for the best window in them.
  List<HourForecast> hoursIn(DateTime from, DateTime? to) => [
    for (final h in remaining)
      if ((h.time.hour == now.hour ? !now.isBefore(from) : !h.time.isBefore(from)) &&
          (to == null || !h.time.add(const Duration(hours: 1)).isAfter(to)))
        h,
  ];
  HourForecast? hourOf(DateTime t) => remaining.where((h) => h.time.hour == t.hour).firstOrNull;

  final firstWet = steps.indexWhere((s) => s.wet);

  // Case 1: dry for the rest of the day.
  if (firstWet < 0) {
    final allClear = remaining.every((h) => h.code <= 1);
    final lead = allClear
        ? (now.hour < 15 ? 'Clear all day' : 'Clear for the rest of the day')
        : (now.hour < 15 ? 'Dry all day' : 'Dry for the rest of the day');

    final window = _bestWindow(remaining);
    if (window != null && _hasDistinctPeak(remaining, window)) {
      return '$lead · Best window ${_hh(window.start)}–${_hh(window.end)}';
    }
    return lead;
  }

  final precipWord = _precipWord([
    for (final s in steps)
      if (s.wet) ?hourOf(s.at),
  ]);

  // Case 2: wet right now.
  if (firstWet == 0) {
    final clearIdx = steps.indexWhere((s) => !s.wet);
    if (clearIdx < 0) return '$precipWord for the rest of the day';

    final clear = steps[clearIdx].at;
    final lead = '$precipWord clearing around ${_hm(clear)}';
    final nextWet = steps.skip(clearIdx).where((s) => s.wet).firstOrNull;
    if (nextWet != null) {
      // Between two showers it is not worth calling dry.
      return nextWet.at.difference(clear) >= const Duration(hours: 1) ? '$lead · Dry until ${_hm(nextWet.at)}' : lead;
    }

    final afterClear = hoursIn(clear, null);
    final window = _bestWindow(afterClear);
    if (window != null && _hasDistinctPeak(afterClear, window)) {
      return '$lead · Best window ${_hh(window.start)}–${_hh(window.end)}';
    }
    return lead;
  }

  // Case 3: dry now, precipitation later today.
  final wetAt = steps[firstWet].at;
  if (wetAt.hour <= remaining.first.time.hour + 1) {
    return '$precipWord likely from ${_hm(wetAt)}';
  }

  final lead = 'Dry until ${_hm(wetAt)}';
  final dryBeforeRain = hoursIn(remaining.first.time, wetAt);
  final window = _bestWindow(dryBeforeRain);
  if (window != null &&
      _hasDistinctPeak(dryBeforeRain, window) &&
      (window.start > remaining.first.time.hour || window.end < wetAt.hour)) {
    return '$lead · Best window ${_hh(window.start)}–${_hh(window.end)}';
  }
  return lead;
}

bool _isPrecipCode(int code) => code >= 51;

bool _isSnowCode(int code) => (code >= 71 && code <= 77) || code == 85 || code == 86;

bool _isWet(HourForecast h) => h.rainChance >= 40 || _isPrecipCode(h.code);

String _precipWord(List<HourForecast> wetHours) {
  final hasSnow = wetHours.any((h) => _isSnowCode(h.code));
  final hasRain = wetHours.any((h) => (_isPrecipCode(h.code) && !_isSnowCode(h.code)) || !_isPrecipCode(h.code));
  return hasSnow && !hasRain ? 'Snow' : 'Rain';
}

String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

String _hh(int hour) => '${hour.toString().padLeft(2, '0')}:00';

class _Window {
  const _Window(this.start, this.end, this.score);
  final int start;
  final int end;
  final double score;
}

double _hourScore(HourForecast h) {
  final skyBonus = switch (h.code) {
    <= 1 => 1.5,
    2 => 0.75,
    3 => 0.0,
    _ => -1.0,
  };
  return h.temperature + skyBonus - (h.rainChance * 0.05);
}

/// Picks the warmest, brightest contiguous window of 2–4 hours within a dry stretch.
_Window? _bestWindow(List<HourForecast> dryRun) {
  if (dryRun.length < 3) return null;
  final len = math.min(4, dryRun.length);
  _Window? best;
  for (var i = 0; i <= dryRun.length - len; i++) {
    final slice = dryRun.sublist(i, i + len);
    // Ensure the slice is genuinely contiguous in hours.
    var contiguous = true;
    for (var j = 1; j < slice.length; j++) {
      if (slice[j].time.hour != slice[j - 1].time.hour + 1) {
        contiguous = false;
        break;
      }
    }
    if (!contiguous) continue;
    var sum = 0.0;
    for (final h in slice) {
      sum += _hourScore(h);
    }
    final avg = sum / len;
    if (best == null || avg > best.score) {
      best = _Window(slice.first.time.hour, slice.last.time.hour + 1, avg);
    }
  }
  return best;
}

/// True when [window] is noticeably better than the rest of [dryRun] and
/// narrower than the full stretch, so naming it adds real information.
bool _hasDistinctPeak(List<HourForecast> dryRun, _Window window) {
  if (dryRun.length < 5) return false;
  if (window.start == dryRun.first.time.hour && window.end == dryRun.last.time.hour + 1) {
    return false;
  }
  var minScore = double.infinity;
  for (final h in dryRun) {
    final s = _hourScore(h);
    if (s < minScore) minScore = s;
  }
  return (window.score - minScore) >= 2.0;
}

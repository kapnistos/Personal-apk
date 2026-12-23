import 'dart:math' as math;

import 'weather_service.dart';

/// Builds a calm, one-line plain-English summary of what is left of today's
/// weather from [now] through 22:00. Returns null when there are no remaining
/// daytime hours to summarize (for example late at night or with an empty list).
String? buildDayOutlook(List<HourForecast> hourly, DateTime now) {
  if (hourly.isEmpty || now.hour >= 22) return null;

  final remaining =
      hourly
          .where(
            (h) =>
                h.time.year == now.year &&
                h.time.month == now.month &&
                h.time.day == now.day &&
                h.time.hour >= now.hour &&
                h.time.hour <= 22,
          )
          .toList()
        ..sort((a, b) => a.time.compareTo(b.time));

  if (remaining.isEmpty) return null;

  final wet = remaining.where(_isWet).toList();
  final dry = remaining.where((h) => !_isWet(h)).toList();

  // Case 1: dry for the rest of the day.
  if (wet.isEmpty) {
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

  final precipWord = _precipWord(wet);

  // Case 2: wet right now.
  if (_isWet(remaining.first)) {
    if (dry.isEmpty) return '$precipWord for the rest of the day';

    final clearIdx = remaining.indexWhere((h) => !_isWet(h));
    final clearHour = remaining[clearIdx].time.hour;
    final afterClear = remaining.sublist(clearIdx);
    final nextWetIdx = afterClear.indexWhere(_isWet);

    if (nextWetIdx != -1) {
      final nextWetHour = afterClear[nextWetIdx].time.hour;
      if (nextWetHour > clearHour) {
        return '$precipWord clearing around ${_hh(clearHour)} · Dry until ${_hh(nextWetHour)}';
      }
      return '$precipWord clearing around ${_hh(clearHour)}';
    }

    final window = _bestWindow(afterClear);
    if (window != null && _hasDistinctPeak(afterClear, window)) {
      return '$precipWord clearing around ${_hh(clearHour)} · Best window ${_hh(window.start)}–${_hh(window.end)}';
    }
    return '$precipWord clearing around ${_hh(clearHour)}';
  }

  // Case 3: dry now, precipitation later today.
  final firstWetIdx = remaining.indexWhere(_isWet);
  final firstWetHour = remaining[firstWetIdx].time.hour;
  final dryBeforeRain = remaining.sublist(0, firstWetIdx);

  if (firstWetHour <= remaining.first.time.hour + 1) {
    return '$precipWord likely from ${_hh(firstWetHour)}';
  }

  final lead = 'Dry until ${_hh(firstWetHour)}';
  final window = _bestWindow(dryBeforeRain);
  if (window != null &&
      _hasDistinctPeak(dryBeforeRain, window) &&
      (window.start > remaining.first.time.hour || window.end < firstWetHour)) {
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

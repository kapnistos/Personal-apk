import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../core/fetch.dart';
import '../../core/format.dart';
import '../../core/load_banner.dart' show CausedError, HttpStatusError;
import 'weather_store.dart';

/// Weather data from Open-Meteo (free, no API key).
class Forecast {
  Forecast({
    required this.temperature,
    required this.feelsLike,
    required this.humidity,
    required this.wind,
    required this.code,
    required this.isDay,
    required this.hours,
    required this.days,
    required this.fetchedAt,
    this.windDirection,
    this.gusts,
    this.uvIndex,
    this.pressure,
    this.utcOffset,
  });

  final double temperature;
  final double feelsLike;
  final int humidity;
  final double wind;
  final int code;
  final bool isDay;
  final List<HourForecast> hours;
  final List<DayForecast> days;
  final DateTime fetchedAt;

  /// Where the wind comes from, in degrees (0 = north). Null when the source does not say.
  final double? windDirection;

  /// Wind gusts in km/h.
  final double? gusts;
  final double? uvIndex;

  /// Sea-level pressure in hPa.
  final double? pressure;

  /// The place's offset from UTC. All times in this forecast are the place's own clock; null means the
  /// device's clock.
  final Duration? utcOffset;

  /// The time now on the place's own clock, so a city in another time zone lines up with its hours.
  DateTime get localNow => placeNow(utcOffset);

  String source = '';
  String? note;

  /// Whether what was measured ([temperature], [wind] and so on) is too long ago to pass for now.
  bool get old => DateTime.now().difference(fetchedAt) >= const Duration(hours: 1);

  /// The hours from the one [now] falls in, so a forecast loaded a while ago does not start in the past.
  List<HourForecast> hoursFrom([DateTime? now]) {
    now ??= localNow;
    final hour = DateTime(now.year, now.month, now.day, now.hour);
    return [
      for (final h in hours)
        if (!h.time.isBefore(hour)) h,
    ];
  }

  /// The days from the place's today on: a forecast from last night does not still open with yesterday.
  List<DayForecast> daysFrom([DateTime? now]) {
    final today = dateOnly(now ?? localNow);
    return [
      for (final d in days)
        if (!d.date.isBefore(today)) d,
    ];
  }

  factory Forecast.fromJson(Map<String, dynamic> j) {
    final c = j['current'] as Map<String, dynamic>;
    final h = j['hourly'] as Map<String, dynamic>;
    final d = j['daily'] as Map<String, dynamic>;
    final now = DateTime.parse(c['time'] as String);
    final isDay = (c['is_day'] as num?) == 1;
    // A list can be missing or shorter than the times when a model has no value for it.
    num? at(Map<String, dynamic> m, String key, int i) {
      final list = m[key];
      final v = list is List && i < list.length ? list[i] : null;
      return v is num ? v : null;
    }

    final all = <HourForecast>[];
    final hTimes = (h['time'] as List).cast<String>();
    for (var i = 0; i < hTimes.length; i++) {
      final temp = at(h, 'temperature_2m', i);
      // Unknown is not zero degrees.
      if (temp == null) continue;
      final lit = at(h, 'is_day', i);
      all.add(
        HourForecast(
          time: DateTime.parse(hTimes[i]),
          temperature: temp.toDouble(),
          code: at(h, 'weather_code', i)?.toInt() ?? 0,
          rainChance: at(h, 'precipitation_probability', i)?.toInt() ?? 0,
          isDay: lit == null ? null : lit == 1,
        ),
      );
    }

    final days = <DayForecast>[];
    final dTimes = (d['time'] as List).cast<String>();
    DateTime? sun(String key, int i) {
      final list = d[key];
      final v = list is List && i < list.length ? list[i] : null;
      return v is String ? DateTime.tryParse(v) : null;
    }

    for (var i = 0; i < dTimes.length; i++) {
      final max = at(d, 'temperature_2m_max', i), min = at(d, 'temperature_2m_min', i);
      if (max == null || min == null) continue;
      final date = DateTime.parse(dTimes[i]);
      final (sunrise, sunset) = sunTimes(date, sun('sunrise', i), sun('sunset', i), all, isDay: isDay);
      days.add(
        DayForecast(
          date: date,
          max: max.toDouble(),
          min: min.toDouble(),
          code: at(d, 'weather_code', i)?.toInt() ?? 0,
          rainChance: at(d, 'precipitation_probability_max', i)?.toInt() ?? 0,
          sunrise: sunrise,
          sunset: sunset,
        ),
      );
    }

    final hours = all.where((h) => !h.time.isBefore(now.subtract(const Duration(minutes: 59)))).toList();
    final temperature = (c['temperature_2m'] as num?)?.toDouble() ?? hours.firstOrNull?.temperature;
    if (temperature == null) throw const FormatException('No temperature');
    return Forecast(
      temperature: temperature,
      feelsLike: (c['apparent_temperature'] as num?)?.toDouble() ?? temperature,
      humidity: (c['relative_humidity_2m'] as num?)?.toInt() ?? 0,
      wind: _num(c['wind_speed_10m']),
      code: (c['weather_code'] as num?)?.toInt() ?? hours.firstOrNull?.code ?? 0,
      isDay: isDay,
      hours: hours,
      days: days,
      fetchedAt: DateTime.now(),
      windDirection: (c['wind_direction_10m'] as num?)?.toDouble(),
      gusts: (c['wind_gusts_10m'] as num?)?.toDouble(),
      uvIndex: (c['uv_index'] as num?)?.toDouble(),
      pressure: (c['pressure_msl'] as num?)?.toDouble(),
      utcOffset: j['utc_offset_seconds'] is num ? Duration(seconds: (j['utc_offset_seconds'] as num).toInt()) : null,
    );
  }

  /// This forecast as [WeatherStore] keeps it. Times on the place's clock are written without a zone, so they
  /// read back the same after travelling; only the moment it was loaded is an instant.
  Map<String, Object?> toStored() => {
    'at': fetchedAt.toUtc().toIso8601String(),
    'offset': utcOffset?.inSeconds,
    'source': source,
    'note': note,
    't': temperature,
    'feels': feelsLike,
    'humidity': humidity,
    'wind': wind,
    'code': code,
    'day': isDay,
    'dir': windDirection,
    'gusts': gusts,
    'uv': uvIndex,
    'hpa': pressure,
    'hours': [
      for (final h in hours) [h.time.toIso8601String(), h.temperature, h.code, h.rainChance, h.isDay],
    ],
    'days': [
      for (final d in days)
        [
          d.date.toIso8601String(),
          d.max,
          d.min,
          d.code,
          d.rainChance,
          d.sunrise.toIso8601String(),
          d.sunset.toIso8601String(),
        ],
    ],
  };

  factory Forecast.fromStored(Map<String, dynamic> j) {
    double? n(String key) => (j[key] as num?)?.toDouble();
    return Forecast(
        temperature: n('t')!,
        feelsLike: n('feels')!,
        humidity: j['humidity'] as int,
        wind: n('wind')!,
        code: j['code'] as int,
        isDay: j['day'] as bool,
        fetchedAt: DateTime.parse(j['at'] as String).toLocal(),
        utcOffset: j['offset'] == null ? null : Duration(seconds: j['offset'] as int),
        windDirection: n('dir'),
        gusts: n('gusts'),
        uvIndex: n('uv'),
        pressure: n('hpa'),
        hours: [
          for (final h in (j['hours'] as List).cast<List<dynamic>>())
            HourForecast(
              time: DateTime.parse(h[0] as String),
              temperature: (h[1] as num).toDouble(),
              code: h[2] as int,
              rainChance: h[3] as int,
              isDay: h[4] as bool?,
            ),
        ],
        days: [
          for (final d in (j['days'] as List).cast<List<dynamic>>())
            DayForecast(
              date: DateTime.parse(d[0] as String),
              max: (d[1] as num).toDouble(),
              min: (d[2] as num).toDouble(),
              code: d[3] as int,
              rainChance: d[4] as int,
              sunrise: DateTime.parse(d[5] as String),
              sunset: DateTime.parse(d[6] as String),
            ),
        ],
      )
      ..source = j['source'] as String? ?? ''
      ..note = j['note'] as String?;
  }

  static double _num(Object? v) => (v as num?)?.toDouble() ?? 0;
}

/// The wall-clock time now at a place [offset] from UTC, or the device's own time when unknown.
DateTime placeNow(Duration? offset) {
  if (offset == null) return DateTime.now();
  final u = DateTime.now().toUtc().add(offset);
  return DateTime(u.year, u.month, u.day, u.hour, u.minute, u.second);
}

/// When the sun is up on [date]. Far north and south it can stay up or down all day; services then leave the times
/// out or send a placeholder such as 1970, so the hours of that day decide. Up all day is midnight to midnight,
/// down all day is midnight twice.
(DateTime, DateTime) sunTimes(
  DateTime date,
  DateTime? sunrise,
  DateTime? sunset,
  List<HourForecast> hours, {
  required bool isDay,
}) {
  bool near(DateTime? t) => t != null && daysBetween(date, t).abs() <= 1;
  if (near(sunrise) && near(sunset) && sunset!.isAfter(sunrise!)) return (sunrise, sunset);
  final known = [
    for (final h in hours)
      if (h.isDay != null && dateOnly(h.time) == date) h,
  ];
  final lit = known.where((h) => h.isDay!).toList();
  if (known.isEmpty ? isDay : lit.length == known.length) return (date, addDays(date, 1));
  if (lit.isEmpty) return (date, date);
  final last = lit.last.time;
  return (lit.first.time, DateTime(last.year, last.month, last.day, last.hour + 1));
}

/// "SW" for 225 degrees: the direction the wind blows from.
String compassPoint(double degrees) {
  const names = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
  return names[((degrees % 360) / 45).round() % 8];
}

/// How strong the sun is, by the WHO bands, which go by the whole number shown beside it: 2.6 reads "3 · Moderate".
String uvLabel(double uv) => switch (uv.round()) {
  < 3 => 'Low',
  < 6 => 'Moderate',
  < 8 => 'High',
  < 11 => 'Very high',
  _ => 'Extreme',
};

class HourForecast {
  HourForecast({
    required this.time,
    required this.temperature,
    required this.code,
    required this.rainChance,
    this.isDay,
  });
  final DateTime time;
  final double temperature;
  final int code;
  final int rainChance;

  /// Whether the sun is up. Null when the source does not say.
  final bool? isDay;
}

class DayForecast {
  DayForecast({
    required this.date,
    required this.max,
    required this.min,
    required this.code,
    required this.rainChance,
    required this.sunrise,
    required this.sunset,
  });
  final DateTime date;
  final double max;
  final double min;
  final int code;
  final int rainChance;
  final DateTime sunrise;
  final DateTime sunset;

  /// The sun never sets, or never rises, on this day (see [sunTimes]).
  bool get sunUpAllDay => !sunrise.isAfter(date) && !sunset.isBefore(addDays(date, 1));
  bool get sunDownAllDay => !sunset.isAfter(sunrise);
}

class Place {
  Place({required this.name, required this.region, required this.latitude, required this.longitude, this.country});
  final String name;
  final String region;
  final double latitude;
  final double longitude;

  /// Two letters, as in "NL".
  final String? country;
}

class WeatherException implements Exception, CausedError {
  WeatherException(this.message, {this.cause});
  final String message;

  /// The network error underneath, when there was one, so screens can name it in plain words.
  @override
  final Object? cause;
  @override
  String toString() => message;
}

/// One point of the short-term rain forecast.
class RainPoint {
  RainPoint(this.time, this.mmPerHour);
  final DateTime time;
  final double mmPerHour;
}

/// How hard it rains, by the usual bands: light under 1 mm/h, moderate up to 5, heavy above.
enum RainLevel {
  none('Dry'),
  light('Light'),
  moderate('Moderate'),
  heavy('Heavy');

  const RainLevel(this.label);
  final String label;

  /// Below this it is too little to notice, and the summary calls it dry.
  static const wet = 0.1;

  static RainLevel of(double mmPerHour) => mmPerHour < wet
      ? none
      : mmPerHour < 1
      ? light
      : mmPerHour < 5
      ? moderate
      : heavy;
}

class Nowcast {
  Nowcast({required this.points, required this.source, this.radarUntil, this.utcOffset});
  final List<RainPoint> points;
  final String source;

  /// The place's offset from UTC; times are on the place's clock. Null means the device's clock.
  final Duration? utcOffset;

  /// Where the radar steps end and the coarser model steps begin. Null when there is no radar.
  final DateTime? radarUntil;

  bool get dry => points.every((p) => p.mmPerHour < RainLevel.wet);

  /// The wettest step, or null when it stays dry.
  RainPoint? get peak {
    if (dry) return null;
    return points.reduce((a, b) => b.mmPerHour > a.mmPerHour ? b : a);
  }

  /// When the forecast ends: the last step plus its length.
  DateTime get end {
    if (points.isEmpty) return DateTime.now();
    if (points.length == 1) return points.last.time.add(const Duration(minutes: 5));
    return points.last.time.add(points.last.time.difference(points[points.length - 2].time));
  }

  /// The same forecast from the step that holds [now] onwards, so one fetched a while ago does not still say
  /// "Rain from 11:50" at one o'clock. Empty when every step has passed.
  Nowcast upcoming([DateTime? now]) {
    now ??= placeNow(utcOffset);
    if (points.isNotEmpty && now.difference(points.last.time) > const Duration(minutes: 15)) {
      return Nowcast(points: const [], source: source, radarUntil: radarUntil, utcOffset: utcOffset);
    }
    final current = points.lastIndexWhere((p) => !p.time.isAfter(now!));
    if (current <= 0) return this;
    return Nowcast(points: points.sublist(current), source: source, radarUntil: radarUntil, utcOffset: utcOffset);
  }

  /// A one-line summary, e.g. "Rain starting around 14:35".
  String summary(String Function(DateTime) fmt) {
    if (points.isEmpty) return 'No short-term data';
    final wetNow = points.first.mmPerHour >= RainLevel.wet;
    if (dry) return 'No rain expected in the next ${_hours()}';
    if (wetNow) {
      final stop = points.firstWhere((p) => p.mmPerHour < RainLevel.wet, orElse: () => points.last);
      return stop == points.last && stop.mmPerHour >= RainLevel.wet
          ? 'Rain for the next ${_hours()}'
          : 'Rain stopping around ${fmt(stop.time)}';
    }
    final start = points.firstWhere((p) => p.mmPerHour >= RainLevel.wet);
    return 'Rain starting around ${fmt(start.time)}';
  }

  /// "4 hours", "1 hour", or "45 minutes" for what is left of the window.
  String _hours() {
    final minutes = end.difference(points.first.time).inMinutes;
    if (minutes < 55) return '$minutes minutes';
    final h = (minutes / 60).round();
    return h == 1 ? 'hour' : '$h hours';
  }
}

enum WeatherProvider { openMeteo, google }

class WeatherService {
  WeatherService({http.Client? client, this._store = const WeatherStore()}) : _client = client ?? http.Client();

  static final instance = WeatherService();

  final http.Client _client;
  final _cache = <String, Forecast>{};
  final _nowcastCache = <String, (DateTime, Nowcast)>{};

  /// Requests under way. Home, its widgets and the Weather page ask for the same place at the same moment; they
  /// share one answer.
  final _loading = <String, Future<Forecast>>{};
  final _nowcastLoading = <String, Future<Nowcast>>{};

  final WeatherStore _store;
  bool _restored = false;
  Future<void> _saving = Future.value();

  /// Goes up when the source changes, so an open page loads again.
  final sourceChanges = ValueNotifier<int>(0);

  /// Forecasts loaded before this came from another source: still fine to show, but no longer fresh.
  DateTime? _freshSince;

  /// Google Maps Platform key. When set, Google Weather is used for the forecast.
  String googleKey = '';

  WeatherProvider get provider => googleKey.isEmpty ? WeatherProvider.openMeteo : WeatherProvider.google;

  /// Puts data in the caches. Used by the screenshot harness.
  void seed(double lat, double lon, Forecast f, Nowcast n) {
    _cache[_key(lat, lon)] = f;
    _nowcastCache[_key(lat, lon)] = (DateTime.now(), n);
  }

  /// Returns a cached forecast if it is under 15 minutes old.
  Forecast? cached(double lat, double lon) {
    final f = _cache[_key(lat, lon)];
    if (f == null || (_freshSince?.isAfter(f.fetchedAt) ?? false)) return null;
    final age = DateTime.now().difference(f.fetchedAt);
    // Loaded "in the future" means the device clock was set back; that must not count as fresh for ever.
    return age.inMinutes >= 15 || age.inMinutes < -1 ? null : f;
  }

  /// The last forecast loaded for this place, however old: shown under a "couldn't update" banner when a new
  /// one can't be fetched.
  Forecast? lastKnown(double lat, double lon) => _cache[_key(lat, lon)];

  /// Reads back what earlier runs of the app loaded. Anything loaded since then wins.
  Future<void> restore() async {
    if (_restored) return;
    final saved = await _store.read();
    if (_restored) return;
    _restored = true;
    for (final e in saved.entries) {
      _cache.putIfAbsent(e.key, () => e.value);
    }
  }

  Future<Forecast> forecast(double lat, double lon, {bool force = false}) async {
    final key = _key(lat, lon);
    if (!_restored && _cache[key] == null) await restore();
    if (!force) {
      final c = cached(lat, lon);
      if (c != null) return c;
    }
    return _shared(_loading, key, () => _fetch(key, lat, lon));
  }

  /// Joins the request for [key] that is already under way, or starts one.
  static Future<T> _shared<T>(Map<String, Future<T>> loading, String key, Future<T> Function() start) {
    final running = loading[key];
    if (running != null) return running;
    late final Future<T> f;
    f = start().whenComplete(() {
      if (identical(loading[key], f)) loading.remove(key);
    });
    return loading[key] = f;
  }

  Future<Forecast> _fetch(String key, double lat, double lon) async {
    final source = sourceChanges.value;
    Forecast f;
    if (provider == WeatherProvider.google) {
      try {
        f = await GoogleWeather(_client, googleKey).forecast(lat, lon);
      } on WeatherException {
        // Fall back so a bad key or quota never leaves the screen empty.
        f = await _openMeteo(lat, lon);
        f.note = 'Google Weather failed, showing Open-Meteo';
      }
    } else {
      f = await _openMeteo(lat, lon);
    }
    // The source changed while this was loading: the next request brings the right one.
    if (source != sourceChanges.value) return f;
    _cache[key] = f;
    // One at a time, so two places loaded together both end up in the file.
    _saving = _saving.then((_) async {
      await restore();
      await _store.write(Map.of(_cache));
    });
    return f;
  }

  /// Finishes when every loaded forecast is on disk.
  @visibleForTesting
  Future<void> get saved => _saving;

  Future<Forecast> _openMeteo(double lat, double lon) async {
    final uri = Uri.https('api.open-meteo.com', '/v1/forecast', {
      'latitude': '$lat',
      'longitude': '$lon',
      'current':
          'temperature_2m,apparent_temperature,relative_humidity_2m,is_day,weather_code,wind_speed_10m,'
          'wind_direction_10m,wind_gusts_10m,uv_index,pressure_msl',
      'hourly': 'temperature_2m,weather_code,precipitation_probability,is_day',
      'daily': 'weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,sunrise,sunset',
      'timezone': 'auto',
      'forecast_days': '10',
    });
    final json = await _getJson(uri);
    final Forecast f;
    try {
      f = Forecast.fromJson(json);
    } catch (_) {
      // A changed or truncated answer should show a message, not an endless spinner.
      throw WeatherException('The forecast came back in a form Ember could not read. Try again later.');
    }
    f.source = 'Open-Meteo';
    return f;
  }

  /// Rain for the next 4 hours. Uses Buienradar radar (5-minute steps, about
  /// 2 hours) inside its coverage area, and Open-Meteo 15-minute data for the
  /// rest of the window or anywhere else.
  Future<Nowcast> nowcast(double lat, double lon, {bool force = false}) async {
    final key = _key(lat, lon);
    final hit = _nowcastCache[key];
    if (!force && hit != null) {
      final age = DateTime.now().difference(hit.$1).inMinutes;
      if (age < 5 && age >= -1) return hit.$2;
    }
    return _shared(_nowcastLoading, key, () => _fetchNowcast(key, lat, lon));
  }

  Future<Nowcast> _fetchNowcast(String key, double lat, double lon) async {
    final results = await Future.wait<Object?>([
      if (Buienradar.covers(lat, lon)) Buienradar(_client).text(lat, lon).catchError((_) => ''),
      _openMeteoMinutely(lat, lon).catchError((_) => (<RainPoint>[], null)),
    ]);
    final (model, modelOffset) = results.last as (List<RainPoint>, Duration?);
    // Without the model's answer the forecast still knows the place's clock; the device may be elsewhere.
    final offset = modelOffset ?? _cache[key]?.utcOffset;
    // Radar times are the place's clock too (Dutch/Belgian time), so read them against the place's date.
    final radarText = results.length == 2 ? results.first as String : '';
    final radar = radarText.isEmpty ? <RainPoint>[] : Buienradar.parse(radarText, now: placeNow(offset));
    if (radar.isEmpty && model.isEmpty) {
      throw WeatherException('Short-term rain forecast unavailable.');
    }
    final points = [...radar];
    final radarEnd = radar.isEmpty ? null : radar.last.time.add(const Duration(minutes: 5));
    // Model steps that start before the radar runs out would overlap it.
    points.addAll(model.where((p) => radarEnd == null || !p.time.isBefore(radarEnd)));
    final n = Nowcast(
      points: points,
      source: radar.isEmpty ? 'Open-Meteo' : 'Buienradar + Open-Meteo',
      radarUntil: radarEnd,
      utcOffset: offset,
    );
    _nowcastCache[key] = (DateTime.now(), n);
    return n;
  }

  Future<(List<RainPoint>, Duration?)> _openMeteoMinutely(double lat, double lon) async {
    final uri = Uri.https('api.open-meteo.com', '/v1/forecast', {
      'latitude': '$lat',
      'longitude': '$lon',
      'minutely_15': 'precipitation',
      'forecast_minutely_15': '18',
      'past_minutely_15': '1',
      'timezone': 'auto',
    });
    final j = await _getJson(uri);
    final m = j['minutely_15'] as Map<String, dynamic>;
    final times = (m['time'] as List).cast<String>();
    final values = m['precipitation'] as List;
    final offset = j['utc_offset_seconds'] is num ? Duration(seconds: (j['utc_offset_seconds'] as num).toInt()) : null;
    final points = [
      for (var i = 0; i < times.length; i++)
        // Each value is the rain of the 15 minutes before its time stamp, in mm; turn it into mm/h at the
        // start of those 15 minutes, the way radar steps are stamped.
        RainPoint(
          DateTime.parse(times[i]).subtract(const Duration(minutes: 15)),
          ((values[i] as num?)?.toDouble() ?? 0) * 4,
        ),
    ];
    return (points, offset);
  }

  /// The source or its key changed: load everything again. What is on screen stays until that worked.
  void clearCache() {
    _freshSince = DateTime.now();
    _loading.clear();
    sourceChanges.value++;
  }

  /// The town at a position, from BigDataCloud's free lookup (no key). Null if unknown.
  Future<String?> placeName(double lat, double lon) async {
    try {
      final j = await _getJson(
        Uri.https('api.bigdatacloud.net', '/data/reverse-geocode-client', {
          'latitude': '$lat',
          'longitude': '$lon',
          'localityLanguage': 'en',
        }),
      );
      final name = [j['city'], j['locality']].whereType<String>().where((s) => s.isNotEmpty).firstOrNull;
      return name;
    } catch (_) {
      return null;
    }
  }

  Future<List<Place>> search(String name) async {
    if (name.trim().length < 2) return [];
    final uri = Uri.https('geocoding-api.open-meteo.com', '/v1/search', {
      'name': name.trim(),
      'count': '8',
      'language': 'en',
      'format': 'json',
    });
    final json = await _getJson(uri);
    final results = (json['results'] as List?) ?? [];
    return results.map((r) {
      final m = r as Map<String, dynamic>;
      final region = [m['admin1'], m['country']].whereType<String>().where((s) => s.isNotEmpty).join(', ');
      return Place(
        name: m['name'] as String,
        region: region,
        latitude: (m['latitude'] as num).toDouble(),
        longitude: (m['longitude'] as num).toDouble(),
        country: m['country_code'] as String?,
      );
    }).toList();
  }

  Future<Map<String, dynamic>> _getJson(Uri uri) async {
    final text = await fetchText(_client, uri);
    try {
      return jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      throw WeatherException('The weather service sent something Ember could not read.');
    }
  }

  String _key(double lat, double lon) => '${lat.toStringAsFixed(3)},${lon.toStringAsFixed(3)}';
}

Future<String> fetchText(http.Client client, Uri uri) async {
  try {
    final res = await fetchGet(uri, client: client, timeout: const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw WeatherException('Weather service answered ${res.statusCode}.', cause: HttpStatusError(res.statusCode));
    }
    return res.body;
  } on WeatherException {
    rethrow;
  } catch (e) {
    throw WeatherException('Could not reach the weather service. Check your connection.', cause: e);
  }
}

/// Buienradar precipitation radar forecast for the Netherlands and Belgium.
class Buienradar {
  Buienradar(this._client);
  final http.Client _client;

  /// Rough bounding box of the radar coverage.
  static bool covers(double lat, double lon) => lat >= 49.3 && lat <= 54.0 && lon >= 1.8 && lon <= 8.0;

  Future<List<RainPoint>> rain(double lat, double lon, {DateTime? now}) async =>
      parse(await text(lat, lon), now: now ?? DateTime.now());

  /// The raw "077|14:35" lines.
  Future<String> text(double lat, double lon) => fetchText(
    _client,
    Uri.https('gadgets.buienradar.nl', '/data/raintext/', {
      'lat': lat.toStringAsFixed(2),
      'lon': lon.toStringAsFixed(2),
    }),
  );

  /// Lines look like "077|14:35": intensity 0-255, then local time.
  /// mm/h = 10 ^ ((intensity - 109) / 32).
  static List<RainPoint> parse(String body, {required DateTime now}) {
    final out = <RainPoint>[];
    var day = DateTime(now.year, now.month, now.day);
    // Just after midnight the list still opens with a few steps from yesterday evening ("23:55").
    // Just before midnight it can already open with tomorrow's "00:00".
    final first = RegExp(r'\|(\d{1,2}):(\d{2})').firstMatch(body);
    if (first != null) {
      final ahead = int.parse(first.group(1)!) * 60 + int.parse(first.group(2)!) - (now.hour * 60 + now.minute);
      if (ahead > 12 * 60) day = addDays(day, -1);
      if (ahead < -12 * 60) day = addDays(day, 1);
    }
    int? lastMinutes;
    for (final line in body.split(RegExp(r'\r?\n'))) {
      final parts = line.trim().split('|');
      if (parts.length != 2) continue;
      final value = int.tryParse(parts[0]);
      final hm = parts[1].split(':');
      if (value == null || hm.length != 2) continue;
      final minutes = (int.tryParse(hm[0]) ?? 0) * 60 + (int.tryParse(hm[1]) ?? 0);
      if (lastMinutes != null && minutes < lastMinutes) day = addDays(day, 1);
      lastMinutes = minutes;
      final mm = value == 0 ? 0.0 : math.pow(10, (value - 109) / 32).toDouble();
      // Built from the clock time: adding minutes to midnight is an hour off on the days the clocks change.
      out.add(RainPoint(DateTime(day.year, day.month, day.day, 0, minutes), mm));
    }
    return out;
  }
}

/// Google Maps Platform Weather API. Needs an API key with the Weather API enabled.
class GoogleWeather {
  GoogleWeather(this._client, this._key);
  final http.Client _client;
  final String _key;

  Uri _uri(String path, double lat, double lon, Map<String, String> extra) => Uri.https(
    'weather.googleapis.com',
    path,
    {'key': _key, 'location.latitude': '$lat', 'location.longitude': '$lon', 'unitsSystem': 'METRIC', ...extra},
  );

  Future<Forecast> forecast(double lat, double lon) async {
    final res = await Future.wait([
      fetchText(_client, _uri('/v1/currentConditions:lookup', lat, lon, {})),
      _hours(lat, lon),
      fetchText(_client, _uri('/v1/forecast/days:lookup', lat, lon, {'days': '10', 'pageSize': '10'})),
    ]);
    try {
      return parse(
        jsonDecode(res[0]) as Map<String, dynamic>,
        jsonDecode(res[1]) as Map<String, dynamic>,
        jsonDecode(res[2]) as Map<String, dynamic>,
      );
    } catch (_) {
      throw WeatherException('Google Weather returned data in an unexpected shape.');
    }
  }

  /// The next 48 hours, so tomorrow is complete. Google sends at most 24 at a time; without the second page the
  /// first still stands.
  Future<String> _hours(double lat, double lon) async {
    const ask = {'hours': '48', 'pageSize': '24'};
    final text = await fetchText(_client, _uri('/v1/forecast/hours:lookup', lat, lon, ask));
    try {
      final first = jsonDecode(text) as Map<String, dynamic>;
      final token = first['nextPageToken'];
      if (token is! String || token.isEmpty) return text;
      final more = await fetchText(_client, _uri('/v1/forecast/hours:lookup', lat, lon, {...ask, 'pageToken': token}));
      return jsonEncode({
        'forecastHours': [
          ...first['forecastHours'] as List,
          ...(jsonDecode(more) as Map<String, dynamic>)['forecastHours'] as List,
        ],
      });
    } catch (_) {
      return text;
    }
  }

  static Forecast parse(Map<String, dynamic> cur, Map<String, dynamic> hrs, Map<String, dynamic> dys) {
    double? deg(Object? t) => ((t as Map?)?['degrees'] as num?)?.toDouble();
    int code(Object? cond) => googleToWmo((cond as Map?)?['type'] as String? ?? '');
    int rain(Object? p) => (((p as Map?)?['probability'] as Map?)?['percent'] as num?)?.toInt() ?? 0;

    final hours = <HourForecast>[];
    // The offset can change within two days, when the clocks do.
    final offsets = <DateTime, Duration>{};
    Duration? offset;
    for (final h in (hrs['forecastHours'] as List? ?? const [])) {
      final m = h as Map<String, dynamic>;
      final d = m['displayDateTime'] as Map<String, dynamic>;
      final time = DateTime(d['year'], d['month'], d['day'], d['hours'] ?? 0, d['minutes'] ?? 0);
      offset ??= _offset(d['utcOffset']);
      offsets[dateOnly(time)] = _offset(d['utcOffset']);
      final temp = deg(m['temperature']);
      // Unknown is not zero degrees.
      if (temp == null) continue;
      hours.add(
        HourForecast(
          time: time,
          temperature: temp,
          code: code(m['weatherCondition']),
          rainChance: rain(m['precipitation']),
          isDay: m['isDaytime'] as bool?,
        ),
      );
    }

    final isDay = cur['isDaytime'] as bool? ?? true;
    final days = <DayForecast>[];
    for (final x in (dys['forecastDays'] as List? ?? const [])) {
      final m = x as Map<String, dynamic>;
      final dd = m['displayDate'] as Map<String, dynamic>;
      final date = DateTime(dd['year'], dd['month'], dd['day']);
      final dayPart = m['daytimeForecast'] as Map<String, dynamic>? ?? const {};
      final night = m['nighttimeForecast'] as Map<String, dynamic>? ?? const {};
      final sun = m['sunEvents'] as Map<String, dynamic>? ?? const {};
      final max = deg(m['maxTemperature']), min = deg(m['minTemperature']);
      if (max == null || min == null) continue;
      DateTime? local(Object? iso) {
        final t = iso is String ? DateTime.tryParse(iso) : null;
        if (t == null) return null;
        final u = t.toUtc().add(offsets[date] ?? offsets.values.lastOrNull ?? Duration.zero);
        return DateTime(u.year, u.month, u.day, u.hour, u.minute);
      }

      final (sunrise, sunset) = sunTimes(
        date,
        local(sun['sunriseTime']),
        local(sun['sunsetTime']),
        hours,
        isDay: isDay,
      );
      days.add(
        DayForecast(
          date: date,
          max: max,
          min: min,
          // In the evening today has no daytime part left.
          code: code(dayPart['weatherCondition'] ?? night['weatherCondition']),
          rainChance: math.max(rain(dayPart['precipitation']), rain(night['precipitation'])),
          sunrise: sunrise,
          sunset: sunset,
        ),
      );
    }

    final temperature = deg(cur['temperature']) ?? hours.firstOrNull?.temperature;
    if (temperature == null) throw const FormatException('No temperature');
    final f = Forecast(
      temperature: temperature,
      feelsLike: deg(cur['feelsLikeTemperature']) ?? temperature,
      humidity: (cur['relativeHumidity'] as num?)?.toInt() ?? 0,
      wind: ((((cur['wind'] as Map?)?['speed']) as Map?)?['value'] as num?)?.toDouble() ?? 0,
      code: code(cur['weatherCondition']),
      isDay: isDay,
      hours: hours,
      days: days,
      fetchedAt: DateTime.now(),
      windDirection: ((((cur['wind'] as Map?)?['direction']) as Map?)?['degrees'] as num?)?.toDouble(),
      gusts: ((((cur['wind'] as Map?)?['gust']) as Map?)?['value'] as num?)?.toDouble(),
      uvIndex: (cur['uvIndex'] as num?)?.toDouble(),
      pressure: (((cur['airPressure'] as Map?)?['meanSeaLevelMillibars']) as num?)?.toDouble(),
      utcOffset: offset,
    );
    f.source = 'Google Weather';
    return f;
  }

  static Duration _offset(Object? v) {
    final s = v is String ? v.replaceAll('s', '') : null;
    return Duration(seconds: double.tryParse(s ?? '')?.round() ?? 0);
  }

  /// Maps Google condition types onto WMO codes so the UI has one vocabulary.
  static int googleToWmo(String type) => switch (type) {
    'CLEAR' => 0,
    'MOSTLY_CLEAR' => 1,
    'PARTLY_CLOUDY' => 2,
    'MOSTLY_CLOUDY' || 'CLOUDY' || 'WINDY' => 3,
    'LIGHT_RAIN' || 'LIGHT_TO_MODERATE_RAIN' => 61,
    'RAIN' || 'MODERATE_TO_HEAVY_RAIN' || 'WIND_AND_RAIN' => 63,
    'HEAVY_RAIN' || 'RAIN_PERIODICALLY_HEAVY' => 65,
    'LIGHT_RAIN_SHOWERS' || 'CHANCE_OF_SHOWERS' || 'SCATTERED_SHOWERS' => 80,
    'RAIN_SHOWERS' => 81,
    'HEAVY_RAIN_SHOWERS' => 82,
    'LIGHT_SNOW' || 'LIGHT_TO_MODERATE_SNOW' => 71,
    'SNOW' || 'MODERATE_TO_HEAVY_SNOW' => 73,
    'HEAVY_SNOW' || 'SNOWSTORM' || 'SNOW_PERIODICALLY_HEAVY' || 'HEAVY_SNOW_STORM' || 'BLOWING_SNOW' => 75,
    'LIGHT_SNOW_SHOWERS' ||
    'CHANCE_OF_SNOW_SHOWERS' ||
    'SCATTERED_SNOW_SHOWERS' ||
    'SNOW_SHOWERS' ||
    'HEAVY_SNOW_SHOWERS' => 85,
    'RAIN_AND_SNOW' => 66,
    'HAIL' || 'HAIL_SHOWERS' => 96,
    'THUNDERSTORM' ||
    'THUNDERSHOWER' ||
    'LIGHT_THUNDERSTORM_RAIN' ||
    'SCATTERED_THUNDERSTORMS' ||
    'HEAVY_THUNDERSTORM' => 95,
    _ => 3,
  };
}

/// WMO weather interpretation codes.
class WeatherCode {
  static String label(int code) => switch (code) {
    0 => 'Clear',
    1 => 'Mostly clear',
    2 => 'Partly cloudy',
    3 => 'Overcast',
    45 || 48 => 'Fog',
    51 || 53 || 55 => 'Drizzle',
    56 || 57 => 'Freezing drizzle',
    61 => 'Light rain',
    63 => 'Rain',
    65 => 'Heavy rain',
    66 || 67 => 'Freezing rain',
    71 => 'Light snow',
    73 => 'Snow',
    75 => 'Heavy snow',
    77 => 'Snow grains',
    80 || 81 => 'Showers',
    82 => 'Heavy showers',
    85 || 86 => 'Snow showers',
    95 => 'Thunderstorm',
    96 || 99 => 'Thunderstorm, hail',
    _ => 'Unknown',
  };

  static IconData icon(int code, {bool isDay = true}) => switch (code) {
    0 || 1 => isDay ? Icons.wb_sunny_rounded : Icons.nightlight_round,
    2 => isDay ? Icons.wb_cloudy_rounded : Icons.nights_stay_rounded,
    3 => Icons.cloud_rounded,
    45 || 48 => Icons.foggy,
    >= 51 && <= 67 => Icons.water_drop_rounded,
    >= 71 && <= 77 => Icons.ac_unit_rounded,
    80 || 81 || 82 => Icons.umbrella_rounded,
    85 || 86 => Icons.ac_unit_rounded,
    >= 95 => Icons.thunderstorm_rounded,
    _ => Icons.cloud_queue_rounded,
  };

  /// Background gradient for the current conditions card.
  static List<Color> gradient(int code, bool isDay) {
    if (!isDay) return const [Color(0xFF1E2A44), Color(0xFF2F3F63)];
    if (code <= 1) return const [Color(0xFF3B83D1), Color(0xFF6FB1E8)];
    if (code <= 3) return const [Color(0xFF5B7A99), Color(0xFF8AA4BD)];
    if (code <= 48) return const [Color(0xFF7A8590), Color(0xFFA3ACB4)];
    if (code >= 95) return const [Color(0xFF3B3F55), Color(0xFF5E6380)];
    if (code >= 71 && code <= 86 && code != 80 && code != 81 && code != 82) {
      return const [Color(0xFF7C93AD), Color(0xFFB4C4D6)];
    }
    return const [Color(0xFF45607E), Color(0xFF6E89A6)];
  }
}

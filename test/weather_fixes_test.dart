import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/weather/weather_service.dart';
import 'package:hub/apps/weather/weather_store.dart';

/// An Open-Meteo answer for three days from 15 June 2026, asked at 14:45 in a place nine hours ahead of UTC.
Map<String, dynamic> answer({
  Object? temperature = 21.0,
  List<Object?> sunrise = const ['2026-06-15T04:25', '2026-06-16T04:25', '2026-06-17T04:25'],
  List<Object?> sunset = const ['2026-06-15T19:00', '2026-06-16T19:00', '2026-06-17T19:00'],
  List<Object?> max = const [25, 26, 27],
  bool Function(int hour)? lit,
  Map<int, Object?> hourTemps = const {},
}) => {
  'utc_offset_seconds': 9 * 3600,
  'current': {'time': '2026-06-15T14:45', 'temperature_2m': temperature, 'is_day': 1, 'weather_code': 1},
  'hourly': {
    'time': [
      for (var d = 15; d < 18; d++)
        for (var h = 0; h < 24; h++) '2026-06-${d}T${'$h'.padLeft(2, '0')}:00',
    ],
    'temperature_2m': [for (var i = 0; i < 72; i++) hourTemps.containsKey(i) ? hourTemps[i] : 10 + i % 24],
    'weather_code': [for (var i = 0; i < 72; i++) 1],
    'is_day': [for (var i = 0; i < 72; i++) (lit?.call(i % 24) ?? (i % 24 >= 5 && i % 24 < 19)) ? 1 : 0],
  },
  'daily': {
    'time': ['2026-06-15', '2026-06-16', '2026-06-17'],
    'temperature_2m_max': max,
    'temperature_2m_min': [15, 16, 17],
    'weather_code': [1, 2, 3],
    'precipitation_probability_max': [null, 10, 20],
    'sunrise': sunrise,
    'sunset': sunset,
  },
};

void main() {
  group('missing values', () {
    test('an unknown temperature is left out, never shown as zero', () {
      final f = Forecast.fromJson(answer(temperature: null, hourTemps: {15: null}, max: [25, null, 27]));
      expect(f.temperature, 24, reason: 'the hour we are in stands in');
      expect(f.feelsLike, 24);
      expect(f.hours.map((h) => h.time.hour).take(3), [14, 16, 17]);
      expect(f.days.map((d) => d.date.day), [15, 17]);
    });

    test('hours reach past tomorrow, so the morning brief knows the whole day', () {
      expect(Forecast.fromJson(answer()).hours.last.time, DateTime(2026, 6, 17, 23));
    });

    test('where the sun stays up or down all day the forecast still loads', () {
      final up = Forecast.fromJson(answer(sunrise: [null, null, null], sunset: [null, null, null], lit: (_) => true));
      expect(up.days.every((d) => d.sunUpAllDay && !d.sunDownAllDay), isTrue);
      final down = Forecast.fromJson(
        answer(
          sunrise: List.filled(3, '1970-01-01T00:00'),
          sunset: List.filled(3, '1970-01-01T01:00'),
          lit: (_) => false,
        ),
      );
      expect(down.days.every((d) => d.sunDownAllDay && !d.sunUpAllDay), isTrue);
      final usual = Forecast.fromJson(answer()).days.first;
      expect((usual.sunUpAllDay, usual.sunDownAllDay), (false, false));
      expect(usual.sunrise, DateTime(2026, 6, 15, 4, 25));
    });

    test('Google without a temperature is an error, not 0 degrees', () {
      expect(() => GoogleWeather.parse({}, {}, {}), throwsFormatException);
    });
  });

  test('an older forecast starts at the hour and the day it is now', () {
    final f = Forecast.fromJson(answer());
    final now = DateTime(2026, 6, 16, 8, 20);
    expect(f.hoursFrom(now).first.time, DateTime(2026, 6, 16, 8));
    expect(f.daysFrom(now).first.date, DateTime(2026, 6, 16));
  });

  test('the UV word belongs to the number beside it', () {
    expect((uvLabel(2.4), uvLabel(2.6), uvLabel(7.5)), ('Low', 'Moderate', 'Very high'));
  });

  group('Buienradar times', () {
    test('a list that already opens with 00:00 just before midnight is about tomorrow', () {
      final pts = Buienradar.parse('000|00:00\n077|00:05\n', now: DateTime(2026, 10, 29, 23, 58));
      expect(pts.first.time, DateTime(2026, 10, 30));
    });

    // Only fails without the fix where clocks change on this day, such as TZ=Europe/Amsterdam.
    test('are right on the days the clocks change', () {
      for (final day in [DateTime(2026, 3, 29), DateTime(2026, 10, 25)]) {
        final pts = Buienradar.parse('000|14:35\n', now: DateTime(day.year, day.month, day.day, 14, 33));
        expect(pts.single.time, DateTime(day.year, day.month, day.day, 14, 35));
      }
    });
  });

  group('service', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('ember_weather'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('screens asking at the same moment share one request', () async {
      var asked = 0;
      final gate = Completer<void>();
      final s = WeatherService(
        store: WeatherStore(dir: dir),
        client: MockClient((_) async {
          asked++;
          await gate.future;
          return http.Response(jsonEncode(answer()), 200);
        }),
      );
      final both = [s.forecast(1, 2), s.forecast(1, 2)];
      // Both have read what was saved and want a request, before the first answer is in.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      gate.complete();
      await Future.wait(both);
      expect(asked, 1);
      await s.forecast(1, 2, force: true);
      expect(asked, 2);
      await s.saved;
    });

    test('a failed request is not kept: the next one tries again', () async {
      var ok = false;
      final s = WeatherService(
        store: WeatherStore(dir: dir),
        client: MockClient((_) async => ok ? http.Response(jsonEncode(answer()), 200) : http.Response('', 500)),
      );
      await expectLater(s.forecast(1, 2), throwsA(isA<WeatherException>()));
      ok = true;
      expect((await s.forecast(1, 2)).temperature, 21);
      await s.saved;
    });

    test('the last forecast is there again after a restart without a connection', () async {
      final online = WeatherService(
        store: WeatherStore(dir: dir),
        client: MockClient((_) async => http.Response(jsonEncode(answer()), 200)),
      );
      final f = await online.forecast(1, 2);
      await online.saved;

      final offline = WeatherService(
        store: WeatherStore(dir: dir),
        client: MockClient((_) async => throw const SocketException('offline')),
      );
      await expectLater(offline.forecast(1, 2, force: true), throwsA(isA<WeatherException>()));
      final kept = offline.lastKnown(1, 2)!;
      expect(jsonEncode(kept.toStored()), jsonEncode(f.toStored()));
      expect(kept.utcOffset, const Duration(hours: 9));
      expect((await offline.forecast(1, 2)).temperature, 21, reason: 'under 15 minutes old: no request needed');
    });

    test('a damaged file, or a forecast of days ago, is ignored', () async {
      File('${dir.path}/weather.json').writeAsStringSync('{"1.000,2.000": {"t": 4}, ');
      expect(await WeatherStore(dir: dir).read(), isEmpty);
      await WeatherStore(dir: dir).write({'a': Forecast.fromJson(answer())});
      expect(await WeatherStore(dir: dir).read(), hasLength(1));
      expect(await WeatherStore(dir: dir).read(now: DateTime.now().add(const Duration(days: 4))), isEmpty);
    });

    test('whatever is in the file, starting goes on and only believable weather comes back', () async {
      final file = File('${dir.path}/weather.json');
      final good = Forecast.fromJson(answer()).toStored();
      Map<String, Object?> but(Map<String, Object?> change) => {...good, ...change};
      String at(Duration d) => DateTime.now().toUtc().add(d).toIso8601String();
      final odd = <String, Object?>{
        'nothing': null, 'text': 'x', 'list': <int>[], 'empty': <String, int>{}, //
        'text for a number': but({'t': '12'}),
        'no hours': but({'hours': null}),
        'odd hours': but({
          'hours': [1, 2],
        }),
        'short days': but({
          'days': [
            ['2026-12-01'],
          ],
        }),
        'no date': but({'at': 'yesterday'}),
        'from later': but({'at': at(const Duration(days: 400))}),
        'too old': but({'at': at(const Duration(days: -4))}),
        'nothing about now': but({'hours': <Object>[], 'at': at(const Duration(hours: -20))}),
      };
      file.writeAsStringSync(jsonEncode({...odd, 'good': good}));
      expect((await WeatherStore(dir: dir).read()).keys, ['good']);

      for (final bytes in [
        <int>[],
        [0xff, 0xfe, 0x00, 0x80],
        utf8.encode('[]'),
        utf8.encode('null'),
        utf8.encode('{"1.000,2.000":'),
      ]) {
        file.writeAsBytesSync(bytes);
        final s = WeatherService(
          store: WeatherStore(dir: dir),
          client: MockClient((_) async => http.Response(jsonEncode(answer()), 200)),
        );
        await s.restore();
        expect(s.lastKnown(1, 2), isNull);
        // And the next forecast repairs it.
        await s.forecast(1, 2);
        await s.saved;
        expect(await WeatherStore(dir: dir).read(), hasLength(1));
      }

      // Not a file at all, or a folder that is gone.
      file.deleteSync();
      Directory(file.path).createSync();
      expect(await WeatherStore(dir: dir).read(), isEmpty);
      await WeatherStore(dir: dir).write({'a': Forecast.fromJson(answer())});
      final gone = WeatherStore(dir: Directory('${dir.path}/gone'));
      await gone.write({'a': Forecast.fromJson(answer())});
      expect(await gone.read(), isEmpty);
    });

    test('a new source loads again, and keeps the old forecast until it has', () async {
      final s = WeatherService(
        store: WeatherStore(dir: dir),
        client: MockClient((_) async => http.Response(jsonEncode(answer()), 200)),
      );
      await s.forecast(1, 2);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      s.clearCache();
      expect(s.cached(1, 2), isNull);
      expect(s.lastKnown(1, 2), isNotNull);
      await s.saved;
    });

    test('radar times are read on the clock of the place when the model does not answer', () async {
      final offset = DateTime.now().timeZoneOffset + const Duration(hours: 5);
      final local = placeNow(offset);
      String hm(DateTime t) => '${'${t.hour}'.padLeft(2, '0')}:${'${t.minute}'.padLeft(2, '0')}';
      final s = WeatherService(
        store: WeatherStore(dir: dir),
        client: MockClient((r) async {
          if (r.url.host.contains('buienradar')) return http.Response('109|${hm(local)}', 200);
          if (r.url.queryParameters.containsKey('minutely_15')) return http.Response('', 500);
          return http.Response(jsonEncode({...answer(), 'utc_offset_seconds': offset.inSeconds}), 200);
        }),
      );
      await s.forecast(52, 5);
      final n = await s.nowcast(52, 5);
      expect(n.utcOffset, offset);
      expect(n.upcoming().points, isNotEmpty);
      await s.saved;
    });

    test('Google hours come in two pages, and one is enough', () async {
      var second = true;
      Map<String, dynamic> hour(int day, int h) => {
        'displayDateTime': {'year': 2026, 'month': 6, 'day': day, 'hours': h, 'utcOffset': '7200s'},
        'temperature': {'degrees': 12},
      };
      final google = GoogleWeather(
        MockClient((r) async {
          if (r.url.path.contains('currentConditions')) {
            return http.Response('{"temperature":{"degrees":12}}', 200);
          }
          if (r.url.path.contains('days')) return http.Response('{}', 200);
          if (!r.url.queryParameters.containsKey('pageToken')) {
            return http.Response(
              jsonEncode({
                'forecastHours': [hour(15, 9)],
                'nextPageToken': 'x',
              }),
              200,
            );
          }
          return second
              ? http.Response(
                  jsonEncode({
                    'forecastHours': [hour(16, 9)],
                  }),
                  200,
                )
              : http.Response('', 500);
        }),
        'key',
      );
      expect((await google.forecast(1, 2)).hours, hasLength(2));
      second = false;
      final one = await google.forecast(1, 2);
      expect(one.hours, hasLength(1));
      expect(one.utcOffset, const Duration(hours: 2));
    });
  });
}

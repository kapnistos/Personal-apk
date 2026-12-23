import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/weather/weather_service.dart';
import 'package:hub/apps/weather/weather_summary.dart';

HourForecast _hour(int hour, {double temp = 18, int code = 0, int rainChance = 0, int day = 15}) =>
    HourForecast(time: DateTime(2026, 6, day, hour), temperature: temp, code: code, rainChance: rainChance);

void main() {
  final morning = DateTime(2026, 6, 15, 9, 15);

  group('buildDayOutlook', () {
    test('returns null for empty list', () {
      expect(buildDayOutlook(const [], morning), isNull);
    });

    test('returns null late at night (22:00 and after)', () {
      final hours = [for (var h = 22; h <= 23; h++) _hour(h)];
      expect(buildDayOutlook(hours, DateTime(2026, 6, 15, 22, 0)), isNull);
      expect(buildDayOutlook(hours, DateTime(2026, 6, 15, 23, 30)), isNull);
    });

    test('returns null when hourly list only has tomorrow or past hours', () {
      final onlyPast = [_hour(7), _hour(8)];
      final onlyTomorrow = [_hour(10, day: 16), _hour(11, day: 16)];
      expect(buildDayOutlook(onlyPast, morning), isNull);
      expect(buildDayOutlook(onlyTomorrow, morning), isNull);
    });

    test('summarizes a uniformly clear dry day without redundant window', () {
      final hours = [for (var h = 9; h <= 22; h++) _hour(h, temp: 20, code: 0)];
      expect(buildDayOutlook(hours, morning), 'Clear all day');
    });

    test('adds best window on a clear dry day with a warm midday peak', () {
      final temps = {
        9: 13.0,
        10: 15.0,
        11: 18.0,
        12: 21.0,
        13: 23.0,
        14: 23.0,
        15: 22.0,
        16: 19.0,
        17: 17.0,
        18: 15.0,
        19: 14.0,
        20: 13.0,
        21: 12.0,
        22: 11.0,
      };
      final hours = [for (final e in temps.entries) _hour(e.key, temp: e.value, code: 0)];
      expect(buildDayOutlook(hours, morning), 'Clear all day · Best window 12:00–16:00');
    });

    test('summarizes an overcast dry day', () {
      final hours = [for (var h = 9; h <= 22; h++) _hour(h, temp: 16, code: 3)];
      expect(buildDayOutlook(hours, morning), 'Dry all day');
    });

    test('summarizes dry now with rain later and highlights best dry window', () {
      final hours = [
        _hour(9, temp: 14, code: 2, rainChance: 10),
        _hour(10, temp: 16, code: 1, rainChance: 10),
        _hour(11, temp: 19, code: 0, rainChance: 5),
        _hour(12, temp: 21, code: 0, rainChance: 5),
        _hour(13, temp: 22, code: 0, rainChance: 5),
        _hour(14, temp: 21, code: 1, rainChance: 10),
        _hour(15, temp: 19, code: 2, rainChance: 20),
        for (var h = 16; h <= 22; h++) _hour(h, temp: 16, code: 61, rainChance: 70),
      ];
      expect(buildDayOutlook(hours, morning), 'Dry until 16:00 · Best window 11:00–15:00');
    });

    test('summarizes rain arriving in the next hour', () {
      final hours = [
        _hour(13, temp: 18, code: 2, rainChance: 15),
        for (var h = 14; h <= 22; h++) _hour(h, temp: 15, code: 63, rainChance: 80),
      ];
      expect(buildDayOutlook(hours, DateTime(2026, 6, 15, 13, 10)), 'Rain likely from 14:00');
    });

    test('summarizes rain now clearing later in the day', () {
      final hours = [
        for (var h = 9; h <= 12; h++) _hour(h, temp: 14, code: 61, rainChance: 75),
        for (var h = 13; h <= 22; h++) _hour(h, temp: 18, code: 2, rainChance: 10),
      ];
      expect(buildDayOutlook(hours, morning), 'Rain clearing around 13:00');
    });

    test('summarizes rain now clearing temporarily before more rain', () {
      final hours = [
        for (var h = 9; h <= 12; h++) _hour(h, temp: 14, code: 61, rainChance: 75),
        for (var h = 13; h <= 16; h++) _hour(h, temp: 18, code: 2, rainChance: 10),
        for (var h = 17; h <= 22; h++) _hour(h, temp: 15, code: 80, rainChance: 65),
      ];
      expect(buildDayOutlook(hours, morning), 'Rain clearing around 13:00 · Dry until 17:00');
    });

    test('summarizes rain all day', () {
      final hours = [for (var h = 9; h <= 22; h++) _hour(h, temp: 13, code: 63, rainChance: 85)];
      expect(buildDayOutlook(hours, morning), 'Rain for the rest of the day');
    });

    test('treats high rainChance (>= 40%) as wet even with cloudy code', () {
      final hours = [
        for (var h = 9; h <= 14; h++) _hour(h, temp: 18, code: 2, rainChance: 10),
        for (var h = 15; h <= 22; h++) _hour(h, temp: 17, code: 3, rainChance: 45),
      ];
      final result = buildDayOutlook(hours, morning);
      expect(result, isNotNull);
      expect(result, startsWith('Dry until 15:00'));
    });
  });
}

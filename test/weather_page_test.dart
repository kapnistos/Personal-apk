import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/weather/weather_page.dart';
import 'package:hub/apps/weather/weather_service.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';

import 'flows_test.dart' show done, pumpPage, scrollThrough, settle;

/// Three days at a place [offset] from UTC, loaded [age] ago; every hour is [temp] degrees.
Forecast forecast(Duration offset, {double temp = 10, Duration age = Duration.zero}) {
  final then = placeNow(offset).subtract(age);
  final today = dateOnly(then);
  return Forecast(
    temperature: temp,
    feelsLike: temp,
    humidity: 70,
    wind: 10,
    code: 3,
    isDay: true,
    hours: [
      for (var i = then.hour; i < 72; i++)
        HourForecast(
          time: DateTime(today.year, today.month, today.day, i),
          temperature: temp,
          code: 3,
          rainChance: i == 34 ? 80 : 0,
        ),
    ],
    days: [
      for (var i = 0; i < 3; i++)
        DayForecast(
          date: addDays(today, i),
          max: temp + i,
          min: -10,
          code: 61,
          rainChance: 80,
          sunrise: addDays(today, i),
          sunset: addDays(today, i + 1),
        ),
    ],
    fetchedAt: DateTime.now().subtract(age),
    utcOffset: offset,
  );
}

void main() {
  personalEdition = false;
  final none = Nowcast(points: const [], source: 'test');

  Future<(AppDatabase, City)> open(WidgetTester t, double lat, (Size, bool, double) config) async {
    final db = await pumpPage(t, config, () => const WeatherPage(), demo: false);
    await t.runAsync(() => db.addCity('Far town', '', lat, 20));
    final city = (await t.runAsync(() => db.select(db.cities).get()))!.firstWhere((c) => c.name == 'Far town');
    final ctx = t.element(find.byType(WeatherPage));
    await t.runAsync(() => ctx.settings.setRaw('weather.city', '${city.id}'));
    await settle(t);
    return (db, city);
  }

  const phone = (Size(412, 2400), false, 1.0);

  // One of these is always on another date than this device.
  for (final hours in [14, -11]) {
    testWidgets('a place at UTC$hours opens with its own Today, and says what time it is there', (t) async {
      final offset = Duration(hours: hours);
      WeatherService.instance.seed(60.0 + hours, 20, forecast(offset), none);
      final (db, _) = await open(t, 60.0 + hours, phone);
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Tomorrow'), findsOneWidget);
      expect(find.text('Yesterday'), findsNothing);
      expect(find.textContaining(RegExp(r'^It is \d\d:\d\d.* there$')), findsOneWidget);
      expect(find.text('Up all day'), findsOneWidget);
      await done(t, db);
    });
  }

  testWidgets('a day opens hour by hour', (t) async {
    WeatherService.instance.seed(47, 20, forecast(DateTime.now().timeZoneOffset), none);
    final (db, _) = await open(t, 47, phone);
    expect(find.textContaining('there'), findsNothing);
    await t.tap(find.text('Tomorrow'));
    await settle(t);
    expect(find.text('Rain most likely around 10:00 (80%)'), findsOneWidget);
    expect(find.text('Sun: Up all day'), findsOneWidget);
    expect(t.takeException(), isNull);
    await done(t, db);
  });

  testWidgets('a forecast from yesterday does not call yesterday today', (t) async {
    final offset = DateTime.now().timeZoneOffset;
    WeatherService.instance.seed(46, 20, forecast(offset, age: const Duration(hours: 24)), none);
    final (db, _) = await open(t, 46, phone);
    expect(find.text('Yesterday'), findsNothing);
    expect(find.text('2-day forecast'), findsOneWidget);
    await done(t, db);
  });

  testWidgets('the outlook says what the rain card says', (t) async {
    final offset = DateTime.now().timeZoneOffset;
    final now = placeNow(offset);
    final f = forecast(offset, temp: 7);
    final wet = Nowcast(
      source: 'test',
      points: [for (var m = 0; m < 120; m += 5) RainPoint(now.add(Duration(minutes: m)), m < 30 ? 2 : 0)],
    );
    WeatherService.instance.seed(42, 20, f, wet);
    final (db, _) = await open(t, 42, phone);
    expect(find.textContaining('Rain stopping around'), findsOneWidget);
    // After ten in the evening there is no outlook.
    if (now.hour < 22) {
      expect(find.textContaining(RegExp('^Dry')), findsNothing);
      expect(find.textContaining(RegExp('^Rain (clearing|for the rest)')), findsOneWidget);
    }
    await done(t, db);
  });

  testWidgets('a saved forecast shows this hour, not what was measured when it was loaded', (t) async {
    final offset = DateTime.now().timeZoneOffset;
    final f = forecast(offset, temp: 7, age: const Duration(hours: 5));
    // Measured five hours ago: 29 degrees.
    final saved = Forecast.fromStored({...f.toStored().cast<String, dynamic>(), 't': 29, 'wind': 88, 'feels': 31});
    WeatherService.instance.seed(43, 20, saved, none);
    final (db, _) = await open(t, 43, phone);
    expect(find.text('29°'), findsNothing);
    expect(find.text('7°'), findsWidgets);
    expect(find.textContaining('From the forecast loaded'), findsOneWidget);
    expect(find.textContaining('Feels like'), findsNothing);
    expect(find.text('Wind'), findsNothing);
    await done(t, db);
  });

  testWidgets('"My location" somewhere else shows the weather there', (t) async {
    final offset = DateTime.now().timeZoneOffset;
    WeatherService.instance.seed(44, 20, forecast(offset, temp: 5), none);
    WeatherService.instance.seed(45, 20, forecast(offset, temp: 25), none);
    final (db, city) = await open(t, 44, phone);
    expect(find.text('5°'), findsWidgets);
    await t.runAsync(
      () =>
          (db.update(db.cities)..where((c) => c.id.equals(city.id))).write(const CitiesCompanion(latitude: Value(45))),
    );
    await settle(t);
    expect(find.text('25°'), findsWidgets);
    expect(find.text('5°'), findsNothing);
    await done(t, db);
  });

  testWidgets('loads nothing in the background, and again when Ember is back', (t) async {
    final offset = DateTime.now().timeZoneOffset;
    WeatherService.instance.seed(43, 20, forecast(offset, temp: 5), none);
    final (db, _) = await open(t, 43, phone);
    // A newer one is waiting; only a page that looks again shows it.
    WeatherService.instance.seed(43, 20, forecast(offset, temp: 25), none);
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pump(const Duration(minutes: 11));
    await t.pump();
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive]) {
      // Still looking at the old one until it is in front again.
      if (s == AppLifecycleState.hidden) expect(find.text('25°'), findsNothing);
      t.binding.handleAppLifecycleStateChanged(s);
    }
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(t);
    expect(find.text('25°'), findsWidgets);
    await done(t, db);
  });

  for (final c in const [(Size(320, 640), true, 2.0), (Size(360, 740), false, 1.3)]) {
    testWidgets('fits a phone of ${c.$1.width.toInt()} wide at text x${c.$3}', (t) async {
      WeatherService.instance.seed(42, 20, forecast(const Duration(hours: 14), temp: -12), none);
      final (db, _) = await open(t, 42, c);
      expect(t.takeException(), isNull);
      await scrollThrough(t);
      expect(t.takeException(), isNull);
      final today = find.text('Today');
      final list = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
      await t.scrollUntilVisible(today, 200, scrollable: list);
      await t.ensureVisible(today);
      await t.pump();
      await t.tap(today);
      await settle(t);
      expect(find.textContaining('Sun: '), findsOneWidget);
      expect(t.takeException(), isNull);
      await done(t, db);
    });
  }
}

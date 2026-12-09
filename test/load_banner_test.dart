import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:hub/apps/calendar/feed_sync.dart';
import 'package:hub/apps/shopping/offers.dart';
import 'package:hub/apps/weather/weather_page.dart';
import 'package:hub/apps/weather/weather_service.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/load_banner.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

import 'flows_test.dart' show done, pumpPage, settle;

/// A forecast loaded at [at], warm enough to spot on screen.
Forecast _forecast(DateTime at) {
  final h0 = DateTime(at.year, at.month, at.day, at.hour);
  final today = dateOnly(at);
  return Forecast(
    temperature: 23,
    feelsLike: 23,
    humidity: 70,
    wind: 10,
    code: 3,
    isDay: true,
    hours: [
      for (var i = 0; i < 24; i++)
        HourForecast(time: h0.add(Duration(hours: i)), temperature: 10, code: 3, rainChance: 0),
    ],
    days: [
      DayForecast(
        date: today,
        max: 14,
        min: 6,
        code: 3,
        rainChance: 0,
        sunrise: today.add(const Duration(hours: 7)),
        sunset: today.add(const Duration(hours: 17)),
      ),
    ],
    fetchedAt: at,
  );
}

void main() {
  group('friendlyLoadError', () {
    test('network trouble reads as no connection or no answer', () {
      expect(friendlyLoadError(const SocketException('Failed host lookup')), 'No connection');
      expect(friendlyLoadError(http.ClientException('Connection closed')), 'No connection');
      expect(friendlyLoadError(TimeoutException('slow')), "The server didn't answer");
    });

    test('error codes from a service read as its problem', () {
      expect(friendlyLoadError(const HttpStatusError(500)), 'The service had a problem');
      expect(friendlyLoadError(const HttpStatusError(404)), 'The service had a problem');
      expect(friendlyLoadError(const OfferError(503)), 'The service had a problem');
      expect(friendlyLoadError(const OfferError(429)), 'Too many requests. Try again in a minute');
      expect(friendlyLoadError(const FormatException('bad json')), "The service sent something Ember couldn't read");
    });

    test('wrapped errors are explained by their cause', () {
      expect(
        friendlyLoadError(WeatherException('Could not reach', cause: TimeoutException('x'))),
        "The server didn't answer",
      );
      expect(
        friendlyLoadError(FeedSyncError('Work: no', cause: const HttpStatusError(502))),
        'The service had a problem',
      );
      // Without a cause, the error's own sentence is used.
      expect(
        friendlyLoadError(WeatherException('Google Weather returned odd data.')),
        'Google Weather returned odd data.',
      );
      expect(friendlyLoadError(StateError('?')), 'Something went wrong');
    });
  });

  test('the banner says how old the data on screen is', () {
    final now = DateTime(2026, 12, 9, 12, 0);
    expect(loadedWhen(now.subtract(const Duration(seconds: 20)), now: now), 'just now');
    expect(loadedWhen(now.subtract(const Duration(minutes: 5)), now: now), '5 min ago');
    expect(loadedWhen(DateTime(2026, 12, 9, 9, 40), now: now), 'at 09:40');
    expect(loadedWhen(DateTime(2026, 12, 8, 18, 0), now: now), 'yesterday');
    expect(loadedWhen(DateTime(2026, 11, 3, 18, 0), now: now), 'on 3 Nov');
    expect(
      staleMessage('the weather', const SocketException('x'), DateTime(2026, 12, 9, 9, 40), now: now),
      "Couldn't update the weather. No connection. Showing what was loaded at 09:40.",
    );
    expect(
      staleMessage('prices', const HttpStatusError(500), null),
      "Couldn't update prices. The service had a problem.",
    );
  });

  testWidgets('the banner offers Try again', (t) async {
    var tries = 0;
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.light]),
        home: Scaffold(
          body: StaleBanner(what: 'the news', error: TimeoutException('x'), onRetry: () => tries++),
        ),
      ),
    );
    expect(find.text("Couldn't update the news. The server didn't answer."), findsOneWidget);
    await t.tap(find.text('Try again'));
    expect(tries, 1);
  });

  testWidgets('weather keeps the last forecast on screen under a banner when updating fails', (t) async {
    const lat = 40.111, lon = 22.222;
    // Loaded two hours ago, so the page fetches again; the test HTTP client answers 400 to everything.
    final at = DateTime.now().subtract(const Duration(hours: 2));
    WeatherService.instance.seed(lat, lon, _forecast(at), Nowcast(points: const [], source: 'test'));
    final db = await pumpPage(t, (const Size(412, 915), false, 1.0), () => const WeatherPage(), demo: false);
    await t.runAsync(() => db.addCity('Old town', '', lat, lon));
    final id = (await t.runAsync(() => db.select(db.cities).get()))!.firstWhere((c) => c.name == 'Old town').id;
    final ctx = t.element(find.byType(WeatherPage));
    await t.runAsync(() => ctx.settings.setRaw('weather.city', '$id'));
    await settle(t, 8);

    expect(find.textContaining("Couldn't update the weather. The service had a problem."), findsOneWidget);
    expect(find.textContaining('Showing what was loaded ${loadedWhen(at)}'), findsOneWidget);
    expect(find.text('Try again'), findsWidgets);
    // The old forecast is still there below it.
    expect(find.text('23°'), findsWidgets);
    expect(find.text("Couldn't load the forecast"), findsNothing);
    await done(t, db);
  });
}

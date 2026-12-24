import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:drift/drift.dart' show Value;
import 'package:hub/apps/calendar/calendar_page.dart';
import 'package:hub/apps/calendar/feed_sync.dart';
import 'package:hub/apps/news/news_page.dart';
import 'package:hub/apps/news/news_service.dart';
import 'package:hub/apps/shopping/shopping_page.dart';
import 'package:hub/apps/shopping/offers.dart';
import 'package:hub/apps/weather/weather_page.dart';
import 'package:hub/apps/weather/weather_service.dart';
import 'package:hub/core/db/database.dart';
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
        // The third hour stands out: it is the running one for a forecast of two hours ago.
        HourForecast(time: h0.add(Duration(hours: i)), temperature: i == 2 ? 17 : 10, code: 3, rainChance: 0),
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

/// Counts the web connections made while a test runs; the test binding still answers each with error 400.
class _CountingHttp extends HttpOverrides {
  _CountingHttp(this._inner);
  final HttpOverrides? _inner;
  int made = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    made++;
    return _inner?.createHttpClient(context) ?? super.createHttpClient(context);
  }
}

_CountingHttp _countHttp() {
  final old = HttpOverrides.current;
  final counting = _CountingHttp(old);
  HttpOverrides.global = counting;
  addTearDown(() => HttpOverrides.global = old);
  return counting;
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
    // The old forecast is still there below it: what it said for this hour, not what was measured back then.
    expect(find.text('17°'), findsWidgets);
    expect(find.text('23°'), findsNothing);
    expect(find.text("Couldn't load the forecast"), findsNothing);
    await done(t, db);
  });

  testWidgets('news keeps the last stories under a banner, and Try again loads again', (t) async {
    final news = NewsService.instance
      ..items = []
      ..fetchedAt = null
      ..lastError = null;
    addTearDown(() {
      news
        ..items = []
        ..fetchedAt = null
        ..lastError = null;
    });
    final http = _countHttp();
    // Loaded two hours ago, so the page fetches again, and every feed fails.
    final at = DateTime.now().subtract(const Duration(hours: 2));
    final story = NewsItem(
      title: 'Canal boats return to the old harbour',
      link: 'https://example.com/boats',
      source: 'Example News',
      topic: 'General',
      published: at,
    );
    final db = await pumpPage(
      t,
      (const Size(412, 915), false, 1.0),
      () => const NewsPage(),
      demo: false,
      before: (s) => s.setRaw(
        'news.cache',
        jsonEncode({
          'at': at.millisecondsSinceEpoch,
          'items': [story.toJson()],
        }),
      ),
    );
    await settle(t, 8);

    expect(find.textContaining("Couldn't update the news. The service had a problem."), findsOneWidget);
    expect(find.textContaining('Showing what was loaded ${loadedWhen(at)}'), findsOneWidget);
    expect(find.text(story.title), findsOneWidget);
    expect(find.text("Couldn't load the news"), findsNothing);

    final before = http.made;
    await t.tap(find.text('Try again'));
    await settle(t, 8);
    expect(http.made, greaterThan(before));
    expect(find.textContaining("Couldn't update the news."), findsOneWidget);
    expect(find.text(story.title), findsOneWidget);
    await done(t, db);
  });

  testWidgets('news with nothing saved says it could not load, with Try again', (t) async {
    final news = NewsService.instance
      ..items = []
      ..fetchedAt = null
      ..lastError = null;
    addTearDown(() {
      news
        ..items = []
        ..fetchedAt = null
        ..lastError = null;
    });
    final db = await pumpPage(t, (const Size(412, 915), false, 1.0), () => const NewsPage(), demo: false);
    await settle(t, 8);
    expect(find.text("Couldn't load the news"), findsOneWidget);
    expect(find.text('The service had a problem'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    await done(t, db);
  });

  testWidgets('a failed price check keeps the list, says why, and Try again checks again', (t) async {
    final http = _countHttp();
    final db = await pumpPage(t, (const Size(412, 915), false, 1.0), () => const ShoppingPage());
    final items = await t.runAsync(() => db.select(db.shoppingItems).get());
    final first = items!.firstWhere((i) => !i.done).name;
    await t.tap(find.text('Check prices'));
    await settle(t, 8);

    expect(find.textContaining("Couldn't update prices."), findsOneWidget);
    expect(find.text(first), findsWidgets);

    final before = http.made;
    await t.tap(find.text('Try again'));
    await settle(t, 8);
    expect(http.made, greaterThan(before));
    expect(find.textContaining("Couldn't update prices."), findsOneWidget);
    expect(find.text(first), findsWidgets);
    await done(t, db);
  });

  testWidgets('a subscribed calendar that fails to update keeps its events under a banner', (t) async {
    final db = await pumpPage(t, (const Size(412, 915), false, 1.0), () => const CalendarPage(), demo: false);
    final now = DateTime.now();
    final synced = now.subtract(const Duration(hours: 3));
    final start = DateTime(now.year, now.month, now.day, 12);
    await t.runAsync(
      () => db.batch((b) {
        b.insert(
          db.calendars,
          CalendarsCompanion.insert(
            id: const Value(900),
            name: 'Work',
            color: 0xFF4A7BB7,
            icsUrl: const Value('https://example.com/work.ics'),
            syncedAt: Value(synced),
          ),
        );
        b.insert(
          db.events,
          EventsCompanion.insert(
            calendarId: 900,
            title: 'Team lunch',
            start: start,
            end: start.add(const Duration(hours: 1)),
          ),
        );
      }),
    );
    // What the app does every half hour: the link answers with an error.
    await t.runAsync(() => FeedSync.instance.syncStale(db));
    await settle(t, 6);

    expect(find.textContaining("Couldn't update Work. The service had a problem."), findsOneWidget);
    expect(find.textContaining('Showing what was loaded ${loadedWhen(synced)}'), findsOneWidget);
    expect(find.text('Team lunch'), findsWidgets);

    final problem = FeedSync.instance.problem.value;
    await t.tap(find.text('Try again'));
    await settle(t, 6);
    // It tried again (a new failure replaced the old one) and the events are still there.
    expect(FeedSync.instance.problem.value, isNotNull);
    expect(identical(FeedSync.instance.problem.value, problem), isFalse);
    expect(find.text('Team lunch'), findsWidgets);

    // Unsubscribed, the calendar's problem is forgotten, so later tests start clean.
    await t.runAsync(() => db.customStatement('DELETE FROM events; DELETE FROM calendars WHERE id = 900;'));
    await t.runAsync(() => FeedSync.instance.syncStale(db));
    expect(FeedSync.instance.problem.value, isNull);
    await done(t, db);
  });
}

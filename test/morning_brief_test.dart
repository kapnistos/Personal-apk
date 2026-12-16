import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/weather/weather_service.dart';
import 'package:hub/core/automations.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/morning_brief.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/automations_page.dart';

/// A forecast for one day, loaded at [fetched], with rain likely from 14:00.
Forecast forecastFor(DateTime day, {required DateTime fetched, bool rain = true}) => Forecast(
  temperature: 11,
  feelsLike: 9,
  humidity: 80,
  wind: 12,
  code: 2,
  isDay: true,
  hours: [
    for (var h = 0; h < 24; h++)
      HourForecast(
        time: DateTime(day.year, day.month, day.day, h),
        temperature: 8.0 + h / 2,
        code: rain && h >= 14 ? 61 : 2,
        rainChance: rain && h >= 14 ? 80 : 10,
      ),
  ],
  days: const [],
  fetchedAt: fetched,
);

/// The switch row for a brief piece (the group around it reuses the key).
Finder row(String piece) => find.byWidgetPredicate((w) => w is SwitchListTile && w.key == ValueKey('$briefKey.$piece'));

void main() {
  group('brief text', () {
    final at = DateTime(2026, 12, 16, 7, 30);
    const weather = BriefWeather(temperature: 12, sky: 'partly cloudy');

    test('every piece, in order', () {
      expect(
        briefText(
          at: at,
          weather: BriefWeather(temperature: 12, sky: 'overcast', rainFrom: DateTime(2026, 12, 16, 14)),
          event: (title: 'Lecture', start: DateTime(2026, 12, 16, 9), allDay: false),
          dueToday: 3,
          safeCents: 4250,
        ),
        '12°, rain from 14:00 · Lecture at 09:00 · 3 tasks due · €42 left to spend',
      );
    });

    test('a missing piece is left out', () {
      expect(briefText(at: at, weather: weather), '12°, partly cloudy');
      expect(
        briefText(at: at, event: (title: 'Lecture', start: DateTime(2026, 12, 16, 9), allDay: false)),
        'Lecture at 09:00',
      );
      expect(
        briefText(at: at, event: (title: 'Holiday', start: DateTime(2026, 12, 16), allDay: true)),
        'Holiday all day',
      );
      expect(briefText(at: at, dueToday: 1), '1 task due');
      expect(briefText(at: at, dueToday: 2, overdue: 1), '2 tasks due, 1 overdue');
      expect(briefText(at: at, overdue: 2), '2 overdue tasks');
      expect(briefText(at: at, safeCents: -500), 'Nothing left to spend');
      expect(briefText(at: at), 'Nothing planned today');
    });

    test('hidden amounts leave the money out', () {
      expect(briefText(at: at, weather: weather, safeCents: 4200, hideAmounts: true), '12°, partly cloudy');
      expect(briefText(at: at, safeCents: 4200, hideAmounts: true), 'Nothing planned today');
    });

    test('rain or snow at the hour itself, and long titles', () {
      expect(
        briefText(
          at: at,
          weather: BriefWeather(temperature: 2, sky: 'snow', rainFrom: at, snow: true),
        ),
        '2°, snow',
      );
      final long = briefText(at: at, event: (title: 'A' * 60, start: DateTime(2026, 12, 16, 9), allDay: false));
      expect(long.length, lessThan(55));
    });
  });

  group('brief weather', () {
    final at = DateTime(2026, 12, 16, 7, 30);

    test('uses the hour of the brief, in the chosen unit', () {
      final f = forecastFor(at, fetched: DateTime(2026, 12, 15, 22));
      final w = briefWeather(f, at, TempUnit.celsius)!;
      expect(w.temperature, 12); // 8 + 7/2 = 11.5
      expect(w.rainFrom, DateTime(2026, 12, 16, 14));
      expect(briefWeather(f, at, TempUnit.fahrenheit)!.temperature, 53);
      expect(briefWeather(forecastFor(at, fetched: at, rain: false), at, TempUnit.celsius)!.rainFrom, isNull);
    });

    test('no forecast, an old one, or one that does not reach the hour: no weather', () {
      expect(briefWeather(null, at, TempUnit.celsius), isNull);
      expect(briefWeather(forecastFor(at, fetched: DateTime(2026, 12, 14, 7)), at, TempUnit.celsius), isNull);
      final yesterday = forecastFor(DateTime(2026, 12, 15), fetched: DateTime(2026, 12, 15, 20));
      expect(briefWeather(yesterday, at, TempUnit.celsius), isNull);
    });
  });

  group('brief times', () {
    test('the chosen time each day, starting tomorrow once today has passed', () {
      final t = briefTimes(DateTime(2026, 12, 16, 8), (7, 30), null);
      expect(t.length, 6);
      expect(t.first, DateTime(2026, 12, 17, 7, 30));
      expect(briefTimes(DateTime(2026, 12, 16, 6), (7, 30), null).first, DateTime(2026, 12, 16, 7, 30));
    });

    test('inside quiet hours it waits until they end', () {
      final t = briefTimes(DateTime(2026, 12, 16, 1), (6, 15), quietHours('22:00-07:00'));
      expect(t.first, DateTime(2026, 12, 16, 7));
      expect(briefTimes(DateTime(2026, 12, 16, 1), (7, 30), quietHours('22:00-07:00')).first.hour, 7);
    });

    test('summer time starting or ending keeps the wall-clock time', () {
      for (final now in [DateTime(2027, 3, 26, 12), DateTime(2027, 10, 29, 12)]) {
        final t = briefTimes(now, (7, 30), null);
        expect(t.length, 6);
        for (final x in t) {
          expect((x.hour, x.minute), (7, 30));
        }
        expect(t.map((x) => x.day).toSet().length, 6);
      }
    });
  });

  group('planned with the other automations', () {
    final now = DateTime(2026, 12, 16, 6); // Before the brief.

    Future<AppDatabase> seeded() async {
      final db = AppDatabase(NativeDatabase.memory());
      await db.writeSetting(briefKey, '07:30');
      await db.addCity('Eindhoven', 'NL', 51.44, 5.47);
      final cal = (await db.watchCalendars().first).first.id;
      await db.saveEvent(
        EventsCompanion.insert(
          calendarId: cal,
          title: 'Lecture',
          start: DateTime(2026, 12, 16, 9),
          end: DateTime(2026, 12, 16, 11),
        ),
      );
      await db.addTodo('Report', due: DateTime(2026, 12, 16));
      await db.addTodo('Essay', due: DateTime(2026, 12, 16));
      await db.addTodo('Late one', due: DateTime(2026, 12, 14));
      final abn = (await db.watchAccounts().first).first;
      await db.setAccountBalance(abn.id, 50000, at: DateTime(2026, 12, 15));
      return db;
    }

    Forecast? weather(double lat, double lon) =>
        forecastFor(DateTime(2026, 12, 16), fetched: DateTime(2026, 12, 15, 23));

    test('takes the place of the briefing, and only the next one says weather and money', () async {
      final db = await seeded();
      final plan = await planAutomations(db, now: now, forecast: weather);
      expect(plan.where((p) => p.id >= 500000 && p.id < 500007), isEmpty);
      final briefs = plan.where((p) => p.id >= briefIdBase && p.id < briefIdBase + 7).toList();
      expect(briefs.length, 7);
      expect(briefs.first.at, DateTime(2026, 12, 16, 7, 30));
      expect(briefs.first.title, 'Good morning');
      expect(briefs.first.payload, 'today');
      expect(
        briefs.first.body,
        '12°, rain from 14:00 · Lecture at 09:00 · 2 tasks due, 1 overdue · €500 left to spend',
      );
      expect(briefs[1].body, '3 overdue tasks');
      await db.close();
    });

    test('pieces switched off and hidden amounts are left out', () async {
      final db = await seeded();
      await db.writeSetting('$briefKey.weather', 'off');
      await db.writeSetting('$briefKey.tasks', 'off');
      await db.writeSetting(hideAmountsKey, 'on');
      final first = (await planAutomations(db, now: now, forecast: weather)).firstWhere((p) => p.id == briefIdBase);
      expect(first.body, 'Lecture at 09:00');
      await db.close();
    });

    test('without a fresh forecast the brief still comes, without weather', () async {
      final db = await seeded();
      final first = (await planAutomations(
        db,
        now: now,
        forecast: (_, _) => null,
      )).firstWhere((p) => p.id == briefIdBase);
      expect(first.body, startsWith('Lecture at 09:00'));
      await db.close();
    });

    test('off by default, and quiet hours move it', () async {
      final db = AppDatabase(NativeDatabase.memory());
      expect(
        (await planAutomations(db, now: now)).where((p) => p.id >= briefIdBase && p.id < briefIdBase + 7),
        isEmpty,
      );
      await db.writeSetting(briefKey, '06:00');
      final first = (await planAutomations(db, now: now)).firstWhere((p) => p.id == briefIdBase);
      expect(first.at, DateTime(2026, 12, 16, 7)); // Default quiet hours end at 07:00.
      await db.close();
    });
  });

  testWidgets('Notifications: turning the morning brief on shows its time and pieces', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(theme: buildTheme(Brightness.light), home: const NotificationsPage()),
      ),
    );
    // Let the "Coming up" list finish its look at the week, one question to the database at a time.
    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await settle();
    expect(find.text('Morning brief'), findsOneWidget);
    expect(row('weather'), findsNothing);

    await tester.runAsync(() => settings.setRaw(briefKey, briefSuggestedTime));
    await tester.pump();
    expect(find.text('07:30'), findsWidgets);
    for (final k in briefPieces) {
      expect(row(k), findsOneWidget);
    }
    expect(find.text('Off while the morning brief is on'), findsOneWidget);
    expect(find.text('Until payday, from Plan ahead'), findsOneWidget);

    await tester.runAsync(() => settings.setRaw(hideAmountsKey, 'on'));
    await tester.pump();
    expect(find.text('Left out while amounts are hidden'), findsOneWidget);

    expect(tester.widget<SwitchListTile>(row('money')).value, isTrue);
    await tester.runAsync(() => settings.setRaw('$briefKey.money', 'off'));
    await tester.pump();
    expect(tester.widget<SwitchListTile>(row('money')).value, isFalse);

    await tester.runAsync(() => settings.setRaw(briefKey, '06:00'));
    await tester.pump();
    expect(find.text('Inside quiet hours, so it comes at 07:00'), findsOneWidget);

    await settle();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });
}

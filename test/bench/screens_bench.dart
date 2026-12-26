// What one write and one keystroke cost on the busiest screens, with years of made-up data.
// Not part of the suite (it takes minutes and only prints): flutter test test/bench/screens_bench.dart
// The times are from a debug build on a PC; compare them with each other, not with a phone.
import 'package:drift/drift.dart' hide Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/calendar_page.dart';
import 'package:hub/apps/habits/habits_page.dart';
import 'package:hub/apps/notes/notes_page.dart';
import 'package:hub/apps/spaces/my_spaces.dart';
import 'package:hub/apps/spaces/space_page.dart';
import 'package:hub/apps/todo/todo_page.dart';
import 'package:hub/apps/weather/weather_page.dart';
import 'package:hub/apps/weather/weather_service.dart';
import 'package:hub/apps/wallet/insights.dart' show spendTargetKey;
import 'package:hub/apps/wallet/transactions_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/search_page.dart';
import 'package:hub/shell/home_page.dart';
import 'package:hub/shell/today_view.dart';

import '../perf_data.dart';
import '../weather_page_test.dart' show forecast;

void main() {
  Widget today(BuildContext _) => Scaffold(
    body: SingleChildScrollView(
      child: TodayView(now: DateTime.now(), name: 'Alex', greet: true, mascot: false, onTasks: () {}, onWallet: () {}),
    ),
  );

  final screens = <(String, WidgetBuilder, String?)>[
    ('Today', today, null),
    ('Home', (_) => HomePage(onOpenTab: (_) {}), null),
    ('Wallet, Spending', (_) => const WalletPage(), null),
    ('Wallet, Savings', (_) => const WalletPage(initialTab: 1), null),
    ('Wallet, Investing', (_) => const WalletPage(initialTab: 2), null),
    ('Wallet, Goals', (_) => const WalletPage(initialTab: 3), null),
    ('All transactions', (_) => const TransactionsPage(), 'mark'),
    ('Calendar', (_) => const CalendarPage(), null),
    ('Search', (_) => const SearchPage(initialQuery: 'mar'), 'mark'),
    ('Notes', (_) => const NotesPage(), 'mark'),
    ('To-do', (_) => const TodoPage(), null),
    ('Habits', (_) => const HabitsPage(), null),
    ('Spaces', (_) => const SpacesPage(), null),
    ('Weather', (_) => const WeatherPage(), null),
    ('One space', (_) => const SpacePage(spaceId: 1), null),
  ];

  for (final (name, page, typed) in screens) {
    testWidgets(name, (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final settings = AppSettings(db);
      await tester.runAsync(() async {
        await settings.load();
        await seedLots(db);
        await seedHabits(db);
        await seedSpaces(db);
        await _seedWeather(db);
      });
      await tester.runAsync(() => settings.setRaw(spendTargetKey, '150000'));

      final shown = ValueNotifier(true), opened = ValueNotifier(true);
      await tester.pumpWidget(
        Hub(
          db: db,
          settings: settings,
          child: MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ValueListenableBuilder(
              valueListenable: shown,
              child: ValueListenableBuilder(
                valueListenable: opened,
                builder: (_, open, _) => open ? Builder(builder: page) : const SizedBox(),
              ),
              builder: (_, on, child) => IndexedStack(
                index: on ? 0 : 1,
                children: [
                  TickerMode(
                    enabled: on,
                    child: HubWhenShown(shown: on, child: child!),
                  ),
                  const SizedBox(),
                ],
              ),
            ),
          ),
        ),
      );

      Future<void> settle(int frames) async {
        for (var i = 0; i < frames; i++) {
          await tester.pump(const Duration(milliseconds: 60));
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        }
      }

      await settle(30);

      /// The middle of five runs: time spent and widgets built.
      Future<String> measure(Future<void> Function(int i) act, {int frames = 8}) async {
        final ms = <int>[], built = <int>[];
        for (var i = 0; i < 6; i++) {
          var n = 0;
          debugOnRebuildDirtyWidget = (_, _) => n++;
          final watch = Stopwatch()..start();
          await act(i);
          await settle(frames);
          watch.stop();
          debugOnRebuildDirtyWidget = null;
          // The first one warms up.
          if (i == 0) continue;
          ms.add(watch.elapsedMilliseconds);
          built.add(n);
        }
        ms.sort();
        built.sort();
        return '${ms[2]} ms / ${built[2]} built';
      }

      Future<void> write(int i) async {
        await tester.runAsync(() => addOne(db, i));
        db.notifyUpdates({
          for (final t in const ['entries', 'todos', 'events', 'notes']) TableUpdate(t),
        });
      }

      final opening = <int>[];
      for (var i = 0; i < 6; i++) {
        opened.value = false;
        await settle(2);
        final watch = Stopwatch()..start();
        opened.value = true;
        await settle(12);
        if (i > 0) opening.add(watch.elapsedMilliseconds);
      }
      opening.sort();

      final idle = await measure((_) async {});
      final open = await measure(write);
      String key = '-';
      if (typed != null) {
        final field = find.byType(EditableText).first;
        key = await measure((i) async => tester.enterText(field, typed.substring(0, 2 + i % 3)));
        await tester.enterText(field, '');
        await settle(8);
      }
      shown.value = false;
      await settle(4);
      final hidden = await measure(write);
      // ignore: avoid_print
      print('BENCH | $name | open ${opening[2]} ms | idle $idle | write $open | write while hidden $hidden | key $key');

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(db.close);
      await tester.pump(const Duration(seconds: 1));
    }, timeout: const Timeout(Duration(minutes: 8)));
  }
}

/// Forty places with a forecast each.
Future<void> _seedWeather(AppDatabase db) async {
  for (var i = 0; i < 40; i++) {
    await db.addCity('Town $i', '', 40.0 + i / 10, 20);
  }
  for (final c in await db.select(db.cities).get()) {
    WeatherService.instance.seed(
      c.latitude,
      c.longitude,
      forecast(Duration.zero),
      Nowcast(points: const [], source: ''),
    );
  }
}

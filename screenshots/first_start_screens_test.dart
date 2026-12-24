// What someone sees who just installed Ember: every main screen without any data, on a phone and on a computer.
// Run: flutter test screenshots/first_start_screens_test.dart --update-goldens
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/ai_chat_page.dart';
import 'package:hub/apps/ai/ai_service.dart';
import 'package:hub/apps/calendar/calendar_page.dart';
import 'package:hub/apps/clock/clock_page.dart';
import 'package:hub/apps/habits/habits_page.dart';
import 'package:hub/apps/lists/lists_page.dart';
import 'package:hub/apps/mail/mail_page.dart';
import 'package:hub/apps/news/news_page.dart';
import 'package:hub/apps/news/news_service.dart';
import 'package:hub/apps/spaces/my_spaces.dart';
import 'package:hub/apps/spaces/space_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/apps/weather/weather_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/main.dart';
import 'package:hub/shell/apps_page.dart';
import 'package:hub/shell/settings_page.dart';

import 'screenshots_test.dart' show loadFonts;

void main() {
  AiSetup.store = MemoryAiKeyStore();
  setUpAll(loadFonts);

  final shots = <String, Widget Function()?>{
    'home': null,
    'wallet': () => const WalletPage(),
    'savings': () => const WalletPage(initialTab: 1),
    'investing': () => const WalletPage(initialTab: 2),
    'goals': () => const WalletPage(initialTab: 3),
    'calendar': () => const CalendarPage(),
    'todo': () => const ListsPage(initial: ListsView.todo),
    'notes': () => const ListsPage(initial: ListsView.notes),
    'shopping': () => const ListsPage(initial: ListsView.shopping),
    'spaces': () => const SpacesPage(),
    'job': () => const SpaceLauncher(gid: 'seed-job', fallbackName: 'Job'),
    'apps': () => const AppsPage(),
    'mail': () => const MailPage(),
    'news': () => const NewsPage(),
    'weather': () => const WeatherPage(),
    'clock': () => const ClockPage(),
    'habits': () => const HabitsPage(),
    'chat': () => const AiChatPage(agent: true),
    'settings': () => const SettingsPage(),
  };

  for (final (device, size, dpr) in [
    ('phone', const Size(1080, 2340), 2.625),
    ('desktop', const Size(1440, 900), 1.0),
  ]) {
    for (final e in shots.entries) {
      testWidgets('$device ${e.key}', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = dpr;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final settings = AppSettings(db);
        NewsService.instance
          ..items = []
          ..fetchedAt = DateTime.now();
        await tester.runAsync(settings.load);
        final Widget app = e.value == null
            ? HubApp(db: db, settings: settings)
            : Hub(
                db: db,
                settings: settings,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildTheme(Brightness.light),
                  localizationsDelegates: GlobalMaterialLocalizations.delegates,
                  supportedLocales: const [Locale('en', 'GB')],
                  locale: const Locale('en', 'GB'),
                  home: e.value!(),
                ),
              );
        await tester.pumpWidget(app);
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
          await tester.pump(const Duration(milliseconds: 100));
        }
        await expectLater(find.byWidget(app), matchesGoldenFile('new/$device-${e.key}.png'));
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 15));
        await tester.runAsync(db.close);
      });
    }
  }
}

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/account_page.dart';
import 'package:hub/apps/wallet/connections_page.dart';
import 'package:hub/apps/wallet/holding_page.dart';
import 'package:hub/apps/wallet/insights_page.dart';
import 'package:hub/apps/wallet/monthly_report_page.dart';
import 'package:hub/apps/wallet/net_worth_page.dart';
import 'package:hub/apps/wallet/planner_page.dart';
import 'package:hub/apps/wallet/splits_page.dart';
import 'package:hub/apps/wallet/subscriptions_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/finance/secrets.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

import '../test/finance_demo.dart';
import 'screenshots_test.dart' show loadFonts, seed;

/// Pictures of the finance hub screens: flutter test screenshots/finance_screens_test.dart --update-goldens
void main() {
  personalEdition = false;
  setUpAll(loadFonts);
  final keys = MemorySecretStore()
    ..values['fin.t212.key'] = 'demo'
    ..values['fin.t212.secret'] = 'demo'
    ..values['fin.eb.appId'] = 'demo'
    ..values['fin.eb.pem'] = 'demo';
  final shots = <String, Widget Function()>{
    'investing-t212': () => const WalletPage(initialTab: 2),
    'connections': () => ConnectionsPage(secrets: FinanceSecrets(keys)),
    'wallet-banner': () => const WalletPage(),
    'insights': () => const InsightsPage(),
    'monthly-report': () => const MonthlyReportPage(),
    'shared': () => const SplitsPage(),
    'recurring': () => const SubscriptionsPage(),
    'planner': () => const PlannerPage(),
    'net-worth': () => const NetWorthPage(),
    'account': () => const AccountPage(accountId: 1),
    'holding': () => const HoldingPage(ticker: 'VWCE_EQ'),
  };
  for (final dark in [false, true]) {
    for (final e in shots.entries) {
      testWidgets('phone ${dark ? 'dark' : 'light'} ${e.key}', (tester) async {
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 2.625;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final settings = AppSettings(db);
        await tester.runAsync(() async {
          await settings.load();
          await seed(db, settings);
          await seedFinanceDemo(db);
          await settings.setThemeMode(dark ? ThemeMode.dark : ThemeMode.light);
        });
        final app = Hub(
          db: db,
          settings: settings,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildTheme(Brightness.light),
            darkTheme: buildTheme(Brightness.dark),
            themeMode: settings.themeMode,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: const [Locale('en', 'GB')],
            locale: const Locale('en', 'GB'),
            home: e.value(),
          ),
        );
        await tester.pumpWidget(app);
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(tester.takeException(), isNull);
        await expectLater(find.byWidget(app), matchesGoldenFile('out/phone-${dark ? 'dark' : 'light'}-${e.key}.png'));
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 15));
        await tester.runAsync(db.close);
      });
    }
  }
}

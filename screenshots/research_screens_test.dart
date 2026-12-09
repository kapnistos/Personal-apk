import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/research/research_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

import '../test/research_overview_test.dart' show seed;
import 'screenshots_test.dart' show loadFonts;

/// Pictures of the Research home: flutter test screenshots/research_screens_test.dart --update-goldens
void main() {
  setUpAll(loadFonts);
  for (final dark in [false, true]) {
    testWidgets('phone ${dark ? 'dark' : 'light'} research', (tester) async {
      tester.view.physicalSize = const Size(1080, 4000);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final settings = AppSettings(db);
      await tester.runAsync(() async {
        await settings.load();
        await seed(db);
      });
      final app = Hub(
        db: db,
        settings: settings,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(Brightness.light),
          darkTheme: buildTheme(Brightness.dark),
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('en', 'GB')],
          locale: const Locale('en', 'GB'),
          home: const ResearchPage(),
        ),
      );
      await tester.pumpWidget(app);
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.takeException(), isNull);
      await expectLater(find.byWidget(app), matchesGoldenFile('out/phone-${dark ? 'dark' : 'light'}-research.png'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 15));
      await tester.runAsync(db.close);
    });
  }
}

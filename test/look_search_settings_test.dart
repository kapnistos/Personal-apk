// Settings pages appear in Search, open the right place, and hide AI entries when AI is switched off.
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/search_page.dart';
import 'package:hub/shell/settings_page.dart';

import 'ai_test.dart' show settle;

void main() {
  tearDown(() => aiFeaturesOn = true);

  test('goToPlaces finds common settings by plain words', () {
    aiFeaturesOn = true;
    final places = goToPlaces();
    String? firstMatch(String q) => places.where((g) => g.matches(q)).map((g) => g.id).firstOrNull;

    expect(firstMatch('backup'), 'page:backup');
    expect(firstMatch('dark'), 'page:appearance');
    expect(firstMatch('sync'), 'page:sync');
    expect(firstMatch('lock'), 'page:privacy');
    expect(firstMatch('day ahead'), 'page:automations');
    expect(firstMatch('use ai'), 'page:privacy');
    expect(places.any((g) => g.id == 'page:ai'), isTrue);
    expect(places.any((g) => g.id == 'page:aiAccess'), isTrue);
  });

  test('goToPlaces hides AI settings when AI is switched off', () {
    aiFeaturesOn = false;
    final ids = goToPlaces().map((g) => g.id).toSet();
    expect(ids.contains('page:ai'), isFalse);
    expect(ids.contains('page:aiAccess'), isFalse);
    // Privacy stays reachable so the user can turn AI back on.
    expect(ids.contains('page:privacy'), isTrue);
  });

  testWidgets('SearchPage finds settings and opens the right page', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);

    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(theme: buildTheme(Brightness.light), home: const SearchPage()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    for (final (query, title) in const [
      ('backup', 'Backup and export'),
      ('sync', 'Sync'),
      ('lock', 'Privacy and app lock'),
      ('dark', 'Appearance'),
    ]) {
      await tester.enterText(find.byType(TextField), query);
      await tester.pump(const Duration(milliseconds: 250));
      await settle(tester);
      expect(find.text(title), findsWidgets, reason: 'Searching "$query" should show "$title"');
    }

    await tester.tap(find.text('Appearance').first);
    await settle(tester);
    expect(find.byType(AppearancePage), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });
}

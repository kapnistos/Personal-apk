import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/research/research_overview.dart';
import 'package:hub/apps/research/research_page.dart';
import 'package:hub/apps/research/research_store.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

/// Made-up research rows only.
Future<void> seed(AppDatabase db) async {
  await db.saveResearch('plan', {'title': 'Prepare samples', 'phase': 'Phase 1', 'status': 'Done'});
  await db.saveResearch('plan', {'title': 'Run series A', 'phase': 'Phase 2', 'progress': 40});
  await db.saveResearch('plan', {'title': 'Run series B', 'phase': 'Phase 2', 'progress': 20, 'due': '2026-12-01'});
  await db.saveResearch('plan', {'title': 'Write up', 'phase': 'Phase 10'});
  await db.saveResearch('tests', {'title': 'T-001', 'date': '2026-11-03', 'status': 'Done'});
  await db.saveResearch('tests', {'title': 'T-002', 'date': '2026-11-20', 'status': 'Planned'});
  await db.saveResearch('tests', {'title': 'T-003', 'date': '2026-12-02', 'status': 'Done'});
  await db.saveResearch('tests', {'title': 'Old', 'date': '2024-01-01', 'status': 'Done'});
  await db.saveResearch('testplan', {'title': 'Type A, compression', 'qty': 6, 'done': 2, 'status': 'Running'});
  await db.saveResearch('testplan', {'title': 'Type B, finished', 'qty': 3, 'done': 3, 'status': 'Done'});
  await db.saveResearch('papers', {'title': 'Paper one', 'status': 'Read'});
  await db.saveResearch('papers', {'title': 'Paper two', 'status': 'To read'});
  await db.saveResearch('next', {'title': 'Book the rig', 'status': 'To do', 'due': '2026-12-10'});
  await db.saveResearch('next', {'title': 'Far away', 'status': 'To do', 'due': '2027-06-01'});
  await db.saveResearch('anneal', {'title': 'A-01', 'status': 'In furnace', 'end': '2026-12-09'});
}

void main() {
  final now = DateTime(2026, 12, 8);

  test('overview numbers come from the rows', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seed(db);
    final rows = await db.watchResearch().first;

    final phases = planProgress(rows);
    expect(phases.map((p) => p.phase), ['Phase 1', 'Phase 2', 'Phase 10']);
    expect(phases.map((p) => p.percent.round()), [100, 30, 0]);

    final months = testsPerMonth(rows, now: now);
    expect(months, hasLength(12));
    expect(months.last.$1, DateTime(2026, 12));
    expect((months.last.$2, months.last.$3), (1, 1));
    expect((months[10].$2, months[10].$3), (2, 1));
    expect(months.fold(0, (a, m) => a + m.$2), 3); // the 2024 test is outside the window

    final testing = testingProgress(rows);
    expect(testing.map((t) => (t.$1.title, t.$2, t.$3)), [('Type A, compression', 2, 6)]);

    expect(readingStatus(rows), {'To read': 1, 'Reading': 0, 'Read': 1, 'Cited': 0});

    final due = comingUp(rows, now: now);
    expect(due.map((d) => d.$1.title), ['Run series B', 'A-01', 'Book the rig']);
  });

  for (final width in [320.0, 400.0]) {
    for (final dark in [false, true]) {
      testWidgets('Research home with the overview ${width.toInt()} ${dark ? 'dark' : 'light'}', (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final settings = AppSettings(db);
        await tester.runAsync(() async {
          await settings.load();
          await seed(db);
        });
        await tester.pumpWidget(
          Hub(
            db: db,
            settings: settings,
            child: MaterialApp(
              theme: buildTheme(Brightness.light),
              darkTheme: buildTheme(Brightness.dark),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              home: const ResearchPage(),
            ),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('Research plan'), findsWidgets);
        expect(find.text('Tests per month'), findsOneWidget);
        expect(find.text('Coming up'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 15));
        await tester.runAsync(db.close);
      });
    }
  }
}

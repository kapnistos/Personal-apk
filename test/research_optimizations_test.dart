import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/research/research_page.dart';
import 'package:hub/apps/research/research_store.dart';
import 'package:hub/apps/research/research_tests_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

void main() {
  test('researchFields caches decoded maps, isolates mutations, and invalidates on update', () {
    clearResearchFieldsCache();
    final t1 = DateTime(2026, 12, 1, 10);
    final row1 = ResearchItem(
      id: 42,
      section: 'tests',
      title: 'Test A',
      data: jsonEncode({'code': 'T-042', 'status': 'Running'}),
      createdAt: t1,
      updatedAt: t1,
    );
    final first = researchFields(row1);
    expect(first['code'], 'T-042');
    expect(first['title'], 'Test A');
    first['status'] = 'MutatedLocally';

    // Cached entry returns a fresh mutable map without leaking caller mutations.
    final second = researchFields(row1);
    expect(second['status'], 'Running');

    // Updated timestamp / payload invalidates cache.
    final row2 = row1.copyWith(
      title: 'Test A2',
      data: jsonEncode({'code': 'T-042', 'status': 'Done'}),
      updatedAt: t1.add(const Duration(minutes: 1)),
    );
    final third = researchFields(row2);
    expect(third['status'], 'Done');
    expect(third['title'], 'Test A2');
  });

  test('downsampleCurvePoints preserves endpoints and bucket extrema for large curves', () {
    final pts = <(double, double)>[
      for (var i = 0; i < 5000; i++) (i.toDouble(), i == 1234 ? 999.0 : (i == 3456 ? -250.0 : (i % 20).toDouble())),
    ];
    final out = downsampleCurvePoints(pts, maxPoints: 400);
    expect(out.length, lessThanOrEqualTo(400));
    expect(out.first, pts.first);
    expect(out.last, pts.last);
    expect(out.any((p) => p.$2 == 999.0), isTrue);
    expect(out.any((p) => p.$2 == -250.0), isTrue);
  });

  testWidgets('ResearchPage universal search, quick-add pills, and test status cycling work', (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(() async {
      await settings.load();
      await db.saveResearch('tests', {'title': 'Tensile Coupon 7', 'code': 'T-007', 'status': 'Planned'});
      await db.saveResearch('papers', {'title': 'PA6 Thermal Aging Study', 'status': 'To read'});
      await db.saveResearch('plan', {'title': 'Finish characterization', 'phase': 'Phase 1', 'progress': 50});
    });

    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(theme: buildTheme(Brightness.light), home: const ResearchPage()),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Test'), findsOneWidget);
    expect(find.text('Next step'), findsOneWidget);

    // Search finds items across both tests and papers.
    await tester.enterText(find.byType(TextField), 'thermal');
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Results (1)'), findsOneWidget);
    expect(find.text('PA6 Thermal Aging Study'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear search'));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Results (1)'), findsNothing);

    // Open Tests page and tap status pill to cycle Planned -> Running.
    await tester.tap(find.text('Tests'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ResearchTestsPage), findsOneWidget);
    expect(find.text('Planned'), findsWidgets);
    await tester.tap(find.text('Planned').last);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 200));
    final updated = await tester.runAsync(() => db.watchResearch('tests').first);
    expect(researchFields(updated!.single)['status'], 'Running');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });
}

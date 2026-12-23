import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/year_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

Future<void> _pumpYearPage(
  WidgetTester tester,
  Future<void> Function(AppDatabase db, AppSettings settings) body, {
  bool hideAmounts = false,
  Future<void> Function(AppDatabase db)? seed,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final settings = AppSettings(db);
  await tester.runAsync(() async {
    await settings.load();
    if (hideAmounts) await settings.setHideAmounts(true);
    await seed?.call(db);
  });
  await tester.pumpWidget(
    Hub(
      db: db,
      settings: settings,
      child: MaterialApp(theme: buildTheme(Brightness.light), home: const YearPage()),
    ),
  );
  await tester.pump(const Duration(milliseconds: 50));
  await body(db, settings);
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 15));
  await tester.runAsync(db.close);
}

void main() {
  tearDown(() {
    hideMoneyAmounts = false;
  });

  group('savingsRatePercent', () {
    test('returns null when income is zero or negative', () {
      expect(savingsRatePercent(0, 0), isNull);
      expect(savingsRatePercent(0, 5000), isNull);
      expect(savingsRatePercent(-1000, 500), isNull);
    });

    test('rounds savings rate to nearest whole percent', () {
      expect(savingsRatePercent(100000, 76000), 24);
      expect(savingsRatePercent(30000, 10000), 67);
      expect(savingsRatePercent(50000, 50000), 0);
      expect(savingsRatePercent(50000, 0), 100);
      expect(savingsRatePercent(100000, 120000), -20);
    });
  });

  group('formatYearSummary', () {
    test('formats visible yearly recap with amounts and savings rate', () {
      final summary = formatYearSummary(
        year: 2026,
        incomeCents: 100000,
        expenseCents: 76000,
        currency: 'EUR',
        hideAmounts: false,
      );

      expect(summary, contains('2026 summary'));
      expect(summary, contains('Came in: ${money(100000, 'EUR', forceShow: true)}'));
      expect(summary, contains('Went out: ${money(76000, 'EUR', forceShow: true)}'));
      expect(summary, contains('Left over: ${money(24000, 'EUR', signed: true, forceShow: true)}'));
      expect(summary, contains('Savings rate: 24%'));
    });

    test('omits savings rate line when income is zero and visible', () {
      final summary = formatYearSummary(
        year: 2026,
        incomeCents: 0,
        expenseCents: 5000,
        currency: 'EUR',
        hideAmounts: false,
      );

      expect(summary, contains('2026 summary'));
      expect(summary, isNot(contains('Savings rate:')));
    });

    test('masks monetary amounts and savings rate when hideAmounts is true', () {
      final summary = formatYearSummary(
        year: 2026,
        incomeCents: 100000,
        expenseCents: 76000,
        currency: 'EUR',
        hideAmounts: true,
      );

      expect(summary, contains('2026 summary'));
      expect(summary, contains('Came in: ••••'));
      expect(summary, contains('Went out: ••••'));
      expect(summary, contains('Left over: ••••'));
      expect(summary, contains('Savings rate: ••••'));
      expect(summary, isNot(contains('1,000')));
      expect(summary, isNot(contains('1000')));
      expect(summary, isNot(contains('760')));
      expect(summary, isNot(contains('240')));
      expect(summary, isNot(contains('24%')));
    });
  });

  group('YearPage', () {
    testWidgets('renders savings rate highlight and copies summary', (tester) async {
      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final year = DateTime.now().year;
      await _pumpYearPage(
        tester,
        seed: (db) async {
          await db.addEntry(
            EntriesCompanion.insert(
              amountCents: 100000,
              kind: EntryKind.income,
              category: 'Salary',
              date: DateTime(year, 1, 1),
            ),
          );
          await db.addEntry(
            EntriesCompanion.insert(
              amountCents: 76000,
              kind: EntryKind.expense,
              category: 'Groceries',
              date: DateTime(year, 1, 1),
            ),
          );
        },
        (db, _) async {
          await tester.pump(const Duration(milliseconds: 100));

          expect(find.text('Saved 24% of income'), findsOneWidget);
          expect(find.byTooltip('Copy year summary'), findsOneWidget);

          await tester.tap(find.byTooltip('Copy year summary'));
          await tester.pump(const Duration(milliseconds: 100));

          expect(find.text('Year summary copied'), findsOneWidget);
          expect(copiedText, isNotNull);
          expect(copiedText, contains('$year summary'));
          expect(copiedText, contains('Savings rate: 24%'));
        },
      );
    });

    testWidgets('masks savings rate and copied summary when hideAmounts is true', (tester) async {
      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final year = DateTime.now().year;
      await _pumpYearPage(
        tester,
        hideAmounts: true,
        seed: (db) async {
          await db.addEntry(
            EntriesCompanion.insert(
              amountCents: 100000,
              kind: EntryKind.income,
              category: 'Salary',
              date: DateTime(year, 1, 1),
            ),
          );
          await db.addEntry(
            EntriesCompanion.insert(
              amountCents: 76000,
              kind: EntryKind.expense,
              category: 'Groceries',
              date: DateTime(year, 1, 1),
            ),
          );
        },
        (db, _) async {
          await tester.pump(const Duration(milliseconds: 100));

          expect(find.text('Saved 24% of income'), findsNothing);
          expect(find.text('••••'), findsWidgets);

          await tester.tap(find.byTooltip('Copy year summary'));
          await tester.pump(const Duration(milliseconds: 100));

          expect(find.text('Year summary copied'), findsOneWidget);
          expect(copiedText, isNotNull);
          expect(copiedText, contains('Came in: ••••'));
          expect(copiedText, contains('Savings rate: ••••'));
          expect(copiedText, isNot(contains('24%')));
          expect(copiedText, isNot(contains('760')));
        },
      );
    });
  });
}

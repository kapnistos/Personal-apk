import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/monthly_report_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/balances.dart';
import 'package:hub/core/finance/monthly_report.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

import 'finance_demo.dart';

var _id = 0;
Entry _e(
  EntryKind kind,
  int cents,
  DateTime date, {
  String category = 'Groceries',
  String who = '',
  int? subscriptionId,
}) => Entry(
  id: ++_id,
  amountCents: cents,
  kind: kind,
  category: category,
  note: '',
  account: 'Main',
  date: date,
  subscriptionId: subscriptionId,
  currency: 'EUR',
  counterparty: who,
  source: 'manual',
  categoryLocked: false,
);

InvestActivityData _act(String kind, int cents, DateTime date) => InvestActivityData(
  id: ++_id,
  provider: 'trading212',
  externalId: 'x$_id',
  kind: kind,
  date: date,
  ticker: '',
  name: '',
  quantity: 0,
  price: 0,
  amountCents: cents,
  currency: 'EUR',
  feeCents: 0,
);

/// Four months of made-up data ending with May 2026.
List<Entry> _entries() => [
  for (final m in [2, 3, 4]) ...[
    _e(EntryKind.income, 200000, DateTime(2026, m, 1), category: 'Salary', who: 'Employer'),
    _e(EntryKind.expense, 30000, DateTime(2026, m, 3), who: 'Market'),
    _e(EntryKind.expense, 10000, DateTime(2026, m, 10), category: 'Eating out', who: 'Pizza place'),
    _e(EntryKind.subscription, 999, DateTime(2026, m, 12), category: 'Streaming', who: 'Video', subscriptionId: 1),
  ],
  // May: more groceries, less eating out, one big purchase.
  _e(EntryKind.income, 210000, DateTime(2026, 5, 1), category: 'Salary', who: 'Employer'),
  _e(EntryKind.expense, 45000, DateTime(2026, 5, 3), who: 'Market'),
  _e(EntryKind.expense, 5000, DateTime(2026, 5, 10), category: 'Eating out', who: 'Pizza place'),
  _e(EntryKind.subscription, 999, DateTime(2026, 5, 12), category: 'Streaming', who: 'Video', subscriptionId: 1),
  _e(EntryKind.expense, 60000, DateTime(2026, 5, 20), category: 'Shopping', who: 'Furniture store'),
  _e(EntryKind.transfer, 50000, DateTime(2026, 5, 21), category: 'Transfer'),
];

void main() {
  tearDown(() => hideMoneyAmounts = false);

  group('MonthlyReport', () {
    final now = DateTime(2026, 6, 15);
    final may = DateTime(2026, 5);

    test('money in, out, net, savings rate and comparisons', () {
      final r = MonthlyReport.compute(entries: _entries(), month: may, now: now);
      expect(r.complete, isTrue);
      expect(r.moneyIn, 210000);
      expect(r.moneyOut, 45000 + 5000 + 999 + 60000);
      expect(r.net, 210000 - 110999);
      expect(r.savingsRate, closeTo((210000 - 110999) / 210000, 1e-9));
      expect(r.previous!.moneyOut, 40999);
      expect(r.average!.moneyOut, 40999);
      expect(r.outVsPrevious, closeTo((110999 - 40999) / 40999, 1e-9));
      expect(r.history, hasLength(MonthlyReport.historyMonths));
      expect(r.history.last.month, may);
      expect(r.history.first.moneyIn, 0); // December, before any data
    });

    test('categories with change, merchants, biggest, counts', () {
      final r = MonthlyReport.compute(entries: _entries(), month: may, now: now);
      expect(r.topCategories.first.category, 'Shopping');
      final groceries = r.categories.firstWhere((c) => c.category == 'Groceries');
      expect(groceries.cents, 45000);
      expect(groceries.previousCents, 30000);
      expect(groceries.change, 15000);
      expect(groceries.averageCents, 30000);
      expect(r.topMerchants.first.name, 'Furniture store');
      expect(r.biggest!.amountCents, 60000);
      expect(r.transactions, 5); // the transfer is left out
      expect(r.purchases, 4);
      expect(r.noSpendDays, 31 - 4);
      expect(r.recurringCents, 999); // amounts that vary a lot do not count as repeating
    });

    test('budgets kept and broken', () {
      final r = MonthlyReport.compute(
        entries: _entries(),
        month: may,
        now: now,
        budgets: const [
          Budget(category: 'Groceries', monthlyCents: 40000),
          Budget(category: 'Eating out', monthlyCents: 10000),
        ],
      );
      expect(r.budgetsKept, 1);
      expect(r.budgetsBroken, 1);
      expect(r.budgets.first.category, 'Groceries'); // the tightest first
      expect(r.highlights, contains('1 of 2 budgets went over'));
    });

    test('net worth, investments and dividends over the month', () {
      final from = DateTime(2026, 4, 30);
      final days = daysBetween(from, now) + 1;
      final series = NetWorthSeries(
        from: from,
        cash: [for (var i = 0; i < days; i++) 100000 + i * 100],
        investments: [for (var i = 0; i < days; i++) 500000 + i * 1000],
      );
      final r = MonthlyReport.compute(
        entries: _entries(),
        month: may,
        now: now,
        netWorth: series,
        activity: [
          _act('deposit', 10000, DateTime(2026, 5, 4)),
          _act('dividend', 1234, DateTime(2026, 5, 15)),
          _act('dividend', 999, DateTime(2026, 4, 15)),
        ],
      );
      expect(r.netWorthChange, 31 * 1100);
      expect(r.investChange, 31 * 1000);
      expect(r.investContributions, 10000);
      expect(r.investGrowth, 31000 - 10000);
      expect(r.dividendsCents, 1234);
      expect(r.dividendCount, 1);
    });

    test('highlights are plain and at most four', () {
      final r = MonthlyReport.compute(entries: _entries(), month: may, now: now);
      expect(r.highlights, isNotEmpty);
      expect(r.highlights.length, lessThanOrEqualTo(4));
      expect(r.highlights.first, startsWith('You kept'));
      expect(r.highlights, contains(startsWith('Spending was')));
    });

    test('running month and empty month', () {
      final r = MonthlyReport.compute(entries: _entries(), month: may, now: DateTime(2026, 5, 12));
      expect(r.complete, isFalse);
      expect(r.daysCounted, 12);
      final empty = MonthlyReport.compute(entries: _entries(), month: DateTime(2025, 1), now: now);
      expect(empty.isEmpty, isTrue);
      expect(empty.previous, isNull);
      expect(empty.highlights, isEmpty);
    });

    test('default month', () {
      expect(defaultReportMonth(DateTime(2026, 1, 5)), DateTime(2025, 12));
      expect(defaultReportMonth(DateTime(2026, 1, 8)), DateTime(2026, 1));
    });

    test('share text follows hide amounts', () {
      final r = MonthlyReport.compute(entries: _entries(), month: may, now: now);
      expect(r.shareText('May 2026'), contains(money(210000, 'EUR')));
      hideMoneyAmounts = true;
      final hidden = r.shareText('May 2026');
      expect(hidden, contains('Money in: ••••'));
      expect(hidden, isNot(contains('2,100')));
      expect(hidden, isNot(contains('2.100')));
      expect(hidden, isNot(contains(RegExp(r'€\s?\d'))));
    });
  });

  group('MonthlyReportPage', () {
    setUpAll(() async {
      final inter = FontLoader('Inter');
      for (final w in ['Light', 'Regular', 'Medium', 'SemiBold', 'Bold']) {
        inter.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter-$w.otf').readAsBytesSync())));
      }
      await inter.load();
    });

    Future<void> seed(AppDatabase db) async {
      final now = DateTime.now();
      await seedFinanceDemo(db, now: now);
      await db.saveAccount(AccountsCompanion.insert(name: 'Demo Bank', color: 0xFF3A78C9));
      Future<void> e(EntryKind k, int cents, String cat, String who, DateTime d) => db.addEntry(
        EntriesCompanion.insert(
          amountCents: cents,
          kind: k,
          category: cat,
          counterparty: Value(who),
          account: const Value('Demo Bank'),
          date: d,
        ),
      );
      for (final back in [0, 1, 2, 3]) {
        final m = DateTime(now.year, now.month - back);
        await e(EntryKind.income, 234500, 'Salary', 'Employer', DateTime(m.year, m.month, 1, 9));
        await e(
          EntryKind.expense,
          4321 + back * 700,
          'Groceries',
          'A rather long supermarket name',
          DateTime(m.year, m.month, 1, 18),
        );
        await e(EntryKind.expense, 1999, 'Eating out', 'Pizza place', DateTime(m.year, m.month, 1, 20));
        await e(EntryKind.subscription, 999, 'Streaming', 'Video service', DateTime(m.year, m.month, 1, 8));
        await e(EntryKind.expense, 87654, 'Shopping', 'Furniture store', DateTime(m.year, m.month, 1, 12));
      }
      await db.setBudget('Groceries', 4000);
      await db.setBudget('Eating out', 5000);
    }

    for (final size in const [Size(360, 740), Size(320, 568)]) {
      for (final b in Brightness.values) {
        final tag = '${size.width.toInt()}x${size.height.toInt()} ${b.name}';

        Future<AppDatabase> pump(WidgetTester tester, {bool hide = false}) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          final settings = AppSettings(db);
          await tester.runAsync(() async {
            await settings.load();
            await seed(db);
            if (hide) await settings.setHideAmounts(true);
          });
          final now = DateTime.now();
          await tester.pumpWidget(
            Hub(
              db: db,
              settings: settings,
              child: MaterialApp(
                theme: buildTheme(b),
                home: MonthlyReportPage(month: DateTime(now.year, now.month)),
              ),
            ),
          );
          for (var i = 0; i < 4; i++) {
            await tester.pump(const Duration(milliseconds: 150));
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
          }
          await tester.pump(const Duration(milliseconds: 400));
          return db;
        }

        Future<void> close(WidgetTester tester, AppDatabase db) async {
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 5));
          await tester.runAsync(db.close);
        }

        /// Every text on screen, the page scrolled from top to bottom.
        Future<List<String>> readAll(WidgetTester tester) async {
          final seen = <String>[];
          final list = find.byType(Scrollable).first;
          for (var i = 0; i < 30; i++) {
            for (final w in tester.widgetList<Text>(find.byType(Text))) {
              final s = w.data ?? w.textSpan?.toPlainText();
              if (s != null) seen.add(s);
            }
            if (find.text('Share as text').evaluate().isNotEmpty && i > 0) break;
            await tester.drag(list, const Offset(0, -300));
            await tester.pump(const Duration(milliseconds: 100));
          }
          return seen;
        }

        testWidgets('monthly report renders $tag', (tester) async {
          final db = await pump(tester);
          expect(find.text('Monthly report'), findsOneWidget);
          expect(find.text('Left over'), findsOneWidget);
          final texts = await readAll(tester);
          expect(texts, contains('Where it went'));
          expect(texts, contains('Last six months'));
          expect(texts, contains('Budgets so far'));
          expect(texts, contains('Furniture store'));
          await tester.ensureVisible(find.text('Share as text'));
          await tester.pump();
          String? copied;
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
            return null;
          });
          await tester.tap(find.text('Share as text'));
          await tester.pump(const Duration(milliseconds: 300));
          expect(copied, contains('Money in:'));
          expect(copied, contains(money(234500, 'EUR')));
          // Back a month and forward again through the bar.
          await tester.drag(find.byType(Scrollable).first, const Offset(0, 5000));
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(find.byTooltip('Previous month'));
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.textContaining('Left over'), findsOneWidget);
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
          await close(tester, db);
        });

        testWidgets('monthly report hides amounts $tag', (tester) async {
          final db = await pump(tester, hide: true);
          final texts = await readAll(tester);
          expect(texts, contains('Where it went'));
          final amount = RegExp(r'€\s?\d|\d[.,]\d\d\b|\d{1,3}([.,]\d{3})+');
          final leaks = texts.where(amount.hasMatch).toList();
          expect(leaks, isEmpty, reason: 'amounts shown while hidden: $leaks');
          expect(texts.any((t) => t.contains('••••')), isTrue);
          await close(tester, db);
          hideMoneyAmounts = false;
        });
      }
    }
  });
}

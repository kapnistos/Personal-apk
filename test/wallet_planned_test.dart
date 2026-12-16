import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/insights.dart';
import 'package:hub/apps/wallet/wallet_model.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/monthly_report.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';

var _id = 0;
Entry _e(EntryKind kind, int cents, DateTime date, {String category = 'Groceries'}) => Entry(
  id: ++_id,
  amountCents: cents,
  kind: kind,
  category: category,
  note: '',
  account: 'Main',
  date: date,
  currency: 'EUR',
  counterparty: '',
  source: 'manual',
  categoryLocked: false,
);

void main() {
  group('planned entries dated after today', () {
    final now = DateTime(2026, 12, 16, 9, 30);

    test('bookedSoFar keeps today (any time) and earlier, plannedAfterToday the rest', () {
      final early = _e(EntryKind.expense, 100, DateTime(2026, 12, 1));
      final tonight = _e(EntryKind.expense, 200, DateTime(2026, 12, 16, 22));
      final tomorrow = _e(EntryKind.expense, 300, DateTime(2026, 12, 17));
      final rent = _e(EntryKind.expense, 90000, DateTime(2026, 12, 30));
      final all = [early, tonight, tomorrow, rent];
      expect(bookedSoFar(all, now), [early, tonight]);
      expect(plannedAfterToday(all, now), [tomorrow, rent]);
    });

    test('the monthly report for the running month leaves planned entries out', () {
      final r = MonthlyReport.compute(
        entries: [
          _e(EntryKind.income, 200000, DateTime(2026, 12, 1), category: 'Salary'),
          _e(EntryKind.expense, 5000, DateTime(2026, 12, 10)),
          // Planned for later this month: not money in or out yet.
          _e(EntryKind.expense, 90000, DateTime(2026, 12, 28), category: 'Rent'),
          _e(EntryKind.income, 50000, DateTime(2026, 12, 30), category: 'Bonus'),
        ],
        month: DateTime(2026, 12),
        now: now,
      );
      expect(r.current.moneyIn, 200000);
      expect(r.current.moneyOut, 5000);
      expect(r.categories.map((c) => c.category), ['Groceries']);
      expect(r.transactions, 2);
    });
  });

  testWidgets('the Wallet In/Out line counts only what has happened, planned money out shown apart', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(settings.load);
    final today = dateOnly(DateTime.now());
    final month = DateTime(today.year, today.month);
    final entries = [
      _e(EntryKind.income, 100000, today, category: 'Salary'),
      _e(EntryKind.expense, 2500, today),
      // Dated tomorrow: planned, so not in "out" yet.
      _e(EntryKind.expense, 40000, addDays(today, 1), category: 'Rent'),
    ];
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(
          home: Scaffold(
            body: SpendingHero(month: month, monthEntries: entries, currency: 'EUR', compact: true),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Net this month'), findsOneWidget);
    expect(find.text(money(97500, 'EUR', signed: true)), findsOneWidget);
    expect(find.textContaining('${money(2500, 'EUR')} out', findRichText: true), findsOneWidget);
    expect(find.textContaining('${money(40000, 'EUR')} planned', findRichText: true), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });
}

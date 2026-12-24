import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/forecast.dart';
import 'package:hub/core/finance/monthly_report.dart';
import 'package:hub/core/finance/planner.dart';
import 'package:hub/core/finance/spending_insights.dart';
import 'package:hub/core/finance/splits.dart';
import 'package:hub/core/finance/splits_store.dart';

var _id = 0;

Entry _e(int cents, DateTime date, String who, {EntryKind kind = EntryKind.expense, String category = 'Other'}) =>
    Entry(
      id: ++_id,
      amountCents: cents,
      kind: kind,
      category: category,
      note: '',
      account: 'Main',
      date: date,
      currency: 'EUR',
      counterparty: who,
      source: 'enablebanking',
      categoryLocked: false,
    );

Subscription _s(String name, int cents, DateTime next, {EntryKind kind = EntryKind.expense}) => Subscription(
  id: 1,
  name: name,
  amountCents: cents,
  kind: kind,
  category: 'Home',
  account: 'Main',
  periodMonths: 1,
  nextDate: next,
  active: true,
);

void main() {
  group('recurring payments in the history', () {
    test('a price rise does not hide a bill', () {
      final found = detectRecurringPayments([
        for (var m = 1; m <= 6; m++) _e(1000, DateTime(2026, m, 5), 'Video'),
        for (var m = 7; m <= 9; m++) _e(1400, DateTime(2026, m, 5), 'Video'),
      ]);
      expect((found.single.averageCents, found.single.occurrences), (1400, 3));
    });

    test('two at the new price are not enough, nor are visits to a shop', () {
      expect(
        detectRecurringPayments([
          _e(1000, DateTime(2026, 1, 5), 'Video'),
          _e(1400, DateTime(2026, 2, 5), 'Video'),
          _e(1400, DateTime(2026, 3, 5), 'Video'),
          for (final (d, c) in [(1, 2100), (4, 900), (11, 5400), (13, 2050), (25, 2100)])
            _e(c, DateTime(2026, 3, d), 'Market'),
        ]),
        isEmpty,
      );
    });
  });

  group('the plan until payday', () {
    test('a salary on the 31st is not moved to the 28th by February', () {
      final p = detectPayday(
        entries: const [],
        subs: [_s('Work', 200000, DateTime(2026, 1, 31), kind: EntryKind.income)],
        now: DateTime(2026, 3, 5),
      );
      expect(p!.next, DateTime(2026, 3, 31));
      final found = detectPayday(
        entries: [
          for (final d in [DateTime(2025, 11, 30), DateTime(2025, 12, 31), DateTime(2026, 1, 31)])
            _e(200000, d, 'Work', kind: EntryKind.income),
        ],
        subs: const [],
        now: DateTime(2026, 3, 5),
      );
      expect(found!.next, DateTime(2026, 3, 31));
    });

    test('a bill expected yesterday and not seen yet is still to come', () {
      final entries = [for (var m = 1; m <= 4; m++) _e(80000, DateTime(2026, m, 10), 'Landlord')];
      List<DateTime> days(DateTime now) => [
        for (final u in upcomingPayments(entries: entries, subs: const [], now: now, days: 10)) u.date,
      ];
      expect(days(DateTime(2026, 5, 11, 9)), [DateTime(2026, 5, 11)]);
      expect(days(DateTime(2026, 5, 15, 9)), isEmpty);
    });

    test('rent the bank reports is not spent twice', () {
      final now = DateTime(2026, 5, 8, 12);
      final entries = [
        for (var m = 2; m <= 4; m++) _e(90000, DateTime(2026, m, 10), 'Landlord'),
        for (var m = 2; m <= 4; m++) _e(5000, DateTime(2026, m, 12), 'City Gym'),
        for (var i = 1; i <= 90; i++) _e(500 + i % 7 * 300, DateTime(2026, 5, 8 - i), 'Shop ${i % 5}'),
      ];
      final plan = buildPaydayPlan(
        accounts: const [],
        entries: entries,
        subs: [_s('City Gym', 5000, DateTime(2026, 5, 12))],
        now: now,
      );
      expect(plan.billsBeforeCents, 95000);
      expect(plan.usualDailyCents, inInclusiveRange(1200, 1600));
    });
  });

  test('planned payments are not in this month\'s categories yet', () {
    final i = SpendingInsights.compute([
      _e(1000, DateTime(2026, 5, 3), 'Shop', category: 'Groceries'),
      _e(90000, DateTime(2026, 5, 28), 'Landlord', category: 'Home'),
    ], DateTime(2026, 5), now: DateTime(2026, 5, 8));
    expect(i.spent, 1000);
    expect(i.categories.map((c) => (c.category, c.share)), [('Groceries', 1.0)]);
    expect(i.biggest.single.amountCents, 1000);
  });

  test('a month that is still running is not called lower than last month', () {
    final r = MonthlyReport.compute(
      entries: [
        _e(60000, DateTime(2026, 4, 20), 'Shop', category: 'Groceries'),
        _e(1000, DateTime(2026, 5, 2), 'Shop', category: 'Groceries'),
      ],
      month: DateTime(2026, 5),
      now: DateTime(2026, 5, 3),
      budgets: const [Budget(category: 'Groceries', monthlyCents: 50000)],
    );
    expect(r.highlights.where((h) => h.contains('down')), isEmpty);
    expect(r.highlights, contains('Your budget holds so far'));
  });

  group('splits', () {
    SplitRecord dinner(String id) => SplitRecord(
      id: id,
      date: DateTime(2026, 5),
      title: 'Dinner',
      totalCents: 2000,
      paidBy: splitMe,
      shares: const [SplitShare(splitMe, 1000), SplitShare('a', 1000)],
    );
    final book = const SplitBook(people: [SplitPerson('a', 'Alex')]).putRecord(dinner('1'));

    test('ticking off a share that was partly paid leaves nothing owed', () {
      final part = book.settleUp('a', cents: 400);
      expect(balanceWith(part, 'a'), 600);
      final done = part.setShareSettled('1', 'a', true);
      expect(balances(done), isEmpty);
      // With another dinner open, the payment still counts for that one.
      expect(balanceWith(part.putRecord(dinner('2')).setShareSettled('1', 'a', true), 'a'), 600);
    });

    test('two changes at the same moment are both kept', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final store = SplitsStore.of(db);
      await Future.wait([
        store.update((b) => b.addPerson('Alex').$1),
        store.update((b) => b.addPerson('Sam').$1),
      ]);
      expect((await store.read()).people.map((p) => p.name), ['Alex', 'Sam']);
      store.dispose();
      await db.close();
    });
  });
}

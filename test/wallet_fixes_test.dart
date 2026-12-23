import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/accounts_page.dart';
import 'package:hub/apps/wallet/analysis_page.dart';
import 'package:hub/apps/wallet/category_change.dart';
import 'package:hub/apps/wallet/insights.dart';
import 'package:hub/apps/wallet/investing_page.dart';
import 'package:hub/apps/wallet/own_transfers_page.dart';
import 'package:hub/apps/wallet/pace.dart';
import 'package:hub/apps/wallet/planner_page.dart';
import 'package:hub/apps/wallet/savings_page.dart';
import 'package:hub/apps/wallet/splits_page.dart';
import 'package:hub/apps/wallet/subscriptions_page.dart';
import 'package:hub/apps/wallet/wallet_logic.dart';
import 'package:hub/apps/wallet/year_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/forecast.dart';
import 'package:hub/core/finance/money_alerts.dart';
import 'package:hub/core/finance/own_transfers.dart';
import 'package:hub/core/finance/planner.dart';
import 'package:hub/core/finance/transfers.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';

/// One test per wallet bug from the audit of December 2026.

var _id = 0;
Entry _e(
  int cents,
  DateTime date, {
  EntryKind kind = EntryKind.expense,
  String category = 'Groceries',
  String note = 'Shop',
  String account = 'Main',
  String? mark,
}) => Entry(
  id: ++_id,
  amountCents: cents,
  kind: kind,
  category: category,
  note: note,
  account: account,
  date: date,
  currency: 'EUR',
  counterparty: '',
  source: 'manual',
  categoryLocked: false,
  transferMark: mark,
);

Subscription _s(String name, int cents, DateTime next, {EntryKind kind = EntryKind.subscription}) => Subscription(
  id: ++_id,
  name: name,
  amountCents: cents,
  kind: kind,
  category: 'Rent',
  account: 'Main',
  periodMonths: 1,
  nextDate: next,
  active: true,
);

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

/// Shows [page], opened from a first page so there is a way back, runs [body] and cleans up.
Future<void> _show(
  WidgetTester t,
  Widget page,
  Future<void> Function(AppDatabase db, AppSettings settings) body, {
  Future<void> Function(AppDatabase db)? seed,
}) async {
  t.view.physicalSize = const Size(420, 1600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final settings = AppSettings(db);
  await t.runAsync(() async {
    await settings.load();
    await seed?.call(db);
  });
  await t.pumpWidget(
    Hub(
      db: db,
      settings: settings,
      child: MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page)),
            child: const Text('open page'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open page'));
  await _settle(t);
  await body(db, settings);
  expect(t.takeException(), isNull);
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 15));
  await t.runAsync(db.close);
}

void main() {
  test('2: units and prices keep every digit in the editor', () {
    expect(exactNumber(0.12345678), '0.12345678');
    expect(exactNumber(0.1 + 0.2), '0.3');
    expect(exactNumber(1500), '1500');
    expect(formatUnits(0.00001234), '0.00001234');
    expect(formatUnits(12.34567), '12.3457');
    expect(formatUnits(100), '100');
  });

  test('4: a paused payment picks up from now, on its own day', () {
    expect(resumeDate(DateTime(2026, 1, 31), 1, DateTime(2026, 4, 10)), DateTime(2026, 4, 30));
    expect(resumeDate(DateTime(2026, 12, 25), 1, DateTime(2026, 12, 23)), DateTime(2026, 12, 25));
    expect(resumeDate(DateTime(2024, 5, 1), 12, DateTime(2026, 5, 1, 18)), DateTime(2026, 5, 1));
  });

  testWidgets('4: turning a paused payment back on books nothing for the months it was off', (t) async {
    final old = addMonths(dateOnly(DateTime.now()), -5);
    await _show(
      t,
      const SubscriptionsPage(),
      (db, _) async {
        final sub = (await t.runAsync(() => db.select(db.subscriptions).getSingle()))!;
        editRecurring(t.element(find.byType(SubscriptionsPage)), sub);
        await _settle(t);
        await t.ensureVisible(find.text('Active'));
        await t.tap(find.text('Active'));
        await t.pump();
        await t.ensureVisible(find.text('Save'));
        await t.tap(find.text('Save'));
        await _settle(t);
        final entries = (await t.runAsync(() => db.select(db.entries).get()))!;
        // At most today's own payment.
        expect(entries.where((e) => e.date.isBefore(dateOnly(DateTime.now()))), isEmpty);
      },
      seed: (db) => db.saveSubscription(
        SubscriptionsCompanion.insert(
          name: 'Gym',
          amountCents: 2500,
          kind: EntryKind.subscription,
          category: 'Gym',
          nextDate: old,
          active: const Value(false),
        ),
      ),
    );
  });

  test('5: renaming an account takes its balance history along', () async {
    final db = AppDatabase(NativeDatabase.memory());
    Future<void> snap(String a, String day, int cents) =>
        db.into(db.balanceSnapshots).insert(BalanceSnapshotsCompanion.insert(account: a, day: day, cents: cents));
    await snap('Main', '2026-12-01', 100);
    await snap('Main', '2026-12-02', 200);
    await snap('Daily', '2026-12-02', 999);
    await renameAccountEverywhere(db, 'Main', 'Daily');
    final rows = await db.select(db.balanceSnapshots).get();
    expect(
      {for (final r in rows) '${r.account} ${r.day}': r.cents},
      {'Daily 2026-12-01': 100, 'Daily 2026-12-02': 999, 'Main 2026-12-02': 200},
    );
    await db.close();
  });

  test('6: the day strip leaves out money moved between own accounts', () {
    final now = DateTime(2026, 12, 10);
    final m = MonthDays.of(
      [_e(1000, DateTime(2026, 12, 3)), _e(50000, DateTime(2026, 12, 3), mark: TransferMark.own)],
      DateTime(2026, 12),
      now,
    );
    expect(m.everyday[2], 1000);
  });

  group('9: the forecast', () {
    final now = DateTime(2026, 12, 11);
    test('averages full months, not the running one', () {
      final f = buildCashFlowForecast(
        [_e(30000, DateTime(2026, 10, 5)), _e(30000, DateTime(2026, 11, 5)), _e(3000, DateTime(2026, 12, 2))],
        const [],
        now: now,
      );
      expect(f.first.discretionarySpendCents, 30000);
    });

    test('starts from what is left at the end of this month', () {
      final f = buildCashFlowForecast(
        [_e(31000, DateTime(2026, 11, 5))],
        [
          _s('Rent', 80000, DateTime(2026, 12, 28)),
          _s('Salary', 200000, DateTime(2026, 12, 24), kind: EntryKind.income),
        ],
        currentBalanceCents: 50000,
        now: now,
      );
      // 500 + 2000 - 800, less 20 of 31 days of the usual 310.
      const endOfMonth = 50000 + 200000 - 80000 - 20000;
      expect(f.first.projectedEndingBalanceCents, endOfMonth + 200000 - 80000 - 31000);
    });

    test('counts a subscription nobody keeps, but not a kept one twice', () {
      final entries = [
        _e(1500, DateTime(2026, 11, 5), kind: EntryKind.subscription, note: 'Video service'),
        _e(80000, DateTime(2026, 11, 1), note: 'RENT November'),
      ];
      final f = buildCashFlowForecast(entries, [_s('Rent', 80000, DateTime(2027, 1, 1))], now: now);
      expect(f.first.discretionarySpendCents, 1500);
      expect(f.first.recurringBillsCents, 80000);
    });
  });

  testWidgets('10: the forecast on Analysis is about now, whichever month is on screen', (t) async {
    final now = DateTime.now();
    await _show(
      t,
      const AnalysisPage(),
      (db, _) async {
        String ending() =>
            [for (final w in t.widgetList<Text>(find.textContaining('€'))) w.data ?? '']
                .where((s) => s.contains('123'))
                .join('|');
        final before = ending();
        expect(before, isNotEmpty);
        await t.tap(find.byTooltip('Previous month'));
        await _settle(t);
        await t.tap(find.byTooltip('Previous month'));
        await _settle(t);
        expect(ending(), before);
      },
      seed: (db) async {
        await db.saveAccount(
          AccountsCompanion.insert(
            name: 'Main',
            balanceCents: const Value(12345600),
            balanceAt: Value(addDays(dateOnly(now), -1)),
            color: 0xFF000000,
          ),
        );
      },
    );
  });

  group('13: planned entries are not spent yet', () {
    final now = DateTime.now();
    final later = addDays(dateOnly(now), 1);
    testWidgets('in the year overview', (t) async {
      await _show(
        t,
        const YearPage(),
        (_, _) async => expect(find.textContaining('999'), findsNothing),
        seed: (db) => db.addEntry(
          EntriesCompanion.insert(amountCents: 99900, kind: EntryKind.expense, category: 'Rent', date: later),
        ),
      );
    });

    testWidgets('in your patterns', (t) async {
      final db = AppDatabase(NativeDatabase.memory());
      final settings = AppSettings(db);
      await t.pumpWidget(
        Hub(
          db: db,
          settings: settings,
          child: MaterialApp(
            home: Scaffold(
              body: PatternsCard(
                entries: [
                  for (var i = 0; i < 5; i++) _e(100, dateOnly(now), note: 'Bakery'),
                  _e(99900, later, note: 'Holiday'),
                ],
                currency: 'EUR',
              ),
            ),
          ),
        ),
      );
      expect(find.text('Bakery'), findsOneWidget);
      expect(find.text('Holiday'), findsNothing);
      await t.pumpWidget(const SizedBox());
      await t.runAsync(db.close);
    });
  });

  test('14: years of transactions are checked for duplicates quickly, with the same answer', () {
    final list = [
      for (var i = 0; i < 12000; i++) _e(100 + i % 4000, DateTime(2026, 1, 1 + i ~/ 40), note: 'Shop ${i % 97}'),
      _e(777777, DateTime(2026, 5, 1), note: 'Twice'),
      _e(777777, DateTime(2026, 5, 2), note: 'TWICE'),
      _e(777777, DateTime(2026, 5, 9), note: 'Twice'),
    ];
    final watch = Stopwatch()..start();
    final r = dedupEntries(list);
    expect(watch.elapsedMilliseconds, lessThan(1000));
    expect(r.duplicates.where((e) => e.amountCents == 777777), hasLength(1));
    expect(r.unique.length + r.duplicates.length, list.length);
  });

  testWidgets('15: on payday the plan says so, not the first of next month', (t) async {
    final today = dateOnly(DateTime.now());
    final subs = [_s('Salary', 200000, today, kind: EntryKind.income)];
    final plan = buildPaydayPlan(accounts: const [], entries: const [], subs: subs, now: today);
    expect(plan.paydayToday, isTrue);
    await _show(
      t,
      const PlannerPage(),
      (_, _) async => expect(find.textContaining('Payday is today, Salary'), findsOneWidget),
      seed: (db) => db.saveSubscription(
        SubscriptionsCompanion.insert(
          name: 'Salary',
          amountCents: 200000,
          kind: EntryKind.income,
          category: 'Salary',
          nextDate: today,
        ),
      ),
    );
  });

  test('16: moving money to savings does not set off a budget alert', () {
    final now = DateTime(2026, 12, 10);
    List<MoneyAlert> run(String? mark) => evaluateMoneyAlerts(
      settings: const MoneyAlertSettings(),
      accounts: const [],
      entries: [_e(50000, DateTime(2026, 12, 3), mark: mark)],
      subs: const [],
      budgets: const {'Groceries': 10000},
      now: now,
    );
    bool budget(List<MoneyAlert> l) => l.any((a) => a.kind == MoneyAlertKind.budget);
    expect(budget(run(null)), isTrue);
    expect(budget(run(TransferMark.own)), isFalse);
  });

  testWidgets('17: cancelling "Add person" does not crash while the dialog fades out', (t) async {
    await _show(t, const SplitsPage(), (_, _) async {
      await t.tap(find.textContaining('Add').first);
      await t.pump(const Duration(milliseconds: 300));
      if (find.text('Add person').evaluate().isNotEmpty && find.text('Cancel').evaluate().isEmpty) {
        await t.tap(find.text('Add person').last);
        await t.pump(const Duration(milliseconds: 300));
      }
      await t.enterText(find.byType(TextField).last, 'Alex');
      await t.tap(find.text('Cancel'));
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 30));
        // The keyboard sliding away rebuilds the dialog as it leaves.
        t.view.viewInsets = FakeViewPadding(bottom: 200.0 - i * 20);
      }
      expect(t.takeException(), isNull);
    });
  });

  testWidgets('18: going back keeps the name that was typed', (t) async {
    await _show(t, const OwnTransfersPage(), (_, settings) async {
      await t.enterText(find.byType(TextField), 'Alex Demo');
      Navigator.of(t.element(find.byType(OwnTransfersPage))).pop();
      await _settle(t);
      expect(settings.raw(ownNamesKey), 'Alex Demo');
    });
  });

  group('19', () {
    testWidgets('a goal gives back no more than it holds', (t) async {
      await _show(
        t,
        const Scaffold(body: SavingsTab()),
        (db, _) async {
          await t.tap(find.text('Take out'));
          await _settle(t);
          await t.enterText(find.byType(TextField).first, '50');
          await t.tap(find.widgetWithText(FilledButton, 'Take out'));
          await t.pump();
          expect(find.textContaining('Only'), findsOneWidget);
          await t.enterText(find.byType(TextField).first, '20');
          await t.tap(find.widgetWithText(FilledButton, 'Take out'));
          await _settle(t);
          final moves = (await t.runAsync(() => db.select(db.savingsMoves).get()))!;
          expect(moves.fold<int>(0, (s, m) => s + m.amountCents), 1000);
        },
        seed: (db) async {
          await db.saveGoal(SavingsGoalsCompanion.insert(name: 'Bike', targetCents: 50000));
          await db.addMove(1, 3000);
        },
      );
    });

    testWidgets('deleting a recurring payment asks first', (t) async {
      await _show(
        t,
        const SubscriptionsPage(),
        (db, _) async {
          final sub = (await t.runAsync(() => db.select(db.subscriptions).getSingle()))!;
          editRecurring(t.element(find.byType(SubscriptionsPage)), sub);
          await _settle(t);
          await t.ensureVisible(find.text('Delete'));
          await t.tap(find.text('Delete'));
          await _settle(t);
          expect(find.textContaining('Delete Gym?'), findsOneWidget);
          await t.tap(find.text('Cancel').last);
          await _settle(t);
          expect((await t.runAsync(() => db.select(db.subscriptions).get()))!, hasLength(1));
        },
        seed: (db) => db.saveSubscription(
          SubscriptionsCompanion.insert(
            name: 'Gym',
            amountCents: 2500,
            kind: EntryKind.subscription,
            category: 'Gym',
            nextDate: addDays(dateOnly(DateTime.now()), 3),
          ),
        ),
      );
    });

    test('a category set for every match can be undone, rule and all', () async {
      final db = AppDatabase(NativeDatabase.memory());
      for (final note in ['Corner shop', 'Corner shop', 'Bakery']) {
        await db.addEntry(
          EntriesCompanion.insert(
            amountCents: 100,
            kind: EntryKind.expense,
            category: 'Other',
            note: Value(note),
            date: DateTime(2026, 12),
          ),
        );
      }
      final before = await db.select(db.entries).get();
      final change = await changeCategory(
        db,
        before.first,
        category: 'Groceries',
        kind: EntryKind.expense,
        learnAs: 'Corner shop',
      );
      expect(change.others, 1);
      expect((await db.select(db.entries).get()).map((e) => e.category), ['Groceries', 'Groceries', 'Other']);
      expect(await db.select(db.categoryRules).get(), hasLength(1));
      await change.undo(db);
      expect(await db.select(db.entries).get(), before);
      expect(await db.select(db.categoryRules).get(), isEmpty);
      await db.close();
    });
  });
}

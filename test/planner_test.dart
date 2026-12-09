import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/planner_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/money_alerts.dart';
import 'package:hub/core/finance/planner.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

import 'finance_demo.dart';

var _id = 0;

Entry _e(
  EntryKind kind,
  int cents,
  DateTime date, {
  String who = '',
  String category = 'Other',
  String account = 'Main',
  int? subscriptionId,
}) => Entry(
  id: ++_id,
  amountCents: cents,
  kind: kind,
  category: category,
  note: '',
  account: account,
  date: date,
  subscriptionId: subscriptionId,
  currency: 'EUR',
  counterparty: who,
  source: 'manual',
  categoryLocked: false,
);

Subscription _s(
  int id,
  String name,
  int cents,
  DateTime next, {
  EntryKind kind = EntryKind.subscription,
  int period = 1,
  bool active = true,
}) => Subscription(
  id: id,
  name: name,
  amountCents: cents,
  kind: kind,
  category: 'Other subscription',
  account: 'Main',
  periodMonths: period,
  nextDate: next,
  active: active,
);

Account _a(int id, String name, int cents, DateTime? at, {String kind = 'current'}) => Account(
  id: id,
  name: name,
  color: 0xFF000000,
  balanceCents: cents,
  balanceAt: at,
  number: '',
  position: id,
  provider: '',
  currency: 'EUR',
  kind: kind,
);

final now = DateTime(2026, 3, 10, 12);

List<Entry> _history() => [
  for (final m in [12, 13, 14])
    _e(EntryKind.income, 250000, DateTime(2025, m, 25, 9), who: 'ACME BV', category: 'Salary'),
  _e(EntryKind.expense, 3000, DateTime(2026, 1, 12), who: 'Gym Co'),
  _e(EntryKind.expense, 3000, DateTime(2026, 2, 12), who: 'Gym Co'),
  _e(EntryKind.expense, 5000, DateTime(2026, 3, 5, 10), who: 'Market', category: 'Groceries'),
];

List<Subscription> _subs() => [
  _s(1, 'Rent', 90000, DateTime(2026, 3, 15)),
  _s(2, 'Video service', 999, DateTime(2026, 3, 28)),
  _s(3, 'Old thing', 5000, DateTime(2026, 3, 12), active: false),
];

List<Account> _accounts() => [
  _a(1, 'Main', 150000, DateTime(2026, 3, 1)),
  _a(2, 'Broker', 1000000, DateTime(2026, 3, 1), kind: 'broker'),
];

Future<void> _loadFonts() async {
  final inter = FontLoader('Inter');
  for (final w in ['Light', 'Regular', 'Medium', 'SemiBold', 'Bold']) {
    inter.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter-$w.otf').readAsBytesSync())));
  }
  await inter.load();
}

void main() {
  group('payday', () {
    test('found from monthly income in the history', () {
      final p = detectPayday(entries: _history(), subs: _subs(), now: now)!;
      expect(p.next, DateTime(2026, 3, 25));
      expect(p.amountCents, 250000);
      expect(p.dayOfMonth, 25);
      expect(p.sub, isNull);
    });

    test('a larger kept income item wins', () {
      final subs = [..._subs(), _s(9, 'Salary', 300000, DateTime(2026, 3, 20), kind: EntryKind.income)];
      final p = detectPayday(entries: _history(), subs: subs, now: now)!;
      expect(p.next, DateTime(2026, 3, 20));
      expect(p.sub?.id, 9);
    });

    test('falls back to the last salary entry, and is null without income', () {
      final one = [_e(EntryKind.income, 200000, DateTime(2026, 2, 27), category: 'Salary')];
      expect(detectPayday(entries: one, subs: const [], now: now)!.next, DateTime(2026, 3, 27));
      expect(detectPayday(entries: const [], subs: const [], now: now), isNull);
    });
  });

  test('upcoming: kept items plus detected ones, inactive and kept duplicates left out', () {
    final list = upcomingPayments(entries: _history(), subs: _subs(), now: now);
    expect(list.map((u) => (u.name, u.date)).toList(), [
      ('Gym Co', DateTime(2026, 3, 12)),
      ('Rent', DateTime(2026, 3, 15)),
      ('ACME BV', DateTime(2026, 3, 25)),
      ('Video service', DateTime(2026, 3, 28)),
    ]);
    expect(list.first.detected, isTrue);
    expect(list[1].sub?.id, 1);

    // Once the gym is kept as an item, it is not listed twice.
    final kept = [..._subs(), _s(4, 'Gym Co', 3000, DateTime(2026, 3, 12))];
    final again = upcomingPayments(entries: _history(), subs: kept, now: now);
    expect(again.where((u) => u.name == 'Gym Co'), hasLength(1));
    expect(again.firstWhere((u) => u.name == 'Gym Co').sub?.id, 4);
  });

  test('safe to spend until payday', () {
    final plan = buildPaydayPlan(
      accounts: _accounts(),
      entries: _history(),
      subs: _subs(),
      now: now,
      keepAsideCents: 10000,
    );
    // 150000 set on 1 March, less groceries on the 5th; the broker is not spendable.
    expect(plan.balanceCents, 145000);
    expect(plan.until, DateTime(2026, 3, 25));
    // Rent and the gym before payday; streaming comes after.
    expect(plan.billsBeforeCents, 93000);
    expect(plan.safeCents, 145000 - 93000 - 10000);
    expect(plan.daysLeft, 15);
    expect(plan.perDayCents, 42000 ~/ 15);
    expect(plan.curve, hasLength(15));
    expect(plan.projectedOnPaydayCents, 145000 - 93000 - 15 * plan.usualDailyCents);
    expect(plan.usualDailyCents, greaterThan(0));
  });

  test('no payday: plan runs to the end of the month, per day never negative', () {
    final plan = buildPaydayPlan(
      accounts: [_a(1, 'Main', 1000, DateTime(2026, 3, 1))],
      entries: const [],
      subs: _subs(),
      now: now,
    );
    expect(plan.payday, isNull);
    expect(plan.until, DateTime(2026, 4));
    expect(plan.safeCents, 1000 - 90000 - 999);
    expect(plan.perDayCents, 0);
  });

  group('alerts', () {
    List<MoneyAlert> run(MoneyAlertSettings s, {Map<String, int> budgets = const {}, List<Entry>? extra}) =>
        evaluateMoneyAlerts(
          settings: s,
          accounts: _accounts(),
          entries: [..._history(), ...?extra],
          subs: [..._subs(), _s(5, 'Phone', 2000, DateTime(2026, 3, 11))],
          budgets: budgets,
          now: now,
        );

    test('thresholds', () {
      final big = [_e(EntryKind.expense, 30000, DateTime(2026, 3, 9), who: 'Shop')];
      expect(run(const MoneyAlertSettings(), extra: big).where((a) => a.kind == MoneyAlertKind.large), hasLength(1));
      expect(
        run(const MoneyAlertSettings(largeCents: 50000), extra: big).where((a) => a.kind == MoneyAlertKind.large),
        isEmpty,
      );
      expect(run(const MoneyAlertSettings()).where((a) => a.kind == MoneyAlertKind.low), isEmpty);
      final low = run(const MoneyAlertSettings(lowCents: 200000)).where((a) => a.kind == MoneyAlertKind.low).toList();
      expect(low.map((a) => a.id), ['low:1']);
    });

    test('bill due tomorrow, budgets and a price change', () {
      final change = [_e(EntryKind.subscription, 1199, DateTime(2026, 3, 3), who: 'Video Service')];
      final all = run(const MoneyAlertSettings(), budgets: {'Groceries': 6000}, extra: change);
      expect(all.where((a) => a.kind == MoneyAlertKind.bill).map((a) => a.text), ['Phone, €20.00 from Main']);
      expect(all.where((a) => a.kind == MoneyAlertKind.budget).single.id, 'budget80:Groceries:2026-03');
      expect(all.where((a) => a.kind == MoneyAlertKind.change).single.id, startsWith('change:2:'));
      final over = run(const MoneyAlertSettings(), budgets: {'Groceries': 5000});
      expect(over.where((a) => a.kind == MoneyAlertKind.budget).single.id, 'budget100:Groceries:2026-03');
      final off = run(
        const MoneyAlertSettings(bills: false, budgets: false, changes: false),
        budgets: {'Groceries': 5000},
        extra: change,
      );
      expect(off.where((a) => a.kind != MoneyAlertKind.large && a.kind != MoneyAlertKind.low), isEmpty);
    });

    test('never twice, low balance told again after it recovers', () {
      final low = MoneyAlert(id: 'low:1', time: now, kind: MoneyAlertKind.low, title: 't', text: 'x');
      final bill = MoneyAlert(id: 'bill:sub5:2026-03-11', time: now, kind: MoneyAlertKind.bill, title: 't', text: 'y');
      final first = applyAlerts(const [], const [], [low, bill, bill]);
      expect(first.fresh, hasLength(2));
      expect(first.log, hasLength(2));
      final second = applyAlerts(first.log, first.seen, [low, bill]);
      expect(second.fresh, isEmpty);
      expect(second.log, hasLength(2));
      // Back above the line: forgotten, so the next dip is new.
      final recovered = applyAlerts(second.log, second.seen, [bill]);
      expect(recovered.seen, isNot(contains('low:1')));
      expect(applyAlerts(recovered.log, recovered.seen, [low]).fresh.single.id, 'low:1');
    });

    test('log keeps the last 100, newest first', () {
      var u = applyAlerts(const [], const [], const []);
      for (var i = 0; i < 120; i++) {
        u = applyAlerts(u.log, u.seen, [
          MoneyAlert(id: 'large:$i', time: now, kind: MoneyAlertKind.large, title: 't', text: '$i'),
        ]);
      }
      expect(u.log, hasLength(moneyAlertsLogMax));
      expect(u.log.first.id, 'large:119');
    });

    test('settings and log survive a round trip', () {
      const s = MoneyAlertSettings(low: false, largeCents: 40000);
      final back = MoneyAlertSettings.parse(s.encode());
      expect(back.low, isFalse);
      expect(back.largeCents, 40000);
      expect(back.lowCents, 10000);
      expect(MoneyAlertSettings.parse('not json').large, isTrue);
      final log = [MoneyAlert(id: 'a', time: now, kind: MoneyAlertKind.budget, title: 'T', text: 'x', read: true)];
      final again = parseAlertLog(encodeAlertLog(log)).single;
      expect((again.id, again.kind, again.read, again.time), ('a', MoneyAlertKind.budget, true, now));
    });

    test('check stores alerts once and marks them read', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.delete(db.accounts).go();
      final id = await db.saveAccount(
        AccountsCompanion.insert(name: 'Main', color: 1, balanceCents: const Value(5000), balanceAt: Value(now)),
      );
      final fresh = await checkMoneyAlerts(db, now: now.add(const Duration(minutes: 1)), notify: false);
      expect(fresh.map((a) => a.id), ['low:$id']);
      expect(await checkMoneyAlerts(db, now: now.add(const Duration(minutes: 2)), notify: false), isEmpty);
      await markAlertsRead(db);
      final log = parseAlertLog((await db.readSettings())[moneyAlertsLogKey]);
      expect(log.single.read, isTrue);
    });
  });

  group('planner page', () {
    setUpAll(_loadFonts);
    for (final size in const [Size(360, 740), Size(320, 568)]) {
      for (final b in Brightness.values) {
        testWidgets('smoke ${size.width.toInt()}x${size.height.toInt()} ${b.name}', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          final settings = AppSettings(db);
          final t = DateTime.now();
          await tester.runAsync(() async {
            await settings.load();
            await seedFinanceDemo(db, now: t);
            final acc = await db.saveAccount(AccountsCompanion.insert(name: 'Demo Bank', color: 0xFF3A78C9));
            await db.setAccountBalance(acc, 8000, at: t.subtract(const Duration(days: 2)));
            for (final back in [1, 2, 3]) {
              await db.addEntry(
                EntriesCompanion.insert(
                  amountCents: 210000,
                  kind: EntryKind.income,
                  category: 'Salary',
                  counterparty: const Value('Employer with a rather long name BV'),
                  account: const Value('Demo Bank'),
                  date: DateTime(t.year, t.month - back, 24, 9),
                ),
              );
            }
            await db.addEntry(
              EntriesCompanion.insert(
                amountCents: 31000,
                kind: EntryKind.expense,
                category: 'Shopping',
                note: const Value('A big purchase at a shop with a long name'),
                account: const Value('Demo Bank'),
                date: t.subtract(const Duration(minutes: 1)),
              ),
            );
            await db.saveSubscription(
              SubscriptionsCompanion.insert(
                name: 'Rent for the flat on the long street',
                amountCents: 95000,
                kind: EntryKind.subscription,
                category: 'Rent',
                account: const Value('Demo Bank'),
                nextDate: DateTime(t.year, t.month, t.day + 1),
              ),
            );
            await db.setBudget('Shopping', 20000);
            await db.writeSetting(moneyAlertsSeenKey, '[]');
            await checkMoneyAlerts(db, notify: false);
          });
          await tester.pumpWidget(
            Hub(
              db: db,
              settings: settings,
              child: MaterialApp(theme: buildTheme(b), home: const PlannerPage()),
            ),
          );
          Future<void> settle() async {
            for (var i = 0; i < 4; i++) {
              await tester.pump(const Duration(milliseconds: 150));
              await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
            }
            await tester.pump(const Duration(milliseconds: 400));
          }

          await settle();
          expect(find.text('Safe to spend'), findsOneWidget);
          expect(find.textContaining('Payday'), findsOneWidget);
          final list = find.byType(Scrollable).first;
          await tester.drag(list, const Offset(0, -3000));
          await settle();
          expect(find.textContaining('Alerts'), findsWidgets);
          expect(find.text('Over budget'), findsOneWidget);

          // Read one, then the settings sheet.
          await tester.tap(find.text('Over budget'));
          await settle();
          await tester.tap(find.byTooltip('Alert settings'));
          await settle();
          expect(find.text('Large payments'), findsOneWidget);
          await tester.drag(find.byType(SingleChildScrollView).last, const Offset(0, -600));
          await settle();
          await tester.tap(find.widgetWithText(FilledButton, 'Save'));
          await settle();
          expect(MoneyAlertSettings.parse(settings.raw(moneyAlertsKey)).largeCents, 25000);

          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 15));
          await tester.runAsync(db.close);
        });
      }
    }
  });
}

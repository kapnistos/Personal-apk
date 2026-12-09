import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/subscriptions_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/money_alerts.dart';
import 'package:hub/core/finance/subscription_insights.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

import 'finance_demo.dart';

var _id = 0;

Entry _e(int cents, DateTime date, {String who = '', EntryKind kind = EntryKind.expense, int? subscriptionId}) => Entry(
  id: ++_id,
  amountCents: cents,
  kind: kind,
  category: 'Streaming',
  note: '',
  account: 'Main',
  date: date,
  subscriptionId: subscriptionId,
  currency: 'EUR',
  counterparty: who,
  source: 'bank',
  categoryLocked: false,
);

Subscription _s(
  int id,
  String name,
  int cents,
  DateTime next, {
  EntryKind kind = EntryKind.subscription,
  String category = 'Streaming',
  int period = 1,
  bool active = true,
}) => Subscription(
  id: id,
  name: name,
  amountCents: cents,
  kind: kind,
  category: category,
  account: 'Main',
  periodMonths: period,
  nextDate: next,
  active: active,
);

Future<void> _loadFonts() async {
  final inter = FontLoader('Inter');
  for (final w in ['Light', 'Regular', 'Medium', 'SemiBold', 'Bold']) {
    inter.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter-$w.otf').readAsBytesSync())));
  }
  await inter.load();
}

void main() {
  final now = DateTime(2026, 6, 15, 12);
  final today = dateOnly(now);

  group('costs', () {
    test('monthly and yearly per item, by category, skipping paused, income and trials', () {
      final subs = [
        _s(1, 'Video', 1200, today),
        _s(2, 'Cloud', 12000, today, category: 'Software', period: 12),
        _s(3, 'Insurance', 9000, today, category: 'Insurance', period: 3),
        _s(4, 'Old', 5000, today, active: false),
        _s(5, 'Salary', 200000, today, kind: EntryKind.income, category: 'Salary'),
        _s(6, 'Trial', 999, today),
      ];
      expect(monthlyEquivalent(subs[1]), 1000);
      expect(yearlyEquivalent(subs[2]), 36000);
      final c = recurringCosts(subs, onTrial: {6});
      expect(c.monthlyCents, 1200 + 1000 + 3000);
      expect(c.yearlyCents, 14400 + 12000 + 36000);
      expect(c.count, 3);
      expect(c.incomeMonthlyCents, 200000);
      expect(c.byCategory.map((x) => x.category), ['Insurance', 'Streaming', 'Software']);
    });
  });

  group('trials', () {
    test('round trip, looked up by synced id first, moved off the local id', () {
      final end = DateTime(2026, 7, 1);
      var t = withTrial({}, 4, null, end);
      expect(t, {'4': end});
      expect(parseTrials(encodeTrials(t)), t);
      expect(trialEndFor(4, 'g-4', t), end);
      t = withTrial(t, 4, 'g-4', DateTime(2026, 7, 9));
      expect(t.keys, ['g-4']);
      expect(trialEndsById([_s(4, 'A', 1, today)], {4: 'g-4'}, t), {4: DateTime(2026, 7, 9)});
      expect(withTrial(t, 4, 'g-4', null), isEmpty);
      expect(parseTrials('not json'), isEmpty);
      expect(parseTrials('{"1":"nope","2":"2026-08-01"}').keys, ['2']);
    });
  });

  group('price history', () {
    test('bank payments win over booked ones and rises are found', () {
      final s = _s(1, 'Video service', 1199, today);
      final entries = [
        _e(999, DateTime(2026, 2, 3), who: 'VIDEO SERVICE BV'),
        _e(999, DateTime(2026, 3, 3), who: 'Video Service BV'),
        _e(1099, DateTime(2026, 4, 3), who: 'Video Service BV'),
        _e(1199, DateTime(2026, 5, 3), who: 'Video Service BV'),
        _e(1099, DateTime(2026, 5, 3), subscriptionId: 1),
        _e(1500, DateTime(2026, 5, 4), who: 'Something else'),
      ];
      final h = priceHistory(s, entries);
      expect(h.map((p) => p.cents), [999, 999, 1099, 1199]);
      final rises = priceRises(h);
      expect(rises, hasLength(2));
      expect(rises.last.oldCents, 1099);
      expect(rises.last.newCents, 1199);
      expect(rises.first.percent, closeTo(10.01, 0.01));
      // Booked payments only, when there are no bank ones.
      expect(priceHistory(s, [_e(1099, DateTime(2026, 5, 3), subscriptionId: 1)]).single.cents, 1099);
      // Tiny jitter is not a rise.
      expect(priceRises([PricePoint(today, 1000), PricePoint(today, 1005)]), isEmpty);
    });
  });

  group('insights', () {
    test('renewals, rises, quiet items and found payments', () {
      final subs = [
        _s(1, 'Video service', 1199, DateTime(2026, 6, 20)),
        _s(2, 'Gym club', 3500, DateTime(2026, 6, 1), category: 'Gym'),
        _s(3, 'Cloud storage', 9900, DateTime(2026, 7, 5), category: 'Software', period: 12),
        _s(4, 'Music', 1099, DateTime(2026, 6, 20)),
        _s(5, 'Hand kept', 2000, DateTime(2026, 6, 25)),
        _s(6, 'Far away', 2000, DateTime(2026, 9, 1), period: 6),
      ];
      final entries = [
        for (final (m, c) in [(2, 999), (3, 999), (4, 1199), (5, 1199)])
          _e(c, DateTime(2026, m, 3), who: 'Video Service'),
        // Last gym payment in early March: well over 1.5 months ago.
        _e(3500, DateTime(2026, 2, 1), who: 'Gym Club Amsterdam'),
        _e(3500, DateTime(2026, 3, 1), who: 'Gym Club Amsterdam'),
        // Only booked by Ember: never counts as quiet.
        _e(2000, DateTime(2026, 2, 25), subscriptionId: 5),
        // Not kept yet.
        for (final m in [3, 4, 5, 6]) _e(2500, DateTime(2026, m, 10), who: 'Phone Plan Co'),
        // Not kept, but stopped long ago.
        for (final m in [1, 2, 3]) _e(800, DateTime(2025, m, 10), who: 'Old News'),
        // Weekly: groceries, not a subscription.
        for (var d = 0; d < 6; d++) _e(4000, DateTime(2026, 5, 1 + d * 7), who: 'Market Hall'),
      ];
      final ins = buildSubscriptionInsights(
        subs: subs,
        entries: entries,
        now: now,
        trials: {'g-4': DateTime(2026, 6, 18)},
        gids: {4: 'g-4'},
      );
      expect(ins.renewals.map((r) => r.sub.name), ['Music', 'Video service', 'Hand kept', 'Gym club', 'Cloud storage']);
      expect(ins.renewals.first.trialEnds, isTrue);
      // The gym's stored next date is in the past; it rolls on to 1 July.
      expect(ins.renewals.firstWhere((r) => r.sub.id == 2).date, DateTime(2026, 7, 1));
      expect(ins.raised.single.sub.name, 'Video service');
      expect(ins.raised.single.rise.percent, closeTo(20.02, 0.01));
      expect(ins.quiet.single.sub.name, 'Gym club');
      expect(ins.quiet.single.lastSeen, DateTime(2026, 3, 1));
      expect(ins.found.map((d) => d.merchant), ['Phone Plan Co']);
      expect(ins.trialEnds, {4: DateTime(2026, 6, 18)});
      expect(ins.costs.count, 5);

      final hidden = buildSubscriptionInsights(
        subs: subs,
        entries: entries,
        now: now,
        hidden: {hiddenKeyOf(ins.found.single)},
      );
      expect(hidden.found, isEmpty);
      expect(parseHiddenRecurring(encodeHiddenRecurring({'b', 'a'})), {'a', 'b'});
    });
  });

  group('trial alerts', () {
    List<MoneyAlert> run(DateTime end, {bool bills = true}) => evaluateMoneyAlerts(
      settings: MoneyAlertSettings(bills: bills),
      accounts: const [],
      entries: const [],
      subs: [_s(4, 'Music', 1099, end)],
      budgets: const {},
      now: now,
      upcoming: const [],
      trialEnds: {4: end},
    ).where((a) => a.kind == MoneyAlertKind.trial).toList();

    test('two days before and on the day', () {
      expect(run(DateTime(2026, 6, 17)).single.id, 'trial2:4:2026-06-17');
      expect(run(DateTime(2026, 6, 16)).single.title, 'Free trial ends tomorrow');
      expect(run(DateTime(2026, 6, 15)).single.id, 'trial0:4:2026-06-15');
      expect(run(DateTime(2026, 6, 20)), isEmpty);
      expect(run(DateTime(2026, 6, 10)), isEmpty);
      expect(run(DateTime(2026, 6, 15), bills: false), isEmpty);
    });

    test('checkMoneyAlerts reads trials from settings by synced id', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final id = await db.saveSubscription(
        SubscriptionsCompanion.insert(
          name: 'Music',
          amountCents: 1099,
          kind: EntryKind.subscription,
          category: 'Streaming',
          nextDate: DateTime(2026, 6, 17),
        ),
      );
      final gids = await subscriptionGids(db);
      await db.writeSetting(trialsKey, encodeTrials(withTrial({}, id, gids[id], DateTime(2026, 6, 17))));
      final fresh = await checkMoneyAlerts(db, now: now, notify: false);
      expect(fresh.where((a) => a.kind == MoneyAlertKind.trial).single.id, 'trial2:$id:2026-06-17');
    });
  });

  group('recurring page', () {
    setUpAll(_loadFonts);
    for (final size in const [Size(360, 740), Size(320, 568)]) {
      for (final b in Brightness.values) {
        testWidgets('smoke ${size.width.toInt()}x${size.height.toInt()} ${b.name}', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          final settings = AppSettings(db);
          final t = dateOnly(DateTime.now());
          late int gym;
          await tester.runAsync(() async {
            await settings.load();
            await seedFinanceDemo(db, now: t);
            Future<int> sub(String name, int cents, DateTime next, String cat, {int period = 1}) => db.saveSubscription(
              SubscriptionsCompanion.insert(
                name: name,
                amountCents: cents,
                kind: EntryKind.subscription,
                category: cat,
                account: const Value('Demo Bank'),
                periodMonths: Value(period),
                nextDate: next,
              ),
            );
            Future<void> paid(int cents, DateTime d, String who) => db.addEntry(
              EntriesCompanion.insert(
                amountCents: cents,
                kind: EntryKind.expense,
                category: 'Streaming',
                counterparty: Value(who),
                account: const Value('Demo Bank'),
                date: d,
                source: const Value('bank'),
              ),
            );
            await sub('Video service with a long name', 1199, addDays(t, 6), 'Streaming');
            gym = await sub('Gym club', 3500, addDays(t, 10), 'Gym');
            await sub('Cloud storage', 9900, addDays(t, 12), 'Software', period: 12);
            final music = await sub('Music trial', 1099, addDays(t, 2), 'Streaming');
            await sub('Home insurance', 4200, addDays(t, 20), 'Insurance', period: 3);
            await sub('Rent', 95000, addDays(t, 15), 'Rent');
            await db.saveSubscription(
              SubscriptionsCompanion.insert(
                name: 'Salary',
                amountCents: 210000,
                kind: EntryKind.income,
                category: 'Salary',
                nextDate: addDays(t, 8),
              ),
            );
            for (final (k, c) in [(4, 999), (3, 999), (2, 1199), (1, 1199)]) {
              await paid(c, addDays(t, -30 * k), 'Video Service With A Long Name');
            }
            await paid(3500, addDays(t, -120), 'Gym Club');
            await paid(3500, addDays(t, -90), 'Gym Club');
            for (final k in [3, 2, 1]) {
              await paid(2500, addDays(t, -30 * k + 2), 'Phone Plan Co');
            }
            final gids = await subscriptionGids(db);
            await settings.setRaw(trialsKey, encodeTrials(withTrial({}, music, gids[music], addDays(t, 2))));
          });
          await tester.pumpWidget(
            Hub(
              db: db,
              settings: settings,
              child: MaterialApp(theme: buildTheme(b), home: const SubscriptionsPage()),
            ),
          );
          Future<void> settle() async {
            for (var i = 0; i < 4; i++) {
              await tester.pump(const Duration(milliseconds: 150));
              await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
            }
            await tester.pump(const Duration(milliseconds: 400));
          }

          final list = find.byType(Scrollable).first;
          Future<void> show(Finder f) async {
            await tester.scrollUntilVisible(f, 150, scrollable: list, maxScrolls: 80);
            await settle();
          }

          await settle();
          expect(find.text('Fixed costs per month'), findsOneWidget);
          expect(find.text('Per year'), findsOneWidget);
          await show(find.text('By category'));
          await show(find.text('Renewing soon'));
          expect(find.textContaining('Free trial ends'), findsOneWidget);
          await show(find.text('Price went up'));
          expect(find.text('+20%'), findsOneWidget);
          await show(find.text('Not seen lately'));
          await show(find.text('Mark as stopped'));
          await tester.tap(find.text('Mark as stopped'));
          await settle();
          final stopped = await tester.runAsync(() => db.select(db.subscriptions).get());
          expect(stopped!.firstWhere((s) => s.id == gym).active, isFalse);
          await show(find.text('Found in your payments'));
          expect(find.text('Phone Plan Co'), findsOneWidget);
          await show(find.text('Not recurring'));
          await tester.tap(find.text('Not recurring'));
          await settle();
          expect(parseHiddenRecurring(settings.raw(hiddenRecurringKey)), {'phone plan co'});
          await show(find.text('All items'));
          await show(find.text('Trial'));

          // The editor shows the trial end.
          await tester.tap(find.widgetWithText(ListTile, 'Music trial'));
          await settle();
          expect(find.byTooltip('No free trial'), findsOneWidget);
          await tester.ensureVisible(find.byTooltip('No free trial'));
          await settle();
          await tester.tap(find.byTooltip('No free trial'));
          await settle();
          await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
          await settle();
          await tester.tap(find.widgetWithText(FilledButton, 'Save'));
          await settle();
          expect(parseTrials(settings.raw(trialsKey)), isEmpty);
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 15));
          await tester.runAsync(db.close);
        });
      }
    }
  });
}

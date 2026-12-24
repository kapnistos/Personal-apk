import 'dart:io';
import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/broker_section.dart';
import 'package:hub/apps/wallet/performance_section.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/apps/wallet/holding_page.dart';
import 'package:hub/core/finance/forecast.dart' show computeTimeWeightedReturn;
import 'package:hub/core/finance/fx.dart' show dayKey;
import 'package:hub/core/finance/returns.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

import 'finance_demo.dart';

var _n = 0;

InvestActivityData act(
  String kind,
  int cents,
  DateTime date, {
  String ticker = '',
  String name = '',
  double quantity = 0,
  double price = 0,
  int? realised,
  int fee = 0,
}) => InvestActivityData(
  id: ++_n,
  provider: 'trading212',
  externalId: 'test-$_n',
  kind: kind,
  date: date,
  ticker: ticker,
  name: name,
  quantity: quantity,
  price: price,
  amountCents: cents,
  currency: 'EUR',
  realisedCents: realised,
  feeCents: fee,
);

PortfolioSnapshot snap(String day, int cash, int invested) => PortfolioSnapshot(
  id: ++_n,
  provider: 'trading212',
  day: day,
  currency: 'EUR',
  cashCents: cash,
  investedValueCents: invested,
  costCents: invested,
  unrealisedCents: 0,
  realisedCents: 0,
);

BrokerPosition pos(String ticker, String name, String currency, int value, {double quantity = 1, int? cost}) =>
    BrokerPosition(
      id: ++_n,
      provider: 'trading212',
      ticker: ticker,
      isin: '',
      name: name,
      currency: currency,
      quantity: quantity,
      averagePrice: 1,
      currentPrice: 1,
      valueCents: value,
      costCents: cost ?? value,
      unrealisedCents: 0,
      fxImpactCents: 0,
      updatedAt: DateTime(2026),
    );

DateTime d(int y, int m, int day) => DateTime(y, m, day);
ValuePoint v(DateTime day, int cents) => ValuePoint(day, cents);

void main() {
  group('time-weighted return', () {
    test('no flows: the sub-period returns chain', () {
      final r = timeWeightedReturn([v(d(2026, 1, 1), 10000), v(d(2026, 1, 2), 11000), v(d(2026, 1, 3), 12100)], []);
      expect(r, closeTo(0.21, 1e-9));
    });

    test('a deposit on a snapshot day is in that day\'s value and does not count as return', () {
      // 100 -> 110 (+10%), then 49 deposited on day 3 and the 110 grows 10% to 121: 170 at close.
      final r = timeWeightedReturn(
        [v(d(2026, 1, 1), 10000), v(d(2026, 1, 2), 11000), v(d(2026, 1, 3), 17000)],
        [CashFlow(d(2026, 1, 3), 4900)],
      );
      expect(r, closeTo(0.21, 1e-9));
    });

    test('a withdrawal is added back', () {
      final r = timeWeightedReturn(
        [v(d(2026, 1, 1), 100000), v(d(2026, 1, 2), 90000), v(d(2026, 1, 3), 99000)],
        [CashFlow(d(2026, 1, 2), -20000)],
      );
      expect(r, closeTo(0.21, 1e-9));
    });

    test('a flow on the opening day belongs to the period before', () {
      final r = subPeriodReturn(v(d(2026, 1, 1), 1000), v(d(2026, 1, 2), 1100), [CashFlow(d(2026, 1, 1), 500)]);
      expect(r, closeTo(0.1, 1e-9));
    });

    test('a gap of days weights a flow by how long it was in (Modified Dietz)', () {
      final a = v(d(2026, 1, 1), 100000), b = v(d(2026, 1, 11), 120000);
      expect(subPeriodReturn(a, b, [CashFlow(d(2026, 1, 6), 10000)]), closeTo(10000 / 105000, 1e-9));
      // On the closing day it had no time to work.
      expect(subPeriodReturn(a, b, [CashFlow(d(2026, 1, 11), 10000)]), closeTo(0.1, 1e-9));
      // Flows outside the gap are ignored.
      expect(subPeriodReturn(a, b, [CashFlow(d(2026, 1, 12), 10000)]), closeTo(0.2, 1e-9));
    });

    test('gaps between snapshots chain like daily ones', () {
      final r = timeWeightedReturn([v(d(2026, 1, 1), 1000), v(d(2026, 1, 8), 1100), v(d(2026, 2, 8), 1210)], []);
      expect(r, closeTo(0.21, 1e-9));
    });

    test('an empty start is skipped, not divided by', () {
      final r = timeWeightedReturn(
        [v(d(2026, 1, 1), 0), v(d(2026, 1, 2), 100000), v(d(2026, 1, 3), 110000)],
        [CashFlow(d(2026, 1, 2), 100000)],
      );
      expect(r, closeTo(0.1, 1e-9));
      expect(timeWeightedReturn([v(d(2026, 1, 1), 0), v(d(2026, 1, 2), 0)], []), isNull);
    });

    test('one point has no return', () {
      expect(timeWeightedReturn([v(d(2026, 1, 1), 1000)], []), isNull);
      expect(timeWeightedReturn([], []), isNull);
    });
  });

  group('money that came in after the day\'s last sync', () {
    test('is not a loss that day', () {
      // Synced in the morning, €1,000 deposited in the afternoon, synced again the next day.
      final r = snapshotTimeWeightedReturn(
        [snap('2026-11-01', 100000, 0), snap('2026-11-02', 100000, 0), snap('2026-11-03', 200000, 0)],
        [act('deposit', 100000, d(2026, 11, 2))],
      );
      expect(r, closeTo(0, 1e-9));
    });

    test('also on the first synced day, and with a withdrawal', () {
      final points = [v(d(2026, 11, 1), 100000), v(d(2026, 11, 2), 151000), v(d(2026, 11, 4), 100000)];
      final flows = settleFlows(points, [CashFlow(d(2026, 11, 1), 50000), CashFlow(d(2026, 11, 2), -50000)]);
      expect(flows.map((f) => f.day), [d(2026, 11, 2), d(2026, 11, 3)]);
    });

    test('money that is in the value stays on its day, and so does today\'s', () {
      final points = [v(d(2026, 11, 1), 100000), v(d(2026, 11, 2), 149000), v(d(2026, 11, 3), 149000)];
      final flows = [CashFlow(d(2026, 11, 2), 50000), CashFlow(d(2026, 11, 3), 50000)];
      expect(settleFlows(points, flows), flows);
    });

    test('a loss on the day of a small deposit stays a loss that day', () {
      // €10,000 with €100 added, and the market 1.5% down: less than the deposit is missing, but it did arrive.
      final points = [v(d(2026, 11, 1), 1000000), v(d(2026, 11, 2), 995000), v(d(2026, 11, 3), 996000)];
      final flows = [CashFlow(d(2026, 11, 2), 10000)];
      expect(settleFlows(points, flows), flows);
    });

    test('a fall after the first sync is not taken for a withdrawal', () {
      // €100 taken out before the first sync, 1% down the day after.
      final r = snapshotTimeWeightedReturn(
        [snap('2026-11-01', 1000000, 0), snap('2026-11-02', 990000, 0), snap('2026-11-03', 990000, 0)],
        [act('withdrawal', -10000, d(2026, 11, 1))],
      );
      expect(r, closeTo(-0.01, 1e-9));
    });

    test('the same amount late on two days in a row is seen on both', () {
      final points = [
        v(d(2026, 11, 1), 100000),
        v(d(2026, 11, 2), 100000),
        v(d(2026, 11, 3), 150000),
        v(d(2026, 11, 4), 200000),
      ];
      final flows = settleFlows(points, [CashFlow(d(2026, 11, 2), 50000), CashFlow(d(2026, 11, 3), 50000)]);
      expect(flows.map((f) => f.day), [d(2026, 11, 3), d(2026, 11, 4)]);
    });

    test('ordinary market days with a deposit every week hardly ever fool it', () {
      // Every deposit is in its day's value, so nothing should move, whatever the market did.
      final random = math.Random(7);
      var wrong = 0;
      for (var run = 0; run < 200; run++) {
        var cents = 1000000;
        final points = [v(d(2026, 1, 1), cents)];
        final flows = <CashFlow>[];
        for (var day = 2; day <= 120; day++) {
          cents = (cents * (1 + (random.nextDouble() - 0.5) * 0.03)).round();
          if (day % 7 == 0) {
            cents += 10000;
            flows.add(CashFlow(d(2026, 1, day), 10000));
          }
          points.add(v(d(2026, 1, day), cents));
        }
        final settled = settleFlows(points, flows);
        for (final (i, f) in settled.indexed) {
          if (f.day != flows[i].day) wrong++;
        }
        // Even where the market copied the deposit exactly, the return over the whole time is the same.
        expect(timeWeightedReturn(points, settled), closeTo(timeWeightedReturn(points, flows)!, 0.003));
      }
      expect(wrong / (200 * 17), lessThan(0.04));
    });
  });

  group('periods', () {
    test('a month before the 31st is the last day of the month before', () {
      expect(ReturnPeriod.month.start(d(2026, 3, 31)), d(2026, 2, 28));
      expect(ReturnPeriod.quarter.start(d(2026, 5, 31)), d(2026, 2, 28));
      expect(ReturnPeriod.year.start(d(2028, 2, 29)), d(2027, 2, 28));
    });

    final now = d(2026, 12, 8);

    test('start days', () {
      expect(ReturnPeriod.month.start(now), d(2026, 11, 8));
      expect(ReturnPeriod.quarter.start(now), d(2026, 9, 8));
      expect(ReturnPeriod.ytd.start(now), d(2025, 12, 31));
      expect(ReturnPeriod.year.start(now), d(2025, 12, 8));
      expect(ReturnPeriod.all.start(now), isNull);
    });

    test('a period opens on the last value at or before its start', () {
      final pts = [v(d(2026, 10, 31), 1), v(d(2026, 11, 7), 2), v(d(2026, 11, 9), 3), v(d(2026, 12, 8), 4)];
      expect(pointsSince(pts, d(2026, 11, 8)).map((p) => p.cents), [2, 3, 4]);
      expect(pointsSince(pts, d(2026, 1, 1)).map((p) => p.cents), [1, 2, 3, 4]);
      expect(pointsSince(pts, null), hasLength(4));
    });

    test('period return: gain net of flows, deposits line, approximate flag', () {
      final h = ValueHistory.of(
        [snap('2026-11-01', 100000, 0), snap('2026-11-02', 100000, 10000), snap('2026-12-08', 0, 121000)],
        [act('deposit', 100000, d(2026, 11, 1)), act('deposit', 10000, d(2026, 11, 2))],
      );
      final r = periodReturn(h, ReturnPeriod.month, now: now);
      expect(r.points.map((p) => p.day), [d(2026, 11, 2), d(2026, 12, 8)]);
      expect(r.netDeposits, [110000, 110000]);
      expect(r.gainCents, 11000);
      expect(r.twr, closeTo(0.1, 1e-9));
      expect(r.approximate, isFalse);
    });
  });

  group('approximate history', () {
    final activity = [
      act('deposit', 100000, d(2026, 1, 10)),
      act('buy', -90000, d(2026, 1, 15), ticker: 'VWCE_EQ', quantity: 10, price: 90),
      act('dividend', 500, d(2026, 2, 20), ticker: 'VWCE_EQ'),
      act('deposit', 60000, d(2026, 3, 1)),
      act('buy', -50000, d(2026, 3, 5), ticker: 'VWCE_EQ', quantity: 5, price: 100),
      act('sell', 30000, d(2026, 4, 1), ticker: 'VWCE_EQ', quantity: 3, price: 100),
    ];

    test('month-ends from quantity held times the last trade price, plus cash', () {
      final pts = approximateHistory(activity, d(2026, 4, 2));
      expect(pts.every((p) => p.approximate), isTrue);
      expect(pts.map((p) => p.day), [d(2026, 1, 9), d(2026, 1, 31), d(2026, 2, 28), d(2026, 3, 31)]);
      expect(pts.map((p) => p.cents), [0, 100000, 100500, 170500]);
    });

    test('a sale lowers the quantity and sets the price', () {
      final pts = approximateHistory(activity, d(2026, 5, 15));
      // 12 left at 100.00 and 50.500 in cash.
      expect(pts.last.day, d(2026, 4, 30));
      expect(pts.last.cents, 120000 + 50500);
    });

    test('nothing before the first activity, nothing after the first sync', () {
      expect(approximateHistory(activity, d(2026, 1, 10)), isEmpty);
      expect(approximateHistory([], d(2026, 1, 10)), isEmpty);
    });

    test('joined to synced days and marked approximate', () {
      final h = ValueHistory.of([snap('2026-04-02', 20500, 150000), snap('2026-04-03', 20500, 151000)], activity);
      expect(h.firstSync, d(2026, 4, 2));
      expect(h.points, hasLength(6));
      expect(h.points.where((p) => p.approximate), hasLength(4));
      final all = periodReturn(h, ReturnPeriod.all, now: d(2026, 4, 3));
      expect(all.approximate, isTrue);
      expect(all.twr, isNotNull);
      final month = periodReturn(h, ReturnPeriod.month, now: d(2026, 4, 3));
      expect(month.points.first.day, d(2026, 2, 28));
      expect(month.approximate, isTrue);
    });
  });

  test('put in against growth, and where the growth came from', () {
    final split = growthSplit(
      valueCents: 130000,
      unrealisedCents: 20000,
      activity: [
        act('deposit', 100000, d(2026, 1, 1)),
        act('deposit', 20000, d(2026, 2, 1)),
        act('withdrawal', -10000, d(2026, 3, 1)),
        act('sell', 5000, d(2026, 3, 2), realised: 1500, fee: 20),
        act('dividend', 1200, d(2026, 3, 3)),
        act('interest', 300, d(2026, 3, 4)),
        act('fee', -100, d(2026, 3, 5)),
      ],
    );
    expect(split.netDeposits, 110000);
    expect(split.growth, 20000);
    expect(split.realised, 1500);
    expect(split.dividends, 1200);
    expect(split.interest, 300);
    expect(split.fees, -120);
    expect(split.other, 20000 - 20000 - 1500 - 1200 - 300 + 120);
    expect(growthSplit(valueCents: 0, unrealisedCents: 0, realisedCents: 700, activity: []).realised, 700);
  });

  test('dividends by month, by year and over the last twelve months', () {
    final now = d(2026, 12, 8);
    final inc = dividendIncome([
      act('dividend', 100, d(2025, 11, 30)),
      act('dividend', 200, d(2025, 12, 20)),
      act('dividend', 300, d(2026, 6, 1)),
      act('dividend', 400, d(2026, 6, 28)),
      act('deposit', 99999, d(2026, 6, 2)),
    ], now: now);
    expect(inc.byMonth[d(2026, 6, 1)], 700);
    expect(inc.byYear, {2025: 300, 2026: 700});
    expect(inc.trailing12, 900);
    final months = inc.lastMonths(now);
    expect(months, hasLength(12));
    expect(months.first.$1, d(2026, 1, 1));
    expect(months.last.$1, d(2026, 12, 1));
    expect(months.fold(0, (s, m) => s + m.$2), 700);
  });

  group('allocation', () {
    final positions = [
      pos('VWCE_EQ', 'Vanguard FTSE All-World UCITS ETF', 'EUR', 6000),
      pos('AAPL_US_EQ', 'Apple', 'USD', 2500),
      pos('CSPX_EQ', 'iShares Core S&P 500', 'USD', 1000),
      pos('ASML_EQ', '', 'EUR', 500),
    ];

    test('by holding, largest first, shares add to one', () {
      final s = allocationByAsset(positions);
      expect(s.map((x) => x.label), ['Vanguard FTSE All-World UCITS ETF', 'Apple', 'iShares Core S&P 500', 'ASML']);
      expect(s.first.share, closeTo(0.6, 1e-9));
      expect(s.fold(0.0, (a, x) => a + x.share), closeTo(1, 1e-9));
    });

    test('by currency and by type', () {
      expect({for (final x in allocationByCurrency(positions)) x.label: x.cents}, {'EUR': 6500, 'USD': 3500});
      expect({for (final x in allocationByType(positions)) x.label: x.cents}, {'ETF': 7000, 'Stock': 3000});
    });

    test('type guess', () {
      for (final n in ['Xtrackers MSCI World', 'Amundi Index', 'SPDR S&P 500', 'Some ETF', 'iShares Core']) {
        expect(guessAssetType(n, ''), 'ETF', reason: n);
      }
      for (final n in ['ASML Holding', 'Vetfin', 'Apple']) {
        expect(guessAssetType(n, ''), 'Stock', reason: n);
      }
    });

    test('small slices fold into Other', () {
      final s = topSlices(allocationByAsset(positions), 3);
      expect(s.map((x) => x.label), ['Vanguard FTSE All-World UCITS ETF', 'Apple', 'Other']);
      expect(s.last.cents, 1500);
      expect(slices({'a': 0}), isEmpty);
    });
  });

  group('one time-weighted return', () {
    test('the snapshot form matches the forecast helper and dedupes days', () {
      final snaps = [
        snap('2026-11-01', 20000, 80000),
        snap('2026-11-02', 70000, 90000),
        snap('2026-11-03', 24000, 126000),
      ];
      final acts = [
        act('deposit', 50000, DateTime(2026, 11, 2, 12)),
        act('withdrawal', -26000, DateTime(2026, 11, 3, 12)),
      ];
      expect(snapshotTimeWeightedReturn(snaps, acts), closeTo(0.21, 1e-9));
      expect(computeTimeWeightedReturn(snaps, acts), snapshotTimeWeightedReturn(snaps, acts));
      expect(snapshotValues([snap('2026-11-01', 1, 1), snap('2026-11-01', 2, 2)]).single.cents, 4);
      expect(computeTimeWeightedReturn(const [], const []), isNull);
    });

    test('a UTC time late in the evening counts on the local day', () {
      final t = DateTime.utc(2026, 3, 1, 12);
      expect(dayOf(t), DateTime(t.toLocal().year, t.toLocal().month, t.toLocal().day));
    });
  });

  group('dividends, more', () {
    final now = d(2026, 12, 8);
    final activity = [
      act('dividend', 300, d(2025, 6, 1), ticker: 'VWCE_EQ', name: 'Vanguard FTSE All-World'),
      act('dividend', 500, d(2026, 6, 1), ticker: 'VWCE_EQ'),
      act('dividend', 200, d(2026, 9, 1), ticker: 'OLD_EQ', name: 'Old Co'),
      act('dividend', 100, d(2026, 10, 1)),
    ];

    test('totals, payments newest first and years newest first', () {
      final inc = dividendIncome(activity, now: now);
      expect(inc.total, 1100);
      expect(inc.trailing12, 800);
      expect(inc.payments.first.date, d(2026, 10, 1));
      expect(inc.years, [(2026, 800), (2025, 300)]);
      expect(dividendIncome([], now: now).isEmpty, isTrue);
    });

    test('per holding, with yield on cost and on value', () {
      final rows = dividendsByHolding(activity, [
        pos('VWCE_EQ', 'Vanguard FTSE All-World', 'EUR', 25000, cost: 20000),
      ], now: now);
      expect(rows.map((r) => r.name), ['Vanguard FTSE All-World', 'Old Co', 'Unknown holding']);
      final v = rows.first;
      expect(v.total, 800);
      expect(v.trailing12, 500);
      expect(v.yieldOnCost, closeTo(0.025, 1e-9));
      expect(v.currentYield, closeTo(0.02, 1e-9));
      expect(rows[1].yieldOnCost, isNull);
      expect(rows[1].costCents, 0);
    });
  });

  group('one holding over time', () {
    final now = d(2026, 4, 20);
    final activity = [
      act('deposit', 100000, d(2026, 1, 5)),
      act('buy', -50000, d(2026, 1, 10), ticker: 'VWCE_EQ', quantity: 5, price: 100),
      act('buy', -33000, d(2026, 2, 15), ticker: 'VWCE_EQ', quantity: 3, price: 110),
      act('dividend', 400, d(2026, 3, 1), ticker: 'VWCE_EQ'),
      act('sell', 24000, d(2026, 3, 20), ticker: 'VWCE_EQ', quantity: 2, price: 120, realised: 3250),
      act('buy', -9000, d(2026, 3, 21), ticker: 'OTHER_EQ', quantity: 1, price: 90),
    ];
    final p = pos('VWCE_EQ', 'Vanguard FTSE All-World', 'EUR', 75000, quantity: 6, cost: 62250);

    test('trade days and month-ends, priced at the last trade, then today from the broker', () {
      final h = positionHistory(activity, p, now: now);
      expect(h.points.map((x) => x.day), [
        d(2026, 1, 9),
        d(2026, 1, 10),
        d(2026, 1, 31),
        d(2026, 2, 15),
        d(2026, 2, 28),
        d(2026, 3, 20),
        d(2026, 3, 31),
        d(2026, 4, 20),
      ]);
      expect(h.points.map((x) => x.cents), [0, 50000, 50000, 88000, 88000, 72000, 72000, 75000]);
      expect(h.points.last.approximate, isFalse);
      expect(h.points.first.approximate, isTrue);
      expect(h.approximate, isTrue);
      expect(h.complete, isTrue);
    });

    test('cost is the average cost of what is held', () {
      final h = positionHistory(activity, p, now: now);
      // 83000 for 8, two sold: 6/8 of it stays.
      expect(h.cost, [0, 50000, 50000, 83000, 83000, 62250, 62250, 62250]);
    });

    test('missing early trades are flagged, no trades gives just today', () {
      final more = pos('VWCE_EQ', 'Vanguard FTSE All-World', 'EUR', 75000, quantity: 10);
      expect(positionHistory(activity, more, now: now).complete, isFalse);
      final none = positionHistory(const [], p, now: now);
      expect(none.points, hasLength(1));
      expect(none.points.single.cents, 75000);
      expect(none.complete, isFalse);
    });

    test('a trade today still counts toward the quantity', () {
      final h = positionHistory(
        [act('buy', -1000, d(2026, 4, 20), ticker: 'X_EQ', quantity: 1, price: 10)],
        pos('X_EQ', 'X', 'EUR', 1000, quantity: 1),
        now: now,
      );
      expect(h.points, hasLength(1));
      expect(h.complete, isTrue);
    });

    test('its trades and dividends, newest first', () {
      final list = positionActivity(activity, 'VWCE_EQ');
      expect(list.map((a) => a.kind), ['sell', 'dividend', 'buy', 'buy']);
    });
  });

  testWidgets('one snapshot and no activity: no return yet, no crash at 320 wide', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = snap('2026-12-08', 1000, 5000);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: PerformanceSection(
              data: BrokerData(
                positions: [pos('VWCE_EQ', 'Vanguard FTSE All-World', 'EUR', 5000)],
                snapshot: s,
                snapshots: [s],
                activity: const [],
              ),
              currency: 'EUR',
            ),
          ),
        ),
      ),
    );
    expect(find.textContaining('two days to compare'), findsOneWidget);
    await tester.tap(find.text('All'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  group('Investing screens', () {
    setUpAll(() async {
      final inter = FontLoader('Inter');
      for (final w in ['Light', 'Regular', 'Medium', 'SemiBold', 'Bold']) {
        inter.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter-$w.otf').readAsBytesSync())));
      }
      await inter.load();
    });

    for (final size in const [Size(360, 740), Size(320, 568)]) {
      for (final b in Brightness.values) {
        final tag = '${size.width.toInt()}x${size.height.toInt()} ${b.name}';

        Future<AppDatabase> pump(WidgetTester tester, Widget page, {bool history = false}) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          final settings = AppSettings(db);
          await tester.runAsync(() async {
            await settings.load();
            await seedFinanceDemo(db);
            if (history) await _addHistory(db);
          });
          await tester.pumpWidget(
            Hub(
              db: db,
              settings: settings,
              child: MaterialApp(theme: buildTheme(b), home: page),
            ),
          );
          return db;
        }

        Future<void> settle(WidgetTester tester) async {
          for (var i = 0; i < 3; i++) {
            await tester.pump(const Duration(milliseconds: 150));
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          }
          await tester.pump(const Duration(milliseconds: 400));
        }

        Finder list() =>
            find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).hitTestable().first;

        Future<void> scrollTo(WidgetTester tester, Finder f) async {
          await tester.scrollUntilVisible(f, 200, scrollable: list(), maxScrolls: 80);
          await settle(tester);
        }

        Future<void> close(WidgetTester tester, AppDatabase db) async {
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 15));
          await tester.runAsync(db.close);
        }

        for (final history in [false, true]) {
          testWidgets('investing tab $tag${history ? ', with synced days' : ''}', (tester) async {
            final db = await pump(tester, const WalletPage(initialTab: 2), history: history);
            await settle(tester);
            await scrollTo(tester, find.text('Performance'));
            expect(find.byType(PerformanceSection), findsOneWidget);
            for (final label in ['1M', 'YTD', 'All']) {
              await tester.ensureVisible(find.text(label));
              await tester.tap(find.text(label));
              await settle(tester);
            }
            expect(find.textContaining('Time-weighted'), findsOneWidget);
            expect(find.textContaining('Approximate before'), findsOneWidget);
            // Touch the chart to read a day.
            final chart = find.byType(ValueLineChart);
            await tester.ensureVisible(chart);
            await settle(tester);
            await tester.tapAt(tester.getTopLeft(chart) + const Offset(20, 60));
            await settle(tester);
            expect(find.textContaining('approx.'), findsOneWidget);
            await scrollTo(tester, find.text('Tap a month to read it'));
            await scrollTo(tester, find.text('Where it sits'));
            await scrollTo(tester, find.text('Type'));
            await tester.tap(find.text('Type'));
            await settle(tester);
            expect(find.text('ETF'), findsOneWidget);
            expect(find.text('99%'), findsOneWidget);
            expect(tester.takeException(), isNull);
            await close(tester, db);
          });
        }

        testWidgets('investing tab opens a holding $tag', (tester) async {
          final db = await pump(tester, const WalletPage(initialTab: 2));
          await settle(tester);
          final row = find.widgetWithText(ListTile, 'ASML Holding');
          await scrollTo(tester, row);
          await tester.tap(row);
          await settle(tester);
          expect(find.byType(HoldingPage), findsOneWidget);
          expect(find.textContaining('since bought'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await close(tester, db);
        });

        testWidgets('holding page $tag', (tester) async {
          final db = await pump(tester, const HoldingPage(ticker: 'VWCE_EQ'));
          await settle(tester);
          expect(find.text('Vanguard FTSE All-World'), findsOneWidget);
          expect(find.textContaining('since bought'), findsOneWidget);
          final chart = find.byType(ValueLineChart);
          await tester.ensureVisible(chart);
          await settle(tester);
          for (final label in ['3M', 'All']) {
            await tester.ensureVisible(find.text(label));
            await settle(tester);
            await tester.tap(find.text(label));
            await settle(tester);
          }
          await tester.ensureVisible(chart);
          await settle(tester);
          await tester.tapAt(tester.getTopLeft(chart) + const Offset(10, 60));
          await settle(tester);
          expect(find.textContaining('approx.'), findsOneWidget);
          await scrollTo(tester, find.text('Share of holdings'));
          expect(find.text('54.6%'), findsOneWidget);
          await scrollTo(tester, find.text('Yield on cost'));
          await scrollTo(tester, find.text('Bought 22'));
          expect(find.text('Bought 30'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await close(tester, db);
        });

        testWidgets('sold holding and dividends page $tag', (tester) async {
          final db = await pump(tester, const HoldingPage(ticker: 'AAPL_US_EQ'));
          await settle(tester);
          expect(find.text('No longer held.'), findsOneWidget);
          expect(find.text('Sold 5'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 1));

          await tester.pumpWidget(
            Hub(
              db: db,
              settings: AppSettings(db),
              child: MaterialApp(theme: buildTheme(b), home: const DividendsPage()),
            ),
          );
          await settle(tester);
          expect(find.text('Last 12 months'), findsOneWidget);
          await scrollTo(tester, find.text('By holding'));
          await scrollTo(tester, find.text('Payments'));
          expect(tester.takeException(), isNull);
          await close(tester, db);
        });
      }
    }
  });
}

/// A week of synced days on top of the demo.
Future<void> _addHistory(AppDatabase db) async {
  final t = DateTime.now();
  for (var back = 7; back >= 1; back--) {
    final day = t.subtract(Duration(days: back));
    await db
        .into(db.portfolioSnapshots)
        .insert(
          PortfolioSnapshotsCompanion.insert(
            provider: 'trading212',
            day: dayKey(day),
            cashCents: 34230,
            investedValueCents: 1230000 + back * 1700 * (back.isEven ? 1 : -1),
            costCents: 1102000,
            unrealisedCents: 128000,
            realisedCents: 21540,
          ),
        );
  }
}

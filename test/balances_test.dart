import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/balances.dart';

final now = DateTime(2026, 6, 15, 18);

Account account(
  String name, {
  int id = 1,
  int cents = 0,
  DateTime? at,
  String kind = 'current',
  String currency = 'EUR',
}) => Account(
  id: id,
  name: name,
  color: 0xFF000000,
  balanceCents: cents,
  balanceAt: at,
  number: '',
  position: 0,
  provider: '',
  currency: currency,
  kind: kind,
);

var _id = 0;
Entry entry(String acc, EntryKind kind, int cents, DateTime date) => Entry(
  id: ++_id,
  amountCents: cents,
  kind: kind,
  category: 'Other',
  note: '',
  account: acc,
  date: date,
  currency: 'EUR',
  counterparty: '',
  source: 'manual',
  categoryLocked: false,
);

BalanceSnapshot snap(String acc, String day, int cents, {String currency = 'EUR'}) =>
    BalanceSnapshot(id: ++_id, account: acc, day: day, cents: cents, currency: currency);

void main() {
  group('dailyBalances', () {
    test('walks back from the balance now through each day', () {
      final v = dailyBalances(
        from: DateTime(2026, 6, 12),
        to: now,
        balanceNow: 10000,
        now: now,
        moves: [
          (date: DateTime(2026, 6, 15, 9), delta: -2000), // today: spent 20
          (date: DateTime(2026, 6, 13, 9), delta: 5000), // got 50
        ],
      );
      // 12th, 13th, 14th, 15th at the end of each day.
      expect(v, [7000, 12000, 12000, 10000]);
    });

    test('ignores planned entries and those after the last day', () {
      final v = dailyBalances(
        from: DateTime(2026, 6, 13),
        to: DateTime(2026, 6, 14),
        balanceNow: 10000,
        now: now,
        moves: [
          (date: DateTime(2026, 6, 15, 9), delta: -2000), // after the range: undone first
          (date: DateTime(2026, 6, 20), delta: -99999), // still to come
        ],
      );
      expect(v, [12000, 12000]);
    });

    test('a synced balance replaces the walked one and the walk carries on from it', () {
      final v = dailyBalances(
        from: DateTime(2026, 6, 12),
        to: now,
        balanceNow: 10000,
        now: now,
        moves: [(date: DateTime(2026, 6, 13, 9), delta: -1000)],
        snapshots: {'2026-06-13': 20000},
      );
      expect(v, [21000, 20000, 10000, 10000]);
    });

    test('today keeps the balance passed in over a snapshot from earlier today', () {
      final v = dailyBalances(
        from: DateTime(2026, 6, 15),
        to: now,
        balanceNow: 500,
        now: now,
        snapshots: {'2026-06-15': 900},
      );
      expect(v, [500]);
    });

    test('days before anything was known are null', () {
      final v = dailyBalances(
        from: DateTime(2026, 6, 12),
        to: now,
        balanceNow: 100,
        now: now,
        knownFrom: DateTime(2026, 6, 14, 10),
      );
      expect(v, [null, null, 100, 100]);
    });

    test('an empty range gives nothing', () {
      expect(dailyBalances(from: now, to: DateTime(2026, 6, 1), balanceNow: 1, now: now), isEmpty);
    });
  });

  test('carryForward fills the days between syncs and keeps an older value', () {
    final v = carryForward(DateTime(2026, 6, 10), DateTime(2026, 6, 14), {
      '2026-06-01': 1,
      '2026-06-12': 5,
      '2026-06-14': 7,
    });
    expect(v, [1, 1, 5, 5, 7]);
    expect(carryForward(DateTime(2026, 6, 10), DateTime(2026, 6, 11), {'2026-06-11': 3}), [null, 3]);
  });

  test('currentBalance adds what was booked after the balance was set, not planned entries', () {
    final a = account('Main', cents: 10000, at: DateTime(2026, 6, 10));
    final moves = [
      (date: DateTime(2026, 6, 9), delta: -500), // before: already in the balance
      (date: DateTime(2026, 6, 11), delta: -2500),
      (date: DateTime(2026, 6, 12), delta: 1000),
      (date: DateTime(2026, 7, 1), delta: -9000), // not yet
    ];
    expect(currentBalance(a, moves, now), 8500);
    expect(currentBalance(account('Unset', cents: 0), moves, now), 0);
  });

  test('entryDelta: income in, spending out, transfers do not move', () {
    final d = DateTime(2026, 6, 1);
    expect(entryDelta(entry('a', EntryKind.income, 100, d)), 100);
    expect(entryDelta(entry('a', EntryKind.expense, 100, d)), -100);
    expect(entryDelta(entry('a', EntryKind.subscription, 100, d)), -100);
    expect(entryDelta(entry('a', EntryKind.tax, 100, d)), -100);
    expect(entryDelta(entry('a', EntryKind.transfer, 100, d)), 0);
  });

  test('snapshotsInWallet keeps euro snapshots and scales foreign ones by today', () {
    final eur = account('Main', cents: 5000, at: now);
    expect(snapshotsInWallet(eur, [snap('Main', '2026-06-01', 4000), snap('Other', '2026-06-01', 1)], 'EUR'), {
      '2026-06-01': 4000,
    });
    final usd = account('Dollars', cents: 9000, at: now, currency: 'USD');
    final m = snapshotsInWallet(usd, [
      snap('Dollars', '2026-06-01', 5000, currency: 'USD'),
      snap('Dollars', '2026-06-15', 10000, currency: 'USD'),
    ], 'EUR');
    expect(m, {'2026-06-01': 4500, '2026-06-15': 9000});
  });

  group('AccountHistory', () {
    test('matches the account by name, case and spaces aside', () {
      final a = account('Main', cents: 10000, at: DateTime(2026, 6, 14, 12));
      final h = AccountHistory.of(
        a,
        entries: [
          entry(' main ', EntryKind.expense, 1000, DateTime(2026, 6, 15, 9)),
          entry('Other', EntryKind.expense, 99999, DateTime(2026, 6, 15, 9)),
        ],
        from: DateTime(2026, 6, 14),
        now: now,
        currency: 'EUR',
      );
      expect(h.balance, 9000);
      expect(h.values, [10000, 9000]);
      expect(h.hasBalance, isTrue);
    });

    test('an account with no balance set has none to walk from', () {
      final h = AccountHistory.of(
        account('Main'),
        entries: const [],
        from: DateTime(2026, 6, 14),
        now: now,
        currency: 'EUR',
      );
      expect(h.hasBalance, isFalse);
    });
  });

  group('netWorthSeries', () {
    test('splits cash and investments, adds savings on the day and holdings throughout', () {
      final accounts = [
        account('Main', id: 1, cents: 100000, at: DateTime(2026, 6, 1)),
        account('Broker', id: 2, cents: 50000, at: now, kind: 'broker'),
        account('Unset', id: 3), // never counted
      ];
      final entries = [
        entry('Main', EntryKind.expense, 10000, DateTime(2026, 6, 14, 10)),
        entry('Unset', EntryKind.income, 77777, DateTime(2026, 6, 14, 10)),
      ];
      final s = netWorthSeries(
        accounts: accounts,
        entries: entries,
        snapshots: [snap('Broker', '2026-06-13', 40000)],
        moves: [
          SavingsMove(id: 1, goalId: 1, amountCents: 2000, date: DateTime(2026, 6, 14), note: ''),
          SavingsMove(id: 2, goalId: 9, amountCents: 5000, date: DateTime(2026, 6, 13), note: ''), // bought
        ],
        boughtGoals: {9},
        holdings: [
          const Holding(
            id: 1,
            name: 'Fund',
            symbol: '',
            kind: 'etf',
            units: 2,
            investedCents: 0,
            price: 50,
            account: '',
          ),
        ],
        from: DateTime(2026, 6, 13),
        now: now,
        currency: 'EUR',
      );
      expect(s.length, 3);
      // Main: 100000 until the 14th, then 90000. Savings 2000 from the 14th.
      expect(s.cash, [100000, 92000, 92000]);
      // Broker: 50000 today and walked back to the 14th, the synced 40000 on the 13th; holdings 10000 every day.
      expect(s.investments, [50000, 60000, 60000]);
      expect(s.latest, 152000);
      expect(s.at(DateTime(2026, 6, 14)), 152000);
      expect(s.at(DateTime(2026, 6, 13)), 150000);
      expect(s.at(DateTime(2026, 6, 1)), isNull);
      final t = s.tail(2);
      expect(t.from, DateTime(2026, 6, 14));
      expect(t.cash, [92000, 92000]);
      expect(s.tail(null), same(s));
      expect(s.tail(99), same(s));
    });

    test('an account adds nothing before its history starts', () {
      final s = netWorthSeries(
        accounts: [account('New', cents: 3000, at: DateTime(2026, 6, 15, 8))],
        entries: const [],
        from: DateTime(2026, 6, 13),
        now: now,
        currency: 'EUR',
      );
      expect(s.cash, [0, 0, 3000]);
    });
  });

  test('historyStart finds the earliest day, capped', () {
    final first = historyStart(
      accounts: [account('Main', cents: 1, at: DateTime(2026, 5, 1))],
      entries: [
        entry('Main', EntryKind.expense, 1, DateTime(2026, 3, 2, 10)),
        entry('Main', EntryKind.expense, 1, DateTime(2027, 1, 1)), // planned, ignored
      ],
      snapshots: [snap('Main', '2026-04-01', 1)],
      now: now,
    );
    expect(first, DateTime(2026, 3, 2));
    expect(
      historyStart(
        accounts: const [],
        entries: [entry('Main', EntryKind.expense, 1, DateTime(2010, 1, 1))],
        now: now,
        cap: DateTime(2021, 6, 15),
      ),
      DateTime(2021, 6, 15),
    );
    expect(historyStart(accounts: const [], entries: const [], now: now), DateTime(2026, 6, 15));
  });

  test('inOutSince sums money in and out from a day on', () {
    final r = inOutSince(
      [
        entry('a', EntryKind.income, 5000, DateTime(2026, 6, 2)),
        entry('a', EntryKind.expense, 1200, DateTime(2026, 6, 3)),
        entry('a', EntryKind.transfer, 800, DateTime(2026, 6, 3)),
        entry('a', EntryKind.expense, 999, DateTime(2026, 5, 30)), // before
        entry('a', EntryKind.expense, 999, DateTime(2026, 6, 20)), // after now
      ],
      DateTime(2026, 6, 1),
      now,
    );
    expect(r, (moneyIn: 5000, moneyOut: 1200, net: 3800));
  });
}

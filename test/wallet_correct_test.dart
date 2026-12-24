import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/accounts_page.dart';
import 'package:hub/apps/wallet/balance_chart.dart';
import 'package:hub/apps/wallet/bank_import.dart';
import 'package:hub/apps/wallet/entry_undo.dart';
import 'package:hub/apps/wallet/insights.dart';
import 'package:hub/apps/wallet/investing_page.dart';
import 'package:hub/apps/wallet/merchant_page.dart';
import 'package:hub/apps/wallet/planner_page.dart';
import 'package:hub/apps/wallet/split_follow.dart';
import 'package:hub/apps/wallet/splits_page.dart';
import 'package:hub/apps/wallet/transactions_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/apps/wallet/year_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/money_alerts.dart';
import 'package:hub/core/finance/spending_insights.dart';
import 'package:hub/core/finance/splits.dart';
import 'package:hub/core/finance/splits_store.dart';
import 'package:hub/core/finance/your_share.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';

/// Money on screen in Wallet: shared bills, hidden amounts, and what an edit or an Undo leaves behind.

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _show(
  WidgetTester t,
  Widget page,
  Future<void> Function(AppDatabase db, AppSettings settings) body, {
  Future<void> Function(AppDatabase db)? seed,
  Size size = const Size(420, 1600),
}) async {
  t.view.physicalSize = size;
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
      child: MaterialApp(home: page),
    ),
  );
  await _settle(t);
  await body(db, settings);
  expect(t.takeException(), isNull);
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 15));
  await t.runAsync(db.close);
}

Future<int> _add(
  AppDatabase db,
  int cents, {
  EntryKind kind = EntryKind.expense,
  String category = 'Eating out',
  String note = 'Dinner',
  String account = '',
  DateTime? date,
}) => db.addEntry(
  EntriesCompanion.insert(
    amountCents: cents,
    kind: kind,
    category: category,
    note: Value(note),
    account: Value(account),
    date: date ?? DateTime.now(),
  ),
);

/// Splits entry [id] of [cents] equally with [others].
Future<void> _split(AppDatabase db, int id, int cents, List<String> others) async {
  final store = SplitsStore.of(db);
  final gid = await store.entryGid(id);
  await store.update((b) {
    final ids = [splitMe];
    for (final n in others) {
      final (next, pid) = b.addPerson(n);
      b = next;
      ids.add(pid);
    }
    return b.putRecord(
      SplitRecord(
        id: 'r$id',
        entryGid: gid,
        date: DateTime.now(),
        title: 'Dinner',
        totalCents: cents,
        paidBy: splitMe,
        shares: splitEqual(cents, ids, payer: splitMe),
      ),
    );
  });
  await refreshYourShare(db);
}

Finder _page() => find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first;

void main() {
  tearDown(() {
    hideMoneyAmounts = false;
    setOthersShares(const {});
  });

  testWidgets('Undo of a deleted entry keeps its split, so only your share counts', (t) async {
    late int id;
    await _show(
      t,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final e = await context.db.watchAllEntries().first;
              if (context.mounted) deleteEntryWithUndo(context, e.single);
            },
            child: const Text('delete'),
          ),
        ),
      ),
      (db, _) async {
        await t.tap(find.text('delete'));
        await _settle(t);
        expect(await t.runAsync(() => db.select(db.entries).get()), isEmpty);
        await t.tap(find.text('Undo'));
        await _settle(t);
        await t.runAsync(() => refreshYourShare(db));
        final back = (await t.runAsync(() => db.select(db.entries).getSingle()))!;
        expect(back.id, id);
        expect(countedCents(back), 2000);
      },
      seed: (db) async {
        id = await _add(db, 6000);
        await _split(db, id, 6000, ['Ann', 'Bob']);
      },
    );
  });

  group('hidden amounts stay hidden', () {
    testWidgets('in the six-month chart', (t) async {
      await _show(t, const WalletPage(), (db, settings) async {
        await t.runAsync(() => settings.setHideAmounts(true));
        await _settle(t);
        await t.scrollUntilVisible(find.text('More insights & charts'), 300, scrollable: _page());
        await t.tap(find.text('More insights & charts'));
        await _settle(t);
        await t.scrollUntilVisible(find.text('Spending, last 6 months'), 300, scrollable: _page());
        await _settle(t);
        expect(find.textContaining('€'), findsNothing);
      }, seed: (db) => _add(db, 12300));
    });

    test('in chart labels with whole amounts', () {
      expect(moneyWhole(180000, 'EUR'), '€1,800');
      hideMoneyAmounts = true;
      expect(moneyWhole(180000, 'EUR'), '••••');
    });

    testWidgets('in alerts written before they were hidden', (t) async {
      await _show(
        t,
        const PlannerPage(),
        (db, settings) async {
          await t.runAsync(() => settings.setHideAmounts(true));
          await _settle(t);
          expect(find.text('•••• went out to Bike shop'), findsOneWidget);
        },
        seed: (db) async {
          await db
              .into(db.settings)
              .insertOnConflictUpdate(
                SettingsCompanion.insert(
                  key: moneyAlertsLogKey,
                  value: encodeAlertLog([
                    MoneyAlert(
                      id: 'a',
                      time: DateTime.now(),
                      kind: MoneyAlertKind.large,
                      title: 'Large payment',
                      text: '€1,250.00 went out to Bike shop',
                    ),
                  ]),
                ),
              );
        },
      );
    });

    testWidgets('a balance chart redraws its labels', (t) async {
      final layers = [
        [100, 200, 300],
      ];
      Widget chart() => MaterialApp(
        home: Scaffold(
          body: BalanceChart(from: DateTime(2026), layers: layers, colors: const [Colors.blue], currency: 'EUR'),
        ),
      );
      CustomPainter painter() => t
          .widgetList<CustomPaint>(find.descendant(of: find.byType(BalanceChart), matching: find.byType(CustomPaint)))
          .map((c) => c.painter)
          .nonNulls
          .single;
      await t.pumpWidget(chart());
      final before = painter();
      hideMoneyAmounts = true;
      await t.pumpWidget(chart());
      expect(painter().shouldRepaint(before), isTrue);
    });

    testWidgets('how many units there are, since the price is public', (t) async {
      await _show(
        t,
        const Scaffold(body: InvestingTab()),
        (db, settings) async {
          expect(find.textContaining('10 units'), findsOneWidget);
          await t.runAsync(() => settings.setHideAmounts(true));
          await _settle(t);
          expect(find.textContaining('10 units'), findsNothing);
        },
        seed: (db) async {
          await db.saveHolding(HoldingsCompanion.insert(name: 'Fund', units: 10, investedCents: 100, price: 110));
        },
      );
    });
  });

  group('editing an entry', () {
    Widget opener() => Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            final e = await context.db.watchAllEntries().first;
            if (context.mounted) editEntry(context, entry: e.single);
          },
          child: const Text('edit'),
        ),
      ),
    );

    testWidgets('a new amount goes through to the split', (t) async {
      await _show(t, opener(), (db, _) async {
        await t.tap(find.text('edit'));
        await _settle(t);
        await t.enterText(find.byType(TextField).first, '90');
        await t.tap(find.text('Save'));
        await _settle(t);
        await t.runAsync(() => refreshYourShare(db));
        final e = (await t.runAsync(() => db.select(db.entries).getSingle()))!;
        expect((e.amountCents, countedCents(e)), (9000, 3000));
        expect(find.text('The split now uses the new amount'), findsOneWidget);
      }, seed: (db) async => _split(db, await _add(db, 6000), 6000, ['Ann', 'Bob']));
    });

    testWidgets('keeps what a sync filled in meanwhile, and a picked category stays picked', (t) async {
      await _show(t, opener(), (db, _) async {
        await t.tap(find.text('edit'));
        await _settle(t);
        await t.runAsync(
          () => db
              .update(db.entries)
              .write(const EntriesCompanion(importKey: Value('bank:1'), counterparty: Value('Cafe'))),
        );
        await t.tap(find.text('Groceries'));
        await t.tap(find.text('Save'));
        await _settle(t);
        final e = (await t.runAsync(() => db.select(db.entries).getSingle()))!;
        expect((e.importKey, e.counterparty, e.category, e.categoryLocked), ('bank:1', 'Cafe', 'Groceries', true));
      }, seed: (db) => _add(db, 6000));
    });

    testWidgets('says why nothing is saved without an amount', (t) async {
      await _show(t, opener(), (db, _) async {
        await t.tap(find.text('edit'));
        await _settle(t);
        await t.enterText(find.byType(TextField).first, '');
        await t.tap(find.text('Save'));
        await t.pump();
        expect(find.text('Enter an amount'), findsOneWidget);
      }, seed: (db) => _add(db, 6000));
    });

    test('resplit follows the way it was split and leaves settled shares alone', () {
      SplitRecord rec(SplitMode mode, {bool settled = false}) => SplitRecord(
        id: 'r',
        date: DateTime(2026),
        title: '',
        totalCents: 10000,
        paidBy: splitMe,
        mode: mode,
        shares: [
          const SplitShare(splitMe, 7500),
          SplitShare('a', 2500, settled: settled),
        ],
      );
      expect(resplit(rec(SplitMode.percent), 20000)!.shareOf('a'), 5000);
      expect(resplit(rec(SplitMode.amount), 20000)!.shareOf('a'), 2500);
      expect(resplit(rec(SplitMode.amount), 20000)!.shareOf(splitMe), 17500);
      expect(resplit(rec(SplitMode.amount), 2000), isNull);
      expect(resplit(rec(SplitMode.equal, settled: true), 20000), isNull);
      // I paid, the bill was theirs: a higher amount must not become my own spending.
      SplitRecord theirs(SplitMode mode) => SplitRecord(
        id: 'r',
        date: DateTime(2026),
        title: '',
        totalCents: 10000,
        paidBy: splitMe,
        mode: mode,
        shares: const [SplitShare('a', 3333), SplitShare('b', 6667)],
      );
      expect(resplit(theirs(SplitMode.amount), 20000), isNull);
      expect(resplit(theirs(SplitMode.percent), 20001)!.shareOf(splitMe), 0);
    });
  });

  testWidgets('a day adds up your share of a split bill, not the whole bill', (t) async {
    await _show(t, const WalletPage(), (db, _) async {
      await t.scrollUntilVisible(find.text('Dinner'), 200, scrollable: _page());
      // The row keeps what the bank moved; the day says what it cost.
      expect(find.text('-€60.00'), findsOneWidget);
      // Once on the month card and once over the day: they agree.
      expect(find.text('-€20.00'), findsNWidgets(2));
    }, seed: (db) async => _split(db, await _add(db, 6000), 6000, ['Ann', 'Bob']));
  });

  testWidgets('searching years of transactions builds only the days on screen', (t) async {
    await _show(
      t,
      const WalletPage(),
      (db, _) async {
        await t.scrollUntilVisible(find.byTooltip('Search transactions'), 200, scrollable: _page());
        await t.tap(find.byTooltip('Search transactions'));
        await t.pump();
        await t.tap(find.text('All time'));
        await _settle(t);
        await t.enterText(find.byType(TextField), 'shop');
        await _settle(t);
        expect(find.byType(EntryTile), findsWidgets);
        expect(t.widgetList(find.byType(EntryTile, skipOffstage: false)).length, lessThan(40));
      },
      seed: (db) => db.insertEntries([
        for (var i = 0; i < 600; i++)
          EntriesCompanion.insert(
            amountCents: 100 + i,
            kind: EntryKind.expense,
            category: 'Groceries',
            note: const Value('Shop'),
            date: addDays(DateTime.now(), -i),
          ),
      ]),
    );
  });

  testWidgets('All transactions can be narrowed to a period', (t) async {
    final now = DateTime.now();
    await _show(
      t,
      const TransactionsPage(),
      (db, _) async {
        expect(find.text('2 entries'), findsOneWidget);
        await t.tap(find.byTooltip('Choose a period'));
        await _settle(t);
        await t.tap(find.text('Last month'));
        await _settle(t);
        expect(find.text('1 entry'), findsOneWidget);
        expect(find.text('Old one'), findsOneWidget);
        await t.tap(find.byTooltip('Choose a period'));
        await _settle(t);
        await t.tap(find.text('All time').last);
        await _settle(t);
        expect(find.text('2 entries'), findsOneWidget);
      },
      seed: (db) async {
        await _add(db, 100);
        await _add(db, 200, note: 'Old one', date: DateTime(now.year, now.month - 1, 15));
      },
    );
  });

  test('an exported foreign payment comes back in with the same euros', () {
    final e = Entry(
      id: 1,
      amountCents: 1120,
      kind: EntryKind.expense,
      category: 'Shopping',
      note: 'Book store',
      account: 'Card',
      date: DateTime(2026, 12, 3),
      currency: 'USD',
      originalCents: 1200,
      counterparty: '',
      source: 'enablebanking',
      categoryLocked: false,
    );
    final tx = parseBankExport(transactionsToCsv([e])).rows.single;
    expect((tx.amountCents, tx.currency), (-1120, 'EUR'));
  });

  testWidgets('an account cannot take the name of another one', (t) async {
    await _show(
      t,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final a = (await context.db.watchAccounts().first).firstWhere((a) => a.name == 'Mine');
              if (context.mounted) editAccount(context, account: a);
            },
            child: const Text('edit'),
          ),
        ),
      ),
      (db, _) async {
        await t.tap(find.text('edit'));
        await _settle(t);
        // A bank sync moves the balance while the dialog is open.
        await t.runAsync(
          () => (db.update(
            db.accounts,
          )..where((a) => a.name.equals('Mine'))).write(const AccountsCompanion(balanceCents: Value(777))),
        );
        await t.enterText(find.byType(TextField).first, 'theirs');
        await t.tap(find.text('Save'));
        await _settle(t);
        expect(find.text('You already have an account called theirs'), findsOneWidget);
        expect((await t.runAsync(() => db.select(db.entries).getSingle()))!.account, 'Mine');

        await t.tap(find.text('edit'));
        await _settle(t);
        await t.runAsync(
          () => (db.update(
            db.accounts,
          )..where((a) => a.name.equals('Mine'))).write(const AccountsCompanion(balanceCents: Value(888))),
        );
        await t.enterText(find.byType(TextField).first, 'Daily');
        await t.tap(find.text('Save'));
        await _settle(t);
        final a = (await t.runAsync(() => (db.select(db.accounts)..where((a) => a.name.equals('Daily'))).getSingle()))!;
        expect(a.balanceCents, 888);
        expect((await t.runAsync(() => db.select(db.entries).getSingle()))!.account, 'Daily');

        // Two that have one name already: the number can still be changed.
        await t.runAsync(() => db.saveAccount(AccountsCompanion.insert(name: 'Mine', color: 0)));
        await t.runAsync(() => db.saveAccount(AccountsCompanion.insert(name: 'Mine', color: 0)));
        await t.tap(find.text('edit'));
        await _settle(t);
        await t.enterText(find.byType(TextField).at(1), '4321');
        await t.tap(find.text('Save'));
        await _settle(t);
        final numbers = (await t.runAsync(() => db.select(db.accounts).get()))!.map((a) => a.number);
        expect(numbers, contains('4321'));
      },
      seed: (db) async {
        await db.saveAccount(AccountsCompanion.insert(name: 'Mine', color: 0));
        await db.saveAccount(AccountsCompanion.insert(name: 'Theirs', color: 0));
        await _add(db, 100, account: 'Mine');
      },
    );
  });

  testWidgets('taxes per kind add up to the taxes total', (t) async {
    await _show(
      t,
      const YearPage(),
      (db, _) async {
        expect(find.text('€20.00'), findsWidgets);
        expect(find.text('€60.00'), findsNothing);
      },
      seed: (db) async => _split(
        db,
        await _add(db, 6000, kind: EntryKind.tax, category: 'Municipal tax', date: dateOnly(DateTime.now())),
        6000,
        ['Ann', 'Bob'],
      ),
    );
  });

  test('money at a broker is invested, not on a card', () async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.saveAccount(
      AccountsCompanion.insert(
        name: 'Broker',
        color: 0,
        kind: const Value('broker'),
        balanceCents: const Value(5000),
        balanceAt: Value(DateTime.now()),
      ),
    );
    final w = await computeNetWorth(db);
    expect((w.cards, w.investments, w.total), (0, 5000, 5000));
    await db.close();
  });

  testWidgets('removing a payment takes its wallet entry along, and Undo brings both back', (t) async {
    late SplitSettlement payment;
    await _show(
      t,
      Scaffold(
        body: Builder(
          builder: (context) =>
              TextButton(onPressed: () => removePayment(context, payment), child: const Text('remove')),
        ),
      ),
      (db, _) async {
        final store = SplitsStore.of(db);
        await t.tap(find.text('remove'));
        await _settle(t);
        expect(await t.runAsync(() => db.select(db.entries).get()), isEmpty);
        expect((await t.runAsync(store.read))!.settlements, isEmpty);
        await t.tap(find.text('Undo'));
        await _settle(t);
        final e = (await t.runAsync(() => db.select(db.entries).getSingle()))!;
        final back = (await t.runAsync(store.read))!.settlements.single;
        expect(back.entryGid, await t.runAsync(() => store.entryGid(e.id)));
      },
      seed: (db) async {
        final store = SplitsStore.of(db);
        final gid = await store.entryGid(
          await _add(db, 500, kind: EntryKind.income, category: 'Refund', note: 'Ann paid back'),
        );
        payment = SplitSettlement(
          id: 's',
          person: 'a',
          cents: 500,
          date: DateTime(2026, 12),
          incoming: true,
          entryGid: gid,
        );
        await store.update((b) => b.copyWith(people: [const SplitPerson('a', 'Ann')], settlements: [payment]));
      },
    );
  });

  test('a file that writes the month first is read that way, and days that do not exist are not made up', () {
    final r = parseBankExport('Date,Description,Amount\n03/04/2026,Shop,-1.00\n12/25/2026,Shop,-2.00');
    expect([for (final x in r.rows) x.date], [DateTime(2026, 3, 4), DateTime(2026, 12, 25)]);
    expect(parseDate('03/04/2026'), DateTime(2026, 4, 3));
    expect(parseDate('31-02-2026'), isNull);
  });

  test('a category for a whole merchant can be undone, rule and all', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final id = await _add(db, 100, category: 'Other', note: 'Cafe Blue');
    await (db.update(db.entries)..where((e) => e.id.equals(id))).write(
      const EntriesCompanion(source: Value('csv'), counterparty: Value('Cafe Blue')),
    );
    final e = await db.select(db.entries).getSingle();
    final done = await moveMerchant(db, name: 'Cafe Blue', key: merchantKey(e), category: 'Eating out');
    expect(done.changed, 1);
    expect((await db.select(db.entries).getSingle()).category, 'Eating out');
    await done.edit!.undo(db);
    expect((await db.select(db.entries).getSingle()).category, 'Other');
    expect(await db.select(db.categoryRules).get(), isEmpty);
    await db.close();
  });

  testWidgets('typing a known name offers it, and a tap fills in category and account', (t) async {
    await _show(
      t,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(onPressed: () => editEntry(context), child: const Text('add')),
        ),
      ),
      (db, _) async {
        await t.tap(find.text('add'));
        await _settle(t);
        await t.enterText(find.byType(TextField).at(0), '4.50');
        await t.enterText(find.byType(TextField).at(1), 'blu');
        await t.pump();
        await t.tap(find.widgetWithText(ActionChip, 'Cafe Blue'));
        await t.pump();
        expect(find.byType(ActionChip), findsNothing);
        await t.tap(find.widgetWithText(FilledButton, 'Add'));
        await _settle(t);
        final all = (await t.runAsync(() => db.watchAllEntries().first))!;
        final e = all.firstWhere((e) => e.amountCents == 450);
        expect((e.note, e.category, e.account), ('Cafe Blue', 'Eating out', 'Card'));
      },
      seed: (db) async {
        // Filed differently the first time: the latest one counts.
        await _add(db, 300, note: 'cafe blue', category: 'Other', date: addDays(DateTime.now(), -9));
        await _add(db, 300, note: 'Cafe Blue', account: 'Card', date: addDays(DateTime.now(), -2));
        await _add(db, 300, note: 'Train');
      },
    );
  });
}

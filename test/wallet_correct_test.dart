import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/balance_chart.dart';
import 'package:hub/apps/wallet/bank_import.dart';
import 'package:hub/apps/wallet/entry_undo.dart';
import 'package:hub/apps/wallet/insights.dart';
import 'package:hub/apps/wallet/investing_page.dart';
import 'package:hub/apps/wallet/planner_page.dart';
import 'package:hub/apps/wallet/split_follow.dart';
import 'package:hub/apps/wallet/transactions_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/money_alerts.dart';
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
    });
  });

  testWidgets('a day adds up your share of a split bill, not the whole bill', (t) async {
    await _show(t, const WalletPage(), (db, _) async {
      await t.scrollUntilVisible(find.text('Dinner'), 200, scrollable: _page());
      // The row keeps what the bank moved; the day says what it cost.
      expect(find.text('-€60.00'), findsOneWidget);
      expect(find.text('-€20.00'), findsOneWidget);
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
}

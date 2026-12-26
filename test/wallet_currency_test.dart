import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/apps/wallet/account_page.dart';
import 'package:hub/apps/wallet/bank_import.dart';
import 'package:hub/apps/wallet/import_preview.dart';
import 'package:hub/apps/wallet/investing_page.dart';
import 'package:hub/apps/wallet/net_worth_page.dart';
import 'package:hub/apps/wallet/transactions_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/core/automations.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/bank_provider.dart';
import 'package:hub/core/finance/currency_change.dart';
import 'package:hub/core/finance/finance_sync.dart';
import 'package:hub/core/finance/fx.dart';
import 'package:hub/core/finance/mcp_server.dart';
import 'package:hub/core/finance/secrets.dart';
import 'package:hub/core/finance/splits.dart';
import 'package:hub/core/finance/splits_store.dart';
import 'package:hub/core/finance/wallet_currency.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/shell/currency_choice.dart';

/// Made-up rates, the same every day: 1 euro in each.
const _rates = {'GBP': 0.8, 'USD': 1.25, 'JPY': 160.0, 'CHF': 0.95};
final _now = DateTime(2026, 12, 8, 12);

class _Bank implements BankProvider {
  _Bank(this.balance, this.payments);
  final BankBalance balance;
  final List<BankTransaction> payments;

  @override
  String get id => 'enablebanking';
  @override
  Future<List<BankBalance>> balances(String accountId) async => [balance];
  @override
  Future<List<BankTransaction>> transactions(String accountId, {required DateTime from}) async => payments;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

BankTransaction _pay(String id, int cents, String currency, {int day = 7}) => BankTransaction(
  id: id,
  date: DateTime(2026, 12, day, 9),
  cents: cents,
  currency: currency,
  description: 'Shop $id',
);

void main() {
  late AppDatabase db;
  late EcbRates offline;

  Future<void> rates([Iterable<String>? only]) => db.batch((b) {
    for (final MapEntry(key: c, value: r) in _rates.entries) {
      if (only == null || only.contains(c)) {
        b.insert(db.fxRates, FxRatesCompanion.insert(day: '2026-12-01', currency: c, rate: r));
      }
    }
  });

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    offline = EcbRates(db, client: MockClient((_) async => throw http.ClientException('no route')));
  });

  Future<FinConnection> link(String currency) async {
    final cid = await db
        .into(db.finConnections)
        .insert(FinConnectionsCompanion.insert(provider: 'enablebanking', institution: 'Test Bank'));
    await db
        .into(db.accounts)
        .insert(
          AccountsCompanion.insert(
            name: 'Main',
            color: 0,
            provider: const Value('enablebanking'),
            externalId: const Value('one'),
            connectionId: Value(cid),
            currency: Value(currency),
          ),
        );
    return (db.select(db.finConnections)..where((c) => c.id.equals(cid))).getSingle();
  }

  Future<int> fetch(FinConnection conn, BankBalance balance, List<BankTransaction> payments) => FinanceSync(
    db,
    secrets: FinanceSecrets(MemorySecretStore()),
    fx: offline,
    now: () => _now,
  ).syncBank(_Bank(balance, payments), conn);

  Future<Map<String, Entry>> entries() async => {for (final e in await db.select(db.entries).get()) e.note: e};
  Future<Account> main() async => (await db.select(db.accounts).get()).firstWhere((a) => a.name == 'Main');

  group('what a bank sends', () {
    tearDown(() => db.close());

    // €100 on the account, a payment of €10 and one of $25.
    for (final (wallet, balance, ten, dollars) in [
      ('EUR', 10000, 1000, 2000),
      ('GBP', 8000, 800, 1600),
      ('USD', 12500, 1250, 2500),
      ('JPY', 1600000, 160000, 320000),
      ('CHF', 9500, 950, 1900),
    ]) {
      test('is kept in the currency of the wallet: $wallet', () async {
        await rates();
        await db.writeSetting('currency', wallet);
        final conn = await link('EUR');
        expect(
          await fetch(conn, const BankBalance(cents: 10000, currency: 'EUR', type: 'CLBD'), [
            _pay('a', -1000, 'EUR'),
            _pay('b', -2500, 'USD'),
          ]),
          2,
        );
        final e = await entries();
        expect((await main()).balanceCents, balance);
        expect(e['Shop a']!.amountCents, ten);
        expect(e['Shop b']!.amountCents, dollars);
        // What the bank said stays beside it, unless it is the same.
        expect((e['Shop a']!.currency, e['Shop a']!.originalCents), ('EUR', wallet == 'EUR' ? null : 1000));
        expect((e['Shop b']!.currency, e['Shop b']!.originalCents), ('USD', wallet == 'USD' ? null : 2500));

        // The day before, the bank had €50 there: half of today's.
        await db
            .into(db.balanceSnapshots)
            .insert(BalanceSnapshotsCompanion.insert(account: 'Main', day: '2026-12-07', cents: 5000));
        final view = (await AccountView.load(db, (await main()).id, at: _now))!;
        expect(view.history.values.last, balance);
        expect(view.history.values[view.history.values.length - 2], balance ~/ 2);
        expect((await NetWorthView.load(db, at: _now)).series.latest, balance);

        // The next sync adds nothing twice.
        expect(
          await fetch(conn, const BankBalance(cents: 10000, currency: 'EUR', type: 'CLBD'), [
            _pay('a', -1000, 'EUR'),
            _pay('b', -2500, 'USD'),
          ]),
          0,
        );
      });
    }

    test('a wallet in euro is never marked or converted', () async {
      await rates();
      await fetch(await link('EUR'), const BankBalance(cents: 10000, currency: 'EUR', type: 'CLBD'), [
        _pay('a', -1000, 'EUR'),
        _pay('b', -2500, 'USD'),
        // The ECB has no rate for it: one to one, as it always was.
        _pay('c', -700, 'XXX'),
      ]);
      final before = await db.select(db.entries).get();
      expect(before.last.amountCents, 700);
      expect(await WalletCurrency(db, fx: offline).settle(imported: true), isTrue);
      expect(await db.select(db.entries).get(), before);
      expect(await db.readSettings(), isNot(contains(walletConvertedKey)));
    });

    test('without a rate a payment waits instead of coming in with the wrong amount', () async {
      await db.writeSetting('currency', 'GBP');
      final conn = await link('EUR');
      const balance = BankBalance(cents: 10000, currency: 'EUR', type: 'CLBD');
      expect(await fetch(conn, balance, [_pay('a', -1000, 'EUR'), _pay('own', -300, 'GBP')]), 1);
      expect((await entries()).keys, ['Shop own']);
      expect((await main()).balanceAt, isNull);
      await rates();
      expect(await fetch(conn, balance, [_pay('a', -1000, 'EUR'), _pay('own', -300, 'GBP')]), 1);
      expect((await entries())['Shop a']!.amountCents, 800);
      expect((await main()).balanceCents, 8000);
    });

    test('a payment typed before the bank had it keeps what the bank said beside it', () async {
      await rates();
      await db.writeSetting('currency', 'GBP');
      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 800,
          kind: EntryKind.expense,
          category: 'Groceries',
          note: const Value('Shop a'),
          account: const Value('Main'),
          date: DateTime(2026, 12, 7, 18),
        ),
      );
      await fetch(await link('EUR'), const BankBalance(cents: 1, currency: 'EUR', type: 'CLBD'), [
        _pay('a', -1000, 'EUR'),
      ]);
      final e = (await db.select(db.entries).get()).single;
      expect((e.source, e.amountCents, e.currency, e.originalCents), ('enablebanking', 800, 'EUR', 1000));
    });
  });

  group('choosing another currency', () {
    tearDown(() => db.close());

    Future<void> seed() async {
      await fetch(await link('EUR'), const BankBalance(cents: 10000, currency: 'EUR', type: 'CLBD'), [
        _pay('a', -3000, 'EUR'),
        _pay('b', -2500, 'USD'),
      ]);
      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 1234,
          kind: EntryKind.expense,
          category: 'Groceries',
          note: const Value('typed'),
          date: _now,
        ),
      );
    }

    for (final (to, thirty, dollars, balance) in [
      ('GBP', 2400, 1600, 8000),
      ('USD', 3750, 2500, 12500),
      ('JPY', 480000, 320000, 1600000),
      ('CHF', 2850, 1900, 9500),
    ]) {
      test('converts what the bank sent and leaves what was typed, and back again: $to', () async {
        await rates();
        await seed();
        final before = await db.select(db.entries).get();
        final change = WalletCurrency(db, fx: offline);
        expect(await change.change(to), isTrue);
        expect(await walletCurrency(db), to);
        final e = await entries();
        expect(e['Shop a']!.amountCents, thirty);
        expect(e['Shop b']!.amountCents, dollars);
        expect(e['typed']!.amountCents, 1234);
        expect((await main()).balanceCents, balance);
        final after = await db.select(db.entries).get();
        expect(await change.settle(imported: true), isTrue);
        expect(await db.select(db.entries).get(), after, reason: 'a second time changes nothing');
        expect(await change.change('EUR'), isTrue);
        expect(await db.select(db.entries).get(), before);
        expect((await main()).balanceCents, 10000);
      });
    }

    test('is refused without exchange rates, and nothing changes', () async {
      await rates(['USD']);
      await seed();
      final before = await db.select(db.entries).get();
      expect(await WalletCurrency(db, fx: offline).change('GBP'), isFalse);
      expect(await db.select(db.entries).get(), before);
      expect(await walletCurrency(db), 'EUR');
    });

    test('needs no rates while everything was typed', () async {
      expect(await WalletCurrency(db, fx: offline).change('GBP'), isTrue);
    });

    test(
      'money synced before this was right is put right, a file that did not say its currency is left alone',
      () async {
        await rates();
        await seed();
        await db
            .into(db.entries)
            .insert(
              EntriesCompanion.insert(
                amountCents: 500,
                kind: EntryKind.expense,
                category: 'Other',
                note: const Value('file'),
                date: _now,
                source: const Value('csv'),
                importKey: const Value('csv:Bank:1'),
              ),
            );
        await db.writeSetting('currency', 'GBP');
        expect(await WalletCurrency(db, fx: offline).settle(), isTrue);
        final e = await entries();
        expect(e['Shop a']!.amountCents, 2400);
        expect((e['file']!.amountCents, e['file']!.currency), (500, 'GBP'));
        expect((await main()).balanceCents, 8000);
      },
    );

    test('two at once convert the shares of a split bill only once', () async {
      await rates();
      await seed();
      final store = SplitsStore.of(db);
      final a = (await entries())['Shop a']!;
      final gid = (await store.entryGid(a.id))!;
      await store.update(
        (b) => SplitBook(
          people: b.people,
          settlements: b.settlements,
          records: [
            SplitRecord(
              id: 'r',
              entryGid: gid,
              date: _now,
              title: 'Dinner',
              totalCents: 3000,
              paidBy: splitMe,
              shares: const [SplitShare(splitMe, 1000), SplitShare('sam', 1000), SplitShare('kim', 1000)],
            ),
          ],
        ),
      );
      final change = WalletCurrency(db, fx: offline);
      await Future.wait([change.change('GBP'), change.settle(imported: true)]);
      final r = (await store.read()).records.single;
      expect(r.totalCents, 2400);
      expect(r.shares.map((s) => s.cents), [800, 800, 800]);
      expect((await entries())['Shop a']!.amountCents, 2400);
    });

    test('an amount the assistant corrects is in the currency of the wallet', () async {
      await rates();
      await seed();
      await WalletCurrency(db, fx: offline).change('GBP');
      final id = (await entries())['Shop a']!.id;
      await AgentAction('edit_entry', {'id': id, 'amount': 20}).apply(db, now: _now);
      final e = (await entries())['Shop a']!;
      expect((e.amountCents, e.currency, e.originalCents), (2000, 'GBP', null));
      await WalletCurrency(db, fx: offline).settle(imported: true);
      expect((await entries())['Shop a']!.amountCents, 2000);
    });
  });

  test('shares still add up after rounding to whole yen', () {
    final book = SplitBook(
      records: [
        SplitRecord(
          id: 'r',
          entryGid: 'g',
          date: _now,
          title: 'Dinner',
          totalCents: 1000,
          paidBy: splitMe,
          shares: const [SplitShare(splitMe, 334), SplitShare('sam', 333), SplitShare('kim', 333)],
        ),
      ],
    ).scaled({'g': 160.0}, (c) => wholeCoins(c, 'JPY'));
    final r = book.records.single;
    expect(r.totalCents, 160000);
    expect(r.shares.fold<int>(0, (t, s) => t + s.cents), 160000);
    expect(r.shares.every((s) => s.cents % 100 == 0), isTrue);
  });

  group('a file from the bank', () {
    tearDown(() => db.close());

    test('without a currency is in that of the wallet, with one it is converted', () async {
      await rates();
      await db.writeSetting('currency', 'GBP');
      final silent = parseBankExport('Date,Description,Amount\n2026-12-07,Coffee,-3.50');
      final rows = await prepareImport(db, silent.rows, currency: 'GBP');
      expect(rows.single.walletCents, -350);
      final says = parseBankExport('Date,Description,Amount,Currency\n2026-12-07,Hotel,-100.00,EUR');
      final hotel = await prepareImport(db, says.rows);
      expect(hotel.single.walletCents, -8000);
      await saveImport(db, [...rows, ...hotel]);
      final e = await entries();
      expect((e['Coffee']!.amountCents, e['Coffee']!.currency, e['Coffee']!.originalCents), (350, 'GBP', null));
      expect((e['Hotel']!.amountCents, e['Hotel']!.currency, e['Hotel']!.originalCents), (8000, 'EUR', 10000));

      // An export names the currency its amounts are in, so it comes back the same.
      final back = parseBankExport(transactionsToCsv([e['Hotel']!], currency: 'GBP')).rows.single;
      expect((back.amountCents, back.currency), (-8000, 'GBP'));
    });
  });

  group('the broker', () {
    Future<void> seed(String own, {bool balance = true}) async {
      final cid = await db
          .into(db.finConnections)
          .insert(FinConnectionsCompanion.insert(provider: 'trading212', institution: 'Trading 212'));
      await db
          .into(db.accounts)
          .insert(
            AccountsCompanion.insert(
              name: 'Broker',
              color: 0,
              provider: const Value('trading212'),
              kind: const Value('broker'),
              connectionId: Value(cid),
              currency: Value(own),
              balanceCents: Value(balance ? (own == 'EUR' ? 80000 : 100000) : 0),
              balanceAt: Value(balance ? _now : null),
            ),
          );
      await db
          .into(db.portfolioSnapshots)
          .insert(
            PortfolioSnapshotsCompanion.insert(
              provider: 'trading212',
              day: '2026-12-08',
              currency: Value(own),
              cashCents: 0,
              investedValueCents: 100000,
              costCents: 90000,
              unrealisedCents: 10000,
              realisedCents: 0,
            ),
          );
      await db
          .into(db.holdings)
          .insert(
            HoldingsCompanion.insert(name: 'Fund', kind: const Value('etf'), units: 1, investedCents: 5000, price: 50),
          );
    }

    Future<Map<String, dynamic>> portfolio() async {
      final r = await EmberFinanceMcpServer(db, now: () => _now).handleRequest({
        'id': 1,
        'method': 'tools/call',
        'params': {'name': 'get_portfolio', 'arguments': <String, dynamic>{}},
      });
      return jsonDecode((((r!['result'] as Map)['content'] as List).first as Map)['text'] as String)
          as Map<String, dynamic>;
    }

    test('an account in euro counts for pounds in a wallet in pounds', () async {
      await db.writeSetting('currency', 'GBP');
      await seed('EUR');
      final id = (await db.select(db.accounts).get()).firstWhere((a) => a.name == 'Broker').id;
      final v = (await AccountView.load(db, id, at: _now))!;
      expect(v.portfolio!.last, 80000);
      expect((await NetWorthView.load(db, at: _now)).series.latest, 85000);
      final p = await portfolio();
      expect((p['currency'], (p['summary'] as Map)['totalValueCents']), ('EUR', 85000));
      expect((p['summary'] as Map)['totalValueCurrency'], 'GBP');
      await db.close();
    });

    Future<void> show(WidgetTester t, Widget page) async {
      t.view.physicalSize = const Size(420, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final settings = AppSettings(db);
      await t.runAsync(settings.load);
      await t.pumpWidget(
        Hub(
          db: db,
          settings: settings,
          child: MaterialApp(theme: buildTheme(Brightness.light), home: page),
        ),
      );
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 150));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      }
      await t.pump(const Duration(milliseconds: 400));
    }

    Future<void> close(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 15));
      await t.runAsync(db.close);
    }

    for (final (wallet, total) in [('EUR', '€1,050.00'), ('GBP', '£850.00')]) {
      testWidgets('the total of Investing is in $wallet', (t) async {
        await t.runAsync(() async {
          await db.writeSetting('currency', wallet);
          await seed('EUR');
        });
        await show(t, const Scaffold(body: InvestingTab()));
        expect(find.textContaining(total, findRichText: true), findsWidgets);
        expect(find.textContaining('no exchange rate yet'), findsNothing);
        await close(t);
      });
    }

    testWidgets('and says what is not in it while the broker can not be converted', (t) async {
      await t.runAsync(() async {
        await db.writeSetting('currency', 'GBP');
        await seed('EUR', balance: false);
      });
      await show(t, const Scaffold(body: InvestingTab()));
      expect(find.textContaining('Without Trading 212, which is in EUR'), findsOneWidget);
      expect(find.textContaining('£50.00', findRichText: true), findsWidgets);
      await close(t);
    });

    testWidgets('Settings asks before it changes, and says no without rates', (t) async {
      await t.runAsync(() async {
        await seed('EUR');
      });
      await show(
        t,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => chooseCurrency(context, 'GBP', wallet: WalletCurrency(context.db, fx: offline)),
              child: const Text('Go'),
            ),
          ),
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 5; i++) {
          await t.pump(const Duration(milliseconds: 150));
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        }
        await t.pump(const Duration(milliseconds: 400));
      }

      await t.tap(find.text('Go'));
      await settle();
      expect(find.textContaining('10 stays 10'), findsOneWidget);
      await t.tap(find.text('Change'));
      await settle();
      expect(find.textContaining('Not changed'), findsOneWidget);
      expect(await t.runAsync(() => walletCurrency(db)), 'EUR');
      await close(t);
    });

    testWidgets('Wallet says so while old amounts are not converted', (t) async {
      await t.runAsync(() async {
        await seed('EUR');
        await db.writeSetting('currency', 'GBP');
        await db
            .into(db.balanceSnapshots)
            .insert(BalanceSnapshotsCompanion.insert(account: 'Broker', day: '2026-12-08', cents: 100000));
      });
      await show(t, const WalletPage());
      expect(find.textContaining('not in GBP yet'), findsOneWidget);
      await close(t);
    });
  });

  group('amounts as text', () {
    tearDown(() => db.close());

    test('typing them works in each currency', () {
      expect(parseMoney('£1,234.50'), 123450);
      expect(parseMoney(r'$1,234.50'), 123450);
      expect(parseMoney("CHF 1'234.50"), 123450);
      expect(parseMoney('¥1,500'), 150000);
      expect(parseMoney('¥120,000'), 12000000);
      expect(moneyInput(150000), '1500');
      expect(money(150000, 'JPY'), isNot(contains('.')));
    });

    for (final (currency, bill) in [('EUR', '€13'), ('GBP', '£13'), ('USD', r'$13'), ('JPY', '¥13'), ('CHF', 'CHF')]) {
      test('a notification has the sign of the wallet: $currency', () async {
        await db.writeSetting('currency', currency);
        await db.writeSetting('auto.bills', 'on');
        await db
            .into(db.subscriptions)
            .insert(
              SubscriptionsCompanion.insert(
                name: 'Netflix',
                amountCents: 1300,
                category: 'Streaming',
                kind: EntryKind.subscription,
                nextDate: DateTime(2026, 12, 9),
              ),
            );
        await db.writeSetting('auto.briefing', '08:00');
        final notes = await planAutomations(db, now: _now);
        final text = notes.map((n) => '${n.title} ${n.body}').where((x) => x.contains('Netflix')).join('\n');
        expect(text, contains(bill));
        expect(text, isNot(contains('.00')));
        if (currency != 'EUR') expect(text, isNot(contains('€')));
      });
    }
  });
}

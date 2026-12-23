import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/bank_link.dart';
import 'package:hub/core/finance/bank_provider.dart';
import 'package:hub/core/finance/booked_match.dart';
import 'package:hub/core/finance/enable_banking.dart';
import 'package:hub/core/finance/finance_sync.dart';
import 'package:hub/core/finance/fx.dart';
import 'package:hub/core/finance/secrets.dart';
import 'package:hub/core/finance/trading212.dart';
import 'package:hub/core/recently_deleted.dart';
import 'package:hub/core/sync/sync_engine.dart';

import 'core_sync_old.dart';
import 'sync_test.dart' show roundTrip, tick;

class _Bank implements BankProvider {
  _Bank(this.txs, {this.balance = const BankBalance(cents: 100000, currency: 'EUR', type: 'CLBD')});
  List<BankTransaction> txs;
  BankSession? session;
  BankBalance balance;

  @override
  String get id => 'enablebanking';
  @override
  Future<List<BankInstitution>> institutions(String country) async => [];
  @override
  Future<BankLinkStart> startLink({
    required BankInstitution institution,
    required String redirectUrl,
    required String state,
    required DateTime validUntil,
  }) async => const BankLinkStart('https://bank.example', 'a');
  @override
  Future<BankSession> completeLink(String code) async => session!;
  @override
  Future<String> sessionStatus(String sessionId) async => 'AUTHORIZED';
  @override
  Future<void> revoke(String sessionId) async {}
  @override
  Future<List<BankBalance>> balances(String accountId) async => [balance];
  @override
  Future<List<BankTransaction>> transactions(String accountId, {required DateTime from}) async => txs;
}

BankTransaction tx(String id, int cents, String desc, {DateTime? date, String who = '', String currency = 'EUR'}) =>
    BankTransaction(
      id: id,
      date: date ?? DateTime(2026, 12, 1),
      cents: cents,
      currency: currency,
      description: desc,
      counterparty: who,
    );

BankSession _session(String id, {List<BankAccountRef>? accounts}) => BankSession(
  id: id,
  institution: 'ABN AMRO',
  country: 'NL',
  validUntil: DateTime(2027, 6, 1),
  accounts: accounts ?? [BankAccountRef(id: '$id-cur', currency: 'EUR', iban: 'NL02 ABNA 0123 4567 89')],
);

void main() {
  late AppDatabase db;
  late EcbRates fx;
  var online = false;
  var now = DateTime(2026, 12, 8, 12);
  final secrets = FinanceSecrets(MemorySecretStore());

  EcbRates rates(AppDatabase db) => EcbRates(
    db,
    client: MockClient(
      (_) async => online
          ? http.Response('<x><Cube><Cube time="2026-12-01"><Cube currency="USD" rate="1.25"/></Cube></Cube></x>', 200)
          : http.Response('', 500),
    ),
  );

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    online = false;
    now = DateTime(2026, 12, 8, 12);
    fx = rates(db);
  });
  tearDown(() => db.close());

  BankLinker linker(AppDatabase db, _Bank bank) =>
      BankLinker(db, secrets: secrets, providerFactory: (_, _) => bank, now: () => now);
  Future<int> sync(_Bank bank, {AppDatabase? on}) async {
    final d = on ?? db;
    final conn = (await d.select(d.finConnections).get()).firstWhere((c) => c.provider == 'enablebanking');
    return FinanceSync(d, secrets: secrets, fx: rates(d), now: () => now).syncBank(bank, conn);
  }

  Future<List<Entry>> entries([AppDatabase? d]) => ((d ?? db).select(
    (d ?? db).entries,
  )..orderBy([(e) => OrderingTerm.asc(e.date), (e) => OrderingTerm.asc(e.id)])).get();
  Future<void> addSub(String name, int cents, DateTime next, {String account = 'ABN AMRO', int months = 1}) async {
    await db.delete(db.subscriptions).go();
    await db.saveSubscription(
      SubscriptionsCompanion.insert(
        name: name,
        amountCents: cents,
        kind: EntryKind.subscription,
        category: 'Other',
        nextDate: next,
        account: Value(account),
        periodMonths: Value(months),
      ),
    );
  }

  group('reconnecting a bank', () {
    test('keeps every payment once, also when it was disconnected in between', () async {
      final bank = _Bank([tx('a', -1250, 'Jumbo'), tx('b', -1250, 'Jumbo')]);
      await linker(db, bank).applySession(_session('s1'));
      expect(await sync(bank), 2);
      await linker(db, bank).applySession(_session('s2'));
      bank.txs = [...bank.txs, tx('c', -1250, 'Jumbo')];
      expect(await sync(bank), 1);
      expect(await sync(bank), 0);

      final conn = await db.select(db.finConnections).getSingle();
      await linker(db, bank).disconnect(conn);
      await linker(db, bank).applySession(_session('s3'));
      expect(await sync(bank), 0);
      expect(await entries(), hasLength(3));
    });

    test('a payment with the same reference on another account or day is a payment of its own', () async {
      final bank = _Bank([tx('1', -1250, 'Jumbo')]);
      await linker(db, bank).applySession(_session('s1'));
      await sync(bank);
      await linker(db, bank).applySession(_session('s2'));
      bank.txs = [tx('1', -900, 'Hema', date: DateTime(2026, 12, 4))];
      expect(await sync(bank), 1);
      await db.customStatement("UPDATE entries SET account = 'Revolut'");
      // The other side of a transfer, with the same reference.
      bank.txs = [tx('1', 1250, 'Own account')];
      await linker(db, bank).applySession(_session('s3'));
      expect(await sync(bank), 1);
      expect(await entries(), hasLength(3));
    });

    for (final old in ['', 'phone', 'laptop']) {
      test('nothing is lost, doubled or hidden on the other device${old.isEmpty ? '' : ' (old $old)'}', () async {
        final phoneDb = AppDatabase(NativeDatabase.memory());
        addTearDown(phoneDb.close);
        final laptop = old == 'laptop' ? OldSyncEngine(db) : SyncEngine(db);
        final phone = old == 'phone' ? OldSyncEngine(phoneDb) : SyncEngine(phoneDb);
        if (old.isNotEmpty) await useOldTriggers(old == 'phone' ? phoneDb : db);
        await laptop.setRole('server');
        await phone.setRole('client');
        final bank = _Bank([tx('a', -1250, 'Jumbo'), tx('b', -700, 'Hema')]);
        await linker(db, bank).applySession(_session('s1'));
        await sync(bank);
        await roundTrip(phone, laptop);
        await tick();
        await linker(db, bank).applySession(_session('s2'));
        bank.txs = [...bank.txs, tx('c', -300, 'Bakery')];
        await sync(bank);
        await roundTrip(phone, laptop);
        // The phone holds the bank key as well, and reads the same payments.
        expect(await sync(bank, on: phoneDb), 0);
        await tick();
        await roundTrip(phone, laptop);
        for (final d in [db, phoneDb]) {
          expect([for (final e in await entries(d)) e.amountCents], unorderedEquals([1250, 700, 300]));
        }
      });
    }

    test('two currencies on one IBAN stay on their own cards', () async {
      const eur = BankAccountRef(id: 'e1', currency: 'EUR', iban: 'LT12 3250 0000 0000 1111');
      const usd = BankAccountRef(id: 'u1', currency: 'USD', iban: 'LT12 3250 0000 0000 1111', name: 'Dollars');
      final bank = _Bank([]);
      await linker(db, bank).applySession(_session('s1', accounts: [eur, usd]));
      const eur2 = BankAccountRef(id: 'e2', currency: 'EUR', iban: 'LT12 3250 0000 0000 1111');
      const usd2 = BankAccountRef(id: 'u2', currency: 'USD', iban: 'LT12 3250 0000 0000 1111', name: 'Dollars');
      await linker(db, bank).applySession(_session('s2', accounts: [usd2, eur2]));
      final cards = {
        for (final a in await db.select(db.accounts).get())
          if (a.externalId != null) a.externalId: a.currency,
      };
      expect(cards, {'e2': 'EUR', 'u2': 'USD'});
    });
  });

  group('payments that are already there', () {
    late _Bank bank;
    setUp(() async {
      bank = _Bank([]);
      await linker(db, bank).applySession(_session('s1'));
    });

    test('a refund does not disappear into a payment of the same amount', () async {
      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 4000,
          kind: EntryKind.expense,
          category: 'Fun',
          account: const Value('ABN AMRO'),
          date: DateTime(2026, 12, 1),
        ),
      );
      bank.txs = [tx('r', 4000, 'Refund')];
      expect(await sync(bank), 1);
      bank.txs = [tx('r', 4000, 'Refund'), tx('p', -4000, 'Concert')];
      expect(await sync(bank), 0);
      expect({for (final e in await entries()) e.kind}, {EntryKind.expense, EntryKind.income});
      expect(await entries(), hasLength(2));
    });

    test('a deleted payment stays deleted, until it is brought back', () async {
      bank.txs = [tx('a', -1250, 'Jumbo'), tx('b', -1250, 'Jumbo')];
      await sync(bank);
      await (db.delete(db.entries)..where((e) => e.importKey.equals('eb:s1-cur:a'))).go();
      expect(await sync(bank), 0);
      await linker(db, bank).applySession(_session('s2'));
      expect(await sync(bank), 0);
      expect(await entries(), hasLength(1));
      await db.bringBack((await db.recentlyDeleted()).single);
      expect(await sync(bank), 0);
      expect(await entries(), hasLength(2));
    });

    test('a booked recurring payment and the bank become one, a few days and cents apart', () async {
      await addSub('Netflix', 1399, DateTime(2026, 11, 30));
      expect(await db.bookDueSubscriptions(now: now), 1);
      bank.txs = [tx('n', -1449, 'NETFLIX.COM 5521', date: DateTime(2026, 12, 2), who: 'Netflix International')];
      expect(await sync(bank), 0);
      expect(await sync(bank), 0);
      final e = (await entries()).single;
      expect((e.amountCents, e.date, e.note), (1449, DateTime(2026, 12, 2), 'Netflix'));
      expect(e.importKey, startsWith('sub:'));
      // Deleted by hand: it does not come back as a bank payment.
      await (db.delete(db.entries)..where((x) => x.id.equals(e.id))).go();
      expect(await sync(bank), 0);
      expect(await entries(), isEmpty);
    });

    test('another payment of the same amount and day stays apart', () async {
      await addSub('Netflix', 1399, DateTime(2026, 12, 1));
      await db.bookDueSubscriptions(now: now);
      bank.txs = [tx('s', -1399, 'Spotify AB'), tx('n', -1399, 'Netflix'), tx('m', -1399, 'Netflix')];
      expect(await sync(bank), 2);
      expect(await sync(bank), 0);
      expect(await entries(), hasLength(3));
    });

    test('the bank can come first', () async {
      bank.txs = [tx('n', -1449, 'Netflix', date: DateTime(2026, 11, 29)), tx('s', -1399, 'Spotify')];
      expect(await sync(bank), 2);
      await addSub('Netflix', 1399, DateTime(2026, 12, 1));
      expect(await db.bookDueSubscriptions(now: now), 0);
      final sub = await db.select(db.subscriptions).getSingle();
      expect(sub.nextDate, DateTime(2027, 1, 1));
      expect((await entries()).where((e) => e.subscriptionId == sub.id).single.amountCents, 1449);
      expect(await entries(), hasLength(2));
    });

    test('both devices book it, one has the bank: still one payment', () async {
      final phoneDb = AppDatabase(NativeDatabase.memory());
      addTearDown(phoneDb.close);
      final laptop = SyncEngine(db);
      final phone = SyncEngine(phoneDb);
      await laptop.setRole('server');
      await phone.setRole('client');
      await phoneDb.delete(phoneDb.subscriptions).go();
      await addSub('Netflix', 1399, DateTime(2026, 12, 1));
      await roundTrip(phone, laptop);
      await tick();
      await db.bookDueSubscriptions(now: now);
      bank.txs = [tx('n', -1449, 'Netflix')];
      await sync(bank);
      await phoneDb.bookDueSubscriptions(now: now);
      await tick();
      await roundTrip(phone, laptop);
      await tick();
      await roundTrip(phone, laptop);
      await sync(bank);
      expect(await entries(), hasLength(1));
      expect(await entries(phoneDb), hasLength(1));
      expect((await entries(phoneDb)).single.importKey, (await entries()).single.importKey);
    });

    test('names', () {
      expect(namesMatch('Basic-Fit', 'BASICFIT NEDERLAND'), isTrue);
      expect(namesMatch('Spotify Premium', 'Spotify AB P1234'), isTrue);
      expect(namesMatch('Car insurance', 'Health insurance BV'), isFalse);
      expect(namesMatch('', 'x'), isFalse);
      expect(closeAmount(98000, 100000), isTrue);
      expect(closeAmount(100, 150), isFalse);
    });
  });

  test('without exchange rates a foreign payment waits instead of counting one to one', () async {
    final bank = _Bank([
      tx('u', -12500, 'Hotel', currency: 'USD'),
      tx('e', -500, 'Coffee'),
    ], balance: const BankBalance(cents: 12500, currency: 'USD', type: 'CLBD'));
    await linker(db, bank).applySession(_session('s1'));
    expect(await sync(bank), 1);
    var acc = (await db.select(db.accounts).get()).firstWhere((a) => a.externalId != null);
    expect(acc.syncedAt, isNull);
    expect(acc.balanceCents, isNot(12500));
    expect(await fx.newestDay(), isNull);

    online = true;
    expect(await sync(bank), 1);
    expect((await entries()).map((e) => e.amountCents), unorderedEquals([10000, 500]));
    acc = (await db.select(db.accounts).get()).firstWhere((a) => a.externalId != null);
    expect((acc.balanceCents, acc.syncedAt), (10000, now));
  });

  test('a renamed Trading 212 card keeps its name and stays one card', () async {
    Trading212Client client() => Trading212Client(
      apiKey: 'k',
      apiSecret: 's',
      sleep: (_) async {},
      client: MockClient((r) async {
        final p = r.url.path;
        if (p.endsWith('/summary')) {
          return http.Response(
            jsonEncode({
              'currency': 'EUR',
              'totalValue': 100,
              'cash': {'availableToTrade': 100},
              'investments': {'currentValue': 0, 'totalCost': 0, 'unrealizedProfitLoss': 0, 'realizedProfitLoss': 0},
            }),
            200,
          );
        }
        return http.Response(p.endsWith('/positions') ? '[]' : '{"items": [], "nextPagePath": null}', 200);
      }),
    );
    final s = FinanceSync(db, secrets: secrets, fx: fx, now: () => now);
    await s.syncTrading212(client());
    await db.customStatement("UPDATE accounts SET name = 'Stocks' WHERE provider = 'trading212'");
    await db.customStatement("UPDATE balance_snapshots SET account = 'Stocks'");
    await s.syncTrading212(client());
    final cards = (await db.select(db.accounts).get()).where((a) => a.provider == 'trading212');
    expect(cards.single.name, 'Stocks');
    expect((await db.select(db.balanceSnapshots).get()).single.account, 'Stocks');
  });

  test('two equal payments without a reference are two payments', () {
    final row = {
      'transaction_amount': {'amount': '3.20', 'currency': 'EUR'},
      'credit_debit_indicator': 'DBIT',
      'booking_date': '2026-12-01',
      'remittance_information': ['Bus'],
    };
    final got = EnableBanking.parseAll([
      {...row, 'status': 'PDNG'},
      row,
      row,
      {...row, 'entry_reference': 'x'},
    ]).where((t) => t.booked).toList();
    expect(got.map((t) => t.id).toSet(), hasLength(3));
    // The first keeps the id it has always had.
    expect(got.first.id, EnableBanking.parseTransaction(row).id);
  });

  group('recurring payments at the end of the month', () {
    Future<List<DateTime>> days(DateTime start, List<DateTime> opened, {int months = 1}) async {
      await addSub('Gym', 2000, start, months: months);
      for (final d in opened) {
        await db.bookDueSubscriptions(now: d);
      }
      return [for (final e in await entries()) e.date];
    }

    test('the 31st comes back after February', () async {
      expect(await days(DateTime(2026, 1, 31), [for (var m = 2; m <= 6; m++) DateTime(2026, m, 2)]), [
        DateTime(2026, 1, 31),
        DateTime(2026, 2, 28),
        DateTime(2026, 3, 31),
        DateTime(2026, 4, 30),
        DateTime(2026, 5, 31),
      ]);
    });
    test('the 30th stays the 30th', () async {
      expect(await days(DateTime(2026, 1, 30), [for (var m = 2; m <= 6; m++) DateTime(2026, m, 2)]), [
        DateTime(2026, 1, 30),
        DateTime(2026, 2, 28),
        DateTime(2026, 3, 30),
        DateTime(2026, 4, 30),
        DateTime(2026, 5, 30),
      ]);
    });
    test('the 28th stays the 28th, also every two months', () async {
      expect(
        await days(DateTime(2025, 12, 28), [
          DateTime(2026, 1, 2),
          DateTime(2026, 3, 2),
          DateTime(2026, 5, 2),
        ], months: 2),
        [DateTime(2025, 12, 28), DateTime(2026, 2, 28), DateTime(2026, 4, 28)],
      );
    });
  });
}

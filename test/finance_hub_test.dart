import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:csv/csv.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/wallet/transactions_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/bank_provider.dart';
import 'package:hub/core/finance/categorize.dart';
import 'package:hub/core/finance/enable_banking.dart';
import 'package:hub/core/finance/finance_sync.dart';
import 'package:hub/core/finance/forecast.dart';
import 'package:hub/core/finance/fx.dart';
import 'package:hub/core/finance/mcp_server.dart';
import 'package:hub/core/finance/secrets.dart';
import 'package:hub/core/finance/trading212.dart';
import 'package:hub/core/finance/transfers.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:pointycastle/export.dart';

const _ecb = '''<?xml version="1.0" encoding="UTF-8"?>
<gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
  <gesmes:subject>Reference rates</gesmes:subject>
  <Cube>
    <Cube time="2026-12-07"><Cube currency="USD" rate="1.0500"/><Cube currency="GBP" rate="0.8400"/></Cube>
    <Cube time="2026-12-04"><Cube currency="USD" rate="1.0400"/></Cube>
  </Cube>
</gesmes:Envelope>''';

Map<String, dynamic> _order(int id, String side, double net, {String ticker = 'VUAA_EQ'}) => {
  'order': {
    'id': id,
    'side': side,
    'ticker': ticker,
    'currency': 'EUR',
    'createdAt': '2026-11-0${id % 9 + 1}T10:00:00Z',
    'instrument': {'ticker': ticker, 'name': 'S&P 500', 'isin': 'IE00BFMXXD54', 'currency': 'EUR'},
  },
  'fill': {
    'id': id * 10,
    'filledAt': '2026-11-0${id % 9 + 1}T10:00:05Z',
    'price': 100.0,
    'quantity': 2.0,
    'type': 'TRADE',
    'walletImpact': {
      'currency': 'EUR',
      'netValue': net,
      'realisedProfitLoss': side == 'SELL' ? 12.5 : 0,
      'taxes': [
        {'name': 'CURRENCY_CONVERSION_FEE', 'quantity': -0.15, 'currency': 'EUR'},
      ],
    },
  },
};

/// A fake Trading 212 server. [orders] is what the orders endpoint holds (newest first), served in pages of 2.
MockClient _t212({required List<Map<String, dynamic>> orders, List<int>? statuses, List<String>? calls}) {
  var n = 0;
  return MockClient((req) async {
    calls?.add(req.url.path);
    if (statuses != null && n < statuses.length) {
      final s = statuses[n++];
      if (s != 200) return http.Response('{}', s);
    }
    expect(req.method, 'GET');
    expect(req.headers['Authorization'], 'Basic ${base64.encode(utf8.encode('k:s'))}');
    switch (req.url.path) {
      case '/api/v0/equity/account/summary':
        return http.Response(
          jsonEncode({
            'currency': 'EUR',
            'totalValue': 1520.5,
            'cash': {'availableToTrade': 20.5, 'inPies': 0, 'reservedForOrders': 0},
            'investments': {
              'currentValue': 1500,
              'totalCost': 1400,
              'unrealizedProfitLoss': 100,
              'realizedProfitLoss': 12.5,
            },
          }),
          200,
        );
      case '/api/v0/equity/positions':
        return http.Response(
          jsonEncode([
            {
              'quantity': 15,
              'averagePricePaid': 93.33,
              'currentPrice': 100,
              'createdAt': '2026-01-02T09:00:00Z',
              'instrument': {'ticker': 'VUAA_EQ', 'name': 'S&P 500', 'isin': 'IE00BFMXXD54', 'currency': 'EUR'},
              'walletImpact': {'currency': 'EUR', 'currentValue': 1500, 'totalCost': 1400, 'unrealizedProfitLoss': 100},
            },
          ]),
          200,
        );
      case '/api/v0/equity/history/orders':
        final cursor = int.tryParse(req.url.queryParameters['cursor'] ?? '') ?? 0;
        final page = orders.skip(cursor).take(2).toList();
        final more = cursor + 2 < orders.length;
        return http.Response(
          jsonEncode({
            'items': page,
            'nextPagePath': more ? '/api/v0/equity/history/orders?limit=50&cursor=${cursor + 2}' : null,
          }),
          200,
        );
      case '/api/v0/equity/history/dividends':
        return http.Response(
          jsonEncode({
            'items': [
              {
                'reference': 'd1',
                'ticker': 'VUAA_EQ',
                'amount': 3.21,
                'amountInEuro': 3.21,
                'paidOn': '2026-11-20T00:00:00Z',
                'quantity': 15,
                'grossAmountPerShare': 0.25,
              },
            ],
            'nextPagePath': null,
          }),
          200,
        );
      case '/api/v0/equity/history/transactions':
        return http.Response(
          jsonEncode({
            'items': [
              {
                'reference': 't1',
                'type': 'DEPOSIT',
                'amount': 500,
                'currency': 'EUR',
                'dateTime': '2026-11-01T08:00:00Z',
              },
              {
                'reference': 't2',
                'type': 'INTEREST_ON_FREE_CASH',
                'amount': 0.12,
                'currency': 'EUR',
                'dateTime': '2026-11-30T08:00:00Z',
              },
            ],
            'nextPagePath': null,
          }),
          200,
        );
    }
    return http.Response('not found', 404);
  });
}

class _FakeBank implements BankProvider {
  _FakeBank(this.txs, {this.error});
  List<BankTransaction> txs;
  BankException? error;
  final froms = <DateTime>[];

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
  }) async => const BankLinkStart('https://bank', 'a');
  @override
  Future<BankSession> completeLink(String code) => throw UnimplementedError();
  @override
  Future<String> sessionStatus(String sessionId) async => 'AUTHORIZED';
  @override
  Future<void> revoke(String sessionId) async {}
  @override
  Future<List<BankBalance>> balances(String accountId) async {
    if (error != null) throw error!;
    return const [
      BankBalance(cents: 5000, currency: 'EUR', type: 'ITAV'),
      BankBalance(cents: 123456, currency: 'EUR', type: 'CLBD'),
    ];
  }

  @override
  Future<List<BankTransaction>> transactions(String accountId, {required DateTime from}) async {
    froms.add(from);
    return txs;
  }
}

void main() {
  test('amounts parse to cents without float drift', () {
    expect(toCents('12.3'), 1230);
    expect(toCents('-1250.00'), -125000);
    expect(toCents('0.005'), 1);
    expect(toCents(19.99), 1999);
    expect(toCents('7'), 700);
    expect(toCents(null), 0);
  });

  group('ECB rates', () {
    test('parse, store and convert with the last working day before', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final fx = EcbRates(db, client: MockClient((_) async => http.Response(_ecb, 200)));
      expect(await fx.refresh(), 2);
      expect(await fx.newestDay(), '2026-12-07');
      // Saturday Dec 5 uses Friday Dec 4.
      expect(await fx.rateOn('USD', DateTime(2026, 12, 5)), 1.04);
      expect(await fx.toEur(10500, 'USD', DateTime(2026, 12, 8)), 10000);
      expect(await fx.toEur(500, 'EUR', DateTime(2026, 12, 8)), 500);
      // Before anything stored: earliest known.
      expect(await fx.rateOn('USD', DateTime(2020)), 1.04);
      expect(await fx.rateOn('JPY', DateTime(2026, 12, 8)), isNull);
      await db.close();
    });

    test('falls back to Frankfurter mirror when ecb.europa.eu TLS fails', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final fx = EcbRates(
        db,
        client: MockClient((req) async {
          if (req.url.host == 'www.ecb.europa.eu') {
            throw const HandshakeException('CERTIFICATE_VERIFY_FAILED');
          }
          expect(req.url.host, 'api.frankfurter.dev');
          return http.Response(
            jsonEncode({
              'amount': 1.0,
              'base': 'EUR',
              'rates': {
                '2026-12-07': {'USD': 1.06, 'GBP': 0.835},
                '2026-12-08': {'USD': 1.05, 'GBP': 0.834},
              },
            }),
            200,
          );
        }),
      );
      expect(await fx.refresh(), 2);
      expect(await fx.newestDay(), '2026-12-08');
      expect(await fx.rateOn('USD', DateTime(2026, 12, 8)), 1.05);

      final single = EcbRates.parseFrankfurter(
        jsonEncode({
          'amount': 1.0,
          'base': 'EUR',
          'date': '2026-12-09',
          'rates': {'USD': 1.07},
        }),
      );
      expect(single['2026-12-09']?['USD'], 1.07);
      await db.close();
    });
  });

  group('Trading 212', () {
    test('parses summary, positions and every kind of history item', () async {
      final c = Trading212Client(
        apiKey: 'k',
        apiSecret: 's',
        client: _t212(orders: [_order(1, 'BUY', 200)]),
        sleep: (_) async {},
      );
      final s = await c.summary();
      expect(s.totalCents, 152050);
      expect(s.cashCents, 2050);
      expect(s.unrealisedCents, 10000);
      final p = (await c.positions()).single;
      expect(p.ticker, 'VUAA_EQ');
      expect(p.valueCents, 150000);
      final buy = T212Activity.fromOrder(_order(1, 'BUY', 200))!;
      expect(buy.kind, 'buy');
      expect(buy.amountCents, -20000);
      expect(buy.feeCents, 15);
      final sell = T212Activity.fromOrder(_order(2, 'SELL', 210))!;
      expect(sell.amountCents, 21000);
      expect(sell.realisedCents, 1250);
      final w = T212Activity.fromTransaction({
        'reference': 'x',
        'type': 'WITHDRAW',
        'amount': 50,
        'dateTime': '2026-11-01T00:00:00Z',
      });
      expect(w.kind, 'withdrawal');
      expect(w.amountCents, -5000);
    });

    test('spaces calls to the same endpoint and serves snapshots from cache', () async {
      final calls = <String>[];
      final waits = <Duration>[];
      var clock = DateTime(2026, 12, 8, 12);
      final c = Trading212Client(
        apiKey: 'k',
        apiSecret: 's',
        client: _t212(orders: [], calls: calls),
        now: () => clock,
        sleep: (d) async {
          waits.add(d);
          clock = clock.add(d);
        },
      );
      await c.summary();
      await c.summary(); // cached
      expect(calls.length, 1);
      clock = clock.add(const Duration(seconds: 31));
      await c.summary();
      expect(calls.length, 2);
      expect(waits, isEmpty);
      await c.orders();
      await c.orders();
      expect(waits.single, const Duration(seconds: 3));
    });

    test('backs off on HTTP 429 and then succeeds', () async {
      final waits = <Duration>[];
      final c = Trading212Client(
        apiKey: 'k',
        apiSecret: 's',
        client: _t212(orders: [], statuses: [429, 429, 200]),
        sleep: (d) async => waits.add(d),
      );
      expect((await c.positions()).length, 1);
      expect(waits, [const Duration(seconds: 2), const Duration(seconds: 4)]);
    });

    test('a bad key gives a plain message', () async {
      final c = Trading212Client(
        apiKey: 'k',
        apiSecret: 's',
        client: MockClient((_) async => http.Response('', 401)),
        sleep: (_) async {},
      );
      expect(c.summary, throwsA(isA<Trading212Exception>().having((e) => e.status, 'status', 401)));
    });

    test('sync stores account, positions and history once', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final orders = [_order(3, 'SELL', 210), _order(2, 'BUY', 200), _order(1, 'BUY', 200)];
      final sync = FinanceSync(db, secrets: FinanceSecrets(MemorySecretStore()), now: () => DateTime(2026, 12, 8, 12));
      Trading212Client client() => Trading212Client(
        apiKey: 'k',
        apiSecret: 's',
        client: _t212(orders: orders),
        sleep: (_) async {},
      );
      expect(await sync.syncTrading212(client()), 3 + 1 + 2);
      final acc = (await db.select(db.accounts).get()).firstWhere((a) => a.name == 'Trading 212');
      expect(acc.balanceCents, 152050);
      expect(acc.kind, 'broker');
      expect(acc.provider, 'trading212');
      expect((await db.select(db.brokerPositions).get()).single.quantity, 15);
      expect((await db.select(db.portfolioSnapshots).get()).single.day, '2026-12-08');
      // Second run: nothing new, nothing doubled.
      expect(await sync.syncTrading212(client()), 0);
      expect((await db.select(db.investActivity).get()).length, 6);
      expect((await db.select(db.accounts).get()).where((a) => a.name == 'Trading 212').length, 1);
      // A newer order shows up on the next run.
      orders.insert(0, _order(4, 'BUY', 100));
      expect(await sync.syncTrading212(client()), 1);
      await db.close();
    });
  });

  group('Enable Banking', () {
    final pem = File('test/fixtures/test_rsa_key.pem').readAsStringSync();

    test('signs an RS256 token Enable Banking can verify', () {
      final key = parseRsaPrivateKey(pem);
      final token = signJwt('app-123', key, 1765000000);
      final parts = token.split('.');
      final header = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[0]))));
      final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
      expect(header, {'typ': 'JWT', 'alg': 'RS256', 'kid': 'app-123'});
      expect(payload['aud'], 'api.enablebanking.com');
      expect(payload['exp'] - payload['iat'], 3600);
      final verifier = RSASigner(SHA256Digest(), '0609608648016503040201')
        ..init(false, PublicKeyParameter<RSAPublicKey>(RSAPublicKey(key.modulus!, key.publicExponent!)));
      final ok = verifier.verifySignature(
        Uint8List.fromList(utf8.encode('${parts[0]}.${parts[1]}')),
        RSASignature(base64Url.decode(base64Url.normalize(parts[2]))),
      );
      expect(ok, isTrue);
      // The same key pasted with literal \n (as in an .env file) still reads.
      expect(parseRsaPrivateKey(pem.replaceAll('\n', r'\n')).modulus, key.modulus);
    });

    test('maps transactions, pages through, and reads errors', () async {
      final seen = <String>[];
      final eb = EnableBanking(
        appId: 'app',
        privateKeyPem: pem,
        client: MockClient((req) async {
          seen.add(req.url.toString());
          expect(req.headers['Authorization'], startsWith('Bearer '));
          if (req.url.path.endsWith('/transactions')) {
            final first = req.url.queryParameters['continuation_key'] == null;
            return http.Response(
              jsonEncode({
                'transactions': [
                  {
                    'entry_reference': first ? 'r1' : 'r2',
                    'transaction_amount': {'amount': '12.50', 'currency': 'EUR'},
                    'credit_debit_indicator': 'DBIT',
                    'status': 'BOOK',
                    'booking_date': '2026-12-01',
                    'creditor': {'name': 'Albert Heijn 1234'},
                    'remittance_information': ['AH Amsterdam', 'Pas 123'],
                  },
                ],
                'continuation_key': first ? 'next' : null,
              }),
              200,
            );
          }
          if (req.url.path.endsWith('/balances')) {
            return http.Response(jsonEncode({'error': 'EXPIRED_SESSION', 'message': 'Session expired'}), 401);
          }
          return http.Response('{}', 404);
        }),
      );
      final txs = await eb.transactions('acc1', from: DateTime(2026, 11, 1));
      expect(txs.map((t) => t.id), ['r1', 'r2']);
      expect(txs.first.cents, -1250);
      expect(txs.first.counterparty, 'Albert Heijn 1234');
      expect(txs.first.description, 'AH Amsterdam Pas 123');
      expect(seen.first, contains('date_from=2026-11-01'));
      expect(seen.last, contains('continuation_key=next'));
      await expectLater(
        eb.balances('acc1'),
        throwsA(isA<BankException>().having((e) => e.consentGone, 'consentGone', isTrue)),
      );
    });

    test('a transaction without a reference gets a stable id', () {
      final t = {
        'transaction_amount': {'amount': '5.00', 'currency': 'EUR'},
        'credit_debit_indicator': 'CRDT',
        'booking_date': '2026-12-02',
        'debtor': {'name': 'Mum'},
      };
      final a = EnableBanking.parseTransaction(t);
      expect(a.id, EnableBanking.parseTransaction(t).id);
      expect(a.cents, 500);
      expect(a.description, 'Mum');
    });
  });

  group('bank sync', () {
    late AppDatabase db;
    late FinanceSync sync;
    late FinConnection conn;
    late int accId;
    final now = DateTime(2026, 12, 8, 12);

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      sync = FinanceSync(db, secrets: FinanceSecrets(MemorySecretStore()), now: () => now);
      final cid = await db
          .into(db.finConnections)
          .insert(
            FinConnectionsCompanion.insert(
              provider: 'enablebanking',
              institution: 'ABN AMRO',
              validUntil: Value(now.add(const Duration(days: 10))),
            ),
          );
      conn = await (db.select(db.finConnections)..where((c) => c.id.equals(cid))).getSingle();
      final abn = (await db.select(db.accounts).get()).firstWhere((a) => a.name == 'ABN AMRO');
      accId = abn.id;
      await (db.update(db.accounts)..where((a) => a.id.equals(abn.id))).write(
        AccountsCompanion(
          connectionId: Value(cid),
          externalId: const Value('uid-1'),
          provider: const Value('enablebanking'),
        ),
      );
    });
    tearDown(() => db.close());

    BankTransaction tx(String id, int cents, String desc, {DateTime? date, String who = ''}) => BankTransaction(
      id: id,
      date: date ?? DateTime(2026, 12, 1),
      cents: cents,
      currency: 'EUR',
      description: desc,
      counterparty: who,
    );

    test('stores new transactions, skips known ones and CSV twins, sets the balance', () async {
      // Imported from a CSV earlier, with the person's own category.
      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 4000,
          kind: EntryKind.expense,
          category: 'Eating out',
          account: const Value('ABN AMRO'),
          date: DateTime(2026, 12, 3),
          source: const Value('csv'),
        ),
      );
      final bank = _FakeBank([
        tx('a', -1250, 'Albert Heijn 1234 Amsterdam', who: 'Albert Heijn'),
        tx('b', 250000, 'Salaris december', who: 'Employer BV'),
        tx('c', -4000, 'Restaurant', date: DateTime(2026, 12, 3)),
      ]);
      expect(await sync.syncBank(bank, conn), 2);
      final entries = await db.select(db.entries).get();
      expect(entries.length, 3);
      final twin = entries.firstWhere((e) => e.amountCents == 4000);
      expect(twin.category, 'Eating out');
      expect(twin.source, 'enablebanking');
      final salary = entries.firstWhere((e) => e.amountCents == 250000);
      expect(salary.kind, EntryKind.income);
      final acc = (await db.select(db.accounts).get()).firstWhere((a) => a.id == accId);
      expect(acc.balanceCents, 123456); // the booked balance wins over the available one
      expect(acc.syncedAt, now);
      expect(bank.froms.single, now.subtract(const Duration(days: 365)));
      // Again: nothing new, and it asks only from a week before the last sync.
      expect(await sync.syncBank(bank, conn), 0);
      expect(bank.froms.last, now.subtract(const Duration(days: 7)));
      expect((await db.select(db.balanceSnapshots).get()).single.cents, 123456);
    });

    test('an ended consent marks the bank for reconnecting', () async {
      final bank = _FakeBank([], error: BankException(401, 'ended', code: 'EXPIRED_SESSION'));
      await expectLater(sync.syncBank(bank, conn), throwsA(isA<BankException>()));
      final c = await db.select(db.finConnections).getSingle();
      expect(c.status, 'expired');
      expect(needsAttention([c], now), hasLength(1));
    });

    test('a rate limit keeps the consent active', () async {
      final bank = _FakeBank([], error: BankException(429, 'slow down', code: 'ASPSP_RATE_LIMIT_EXCEEDED'));
      await expectLater(sync.syncBank(bank, conn), throwsA(isA<BankException>()));
      expect((await db.select(db.finConnections).getSingle()).status, 'active');
    });

    test('rules decide the category, the highest priority and longest match first', () async {
      await db.into(db.categoryRules).insert(CategoryRulesCompanion.insert(pattern: 'albert', category: 'Groceries'));
      await db
          .into(db.categoryRules)
          .insert(
            CategoryRulesCompanion.insert(
              pattern: 'albert heijn to go',
              category: 'Lunch',
              kind: const Value('expense'),
            ),
          );
      await db
          .into(db.categoryRules)
          .insert(
            CategoryRulesCompanion.insert(
              field: const Value('iban'),
              pattern: 'NL01 BANK 0000 0000 01',
              category: 'Savings',
              kind: const Value('transfer'),
              priority: const Value(10),
            ),
          );
      final c = await Categorizer.load(db);
      expect(c.classify(description: 'Albert Heijn 1234', counterparty: '', signedCents: -500).$2, 'Groceries');
      expect(c.classify(description: 'ALBERT HEIJN TO GO', counterparty: '', signedCents: -500).$2, 'Lunch');
      final t = c.classify(description: 'Albert', counterparty: '', signedCents: -500, iban: 'NL01BANK0000000001');
      expect(t, (EntryKind.transfer, 'Savings'));
    });
  });

  test('finance tables sync to the other device, exchange rates stay local', () async {
    final laptop = AppDatabase(NativeDatabase.memory());
    final phone = AppDatabase(NativeDatabase.memory());
    final sync = FinanceSync(laptop, secrets: FinanceSecrets(MemorySecretStore()), now: () => DateTime(2026, 12, 8));
    await sync.syncTrading212(
      Trading212Client(
        apiKey: 'k',
        apiSecret: 's',
        client: _t212(orders: [_order(1, 'BUY', 200)]),
        sleep: (_) async {},
      ),
    );
    await laptop.into(laptop.fxRates).insert(FxRatesCompanion.insert(day: '2026-12-07', currency: 'USD', rate: 1.05));
    final server = SyncEngine(laptop);
    final client = SyncEngine(phone);
    await server.apply(await client.collect(0));
    await client.apply(await server.collect(0));
    expect((await phone.select(phone.brokerPositions).get()).single.ticker, 'VUAA_EQ');
    expect((await phone.select(phone.investActivity).get()).length, 4);
    expect(
      (await phone.select(phone.accounts).get()).any((a) => a.name == 'Trading 212' && a.kind == 'broker'),
      isTrue,
    );
    expect(await phone.select(phone.fxRates).get(), isEmpty);
    await laptop.close();
    await phone.close();
  });

  group('Phase 4: transfers, dedup and CSV export', () {
    Entry mkEntry({
      required int id,
      required int cents,
      required EntryKind kind,
      required String account,
      required DateTime date,
      String category = 'Other',
      String note = '',
      String counterparty = '',
      String source = 'manual',
      bool locked = false,
      String currency = 'EUR',
      int? originalCents,
      String? importKey,
    }) => Entry(
      id: id,
      amountCents: cents,
      kind: kind,
      category: category,
      note: note,
      account: account,
      date: date,
      importKey: importKey,
      currency: currency,
      originalCents: originalCents,
      counterparty: counterparty,
      source: source,
      categoryLocked: locked,
    );

    test('detectTransfers matches opposite-sign entries across accounts within 3 days and 2% FX tolerance', () {
      final outSameDay = mkEntry(
        id: 1,
        cents: 50000,
        kind: EntryKind.expense,
        account: 'Bank A',
        date: DateTime(2026, 11, 10),
        note: 'Top up',
      );
      final inNextDay = mkEntry(
        id: 2,
        cents: 50000,
        kind: EntryKind.income,
        account: 'Bank B',
        date: DateTime(2026, 11, 11),
        note: 'Deposit',
      );
      final fxOut = mkEntry(
        id: 3,
        cents: 10000,
        kind: EntryKind.expense,
        account: 'Bank A',
        date: DateTime(2026, 11, 15),
        note: 'USD transfer',
      );
      final fxIn = mkEntry(
        id: 4,
        cents: 9900,
        kind: EntryKind.income,
        account: 'Bank C',
        date: DateTime(2026, 11, 17),
        currency: 'USD',
        originalCents: 10500,
        note: 'USD receive',
      );
      final tooLate = mkEntry(
        id: 5,
        cents: 20000,
        kind: EntryKind.expense,
        account: 'Bank A',
        date: DateTime(2026, 11, 1),
      );
      final tooLateIn = mkEntry(
        id: 6,
        cents: 20000,
        kind: EntryKind.income,
        account: 'Bank B',
        date: DateTime(2026, 11, 6),
      );
      final sameAccountOut = mkEntry(
        id: 7,
        cents: 3000,
        kind: EntryKind.expense,
        account: 'Bank A',
        date: DateTime(2026, 11, 20),
      );
      final sameAccountIn = mkEntry(
        id: 8,
        cents: 3000,
        kind: EntryKind.income,
        account: 'Bank A',
        date: DateTime(2026, 11, 20),
      );

      final res = detectTransfers(
        [outSameDay, inNextDay, fxOut, fxIn, tooLate, tooLateIn, sameAccountOut, sameAccountIn],
        fxToEur: {'USD': 0.945},
      );
      expect(res.pairs, hasLength(2));
      expect(res.matchedIds, {1, 2, 3, 4});
    });

    test('dedupEntries removes duplicates within 1 day and keeps bank/locked copy', () {
      final manual = mkEntry(
        id: 1,
        cents: 1450,
        kind: EntryKind.expense,
        account: 'Bank A',
        date: DateTime(2026, 12, 1),
        note: 'Corner Cafe!!',
        source: 'manual',
      );
      final bank = mkEntry(
        id: 2,
        cents: 1450,
        kind: EntryKind.expense,
        account: 'Bank A',
        date: DateTime(2026, 12, 2),
        note: 'corner   cafe',
        source: 'enablebanking',
      );
      final distinctDay = mkEntry(
        id: 3,
        cents: 1450,
        kind: EntryKind.expense,
        account: 'Bank A',
        date: DateTime(2026, 12, 5),
        note: 'Corner Cafe',
      );

      final res = dedupEntries([manual, bank, distinctDay]);
      expect(res.unique.map((e) => e.id), [2, 3]);
      expect(res.duplicates.map((e) => e.id), [1]);
    });

    test('transactionsToCsv encodes filtered rows with csv package', () {
      final rows = [
        mkEntry(
          id: 1,
          cents: 1250,
          kind: EntryKind.expense,
          account: 'Bank A',
          date: DateTime(2026, 12, 3),
          category: 'Groceries',
          note: 'Market, Central',
          counterparty: 'Fresh Market',
          source: 'enablebanking',
        ),
      ];
      final encoded = transactionsToCsv(rows);
      final decoded = csv.decode(encoded);
      expect(decoded, hasLength(2));
      expect(decoded.first.first, 'Date');
      expect(decoded[1][0], '2026-12-03');
      expect(decoded[1][3], '-12.50');
      expect(decoded[1][8], 'Market, Central');
    });
  });

  group('Phase 5: learnCategoryRule', () {
    test('learns override rule and updates unlocked entries without touching locked ones', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final unlockedId = await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 650,
          kind: EntryKind.expense,
          category: 'Other',
          note: const Value('Bean Roasters Amsterdam'),
          counterparty: const Value('Bean Roasters'),
          date: DateTime(2026, 12, 1),
          categoryLocked: const Value(false),
        ),
      );
      final lockedId = await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 1800,
          kind: EntryKind.expense,
          category: 'Shopping',
          note: const Value('Bean Roasters Gift'),
          counterparty: const Value('Bean Roasters'),
          date: DateTime(2026, 12, 2),
          categoryLocked: const Value(true),
        ),
      );

      final result = await learnCategoryRule(
        db,
        merchant: 'Bean Roasters',
        category: 'Eating out',
        kind: 'expense',
      );
      expect(result.ruleId, isNotNull);
      expect(result.updatedCount, 1);

      final all = await db.select(db.entries).get();
      expect(all.firstWhere((e) => e.id == unlockedId).category, 'Eating out');
      expect(all.firstWhere((e) => e.id == unlockedId).categoryLocked, isFalse);
      expect(all.firstWhere((e) => e.id == lockedId).category, 'Shopping');

      final cat = await Categorizer.load(db);
      expect(cat.classify(description: 'Bean Roasters #4', counterparty: '', signedCents: -400).$2, 'Eating out');
      await db.close();
    });
  });

  group('Phase 6: budgets, recurring detection, forecast and TWR', () {
    Entry mkEntry(int id, int cents, DateTime date, {String note = '', EntryKind kind = EntryKind.expense}) => Entry(
      id: id,
      amountCents: cents,
      kind: kind,
      category: kind == EntryKind.income ? 'Salary' : 'Groceries',
      note: note,
      account: 'Main Bank',
      date: date,
      currency: 'EUR',
      counterparty: note,
      source: 'enablebanking',
      categoryLocked: false,
    );

    test('budgetAlertLevel returns none below 80%, warn80 at 80-99%, over100 at 100%+', () {
      expect(budgetAlertLevel(0, 0), BudgetAlert.none);
      expect(budgetAlertLevel(7999, 10000), BudgetAlert.none);
      expect(budgetAlertLevel(8000, 10000), BudgetAlert.warn80);
      expect(budgetAlertLevel(9999, 10000), BudgetAlert.warn80);
      expect(budgetAlertLevel(10000, 10000), BudgetAlert.over100);
      expect(budgetAlertLevel(12500, 10000), BudgetAlert.over100);
    });

    test('parseCategoryBudgets and encodeCategoryBudgets round-trip cleanly', () {
      final raw = encodeCategoryBudgets({'Groceries': 35000, 'Eating out': 15000, 'Ignored': 0});
      final parsed = parseCategoryBudgets(raw);
      expect(parsed, {'Eating out': 15000, 'Groceries': 35000});
      expect(parseCategoryBudgets('not-json'), isEmpty);
    });

    test('detectRecurringPayments spots weekly, monthly, and yearly bills and rejects irregular amounts', () {
      final entries = [
        // Monthly streaming (3x, ~12.99)
        mkEntry(1, 1299, DateTime(2026, 9, 5), note: 'StreamCo'),
        mkEntry(2, 1299, DateTime(2026, 10, 5), note: 'StreamCo'),
        mkEntry(3, 1299, DateTime(2026, 11, 5), note: 'StreamCo'),
        // Weekly gym class (3x, 15.00)
        mkEntry(4, 1500, DateTime(2026, 11, 1), note: 'Swim Club'),
        mkEntry(5, 1500, DateTime(2026, 11, 8), note: 'Swim Club'),
        mkEntry(6, 1500, DateTime(2026, 11, 15), note: 'Swim Club'),
        // Yearly domain renewal (2x, 24.00)
        mkEntry(7, 2400, DateTime(2025, 11, 10), note: 'DomainHost'),
        mkEntry(8, 2400, DateTime(2026, 11, 10), note: 'DomainHost'),
        // Irregular grocery runs (>10% variance)
        mkEntry(9, 2000, DateTime(2026, 10, 1), note: 'Supermarket'),
        mkEntry(10, 8500, DateTime(2026, 11, 1), note: 'Supermarket'),
      ];

      final detected = detectRecurringPayments(entries);
      expect(detected.map((d) => (d.merchant, d.cadence)), [
        ('DomainHost', RecurringCadence.yearly),
        ('Swim Club', RecurringCadence.weekly),
        ('StreamCo', RecurringCadence.monthly),
      ]);
    });

    test('buildCashFlowForecast projects 1-3 months of income, bills, discretionary spend and ending balance', () {
      final now = DateTime(2026, 12, 8);
      final entries = [
        mkEntry(1, 30000, DateTime(2026, 10, 12), note: 'Shop'),
        mkEntry(2, 40000, DateTime(2026, 11, 14), note: 'Shop'),
        mkEntry(3, 20000, DateTime(2026, 12, 4), note: 'Shop'),
      ];
      final subs = [
        Subscription(
          id: 1,
          name: 'Salary',
          amountCents: 250000,
          kind: EntryKind.income,
          category: 'Salary',
          account: 'Main Bank',
          periodMonths: 1,
          nextDate: DateTime(2026, 12, 25),
          active: true,
        ),
        Subscription(
          id: 2,
          name: 'Rent',
          amountCents: 100000,
          kind: EntryKind.subscription,
          category: 'Rent',
          account: 'Main Bank',
          periodMonths: 1,
          nextDate: DateTime(2026, 12, 1),
          active: true,
        ),
      ];

      final forecast = buildCashFlowForecast(
        entries,
        subs,
        months: 3,
        currentBalanceCents: 500000,
        now: now,
      );
      expect(forecast, hasLength(3));
      // Usual other spending is the average of the full months, Oct (300) and Nov (400): 350.
      // December ends with 5000 + 2500 salary - 23 of 31 days of 350 (259.67) = 7240.33.
      // Net each month: 2500 - 1000 - 350 = +1150.
      expect(forecast[0].month, DateTime(2027, 1));
      expect(forecast[0].projectedIncomeCents, 250000);
      expect(forecast[0].recurringBillsCents, 100000);
      expect(forecast[0].discretionarySpendCents, 35000);
      expect(forecast[0].netCashFlowCents, 115000);
      expect(forecast[0].projectedEndingBalanceCents, 724033 + 115000);
      expect(forecast[2].projectedEndingBalanceCents, 724033 + 3 * 115000);
    });

    test('computeTimeWeightedReturn accounts for deposits and withdrawals across sub-periods', () {
      expect(computeTimeWeightedReturn(const [], const []), isNull);

      // Day 1: 1000 EUR. Day 2: +10% to 1100, then deposit +500 -> 1600.
      // Day 3: +10% to 1760, then withdraw -260 -> 1500.
      // Sub-period 1: (1600 - 500) / 1000 = 1.10. Sub-period 2: (1500 - (-260)) / 1600 = 1760 / 1600 = 1.10.
      // TWR = 1.10 * 1.10 - 1 = 0.21 (21%).
      final snaps = [
        const PortfolioSnapshot(
          id: 1,
          provider: 'trading212',
          day: '2026-11-01',
          currency: 'EUR',
          cashCents: 20000,
          investedValueCents: 80000,
          costCents: 80000,
          unrealisedCents: 0,
          realisedCents: 0,
        ),
        const PortfolioSnapshot(
          id: 2,
          provider: 'trading212',
          day: '2026-11-02',
          currency: 'EUR',
          cashCents: 70000,
          investedValueCents: 90000,
          costCents: 80000,
          unrealisedCents: 10000,
          realisedCents: 0,
        ),
        const PortfolioSnapshot(
          id: 3,
          provider: 'trading212',
          day: '2026-11-03',
          currency: 'EUR',
          cashCents: 24000,
          investedValueCents: 126000,
          costCents: 110000,
          unrealisedCents: 16000,
          realisedCents: 0,
        ),
      ];
      final activities = [
        InvestActivityData(
          id: 1,
          provider: 'trading212',
          externalId: 'dep-1',
          kind: 'deposit',
          date: DateTime(2026, 11, 2, 12),
          ticker: '',
          name: '',
          quantity: 0,
          price: 0,
          amountCents: 50000,
          currency: 'EUR',
          feeCents: 0,
        ),
        InvestActivityData(
          id: 2,
          provider: 'trading212',
          externalId: 'wd-1',
          kind: 'withdrawal',
          date: DateTime(2026, 11, 3, 12),
          ticker: '',
          name: '',
          quantity: 0,
          price: 0,
          amountCents: -26000,
          currency: 'EUR',
          feeCents: 0,
        ),
      ];

      final twr = computeTimeWeightedReturn(snaps, activities);
      expect(twr, isNotNull);
      expect(twr!, closeTo(0.21, 0.0001));
    });
  });

  group('Phase 7: EmberFinanceMcpServer', () {
    late AppDatabase db;
    late EmberFinanceMcpServer mcp;
    final now = DateTime(2026, 12, 8, 12);

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      mcp = EmberFinanceMcpServer(db, now: () => now);
      await db.writeSetting('currency', 'EUR');
      await db.writeSetting('wallet.target', '150000');
      await db.writeSetting(categoryBudgetsKey, encodeCategoryBudgets({'Groceries': 30000}));

      final abn = (await db.select(db.accounts).get()).firstWhere((a) => a.name == 'ABN AMRO');
      await (db.update(db.accounts)..where((a) => a.id.equals(abn.id))).write(
        AccountsCompanion(balanceCents: const Value(200000), balanceAt: Value(DateTime(2026, 12, 1))),
      );

      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 25000,
          kind: EntryKind.expense,
          category: 'Groceries',
          note: const Value('Fresh Market'),
          account: const Value('ABN AMRO'),
          date: DateTime(2026, 12, 4),
        ),
      );
      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 220000,
          kind: EntryKind.income,
          category: 'Salary',
          note: const Value('Monthly Salary'),
          account: const Value('ABN AMRO'),
          date: DateTime(2026, 12, 2),
        ),
      );
      await db.into(db.portfolioSnapshots).insert(
            PortfolioSnapshotsCompanion.insert(
              provider: 'trading212',
              day: '2026-12-01',
              cashCents: 10000,
              investedValueCents: 90000,
              costCents: 85000,
              unrealisedCents: 5000,
              realisedCents: 0,
            ),
          );
      await db.into(db.portfolioSnapshots).insert(
            PortfolioSnapshotsCompanion.insert(
              provider: 'trading212',
              day: '2026-12-08',
              cashCents: 10000,
              investedValueCents: 99000,
              costCents: 85000,
              unrealisedCents: 14000,
              realisedCents: 0,
            ),
          );
      await db.into(db.finConnections).insert(
            FinConnectionsCompanion.insert(
              provider: 'enablebanking',
              institution: 'ABN AMRO',
              country: const Value('NL'),
              externalId: const Value('session-ref-1'),
            ),
          );
      await db.into(db.syncRuns).insert(
            SyncRunsCompanion.insert(
              source: 'enablebanking:ABN AMRO',
              startedAt: DateTime(2026, 12, 8, 10),
              finishedAt: Value(DateTime(2026, 12, 8, 10, 1)),
              ok: const Value(true),
              added: const Value(2),
            ),
          );
    });

    tearDown(() => db.close());

    test('handles initialize, notifications/initialized, and lists every tool', () async {
      final init = await mcp.handleRequest({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2024-11-05'},
      });
      expect(init?['id'], 1);
      expect(init?['result']['serverInfo']['name'], 'ember-finance');

      final notif = await mcp.handleRequest({'jsonrpc': '2.0', 'method': 'notifications/initialized'});
      expect(notif, isNull);

      final list = await mcp.handleRequest({'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'});
      final tools = (list?['result']['tools'] as List).cast<Map<String, dynamic>>();
      expect(tools.map((t) => t['name']), [
        'get_overview',
        'list_accounts',
        'list_transactions',
        'spending_by_category',
        'list_budgets',
        'list_recurring',
        'get_portfolio',
        'get_cashflow_forecast',
        'get_payday_plan',
        'get_sync_status',
      ]);
    });

    test('executes the read-only tools and returns valid JSON without secrets', () async {
      Future<Map<String, dynamic>> call(String name, [Map<String, dynamic> args = const {}]) async {
        final res = await mcp.handleRequest({
          'jsonrpc': '2.0',
          'id': 10,
          'method': 'tools/call',
          'params': {'name': name, 'arguments': args},
        });
        expect(res?['error'], isNull);
        final result = res!['result'] as Map<String, dynamic>;
        expect(result['isError'], isFalse);
        final text = ((result['content'] as List).first as Map)['text'] as String;
        return jsonDecode(text) as Map<String, dynamic>;
      }

      final overview = await call('get_overview', {'month': '2026-12'});
      expect(overview['monthlyIncomeCents'], 220000);
      expect(overview['monthlySpendingCents'], 25000);

      final accounts = await call('list_accounts');
      expect((accounts['accounts'] as List).any((a) => a['name'] == 'ABN AMRO'), isTrue);

      final txs = await call('list_transactions', {'query': 'Market'});
      expect(txs['totalMatches'], 1);

      final cats = await call('spending_by_category', {'month': '2026-12'});
      expect((cats['categories'] as List).first['category'], 'Groceries');
      expect((cats['categories'] as List).first['amountCents'], 25000);

      final budgets = await call('list_budgets', {'month': '2026-12'});
      final grocBudget = (budgets['categoryBudgets'] as List).firstWhere((b) => b['category'] == 'Groceries');
      expect(grocBudget['alert'], 'warn80');

      final recurring = await call('list_recurring');
      expect(recurring.containsKey('configured'), isTrue);

      final portfolio = await call('get_portfolio');
      expect(portfolio['summary']['timeWeightedReturn'], closeTo(9.0, 0.01));

      final forecast = await call('get_cashflow_forecast', {'months': 2});
      expect(forecast['months'], hasLength(2));

      final syncStatus = await call('get_sync_status');
      final syncJson = jsonEncode(syncStatus);
      expect(syncStatus['connections'], hasLength(1));
      expect(syncStatus['recentSyncRuns'], hasLength(1));
      expect(syncJson.contains('session-ref-1'), isFalse);

      final unknown = await mcp.handleRequest({'jsonrpc': '2.0', 'id': 99, 'method': 'unknown/method'});
      expect(unknown?['error']['code'], -32601);
    });
  });
}

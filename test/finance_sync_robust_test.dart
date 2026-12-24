import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart'; // ignore: depend_on_referenced_packages
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/bank_link.dart';
import 'package:hub/core/finance/bank_provider.dart';
import 'package:hub/core/finance/finance_sync.dart';
import 'package:hub/core/finance/fx.dart';
import 'package:hub/core/finance/secrets.dart';
import 'package:hub/core/finance/trading212.dart';

final _now = DateTime(2026, 12, 8, 12);

class _Bank implements BankProvider {
  /// Accounts the bank refuses.
  final refused = <String>{};

  /// How far back it gives payments.
  int maxDays = 9999;
  final asked = <DateTime>[];
  int links = 0;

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
  Future<BankSession> completeLink(String code) async {
    links++;
    return BankSession(
      id: 's',
      institution: 'Test Bank',
      country: 'NL',
      validUntil: DateTime(2027, 6),
      accounts: const [BankAccountRef(id: 'one', currency: 'EUR')],
    );
  }

  @override
  Future<String> sessionStatus(String sessionId) async => 'AUTHORIZED';
  @override
  Future<void> revoke(String sessionId) async {}
  @override
  Future<List<BankBalance>> balances(String accountId) async => refused.contains(accountId)
      ? throw BankException(400, 'closed')
      : [const BankBalance(cents: 100, currency: 'EUR', type: 'CLBD')];
  @override
  Future<List<BankTransaction>> transactions(String accountId, {required DateTime from}) async {
    asked.add(from);
    if (_now.difference(from).inDays > maxDays) throw BankException(422, 'too far back');
    return [
      BankTransaction(id: 'p-$accountId', date: _now, cents: -500, currency: 'EUR', description: 'Coffee $accountId'),
    ];
  }
}

void main() {
  late AppDatabase db;
  late _Bank bank;
  late FinanceSecrets secrets;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    bank = _Bank();
    secrets = FinanceSecrets(MemorySecretStore());
  });
  tearDown(() => db.close());

  Future<FinConnection> link(List<String> ids, {DateTime? syncedAt}) async {
    final cid = await db
        .into(db.finConnections)
        .insert(FinConnectionsCompanion.insert(provider: 'enablebanking', institution: 'Test Bank'));
    for (final id in ids) {
      await db
          .into(db.accounts)
          .insert(
            AccountsCompanion.insert(
              name: 'Card $id',
              color: 0,
              provider: const Value('enablebanking'),
              externalId: Value(id),
              connectionId: Value(cid),
              syncedAt: Value(syncedAt),
            ),
          );
    }
    return db.select(db.finConnections).getSingle();
  }

  FinanceSync sync() => FinanceSync(db, secrets: secrets, now: () => _now);

  test('one account the bank refuses does not keep the others from syncing', () async {
    final conn = await link(['gone', 'fine']);
    bank.refused.add('gone');
    await expectLater(sync().syncBank(bank, conn), throwsA(isA<BankException>()));
    expect((await db.select(db.entries).get()).map((e) => e.account), ['Card fine']);
    expect((await db.select(db.finConnections).getSingle()).status, 'error');
  });

  test('an account linked again after half a year asks for what the bank still gives', () async {
    final conn = await link(['one'], syncedAt: DateTime(2026, 6, 1));
    bank.maxDays = 90;
    expect(await sync().syncBank(bank, conn), 1);
    expect(bank.asked, hasLength(2));
  });

  test('a run dated in the future does not stop the syncing', () async {
    await secrets.setTrading212('k', 's');
    await db
        .into(db.syncRuns)
        .insert(SyncRunsCompanion.insert(source: 'fx', startedAt: _now.add(const Duration(days: 400))));
    final offline = MockClient((_) async => throw http.ClientException('no route', Uri.parse('https://x/acc-1')));
    final result = await FinanceSync(
      db,
      secrets: secrets,
      fx: EcbRates(db, client: offline),
      now: () => _now,
      trading212Factory: (k, s, _) => Trading212Client(apiKey: k, apiSecret: s, client: offline),
    ).runIfDue(const Duration(hours: 1));
    expect(result, isNotNull);
    // And the log says it plainly, without addresses.
    expect(result!.errors.single, 'trading212: No connection. It will be tried again later.');
  });

  test('a connection that hangs gives up', () {
    fakeAsync((async) {
      final client = Trading212Client(
        apiKey: 'k',
        apiSecret: 's',
        client: MockClient((_) => Completer<http.Response>().future),
        now: () => _now,
      );
      Object? error;
      client.summary().then((_) {}, onError: (Object e) {
        error = e;
      });
      async.elapse(const Duration(minutes: 2));
      expect(error, isA<TimeoutException>());
    });
  });

  group('the address the bank sends people back to', () {
    Future<String?> open(String uri) async {
      BankLinker.lastResult.value = null;
      await finishBankLink(db, Uri.parse(uri), secrets: secrets, providerFactory: (_, _) => bank);
      return BankLinker.lastResult.value;
    }

    test('is only accepted with the state of the attempt started here', () async {
      await secrets.setEnableBanking('app', 'pem');
      expect(await open('ember://eb-callback?code=someoneelse&state=x'), contains('does not belong'));
      await secrets.setPendingLink('{"state":"mine"}');
      expect(await open('ember://eb-callback?code=someoneelse'), contains('does not belong'));
      expect(bank.links, 0);
      expect(await secrets.pendingLink(), isNotNull);
      expect(await open('ember://eb-callback?code=right-code&state=mine'), contains('is linked'));
      expect(bank.links, 1);
    });
  });
}

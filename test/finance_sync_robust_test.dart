import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart'; // ignore: depend_on_referenced_packages
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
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
  bool offline = false;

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
  }) async {
    states.add(state);
    return const BankLinkStart('https://bank.example', 'a');
  }

  /// The states sent along with each attempt.
  final states = <String>[];

  @override
  Future<BankSession> completeLink(String code) async {
    if (offline) throw http.ClientException('no route', Uri.parse('https://x/sessions'));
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
      client.summary().then(
        (_) {},
        onError: (Object e) {
          error = e;
        },
      );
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
      expect(
        await open('ember://eb-callback?code=someoneelse&state=x'),
        contains('No bank link is waiting on this device'),
      );
      await secrets.setPendingLink('{"state":"mine"}');
      expect(await open('ember://eb-callback?code=someoneelse'), contains('older attempt'));
      expect(bank.links, 0);
      expect(await secrets.pendingLink(), isNotNull);
      expect(await open('ember://eb-callback?code=right-code&state=mine'), contains('is linked'));
      expect(bank.links, 1);
    });

    const picked = BankInstitution(name: 'Test Bank', country: 'NL');

    test('still finishes the link after Android closed Ember behind the browser', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      FlutterSecureStorage.setMockInitialValues({});
      final dir = Directory.systemTemp.createTempSync('ember-link');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/hub.sqlite');

      // The first life: the phone's own secure storage and a database file.
      final first = AppDatabase(NativeDatabase(file));
      await FinanceSecrets().setEnableBanking('app', 'pem');
      final old = await first
          .into(first.finConnections)
          .insert(FinConnectionsCompanion.insert(provider: 'enablebanking', institution: 'Test Bank (old name)'));
      await BankLinker(first, providerFactory: (_, _) => bank).start(picked, reconnect: old);
      await first.close();

      // The second one knows nothing but what was stored, and starts with the bank's answer.
      final second = AppDatabase(NativeDatabase(file));
      addTearDown(second.close);
      BankLinker.lastResult.value = null;
      final back = Uri.parse('ember://eb-callback?code=right-code&state=${bank.states.single}');
      await finishBankLink(second, back, providerFactory: (_, _) => bank);
      expect(BankLinker.lastResult.value, contains('is linked'));
      expect((await second.select(second.finConnections).getSingle()).id, old);

      // Started from memory days later, Android hands over the same address: not an error.
      await finishBankLink(second, back, providerFactory: (_, _) => bank);
      expect(BankLinker.lastResult.value, isNull);
      expect(bank.links, 1);
    });

    test('says what to do with an older page, each time it is opened', () async {
      await secrets.setEnableBanking('app', 'pem');
      final linker = BankLinker(db, secrets: secrets, providerFactory: (_, _) => bank);
      await linker.start(picked);
      await linker.start(picked);
      final seen = <String>[];
      void listen() {
        if (BankLinker.lastResult.value case final m?) seen.add(m);
      }

      BankLinker.lastResult.value = null;
      BankLinker.lastResult.addListener(listen);
      addTearDown(() => BankLinker.lastResult.removeListener(listen));
      final stale = Uri.parse('ember://eb-callback?code=first-code&state=${bank.states.first}');
      for (var i = 0; i < 2; i++) {
        await finishBankLink(db, stale, secrets: secrets, providerFactory: (_, _) => bank);
      }
      expect(seen, [contains('older attempt'), contains('older attempt')]);
      expect(await open('ember://eb-callback?code=second-code&state=${bank.states.last}'), contains('is linked'));
    });

    test('opened twice at once uses the code once, and without internet it can be opened again', () async {
      await secrets.setEnableBanking('app', 'pem');
      await BankLinker(db, secrets: secrets, providerFactory: (_, _) => bank).start(picked);
      final back = 'ember://eb-callback?code=right-code&state=${bank.states.single}';
      bank.offline = true;
      expect(await open(back), contains('tap Open Ember to try again'));
      bank.offline = false;
      await Future.wait([open(back), open(back)]);
      expect(bank.links, 1);
      expect(BankLinker.lastResult.value, contains('is linked'));
    });

    test('works when the connection is gone, or there are two for the bank', () async {
      final linker = BankLinker(db, secrets: secrets, providerFactory: (_, _) => bank);
      final session = await bank.completeLink('x');
      final id = await linker.applySession(session, reconnect: 99);
      expect((await db.select(db.finConnections).getSingle()).id, id);
      final linked = await (db.select(db.accounts)..where((a) => a.externalId.equals('one'))).getSingle();
      expect(linked.connectionId, id);
      await db
          .into(db.finConnections)
          .insert(FinConnectionsCompanion.insert(provider: 'enablebanking', institution: 'Test Bank'));
      expect(await linker.applySession(session), id);
    });
  });
}

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/bank_link.dart';
import 'package:hub/core/finance/bank_provider.dart';
import 'package:hub/core/finance/secrets.dart';

class _Bank implements BankProvider {
  _Bank(this.session);
  BankSession session;
  final started = <(String, String, DateTime)>[];
  bool revoked = false;

  @override
  String get id => 'enablebanking';
  @override
  Future<List<BankInstitution>> institutions(String country) async => [
    const BankInstitution(name: 'Revolut', country: 'LT', maxConsentDays: 365),
    const BankInstitution(name: 'ABN AMRO', country: 'NL', maxConsentDays: 90),
  ];
  @override
  Future<BankLinkStart> startLink({
    required BankInstitution institution,
    required String redirectUrl,
    required String state,
    required DateTime validUntil,
  }) async {
    started.add((institution.name, redirectUrl, validUntil));
    return BankLinkStart('https://bank.example/auth?state=$state', 'a1');
  }

  @override
  Future<BankSession> completeLink(String code) async => session;
  @override
  Future<String> sessionStatus(String sessionId) async => 'AUTHORIZED';
  @override
  Future<void> revoke(String sessionId) async => revoked = true;
  @override
  Future<List<BankBalance>> balances(String accountId) async => [
    BankBalance(cents: accountId.endsWith('sav') ? 500000 : 123400, currency: 'EUR', type: 'CLBD'),
  ];
  @override
  Future<List<BankTransaction>> transactions(String accountId, {required DateTime from}) async => [
    BankTransaction(
      id: '$accountId-1',
      date: DateTime(2026, 12, 1),
      cents: -2500,
      currency: 'EUR',
      description: 'Jumbo',
    ),
  ];
}

BankSession _abn(String id) => BankSession(
  id: id,
  institution: 'ABN AMRO',
  country: 'NL',
  validUntil: DateTime(2027, 6, 1),
  accounts: [
    BankAccountRef(id: '$id-cur', currency: 'EUR', iban: 'NL02 ABNA 0123 4567 89', cashAccountType: 'CACC'),
    BankAccountRef(id: '$id-sav', currency: 'EUR', iban: 'NL02ABNA0987654321', cashAccountType: 'SVGS'),
  ],
);

void main() {
  late AppDatabase db;
  late FinanceSecrets secrets;
  late _Bank bank;
  final now = DateTime(2026, 12, 8, 12);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    secrets = FinanceSecrets(MemorySecretStore());
    await secrets.setEnableBanking('app', 'pem');
    bank = _Bank(_abn('s1'));
  });
  tearDown(() => db.close());

  BankLinker linker() => BankLinker(db, secrets: secrets, providerFactory: (_, _) => bank, now: () => now);

  test('reads the code from the app link, the return page address, or a pasted code', () {
    expect(BankLinker.parseReturn('ember://eb-callback?code=abc123def&state=s1'), ('abc123def', 's1'));
    expect(BankLinker.parseReturn('https://kapnistos.github.io/Personal-apk/eb-callback?code=9f8e7d6c-5b4a&state=x'), (
      '9f8e7d6c-5b4a',
      'x',
    ));
    expect(BankLinker.parseReturn('  9f8e7d6c-5b4a-3210  '), ('9f8e7d6c-5b4a-3210', null));
    expect(BankLinker.parseReturn('hello there'), isNull);
    expect(BankLinker.parseReturn(''), isNull);
  });

  test('start asks for at most 180 days and the bank\'s own limit, and remembers the attempt', () async {
    await linker().start(const BankInstitution(name: 'Revolut', country: 'LT', maxConsentDays: 365));
    await linker().start(const BankInstitution(name: 'ABN AMRO', country: 'NL', maxConsentDays: 90));
    expect(bank.started[0].$2, BankLinker.redirectUrl);
    expect(bank.started[0].$3, now.add(const Duration(days: 180)));
    expect(bank.started[1].$3, now.add(const Duration(days: 90)));
    final pending = jsonDecode((await secrets.pendingLink())!) as Map;
    expect(pending['bank'], 'ABN AMRO');
    expect(pending['state'], hasLength(32));
  });

  test('a link puts the current account on the bank\'s card and adds a card for savings', () async {
    final msg = await linker().complete('code');
    expect(msg, contains('ABN AMRO is linked: 2 accounts, 2 transactions'));
    final accounts = await db.select(db.accounts).get();
    final abn = accounts.firstWhere((a) => a.name == 'ABN AMRO');
    expect(abn.externalId, 's1-cur');
    expect(abn.provider, 'enablebanking');
    expect(abn.number, '6789');
    expect(abn.balanceCents, 123400);
    final sav = accounts.firstWhere((a) => a.name == 'ABN AMRO Savings');
    expect(sav.kind, 'savings');
    expect(sav.number, '4321');
    final conn = await db.select(db.finConnections).getSingle();
    expect(conn.externalId, 's1');
    expect(conn.validUntil, DateTime(2027, 6, 1));
    expect(await secrets.pendingLink(), isNull);
    // The other cards stay as they were.
    expect(accounts.firstWhere((a) => a.name == 'Revolut').provider, '');
  });

  test('reconnecting renews the same connection and cards', () async {
    await linker().complete('code');
    final conn = await db.select(db.finConnections).getSingle();
    bank.session = _abn('s2');
    await linker().start(
      const BankInstitution(name: 'ABN AMRO', country: 'NL'),
      reconnect: conn.id,
    );
    await linker().complete('code2');
    final conns = await db.select(db.finConnections).get();
    expect(conns.single.externalId, 's2');
    final linked = (await db.select(db.accounts).get()).where((a) => a.provider == 'enablebanking').toList();
    expect(linked.map((a) => a.externalId), unorderedEquals(['s2-cur', 's2-sav']));
    expect(linked.map((a) => a.name), unorderedEquals(['ABN AMRO', 'ABN AMRO Savings']));
  });

  test('an approval from an older attempt is refused', () async {
    await linker().start(const BankInstitution(name: 'ABN AMRO', country: 'NL'));
    expect(() => linker().complete('code', state: 'not-the-one'), throwsA(isA<BankException>()));
  });

  test('a second currency gets its own card', () async {
    bank.session = BankSession(
      id: 'r1',
      institution: 'Revolut',
      country: 'LT',
      validUntil: DateTime(2027, 6, 1),
      accounts: const [
        BankAccountRef(id: 'r-eur', currency: 'EUR', iban: 'LT12 3250 0000 0000 1111'),
        BankAccountRef(id: 'r-usd', currency: 'USD', iban: 'LT12 3250 0000 0000 2222'),
      ],
    );
    await linker().applySession(bank.session);
    final accounts = await db.select(db.accounts).get();
    expect(accounts.firstWhere((a) => a.name == 'Revolut').externalId, 'r-eur');
    expect(accounts.firstWhere((a) => a.name == 'Revolut USD').currency, 'USD');
  });

  test('disconnecting ends the consent and keeps the cards and transactions', () async {
    await linker().complete('code');
    final conn = await db.select(db.finConnections).getSingle();
    await linker().disconnect(conn);
    expect(bank.revoked, isTrue);
    expect(await db.select(db.finConnections).get(), isEmpty);
    final abn = (await db.select(db.accounts).get()).firstWhere((a) => a.name == 'ABN AMRO');
    expect(abn.provider, '');
    expect(abn.connectionId, isNull);
    expect((await db.select(db.entries).get()).where((e) => e.source == 'enablebanking'), hasLength(2));
  });

  test('the return address must match what the Enable Banking application lists', () {
    const url = BankLinker.redirectUrl;
    expect(BankLinker.pickRedirect(const []), url);
    expect(BankLinker.pickRedirect(const ['https://localhost:8789/eb-callback', url]), url);
    expect(BankLinker.pickRedirect(const ['$url/']), '$url/');
    expect(
      () => BankLinker.pickRedirect(const ['https://kapnistos.github.io/personal-apk/eb-callback']),
      throwsA(isA<BankException>().having((e) => e.message, 'message', contains('capital P'))),
    );
    expect(
      () => BankLinker.pickRedirect(const ['https://example.org/back']),
      throwsA(isA<BankException>().having((e) => e.message, 'message', contains(url))),
    );
  });

  test('checking the setup without a key says what to do', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final checks = await BankLinker(db, secrets: FinanceSecrets(MemorySecretStore())).checkSetup();
    expect(checks.single.$1, isFalse);
    expect(checks.single.$2, contains('Enable Banking key'));
  });
}

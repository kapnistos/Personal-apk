import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/analysis_page.dart';
import 'package:hub/apps/wallet/transactions_page.dart';
import 'package:hub/apps/wallet/wallet_model.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/own_transfers.dart';
import 'package:hub/core/finance/transfers.dart' show normalizeEntryDescription;
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

Entry _e(
  int id,
  int cents,
  EntryKind kind,
  String account,
  DateTime date, {
  String note = '',
  String counterparty = '',
  String? mark,
  String category = 'Other',
}) => Entry(
  id: id,
  amountCents: cents,
  kind: kind,
  category: category,
  note: note,
  account: account,
  date: date,
  currency: 'EUR',
  counterparty: counterparty,
  source: 'enablebanking',
  categoryLocked: false,
  transferMark: mark,
);

void main() {
  final d = DateTime(2026, 11, 10);

  tearDown(() => excludeOwnTransfers = true);

  test('ABN AMRO to Revolut pairs and leaves both sides out of the month', () {
    final entries = [
      _e(1, 20000, EntryKind.expense, 'ABN AMRO', d, note: 'To Revolut'),
      _e(2, 20000, EntryKind.income, 'Revolut', d.add(const Duration(days: 1))),
      _e(3, 4500, EntryKind.expense, 'Revolut', d, note: 'Albert Heijn', category: 'Groceries'),
      _e(4, 150000, EntryKind.income, 'ABN AMRO', d, note: 'Salary', category: 'Salary'),
    ];
    expect(findOwnTransfers(entries), {1, 2});
    final s = MonthSummary(entries);
    expect(s.income, 150000);
    expect(s.out, 4500);
    expect(s.byCategory, {'Groceries': 4500});
    expect(s.ownTransfers, 20000);
  });

  test('new accounts and names count at once for entries looked at before', () {
    final entries = [
      _e(1, 20000, EntryKind.expense, 'Revolut', d, counterparty: 'ABN AMRO Bank N.V.'),
      _e(2, 5000, EntryKind.income, 'Revolut', d, counterparty: 'J. Janssen'),
    ];
    const banks = {'revolut': 'revolut', 'card': 'abnamro'};
    expect(findOwnTransfers(entries), isEmpty);
    expect(findOwnTransfers(entries, hints: TransferHints(institutions: Map.of(banks))), {1});
    expect(
      findOwnTransfers(
        entries,
        hints: TransferHints(institutions: Map.of(banks), ownNames: ['Jan Janssen']),
      ),
      {1, 2},
    );
    expect(findOwnTransfers(entries), isEmpty);
  });

  test('switching it off counts own transfers as income and spending again', () {
    final entries = [_e(1, 20000, EntryKind.expense, 'ABN AMRO', d), _e(2, 20000, EntryKind.income, 'Revolut', d)];
    excludeOwnTransfers = false;
    final s = MonthSummary(entries);
    expect(s.income, 20000);
    expect(s.out, 20000);
    expect(ownTransferIds(entries), isEmpty);
    // Labels still say what it is.
    expect(findOwnTransfers(entries), {1, 2});
  });

  test("the person's own choice wins both ways", () {
    final entries = [
      _e(1, 20000, EntryKind.expense, 'ABN AMRO', d, mark: TransferMark.not),
      _e(2, 20000, EntryKind.income, 'Revolut', d),
      _e(3, 900, EntryKind.expense, 'ABN AMRO', d, mark: TransferMark.own),
      _e(4, 5000, EntryKind.income, 'Eurobank', d, mark: TransferMark.iban),
    ];
    expect(findOwnTransfers(entries), {3, 4});
    expect(isOwnTransfer(entries[0]), isFalse);
    expect(isOwnTransfer(entries[2]), isTrue);
    final s = MonthSummary(entries);
    expect(s.out, 20000);
    expect(s.income, 20000);
  });

  test('incoming top-ups count, an outgoing phone top-up does not', () {
    final entries = [
      _e(1, 5000, EntryKind.income, 'Revolut', d, note: 'Top-Up by *1234'),
      _e(2, 1000, EntryKind.expense, 'Revolut', d, note: 'Lebara top up'),
      _e(3, 3000, EntryKind.expense, 'ABN AMRO', d, note: 'Naar eigen rekening'),
    ];
    expect(findOwnTransfers(entries), {1, 3});
  });

  test("the person's name as banks show it, but not a relative with the same surname", () {
    const hints = TransferHints(ownNames: ['Jane Doe']);
    final entries = [
      _e(1, 30000, EntryKind.income, 'Eurobank', d, counterparty: 'DOE J'),
      _e(2, 30000, EntryKind.income, 'ABN AMRO', d, counterparty: 'Mary Doe'),
      _e(3, 12000, EntryKind.expense, 'ABN AMRO', d, counterparty: 'Jane Doe'),
    ];
    expect(findOwnTransfers(entries, hints: hints), {1, 3});
  });

  test("a payment to another of the person's banks counts, its own bank's fee does not", () {
    const hints = TransferHints(
      institutions: {'abn amro': 'abnamro', 'revolut': 'revolut', 'trading 212': 'trading212'},
    );
    final entries = [
      _e(1, 10000, EntryKind.expense, 'ABN AMRO', d, counterparty: 'Revolut Bank UAB'),
      _e(2, 25000, EntryKind.expense, 'ABN AMRO', d, counterparty: 'Trading 212 UK Ltd'),
      _e(3, 300, EntryKind.expense, 'ABN AMRO', d, counterparty: 'ABN AMRO Bank N.V.'),
      _e(4, 800, EntryKind.expense, 'ABN AMRO', d, counterparty: 'Ingenico'),
    ];
    expect(findOwnTransfers(entries, hints: hints), {1, 2});
    expect(brandKey('ABN AMRO Bank N.V.'), 'abnamro');
    expect(brandKey('Trading 212 UK Ltd'), 'trading212');
  });

  test('descriptions compare without accents, capitals and punctuation', () {
    expect(normalizeEntryDescription('  ABN AMRO Bank N.V. '), 'abn amro bank n v');
    expect(normalizeEntryDescription('Top-Up by *1234'), 'top up by 1234');
    expect(normalizeEntryDescription('ΜΕΤΑΦΟΡΆ σε ίδιο'), 'μεταφορα σε ιδιο');
    expect(normalizeEntryDescription('Café *Zoë* €5'), 'café zoë 5');
    expect(normalizeEntryDescription('--'), '');
  });

  test('an IBAN is recognised by the last four digits of an own account', () {
    expect(isOwnIban('NL91 ABNA 0417 1643 00', {'4300'}), isTrue);
    expect(isOwnIban('NL91ABNA0417164300', {'1111'}), isFalse);
    expect(isOwnIban('4300', {'4300'}), isFalse);
  });

  test('a database marks, unmarks and remembers the choice; the scan sees pairs across months', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final out = await db.addEntry(
      EntriesCompanion.insert(
        amountCents: 20000,
        kind: EntryKind.expense,
        category: 'Other',
        account: const Value('ABN AMRO'),
        date: DateTime(2026, 10, 31),
      ),
    );
    await db.addEntry(
      EntriesCompanion.insert(
        amountCents: 20000,
        kind: EntryKind.income,
        category: 'Other',
        account: const Value('Revolut'),
        date: DateTime(2026, 11, 1),
      ),
    );
    await refreshOwnTransfers(db);
    final november = await db.watchEntries(DateTime(2026, 11), DateTime(2026, 12)).first;
    // Only the incoming half is in November, yet it is still known as a transfer.
    expect(MonthSummary(november).income, 0);

    final row = (await db.select(db.entries).get()).firstWhere((e) => e.id == out);
    await setTransferMark(db, row, false);
    await refreshOwnTransfers(db);
    expect((await db.select(db.entries).get()).firstWhere((e) => e.id == out).transferMark, TransferMark.not);
    expect(MonthSummary(await db.watchEntries(DateTime(2026, 11), DateTime(2026, 12)).first).income, 20000);

    await db.writeSetting(ownTransfersKey, 'off');
    await refreshOwnTransfers(db);
    expect(excludeOwnTransfers, isFalse);
    await db.close();
  });

  test('a version 6 database gains the transfer mark column', () async {
    final dir = Directory.systemTemp.createTempSync('hub');
    final file = File('${dir.path}/hub.db');
    File('test/fixtures/v6.db').copySync(file.path);
    final db = AppDatabase(NativeDatabase(file));
    final cols = await db.customSelect('PRAGMA table_info(entries)').get();
    expect(cols.map((c) => c.read<String>('name')), contains('transfer_mark'));
    // Existing rows keep everything and are left for Ember to decide.
    final rows = await db.select(db.entries).get();
    expect(rows.every((e) => e.transferMark == null), isTrue);
    await db.close();
    dir.deleteSync(recursive: true);
  });

  testWidgets('TransactionsPage & AnalysisPage toggle own transfers on and off live', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => excludeOwnTransfers = true);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await tester.runAsync(() async {
      await settings.load();
      final now = DateTime.now();
      final day = DateTime(now.year, now.month, 10);
      await db.saveAccount(AccountsCompanion.insert(name: 'ABN AMRO', color: 0xFF00857A));
      await db.saveAccount(AccountsCompanion.insert(name: 'Revolut', color: 0xFF191C1F));
      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 25000,
          kind: EntryKind.expense,
          category: 'Other',
          account: const Value('ABN AMRO'),
          note: const Value('Transfer to Revolut'),
          date: day,
        ),
      );
      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 25000,
          kind: EntryKind.income,
          category: 'Other',
          account: const Value('Revolut'),
          note: const Value('Top-Up from ABN'),
          date: day,
        ),
      );
      await refreshOwnTransfers(db);
    });

    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(theme: buildTheme(Brightness.light), home: const TransactionsPage()),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 200));

    // Excluded by default: Expense filter hides the outgoing own transfer.
    expect(find.text('Own transfers left out'), findsOneWidget);
    await tester.tap(find.text('Expense'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Transfer to Revolut'), findsNothing);

    // Turning leaving them out OFF counts them under Expense and updates chip label.
    await tester.tap(find.text('Own transfers left out'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 200));
    expect(settings.leaveOutOwnTransfers, isFalse);
    expect(find.text('Own transfers counted'), findsOneWidget);
    expect(find.text('Transfer to Revolut'), findsOneWidget);

    // AnalysisPage reflects the on/off state and allows toggling back on.
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(theme: buildTheme(Brightness.light), home: const AnalysisPage()),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('counted in totals.'), findsOneWidget);
    await tester.tap(find.text('Own transfers counted'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 200));
    expect(settings.leaveOutOwnTransfers, isTrue);
    expect(find.textContaining('left out of totals.'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });
}

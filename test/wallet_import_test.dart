import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/bank_import.dart';
import 'package:hub/apps/wallet/import_preview.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';

const _revolut =
    'Type,Product,Started Date,Completed Date,Description,Amount,Fee,Currency,State,Balance\n'
    'CARD_PAYMENT,Current,2026-12-01 10:00:00,2026-12-02 10:00:00,Coffee Corner,-3.50,0.00,EUR,COMPLETED,100\n'
    'CARD_PAYMENT,Current,2026-12-01 10:00:00,2026-12-02 10:00:00,Coffee Corner,-3.50,0.00,EUR,COMPLETED,96.5\n'
    'CARD_PAYMENT,Current,2026-12-03 10:00:00,2026-12-03 10:00:00,Diner NYC,-20.00,0.00,USD,COMPLETED,80\n';

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<List<Entry>> entries() => (db.select(db.entries)).get();
  Future<void> rate(String cur, double r) =>
      db.into(db.fxRates).insert(FxRatesCompanion.insert(day: '2026-12-01', currency: cur, rate: r));

  group('reading files', () {
    test('two identical rows are two payments, and the first keeps its old key', () {
      final rows = parseBankExport(_revolut).rows;
      expect(rows[0].key, 'revolut:2026-12-01 10:00:00:-3.50:Coffee Corner');
      expect(rows[1].key, '${rows[0].key}#2');
    });

    test('the currency is read', () {
      expect(parseBankExport(_revolut).rows.map((r) => r.currency), ['EUR', 'EUR', 'USD']);
      const csv = 'Date;Description;Amount;Currency\n01-12-2026;Shop;-5,00;GBP\n';
      expect(parseBankExport(csv).rows.single.currency, 'GBP');
      expect(parseBankExport(csv).currencyKnown, isTrue);
    });

    test('ING says "Af" or "Bij" in a column of its own', () {
      const csv =
          'Datum;Naam / Omschrijving;Rekening;Tegenrekening;Code;Af Bij;Bedrag (EUR);Mutatiesoort;Mededelingen\n'
          '20261201;Bakker;X;Y;BA;Af;12,50;Betaalautomaat;\n'
          '20261202;Werkgever;X;Y;OV;Bij;1000,00;Overschrijving;\n';
      expect(parseBankExport(csv).rows.map((r) => r.amountCents), [-1250, 100000]);
      expect(parseBankExport(csv).currencyKnown, isFalse);
    });

    test('a Debit/credit column gives the sign and is not an amount', () {
      const csv =
          'Date,Value date,Description,Debit/credit,Amount\n2026-12-01,2026-12-02,Shop,Debit,12.50\n'
          '2026-12-02,2026-12-02,Job,Credit,99.00\n';
      expect(parseBankExport(csv).rows.map((r) => r.amountCents), [-1250, 9900]);
    });

    test('separate debit and credit columns still work', () {
      const csv = 'Date,Description,Debit,Credit\n2026-12-01,Shop,12.50,\n2026-12-02,Job,,99.00\n';
      expect(parseBankExport(csv).rows.map((r) => r.amountCents), [-1250, 9900]);
    });
  });

  group('adding', () {
    test('importing the same file again adds nothing and does not fail', () async {
      await rate('USD', 1.25);
      final txs = parseBankExport(_revolut).rows;
      expect(await saveImport(db, await prepareImport(db, txs)), 3);
      final again = await prepareImport(db, txs);
      expect(again.map((r) => r.state).toSet(), {ImportState.imported});
      expect(await saveImport(db, again), 0);
      expect(await entries(), hasLength(3));
    });

    test('insertEntries leaves out a key that is there and says how many it added', () async {
      EntriesCompanion row(String key) => EntriesCompanion.insert(
        amountCents: 100,
        kind: EntryKind.expense,
        category: 'Other',
        date: DateTime(2026, 12),
        importKey: Value(key),
      );
      expect(await db.insertEntries([row('csv:a')]), 1);
      expect(await db.insertEntries([row('csv:a'), row('csv:b')]), 1);
    });

    test('another currency is converted and keeps its own amount', () async {
      await rate('USD', 1.25);
      await saveImport(db, await prepareImport(db, parseBankExport(_revolut).rows));
      final e = (await entries()).singleWhere((e) => e.note == 'Diner NYC');
      expect((e.amountCents, e.currency, e.originalCents, e.source), (1600, 'USD', 2000, 'csv'));
    });

    test('without a rate the row stays out instead of counting as euros', () async {
      final rows = await prepareImport(db, parseBankExport(_revolut).rows);
      expect(rows.last.state, ImportState.noRate);
      expect(rows.last.picked, isFalse);
      expect(await saveImport(db, rows), 2);
    });

    test('a row the bank link already brought in is found, once', () async {
      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 350,
          kind: EntryKind.expense,
          category: 'Eating out',
          note: const Value('COFFEE CORNER EINDHOVEN'),
          account: const Value('Revolut'),
          date: DateTime(2026, 12, 2),
          source: const Value('enablebanking'),
        ),
      );
      final rows = await prepareImport(db, parseBankExport(_revolut).rows);
      expect(rows.map((r) => r.state).take(2), [ImportState.match, ImportState.fresh]);
      expect(rows.first.picked, isFalse);
    });

    test('the file goes into the account that was picked', () async {
      final rows = await prepareImport(db, parseBankExport(_revolut).rows, accounts: {'Revolut': 'Daily card'});
      await saveImport(db, rows, accounts: {'Revolut': 'Daily card'});
      expect((await entries()).map((e) => e.account).toSet(), {'Daily card'});
    });
  });

  testWidgets('the preview shows what is new and adds only what is ticked', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = AppSettings(db);
    await tester.runAsync(() async {
      await settings.load();
      await rate('USD', 1.25);
    });
    int? added;
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => added = await Navigator.of(context)
                  .push<int>(MaterialPageRoute(builder: (_) => ImportPreviewPage(result: parseBankExport(_revolut)))),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tester.tap(find.text('go'));
    await settle();
    expect(tester.takeException(), isNull);
    expect(find.text('3 new'), findsOneWidget);
    await tester.tap(find.text('Coffee Corner').first);
    await tester.pump();
    await tester.tap(find.text('Add 2 transactions'));
    await settle();
    expect(added, 2);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/duplicates_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/duplicates.dart';
import 'package:hub/core/finance/splits.dart';
import 'package:hub/core/finance/splits_store.dart';
import 'package:hub/core/settings.dart';

var _id = 0;
Entry _e(
  String note,
  int cents,
  DateTime date, {
  EntryKind kind = EntryKind.expense,
  String source = 'manual',
  String? key,
  String account = 'Main',
  String category = 'Groceries',
}) => Entry(
  id: ++_id,
  amountCents: cents,
  kind: kind,
  category: category,
  note: note,
  account: account,
  date: date,
  importKey: key,
  currency: 'EUR',
  counterparty: '',
  source: source,
  categoryLocked: false,
);

void main() {
  final day = DateTime(2026, 12, 10);

  group('finding', () {
    test('typed in and synced a few days later; the bank row stays', () {
      final typed = _e('Bakery', 1250, day, account: '');
      final bank = _e('BAKERY DE HOEK 123', 1250, DateTime(2026, 12, 13), source: 'enablebanking', key: 'eb:1');
      final p = findDuplicates([typed, bank]).single;
      expect((p.keep, p.drop), (bank, typed));
    });

    test('booked from a recurring item and by the bank', () {
      final sub = _e('Netflix', 1399, day, key: 'sub:x:2026-12-10');
      final bank = _e('NETFLIX.COM Amsterdam', 1399, day, source: 'enablebanking', key: 'eb:2');
      expect(findDuplicates([sub, bank]).single.keep, bank);
    });

    test('what is not a duplicate', () {
      Entry bank(String n, {int cents = 500, String key = 'eb:3', DateTime? date, String account = 'Main'}) =>
          _e(n, cents, date ?? day, source: 'enablebanking', key: key, account: account);
      final typed = _e('Coffee', 500, day);
      // Two rows of one bank are two payments.
      expect(findDuplicates([bank('Coffee'), bank('Coffee', key: 'eb:4')]), isEmpty);
      expect(findDuplicates([typed, bank('Coffee', cents: 501)]), isEmpty);
      expect(findDuplicates([typed, bank('Coffee', date: DateTime(2026, 12, 15))]), isEmpty);
      expect(findDuplicates([typed, bank('Coffee', account: 'Other card')]), isEmpty);
      expect(findDuplicates([typed, bank('Book shop')]), isEmpty);
      expect(findDuplicates([typed, _e('Coffee', 500, day, kind: EntryKind.income, source: 'csv')]), isEmpty);
    });

    test('an entry is in one pair, and a pair that was turned down stays away', () {
      final a = _e('Coffee', 500, day);
      final b = _e('Coffee', 500, day, source: 'enablebanking', key: 'eb:5');
      final c = _e('Coffee', 500, DateTime(2026, 12, 11), source: 'enablebanking', key: 'eb:6');
      final p = findDuplicates([a, b, c]).single;
      expect(p.keep, b);
      expect(findDuplicates([a, b], notThese: {p.key}), isEmpty);
    });
  });

  group('merging', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() async {
      SplitsStore.of(db).dispose();
      await db.close();
    });

    Future<DuplicatePair> seed() async {
      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 1250,
          kind: EntryKind.expense,
          category: 'Eating out',
          note: const Value('Bakery'),
          date: day,
          categoryLocked: const Value(true),
        ),
      );
      await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 1250,
          kind: EntryKind.expense,
          category: 'Other',
          note: const Value('BAKERY 123'),
          account: const Value('Main'),
          date: DateTime(2026, 12, 12),
          source: const Value('enablebanking'),
          importKey: const Value('eb:9'),
        ),
      );
      return findDuplicates(await db.select(db.entries).get()).single;
    }

    test('one entry stays with the chosen category, and undo brings both back', () async {
      final pair = await seed();
      final before = await db.select(db.entries).get();
      final undo = await mergeDuplicate(db, pair);
      final one = (await db.select(db.entries).get()).single;
      expect((one.importKey, one.category, one.account, one.categoryLocked), ('eb:9', 'Eating out', 'Main', true));
      await undo();
      expect(await db.select(db.entries).get(), before);
    });

    test('a split moves to the entry that stays, and back', () async {
      final pair = await seed();
      final store = SplitsStore.of(db);
      final from = await store.entryGid(pair.drop.id), to = await store.entryGid(pair.keep.id);
      await store.update(
        (b) => b.putRecord(
          SplitRecord(
            id: 'r',
            entryGid: from,
            date: day,
            title: 'Bread',
            totalCents: 1250,
            paidBy: splitMe,
            shares: const [SplitShare(splitMe, 625), SplitShare('x', 625)],
          ),
        ),
      );
      final undo = await mergeDuplicate(db, pair);
      expect((await store.read()).records.single.entryGid, to);
      await undo();
      expect((await store.read()).records.single.entryGid, await store.entryGid(pair.drop.id));
    });
  });

  testWidgets('nothing is merged until Merge is tapped, and Keep both is remembered', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    final now = DateTime.now();
    await tester.runAsync(() async {
      await settings.load();
      for (final bank in [false, true]) {
        await db.addEntry(
          EntriesCompanion.insert(
            amountCents: 1250,
            kind: EntryKind.expense,
            category: 'Groceries',
            note: const Value('Bakery'),
            date: DateTime(now.year, now.month, now.day),
            source: Value(bank ? 'enablebanking' : 'manual'),
            importKey: Value(bank ? 'eb:1' : null),
          ),
        );
      }
    });
    await tester.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: const MaterialApp(home: DuplicatesPage()),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await settle();
    expect(find.text('Merge'), findsOneWidget);
    expect((await tester.runAsync(() => db.select(db.entries).get()))!, hasLength(2));
    await tester.tap(find.text('Keep both'));
    await settle();
    expect(find.text('No duplicates found'), findsOneWidget);
    expect(settings.raw(notDuplicatesKey), '1-2');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 15));
    await tester.runAsync(db.close);
  });
}

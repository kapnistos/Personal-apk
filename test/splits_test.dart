import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/splits_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/splits.dart';
import 'package:hub/core/finance/splits_store.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

import 'finance_demo.dart';

SplitRecord _rec(String id, String paidBy, List<SplitShare> shares, {String? gid, DateTime? date, int? total}) =>
    SplitRecord(
      id: id,
      entryGid: gid,
      date: date ?? DateTime(2026, 3, 1),
      title: 'Dinner',
      totalCents: total ?? shares.fold(0, (a, s) => a + s.cents),
      paidBy: paidBy,
      shares: shares,
    );

int _sum(List<SplitShare> s) => s.fold(0, (a, x) => a + x.cents);

void main() {
  group('splitting', () {
    test('equal split puts the odd cents on the payer', () {
      final s = splitEqual(1000, ['a', splitMe, 'b'], payer: splitMe);
      expect(_sum(s), 1000);
      expect({for (final x in s) x.person: x.cents}, {'a': 333, splitMe: 334, 'b': 333});
      final t = splitEqual(1001, ['a', 'b'], payer: 'c');
      expect(_sum(t), 1001);
      expect(t.first.cents, 501);
      expect(splitEqual(500, const [], payer: splitMe), isEmpty);
    });

    test('by amount gives the rest to the payer and refuses too much', () {
      final s = splitByAmount(5000, {'a': 1250, 'b': 2000}, payer: splitMe)!;
      expect({for (final x in s) x.person: x.cents}, {'a': 1250, 'b': 2000, splitMe: 1750});
      expect(splitByAmount(5000, {'a': 6000}, payer: splitMe), isNull);
      expect(splitByAmount(5000, {'a': 3000, splitMe: 1000}, payer: splitMe)!.last.cents, 2000);
      expect(unassignedCents(5000, [1000, 2500]), 1500);
    });

    test('by percentage is cent exact', () {
      final s = splitByPercent(1000, {'a': 33.33, 'b': 33.33}, payer: splitMe)!;
      expect(_sum(s), 1000);
      expect({for (final x in s) x.person: x.cents}, {'a': 333, 'b': 333, splitMe: 334});
      final odd = splitByPercent(999, {'a': 50, splitMe: 50}, payer: splitMe)!;
      expect(_sum(odd), 999);
      expect(odd.firstWhere((x) => x.person == splitMe).cents, 500);
      expect(splitByPercent(1000, {'a': 70, 'b': 40}, payer: splitMe), isNull);
    });
  });

  group('balances', () {
    final book = SplitBook(
      people: const [SplitPerson('a', 'Alex Demo'), SplitPerson('b', 'Bo Sample')],
      records: [
        _rec('r1', splitMe, const [SplitShare(splitMe, 3000), SplitShare('a', 3000), SplitShare('b', 3000)]),
        _rec('r2', 'a', const [SplitShare(splitMe, 1000), SplitShare('a', 1000)]),
        _rec('r3', 'b', const [SplitShare('a', 500), SplitShare('b', 500)]),
      ],
    );

    test('per person and totals', () {
      expect(balances(book), {'a': 2000, 'b': 3000});
      final t = balanceTotals(book);
      expect(t.owedToMe, 5000);
      expect(t.iOwe, 0);
    });

    test('settled shares do not count', () {
      final b = book.setShareSettled('r1', 'b', true);
      expect(balances(b), {'a': 2000});
    });

    test('simplify debts across the group', () {
      // Net: a owes me 3000 and b 500, b is owed 500 by a and owes me 3000, I am owed 6000 less 1000.
      final t = simplifyDebts(book);
      final total = t.fold(0, (a, x) => a + x.cents);
      expect(total, lessThanOrEqualTo(5500));
      final net = <String, int>{};
      for (final x in t) {
        net[x.from] = (net[x.from] ?? 0) - x.cents;
        net[x.to] = (net[x.to] ?? 0) + x.cents;
      }
      expect(net[splitMe], 5000);
      expect(net['a'], -2500);
      expect(net['b'], -2500);
      expect(t.length, 2);
      expect(simplifyNet({'x': -100, 'y': 100}), [const SplitTransfer('x', 'y', 100)]);
    });

    test('settle up in full and in part', () {
      final part = book.settleUp('b', cents: 1200, date: DateTime(2026, 3, 2));
      expect(balanceWith(part, 'b'), 1800);
      expect(part.settlements.single.incoming, isTrue);
      final full = part.settleUp('b');
      expect(balanceWith(full, 'b'), 0);
      // A zero balance closes the history so it can be trimmed later.
      expect(full.settlements.every((s) => s.closed), isTrue);
      expect(full.records.firstWhere((r) => r.id == 'r1').shares.firstWhere((s) => s.person == 'b').settled, isTrue);
      // New spending after that starts fresh.
      final again = full.putRecord(_rec('r4', splitMe, const [SplitShare(splitMe, 100), SplitShare('b', 100)]));
      expect(balanceWith(again, 'b'), 100);
      // Paying someone I owe.
      final owe = SplitBook(
        people: const [SplitPerson('a', 'Alex Demo')],
        records: [
          _rec('x', 'a', const [SplitShare(splitMe, 700), SplitShare('a', 700)]),
        ],
      );
      expect(balanceWith(owe, 'a'), -700);
      final paid = owe.settleUp('a', cents: 200);
      expect(paid.settlements.single.incoming, isFalse);
      expect(balanceWith(paid, 'a'), -500);
      expect(owe.settleUp('nobody'), same(owe));
    });

    test('your share of a split entry', () {
      final b = book.putRecord(
        _rec('r5', splitMe, const [SplitShare(splitMe, 1500), SplitShare('a', 1500)], gid: 'g1'),
      );
      expect(yourShareCentsFor(b, 'g1'), 1500);
      expect(yourShareCentsFor(b, 'other'), isNull);
      expect(yourShareCentsFor(b, null), isNull);
      // One split per entry: saving again replaces it.
      final c = b.putRecord(_rec('r6', splitMe, const [SplitShare(splitMe, 1000), SplitShare('a', 2000)], gid: 'g1'));
      expect(c.records.where((r) => r.entryGid == 'g1'), hasLength(1));
      expect(yourShareCentsFor(c, 'g1'), 1000);
    });

    test('people', () {
      final (b, id) = SplitBook.empty.addPerson('  Alex Demo ');
      expect(b.people.single.name, 'Alex Demo');
      final (same, again) = b.addPerson('alex demo');
      expect(again, id);
      expect(same.people, hasLength(1));
      expect(b.renamePerson(id, 'Al').nameOf(id), 'Al');
      expect(book.removePerson('a').people, hasLength(2), reason: 'still in splits');
      expect(b.removePerson(id).people, isEmpty);
    });
  });

  group('storage', () {
    test('round trip keeps everything', () {
      final b = SplitBook(
        people: const [SplitPerson('a', 'Alex Demo')],
        records: [
          SplitRecord(
            id: 'r',
            entryGid: 'g',
            date: DateTime(2026, 5, 4),
            title: 'Cabin, "weekend"',
            totalCents: 9001,
            paidBy: splitMe,
            mode: SplitMode.percent,
            shares: const [SplitShare(splitMe, 4501), SplitShare('a', 4500, settled: true)],
          ),
        ],
        settlements: [SplitSettlement(id: 's', person: 'a', cents: 100, date: DateTime(2026, 5, 5), incoming: true)],
      );
      final back = SplitBook.decode(b.encode());
      expect(back.encode(), b.encode());
      expect(back.records.single.mode, SplitMode.percent);
      expect(back.records.single.shares.last.settled, isTrue);
      expect(back.settlements.single.incoming, isTrue);
      expect(SplitBook.decode('not json').isEmpty, isTrue);
      expect(SplitBook.decode(null).isEmpty, isTrue);
    });

    test('history is capped to finished items', () {
      var b = SplitBook(people: const [SplitPerson('a', 'Alex Demo')]);
      final recs = [
        for (var i = 0; i < splitHistoryCap + 50; i++)
          _rec('r$i', splitMe, [
            const SplitShare(splitMe, 100),
            SplitShare('a', 100, settled: i >= 10),
          ], date: DateTime(2020).add(Duration(days: i))),
      ].reversed.toList();
      b = b.copyWith(records: recs).tidy();
      expect(b.records.length, splitHistoryCap);
      // The ten open ones are the oldest yet still kept, so the balance is unchanged.
      expect(balanceWith(b, 'a'), 1000);
    });

    test('store saves to the synced key and links entries by gid', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final id = await db.addEntry(
        EntriesCompanion.insert(
          amountCents: 6000,
          kind: EntryKind.expense,
          category: 'Eating out',
          date: DateTime.now(),
        ),
      );
      final store = SplitsStore.of(db);
      final gid = await store.entryGid(id);
      expect(gid, isNotNull);
      await store.update((b) {
        final (next, person) = b.addPerson('Alex Demo');
        return next.putRecord(
          SplitRecord(
            id: 'r',
            entryGid: gid,
            date: DateTime.now(),
            title: 'Pizza',
            totalCents: 6000,
            paidBy: splitMe,
            shares: splitEqual(6000, [splitMe, person], payer: splitMe),
          ),
        );
      });
      final row = await (db.select(db.researchMeta)..where((m) => m.key.equals(splitsKey))).getSingle();
      expect(SplitBook.decode(row.value).records.single.entryGid, gid);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final entry = await (db.select(db.entries)..where((e) => e.id.equals(id))).getSingle();
      expect(yourShareCents(db, entry), 3000);
      store.dispose();
      await db.close();
    });
  });

  setUpAll(() async {
    final inter = FontLoader('Inter');
    for (final w in ['Light', 'Regular', 'Medium', 'SemiBold', 'Bold']) {
      inter.addFont(Future.value(ByteData.sublistView(File('assets/fonts/Inter-$w.otf').readAsBytesSync())));
    }
    await inter.load();
  });

  for (final size in const [Size(360, 740), Size(320, 568)]) {
    for (final b in Brightness.values) {
      final tag = '${size.width.toInt()}x${size.height.toInt()} ${b.name}';

      Future<AppDatabase> pump(WidgetTester tester, Widget page) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final settings = AppSettings(db);
        await tester.runAsync(() async {
          await settings.load();
          await seedFinanceDemo(db);
          final id = await db.addEntry(
            EntriesCompanion.insert(
              amountCents: 8450,
              kind: EntryKind.expense,
              category: 'Eating out',
              note: const Value('Team dinner with a rather long name'),
              date: DateTime.now(),
            ),
          );
          final store = SplitsStore.of(db);
          final gid = await store.entryGid(id);
          await store.update((book) {
            var (next, a) = book.addPerson('Alex Demo');
            final (withB, bo) = next.addPerson('Bo Sample with a long surname');
            next = withB;
            next = next.putRecord(
              SplitRecord(
                id: 'r1',
                entryGid: gid,
                date: DateTime.now(),
                title: 'Team dinner',
                totalCents: 8450,
                paidBy: splitMe,
                shares: splitEqual(8450, [splitMe, a, bo], payer: splitMe),
              ),
            );
            next = next.putRecord(
              SplitRecord(
                id: 'r2',
                date: DateTime.now(),
                title: 'Cabin weekend',
                totalCents: 123456,
                paidBy: bo,
                shares: splitEqual(123456, [splitMe, a, bo], payer: bo),
              ),
            );
            return next.settleUp(a, cents: 500);
          });
        });
        await tester.pumpWidget(
          Hub(
            db: db,
            settings: settings,
            child: MaterialApp(theme: buildTheme(b), home: page),
          ),
        );
        return db;
      }

      Future<void> settle(WidgetTester tester) async {
        for (var i = 0; i < 3; i++) {
          await tester.pump(const Duration(milliseconds: 150));
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        }
        await tester.pump(const Duration(milliseconds: 400));
      }

      Future<void> close(WidgetTester tester, AppDatabase db) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 15));
        await tester.runAsync(db.close);
      }

      testWidgets('shared expenses page and split sheet $tag', (tester) async {
        final db = await pump(tester, const SplitsPage());
        await settle(tester);
        expect(find.text('Owed to you'), findsOneWidget);
        expect(find.text('Alex Demo'), findsOneWidget);
        expect(find.text('Simplest way to settle'), findsOneWidget);

        // Hidden amounts mask the totals too.
        hideMoneyAmounts = true;
        await tester.pumpWidget(
          Hub(
            db: db,
            settings: AppSettings(db),
            child: MaterialApp(
              theme: buildTheme(b),
              home: const SplitsPage(key: ValueKey('again')),
            ),
          ),
        );
        await settle(tester);
        expect(find.text('••••'), findsWidgets);
        hideMoneyAmounts = false;
        await tester.pumpWidget(
          Hub(
            db: db,
            settings: AppSettings(db),
            child: MaterialApp(theme: buildTheme(b), home: const SplitsPage()),
          ),
        );
        await settle(tester);

        // A person, then settle up with the income box.
        await tester.tap(find.text('Alex Demo'));
        await settle(tester);
        expect(find.text('Settle up'), findsOneWidget);
        await tester.tap(find.text('Settle up'));
        await settle(tester);
        expect(find.text('Add to wallet as income'), findsOneWidget);
        await tester.tap(find.text('Save payment'));
        await settle(tester);
        await settle(tester);
        final book = await tester.runAsync(() async {
          final row = await (db.select(db.researchMeta)..where((m) => m.key.equals(splitsKey))).getSingle();
          return SplitBook.decode(row.value);
        });
        final alex = book!.people.firstWhere((p) => p.name == 'Alex Demo').id;
        expect(balanceWith(book, alex), 0);
        final refunds = await tester.runAsync(
          () => (db.select(db.entries)..where((e) => e.category.equals('Refund'))).get(),
        );
        expect(refunds, hasLength(1));

        // The split sheet in every mode.
        await tester.pageBack();
        await settle(tester);
        await tester.tap(find.text('Add shared expense'));
        await settle(tester);
        await tester.enterText(find.byType(TextField).first, '90');
        await tester.pump();
        await tester.ensureVisible(find.widgetWithText(FilterChip, 'Alex Demo'));
        await tester.pump();
        await tester.tap(find.widgetWithText(FilterChip, 'Alex Demo'));
        await tester.pump();
        expect(find.textContaining('Your share'), findsOneWidget);
        await tester.ensureVisible(find.text('Amounts'));
        await tester.pump();
        await tester.tap(find.text('Amounts'));
        await tester.pump();
        await tester.ensureVisible(find.text('%'));
        await tester.pump();
        await tester.tap(find.text('%'));
        await tester.pump();
        await tester.ensureVisible(find.text('Equally'));
        await tester.pump();
        await tester.tap(find.text('Equally'));
        await tester.pump();
        await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await settle(tester);
        final after = await tester.runAsync(() async {
          final row = await (db.select(db.researchMeta)..where((m) => m.key.equals(splitsKey))).getSingle();
          return SplitBook.decode(row.value);
        });
        expect(after!.records, hasLength(3));
        expect(after.records.first.totalCents, 9000);
        expect(after.records.first.shareOf(splitMe), 4500);

        // Editing a split linked to an entry.
        await tester.pump(const Duration(seconds: 6));
        await tester.drag(find.byType(ListView), const Offset(0, -3000));
        await settle(tester);
        await tester.tap(find.text('Team dinner'));
        await settle(tester);
        expect(find.text('Edit split'), findsOneWidget);
        await tester.ensureVisible(find.text('Amounts'));
        await tester.pump();
        await tester.tap(find.text('Amounts'));
        await tester.pump();
        expect(find.text('the rest'), findsOneWidget);
        await close(tester, db);
      });
    }
  }
}

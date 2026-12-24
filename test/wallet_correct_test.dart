import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/entry_undo.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/splits.dart';
import 'package:hub/core/finance/splits_store.dart';
import 'package:hub/core/finance/your_share.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';

/// Money on screen in Wallet: shared bills, hidden amounts, and what an edit or an Undo leaves behind.

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _show(
  WidgetTester t,
  Widget page,
  Future<void> Function(AppDatabase db, AppSettings settings) body, {
  Future<void> Function(AppDatabase db)? seed,
  Size size = const Size(420, 1600),
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final settings = AppSettings(db);
  await t.runAsync(() async {
    await settings.load();
    await seed?.call(db);
  });
  await t.pumpWidget(
    Hub(
      db: db,
      settings: settings,
      child: MaterialApp(home: page),
    ),
  );
  await _settle(t);
  await body(db, settings);
  expect(t.takeException(), isNull);
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 15));
  await t.runAsync(db.close);
}

Future<int> _add(
  AppDatabase db,
  int cents, {
  EntryKind kind = EntryKind.expense,
  String category = 'Eating out',
  String note = 'Dinner',
  String account = '',
  DateTime? date,
}) => db.addEntry(
  EntriesCompanion.insert(
    amountCents: cents,
    kind: kind,
    category: category,
    note: Value(note),
    account: Value(account),
    date: date ?? DateTime.now(),
  ),
);

/// Splits entry [id] of [cents] equally with [others].
Future<void> _split(AppDatabase db, int id, int cents, List<String> others) async {
  final store = SplitsStore.of(db);
  final gid = await store.entryGid(id);
  await store.update((b) {
    final ids = [splitMe];
    for (final n in others) {
      final (next, pid) = b.addPerson(n);
      b = next;
      ids.add(pid);
    }
    return b.putRecord(
      SplitRecord(
        id: 'r$id',
        entryGid: gid,
        date: DateTime.now(),
        title: 'Dinner',
        totalCents: cents,
        paidBy: splitMe,
        shares: splitEqual(cents, ids, payer: splitMe),
      ),
    );
  });
  await refreshYourShare(db);
}

void main() {
  tearDown(() {
    hideMoneyAmounts = false;
    setOthersShares(const {});
  });

  testWidgets('Undo of a deleted entry keeps its split, so only your share counts', (t) async {
    late int id;
    await _show(
      t,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final e = await context.db.watchAllEntries().first;
              if (context.mounted) deleteEntryWithUndo(context, e.single);
            },
            child: const Text('delete'),
          ),
        ),
      ),
      (db, _) async {
        await t.tap(find.text('delete'));
        await _settle(t);
        expect(await t.runAsync(() => db.select(db.entries).get()), isEmpty);
        await t.tap(find.text('Undo'));
        await _settle(t);
        await t.runAsync(() => refreshYourShare(db));
        final back = (await t.runAsync(() => db.select(db.entries).getSingle()))!;
        expect(back.id, id);
        expect(countedCents(back), 2000);
      },
      seed: (db) async {
        id = await _add(db, 6000);
        await _split(db, id, 6000, ['Ann', 'Bob']);
      },
    );
  });
}

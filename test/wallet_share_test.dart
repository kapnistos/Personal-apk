import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/wallet/wallet_model.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/own_transfers.dart';
import 'package:hub/core/finance/splits.dart';
import 'package:hub/core/finance/splits_store.dart';
import 'package:hub/core/finance/your_share.dart';

/// Totals count your share of a split bill, and money paid back is not income.
void main() {
  late AppDatabase db;
  late SplitsStore store;
  late String alex;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = SplitsStore.of(db);
  });
  tearDown(() async {
    setOthersShares(const {});
    store.dispose();
    await db.close();
  });

  Future<Entry> add(int cents, EntryKind kind, String note, {String category = 'Eating out', DateTime? date}) async {
    final id = await db.addEntry(
      EntriesCompanion.insert(
        amountCents: cents,
        kind: kind,
        category: category,
        note: Value(note),
        date: date ?? DateTime(2026, 12, 5),
      ),
    );
    return (db.select(db.entries)..where((e) => e.id.equals(id))).getSingle();
  }

  /// A €30 dinner of which €10 is mine.
  Future<Entry> dinner() async {
    final e = await add(3000, EntryKind.expense, 'Pizzeria');
    final gid = await store.entryGid(e.id);
    await store.update((b) {
      final (next, id) = b.addPerson('Alex Demo');
      alex = id;
      return next.putRecord(
        SplitRecord(
          id: 'r',
          entryGid: gid,
          date: DateTime(2026, 12, 5),
          title: 'Pizza',
          totalCents: 3000,
          paidBy: splitMe,
          shares: [const SplitShare(splitMe, 1000), SplitShare(alex, 2000)],
        ),
      );
    });
    return e;
  }

  Future<MonthSummary> summary() async {
    await refreshOwnTransfers(db);
    return MonthSummary(await db.select(db.entries).get());
  }

  test('a split bill counts for your share, in the total and its category', () async {
    final e = await dinner();
    final s = await summary();
    expect(countedCents(e), 1000);
    expect(s.out, 1000);
    expect(s.byCategory['Eating out'], 1000);
    expect(e.amountCents, 3000);
  });

  test('settling up into the wallet is not income, and undoing it makes it count again', () async {
    await dinner();
    final back = await add(2000, EntryKind.income, 'Alex Demo paid back', category: 'Refund');
    final gid = await store.entryGid(back.id);
    await store.update((b) => b.settleUp(alex, cents: 2000, entryGid: gid, id: 's'));
    final s = await summary();
    expect((s.out, s.income), (1000, 0));
    // The link survives saving.
    expect((await store.read()).settlements.single.entryGid, gid);
  });

  test('older paid-back entries without a link are recognised by their note', () async {
    await dinner();
    await add(2000, EntryKind.income, 'Alex Demo paid back', category: 'Refund', date: DateTime(2026, 12, 7));
    final s = await summary();
    expect((s.out, s.income), (1000, 0));
  });

  test('a bank payment from the person you settled with is not income, another one is', () async {
    await dinner();
    await store.update((b) => b.settleUp(alex, cents: 2000, date: DateTime(2026, 12, 8)));
    await add(2000, EntryKind.income, 'A. Alex via bank', category: 'Other income', date: DateTime(2026, 12, 6));
    await add(2000, EntryKind.income, 'Somebody else', category: 'Other income', date: DateTime(2026, 12, 8));
    final s = await summary();
    expect((s.out, s.income), (1000, 2000));
  });

  test('without splits every entry counts in full', () async {
    final e = await add(1234, EntryKind.expense, 'Shop');
    await refreshYourShare(db);
    expect(countedCents(e), 1234);
  });

  test('the watcher redraws when a split is made', () async {
    final e = await add(3000, EntryKind.expense, 'Pizzeria');
    var changes = 0;
    final w = OwnTransferWatcher(db, () => changes++)..start();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final gid = await store.entryGid(e.id);
    await store.update(
      (b) => b.putRecord(
        SplitRecord(
          id: 'r',
          entryGid: gid,
          date: DateTime(2026, 12, 5),
          title: 'Pizza',
          totalCents: 3000,
          paidBy: splitMe,
          shares: const [SplitShare(splitMe, 1500), SplitShare('x', 1500)],
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(changes, greaterThan(0));
    expect(countedCents(e), 1500);
    await w.stop();
  });
}

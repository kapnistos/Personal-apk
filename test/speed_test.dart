import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/own_transfers.dart';

Future<void> _addEntries(AppDatabase db, int n) async {
  for (var i = 0; i < n; i++) {
    final day = DateTime(2026, 1, 1 + i % 300).millisecondsSinceEpoch ~/ 1000;
    await db.customStatement(
      'INSERT INTO entries (kind, category, amount_cents, date, account, counterparty, note) VALUES (?, ?, ?, ?, ?, ?, ?)',
      // Every tenth pair is the same amount out of one account and into another: a transfer.
      i.isEven
          ? ['expense', 'Groceries', 1000 + i, day, 'ABN AMRO', 'Shop $i', '']
          : ['income', 'Other', i % 10 == 1 ? 1000 + i - 1 : 777, day, 'Revolut', 'Someone $i', ''],
    );
  }
}

void main() {
  test('the database has the indexes for months of money and calendar events', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final names = {
      for (final r in await db.customSelect("SELECT name FROM sqlite_master WHERE type = 'index'").get())
        r.read<String>('name'),
    };
    expect(names, containsAll(['entries_date', 'events_calendar', 'events_start']));
    // Opening again is harmless.
    for (final sql in AppDatabase.speedIndexes) {
      await db.customStatement(sql);
    }
  });

  test('the full transfer scan finds the same in the background as on the main thread', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await _addEntries(db, 60);
    final saved = isolateScanFrom;
    addTearDown(() => isolateScanFrom = saved);
    final all = await db.select(db.entries).get();

    isolateScanFrom = 1 << 30;
    await refreshOwnTransfers(db);
    final inline = ownTransferIds(all);

    isolateScanFrom = 0;
    await refreshOwnTransfers(db);
    final background = ownTransferIds(all);

    expect(inline, isNotEmpty);
    expect(background, inline);
  });
}

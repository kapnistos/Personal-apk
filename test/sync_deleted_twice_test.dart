// The same thing deleted on two devices, and brought back or edited on a third in between.
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_engine.dart';

import 'core_sync_old.dart';
import 'sync_test.dart' show roundTrip;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<AppDatabase> open() async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    return db;
  }

  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 3));
  Future<List<String>> titles(AppDatabase db) async => [for (final n in await db.select(db.notes).get()) n.title];

  for (final (name, oldLaptop, oldPhones) in [
    ('new devices', false, false),
    ('a new laptop and old phones', false, true),
    ('an old laptop and new phones', true, false),
  ]) {
    test('deleted, edited and deleted again ends the same on $name', () async {
      final [laptop, phone, pc] = [await open(), await open(), await open()];
      if (oldLaptop) await useOldTriggers(laptop);
      if (oldPhones) {
        await useOldTriggers(phone);
        await useOldTriggers(pc);
      }
      final server = oldLaptop ? OldSyncEngine(laptop) : SyncEngine(laptop);
      SyncEngine follow(AppDatabase db) => oldPhones ? OldSyncEngine(db) : SyncEngine(db);
      final a = follow(phone), b = follow(pc);
      await server.setRole('server');
      await a.setRole('client');
      await b.setRole('client');
      Future<void> sync(SyncEngine e) async {
        await tick();
        await roundTrip(e, server);
        await tick();
      }

      await phone.saveNote(title: 'bread', body: 'x');
      await sync(a);
      await sync(b);
      await sync(a);

      // The phone deletes it but does not sync yet; the PC edits it, and the laptop then deletes that edit.
      await phone.customStatement('DELETE FROM notes');
      await tick();
      await pc.customStatement("UPDATE notes SET title = 'more bread'");
      await sync(b);
      await laptop.customStatement('DELETE FROM notes');
      await tick();
      for (var i = 0; i < 3; i++) {
        await sync(a);
        await sync(b);
      }
      expect(await titles(pc), await titles(laptop));
      expect(await titles(phone), await titles(laptop));
      // An old laptop forgets that it deleted the edit, so the edit comes back rather than being on one device only.
      expect(await titles(laptop), oldLaptop ? ['more bread'] : isEmpty);
    });
  }

  test('a device never forgets its own later deletion for an older one', () async {
    final phone = await open();
    final e = SyncEngine(phone);
    await e.setRole('client');
    await phone.saveNote(title: 'x', body: '');
    await phone.customStatement('DELETE FROM notes');
    final mine = ((await e.collect(0))['tombstones'] as List).single as Map;
    await e.apply({
      'rows': <String, Object?>{},
      'tombstones': [
        {...mine, 'at': (mine['at'] as int) - 1000},
      ],
    });
    expect((await e.collect(0))['tombstones'], [mine], reason: 'still to be sent');
  });
}

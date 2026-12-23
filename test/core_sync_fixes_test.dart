import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_schema.dart';
import 'package:hub/core/sync/sync_service.dart';

import 'core_sync_old.dart';
import 'sync_test.dart' show roundTrip, tick;

void main() {
  late AppDatabase phoneDb, laptopDb;
  late SyncEngine phone, laptop;

  setUp(() async {
    phoneDb = AppDatabase(NativeDatabase.memory());
    laptopDb = AppDatabase(NativeDatabase.memory());
    phone = SyncEngine(phoneDb);
    laptop = SyncEngine(laptopDb);
    await phone.setRole('client');
    await laptop.setRole('server');
  });
  tearDown(() async {
    await SyncService.instance.stop();
    await phoneDb.close();
    await laptopDb.close();
  });

  Future<void> pay(AppDatabase db, String note, {String? key}) => db.addEntry(
    EntriesCompanion.insert(
      amountCents: 1250,
      kind: EntryKind.expense,
      category: 'Food',
      note: Value(note),
      date: DateTime(2026, 12, 1),
      importKey: Value(key),
    ),
  );
  Future<Map<String, String?>> all(AppDatabase db) async => {
    for (final e in await db.select(db.entries).get()) e.note: e.importKey,
  };
  Future<int> n(AppDatabase db, String sql) async => (await db.customSelect(sql).getSingle()).read<int>('n');

  for (final onPhone in [true, false]) {
    final where = onPhone ? 'the phone' : 'the computer';
    group('a bank reference that moved to another payment reaches $where', () {
      late AppDatabase from, to;
      setUp(() async {
        (from, to) = onPhone ? (laptopDb, phoneDb) : (phoneDb, laptopDb);
        await pay(from, 'bank', key: 'k1');
        await pay(from, 'typed');
        await roundTrip(phone, laptop);
        await tick();
      });

      test('after the first one was deleted', () async {
        await from.customStatement("DELETE FROM entries WHERE note = 'bank'");
        await from.customStatement("UPDATE entries SET import_key = 'k1' WHERE note = 'typed'");
        await roundTrip(phone, laptop);
        expect(await all(to), {'typed': 'k1'});
        expect(await all(from), {'typed': 'k1'});
      });

      test('while the first one got another', () async {
        await from.customStatement("UPDATE entries SET import_key = 'k2' WHERE note = 'bank'");
        await from.customStatement("UPDATE entries SET import_key = 'k1' WHERE note = 'typed'");
        await roundTrip(phone, laptop);
        await tick();
        await roundTrip(phone, laptop);
        expect(await all(to), {'typed': 'k1', 'bank': 'k2'});
        expect(await all(from), {'typed': 'k1', 'bank': 'k2'});
      });

      test('when both made it at the same time', () async {
        await from.customStatement("DELETE FROM entries WHERE note = 'bank'");
        await roundTrip(phone, laptop);
        await tick();
        await from.customStatement("UPDATE entries SET import_key = 'k3' WHERE note = 'typed'");
        await pay(to, 'other', key: 'k3');
        for (var i = 0; i < 3; i++) {
          await tick();
          await roundTrip(phone, laptop);
        }
        expect(await all(to), hasLength(1));
        expect(await all(to), await all(from));
      });
    });
  }

  test('an edit counts, also when the version it changes came from a clock that runs ahead', () async {
    await pay(laptopDb, 'a');
    await laptopDb.customStatement('UPDATE sync_state SET applying = 1');
    final ahead = SyncEngine.now() + 3600000;
    await laptopDb.customStatement('UPDATE entries SET modified = $ahead, srv = ${SyncEngine.now()}');
    await laptopDb.customStatement('UPDATE sync_state SET applying = 0');
    await roundTrip(phone, laptop);
    await tick();
    await phoneDb.customStatement("UPDATE entries SET note = 'b'");
    await roundTrip(phone, laptop);
    expect((await all(laptopDb)).keys, ['b']);
    await tick();
    await phoneDb.customStatement('DELETE FROM entries');
    await roundTrip(phone, laptop);
    expect(await all(laptopDb), isEmpty);
  });

  test('a database from an older build gets the new triggers, and no row counts as changed', () async {
    final dir = await Directory.systemTemp.createTemp('core_sync');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/a.db');
    var db = AppDatabase(NativeDatabase(file));
    await useOldTriggers(db);
    await pay(db, 'a', key: 'k1');
    final version = await n(db, 'SELECT user_version AS n FROM pragma_user_version');
    Future<List<Object?>> rows(AppDatabase db) async => [
      for (final t in syncedTables)
        for (final r in await db.customSelect('SELECT * FROM $t ORDER BY rowid').get()) '$t ${r.data}',
    ];
    final before = await rows(db);
    await db.close();
    await tick();

    db = AppDatabase(NativeDatabase(file));
    expect(await rows(db), before);
    expect(await n(db, 'SELECT user_version AS n FROM pragma_user_version'), version);
    final have = {
      for (final r in await db.customSelect("SELECT name, sql FROM sqlite_master WHERE type = 'trigger'").get())
        r.read<String>('name'): r.read<String>('sql'),
    };
    for (final t in syncedTables) {
      syncTriggers(t).forEach((name, sql) => expect(have[name], sql));
    }
    await db.close();
  });

  test('once sync is off, coming back to the app does not sync', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var asked = 0;
    server.listen((r) async {
      asked++;
      await SyncService.instance.handle(r, laptop, 'secret');
    });
    // Past the first sync, so no safety copy is written to disk.
    await phone.saveState(lastPull: 1, lastPush: 1);
    final s = SyncService.instance;
    await s.configure(phoneDb, mode: 'client', url: 'http://127.0.0.1:${server.port}', token: 'secret');
    for (var i = 0; i < 100 && !s.status.value.startsWith('Synced'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(s.status.value, startsWith('Synced'));
    expect(s.clockOff.value, isNull);
    await s.stop();
    final before = asked;
    await s.syncNow();
    expect(asked, before);
  });

  test('clocks that differ are noticed from two minutes on', () {
    final t = DateTime.utc(2026, 12, 8, 12);
    int at(int seconds) => t.add(Duration(seconds: seconds)).millisecondsSinceEpoch;
    final date = HttpDate.format(t);
    expect(SyncService.clockDifference(date, at(-1), at(1)), isNull);
    expect(SyncService.clockDifference(date, at(-90), at(-89)), isNull);
    expect(SyncService.clockDifference(date, at(-301), at(-300)), const Duration(minutes: 5));
    expect(SyncService.clockDifference(date, at(600), at(601)), const Duration(minutes: -10));
    expect(SyncService.clockDifference(null, 0, 0), isNull);
    expect(SyncService.clockDifference('x', 0, 0), isNull);
  });
}

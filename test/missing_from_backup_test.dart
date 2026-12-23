// Picking from a backup: what is in it but not in Ember any more, and bringing back only that.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/missing_from_backup.dart';
import 'package:hub/core/recently_deleted.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/shell/missing_page.dart';

import 'flows_test.dart' show done, pumpPage, settle;
import 'sync_test.dart' show roundTrip, tick;

void main() {
  personalEdition = false;

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<List<String>> titles(AppDatabase d) async => [for (final t in await d.watchTodos().first) t.title]..sort();

  test('only what is gone is listed, and only what is picked comes back', () async {
    await db.addTodo('Gone and wanted', due: DateTime(2026, 12, 24));
    await db.addTodo('Gone and not wanted');
    final kept = await db.addTodo('Kept');
    await db.addShoppingItem('Bread');
    final json = await backupJson(db);

    await db.customStatement("DELETE FROM todos WHERE title LIKE 'Gone%'");
    await db.customStatement('DELETE FROM shopping_items');
    // Emptied here too, so only the backup still has them.
    await db.forgetAllDeleted();
    await db.updateTodo((await db.todoById(kept))!.copyWith(title: 'Kept and edited'));
    await db.addTodo('New since');

    final compare = await BackupCompare.read(db, json);
    expect(compare.missing.map((m) => m.label), unorderedEquals(['Gone and wanted', 'Gone and not wanted', 'Bread']));
    final wanted = compare.missing.singleWhere((m) => m.label == 'Gone and wanted');
    expect(wanted.due, DateTime(2026, 12, 24));
    expect(await compare.bringBack([wanted]), 1);
    expect(await titles(db), ['Gone and wanted', 'Kept and edited', 'New since']);
    expect(await db.watchShopping().first, isEmpty);
    expect((await db.watchTodos().first).firstWhere((t) => t.title == 'Gone and wanted').due, DateTime(2026, 12, 24));
    // The device's sync role is as it was.
    expect((await db.customSelect('SELECT role FROM sync_state').getSingle()).read<String>('role'), 'none');
  });

  test('a space and a habit come back with what was in them, and are one line each', () async {
    final space = await db.saveSpace(SpacesCompanion.insert(name: 'Thesis', color: 1));
    await db.saveSpaceItem(SpaceItemsCompanion.insert(spaceId: space, kind: 'note', title: const Value('Plan')));
    final habit = await db.saveHabit(HabitsCompanion.insert(name: 'Read', color: 1));
    await db.setHabitDone(habit, DateTime(2026, 12, 1), true);
    final json = await backupJson(db);
    await db.deleteSpace(space);
    await db.deleteHabit(habit);
    // Other rows take new numbers meanwhile; the parts must still find their own parent.
    await db.saveSpace(SpacesCompanion.insert(name: 'Other', color: 1));

    final compare = await BackupCompare.read(db, json);
    expect(compare.missing.map((m) => m.label), unorderedEquals(['Thesis', 'Read']));
    expect(await compare.bringBack(compare.missing), 2);
    final back = (await db.watchSpaces().first).singleWhere((s) => s.name == 'Thesis');
    expect((await db.watchSpaceItems(back.id).first).single.title, 'Plan');
    expect((await db.watchHabitChecks(DateTime(2026, 12)).first).single.day, '2026-12-01');
    expect(await db.recentlyDeleted(), isEmpty);
  });

  test('deleted everywhere through sync: brought back on the laptop, the phone gets it again', () async {
    final phone = AppDatabase(NativeDatabase.memory());
    addTearDown(phone.close);
    final s = SyncEngine(db), a = SyncEngine(phone);
    await s.setRole('server');
    await a.setRole('client');
    for (var i = 0; i < 15; i++) {
      await phone.addTodo('Task $i');
    }
    await tick();
    await roundTrip(a, s);
    final json = await backupJson(db);
    await tick();
    await phone.customStatement('DELETE FROM todos');
    await tick();
    await roundTrip(a, s);
    expect(await titles(db), isEmpty);

    await tick();
    final compare = await BackupCompare.read(db, json);
    expect(await compare.bringBack(compare.missing.where((m) => m.table == 'todos')), 15);
    for (var i = 0; i < 2; i++) {
      await tick();
      await roundTrip(a, s);
    }
    expect(await titles(phone), hasLength(15));
    expect(await titles(db), hasLength(15));
  });

  test('a bank entry that was read again under another id is not missing', () async {
    EntriesCompanion entry() => EntriesCompanion.insert(
      amountCents: 1200,
      kind: EntryKind.expense,
      category: 'Food',
      date: DateTime(2026, 12, 3),
      importKey: const Value('bank-1'),
    );
    final id = await db.addEntry(entry());
    final json = await backupJson(db);
    await db.deleteEntry(id);
    await db.addEntry(entry());
    expect((await BackupCompare.read(db, json)).missing, isEmpty);
  });

  test('another file is refused', () async {
    await expectLater(BackupCompare.read(db, jsonEncode({'app': 'Other'})), throwsFormatException);
    await expectLater(BackupCompare.read(db, '[]'), throwsFormatException);
  });

  testWidgets('the page: pick all of one kind, bring back', (t) async {
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final dir = Directory.systemTemp.createTempSync('missing_backup');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(paths, (_) async => dir.path);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(secure, (_) async => null);
    addTearDown(() {
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(paths, null);
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(secure, null);
      dir.deleteSync(recursive: true);
    });
    late BackupCompare compare;
    final page = ValueNotifier<Widget>(const SizedBox());
    final live = await pumpPage(
      t,
      (const Size(412, 915), false, 1.0),
      () => ValueListenableBuilder(valueListenable: page, builder: (_, w, _) => w),
      demo: false,
    );
    await t.runAsync(() async {
      final old = AppDatabase(NativeDatabase.memory());
      await old.addTodo('Buy stamps');
      await old.addTodo('Call the bank');
      await old.addShoppingItem('Bread');
      final json = await backupJson(old);
      await old.close();
      compare = await BackupCompare.read(live, json);
    });
    page.value = MissingPage(compare: compare);
    await settle(t);
    expect(find.text('Pick what to bring back'), findsOneWidget);
    await t.tap(find.text('All').first);
    await settle(t);
    expect(find.text('Bring back 2'), findsOneWidget);
    await t.tap(find.text('Bring back 2'));
    for (var i = 0; i < 40 && find.text('2 items are back').evaluate().isEmpty; i++) {
      await settle(t, 1);
    }
    final back = (await t.runAsync(() => live.watchTodos().first))!;
    expect(back.map((x) => x.title), unorderedEquals(['Buy stamps', 'Call the bank']));
    expect((await t.runAsync(() => live.watchShopping().first))!, isEmpty);
    await done(t, live);
  });
}

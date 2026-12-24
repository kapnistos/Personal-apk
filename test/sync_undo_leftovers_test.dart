// Undo keeps a thing the same thing on every device, and nothing stays behind of an app that was deleted elsewhere.
import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/made/made_model.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_engine.dart';

import 'core_sync_old.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase phoneDb, laptopDb;
  late SyncEngine phone, laptop;

  Future<void> start({String old = ''}) async {
    if (old == 'laptop') await useOldTriggers(laptopDb);
    if (old == 'phone') await useOldTriggers(phoneDb);
    phone = old == 'phone' ? OldSyncEngine(phoneDb) : SyncEngine(phoneDb);
    laptop = old == 'laptop' ? OldSyncEngine(laptopDb) : SyncEngine(laptopDb);
    await phone.setRole('client');
    await laptop.setRole('server');
  }

  setUp(() {
    phoneDb = AppDatabase(NativeDatabase.memory());
    laptopDb = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    await phoneDb.close();
    await laptopDb.close();
  });

  Future<void> sync() async {
    final state = await phone.state();
    final at = SyncEngine.now();
    await laptop.apply(await phone.collect(state['lastPush']!));
    final now = await laptop.serve();
    await phone.apply(await laptop.collect(state['lastPull']!));
    await phone.saveState(lastPull: now, lastPush: at);
    await Future<void>.delayed(const Duration(milliseconds: 3));
  }

  Future<List<String>> gids(AppDatabase db, String t) async => [
    for (final r in await db.customSelect('SELECT gid FROM $t ORDER BY gid').get()) r.read<String>('gid'),
  ];

  /// Makes one of each, and returns per table how to delete it and how to undo that.
  Future<Map<String, (Future<void> Function(), Future<void> Function())>> one(AppDatabase db) async {
    final day = DateTime(2026, 12, 24);
    final note = await db.saveNote(title: 'n', body: 'b');
    final todo = await db.addTodo('t');
    final entry = await db.addEntry(
      EntriesCompanion.insert(amountCents: 100, kind: EntryKind.expense, category: 'Other', date: day),
    );
    final goal = await db.saveGoal(SavingsGoalsCompanion.insert(name: 'g', targetCents: 100, color: 1));
    final move = await db.addMove(goal, 50);
    final holding = await db.saveHolding(
      HoldingsCompanion.insert(name: 'h', units: 1, investedCents: 1, price: 1),
    );
    final n = await db.customSelect('SELECT * FROM notes').getSingle();
    expect(n.read<int>('id'), note);
    final notes = await db.select(db.notes).getSingle();
    final entries = await db.select(db.entries).getSingle();
    final goals = await db.select(db.savingsGoals).getSingle();
    final moves = await db.select(db.savingsMoves).get();
    final holdings = await db.select(db.holdings).getSingle();
    final todos = (await db.todoById(todo))!;
    return {
      'notes': (() => db.deleteNote(note), () => db.restoreNote(notes)),
      'todos': (() => db.deleteTodo(todo), () => db.restoreTodo(todos)),
      'entries': (() => db.deleteEntry(entry), () => db.restoreEntry(entries)),
      'savings_moves': (() => db.deleteMove(move), () => db.restoreMove(moves.single)),
      'savings_goals': (() => db.deleteGoal(goal), () => db.restoreGoal(goals, moves)),
      'holdings': (() => db.deleteHolding(holding), () => db.restoreHolding(holdings)),
    };
  }

  for (final between in [false, true]) {
    test('Undo gives back the same thing${between ? ', also when the deletion was synced already' : ''}', () async {
      await start();
      final all = await one(phoneDb);
      await sync();
      for (final MapEntry(key: t, value: (delete, undo)) in all.entries) {
        final before = await gids(phoneDb, t);
        final moves = await gids(phoneDb, 'savings_moves');
        expect(before, isNotEmpty, reason: t);
        await delete();
        if (between) {
          await sync();
          expect(await gids(laptopDb, t), isEmpty, reason: t);
        }
        await undo();
        expect(await gids(phoneDb, t), before, reason: t);
        await sync();
        await sync();
        expect(await gids(laptopDb, t), before, reason: t);
        expect(await gids(phoneDb, t), before, reason: t);
        expect(await gids(laptopDb, 'savings_moves'), moves, reason: t);
      }
      expect(await phoneDb.customSelect('SELECT * FROM deleted_items').get(), isEmpty);
    });
  }

  test('putting back something that is still there does not make a second one elsewhere', () async {
    await start();
    final all = await one(phoneDb);
    await sync();
    for (final (_, undo) in all.values) {
      await undo();
    }
    await sync();
    for (final t in all.keys) {
      expect(await gids(laptopDb, t), await gids(phoneDb, t), reason: t);
      expect(await gids(laptopDb, t), hasLength(1), reason: t);
    }
  });

  Future<void> addApp(AppDatabase db, String uid) async {
    await db.into(db.madeApps).insert(MadeAppsCompanion.insert(uid: uid, name: uid, color: 1));
    await db
        .into(db.madeVersions)
        .insert(MadeVersionsCompanion.insert(path: 'v:$uid/1', app: uid, number: 1, html: '<p>'));
    await db.setMadeValue(uid, 'items/1', {'x': 1});
  }

  Future<List<String>> paths(AppDatabase db) async => [
    for (final r in await db.customSelect('SELECT path FROM made_data UNION SELECT path FROM made_versions').get())
      r.read<String>('path'),
  ];

  for (final old in ['', 'phone', 'laptop']) {
    for (final deleter in ['phone', 'laptop']) {
      test('nothing stays behind of an app the $deleter deleted while the other saved in it'
          '${old.isEmpty ? '' : ', with a $old on an older version'}', () async {
        await start(old: old);
        await addApp(phoneDb, 'a');
        await addApp(phoneDb, 'ab');
        await sync();
        final (here, there) = deleter == 'phone' ? (phoneDb, laptopDb) : (laptopDb, phoneDb);
        await here.deleteMadeApp('a');
        await there.setMadeValue('a', 'items/2', {'x': 2});
        await there.setMadeValue('ab', 'items/2', {'x': 2});
        await sync();
        await sync();
        await sync();
        const left = ['d:ab/items/1', 'd:ab/items/2', 'v:ab/1'];
        expect(await paths(phoneDb), left);
        expect(await paths(laptopDb), left);
      });
    }
  }

  test('an app brought back with Undo keeps everything saved in it', () async {
    await start();
    await addApp(phoneDb, 'a');
    await sync();
    final undo = await phoneDb.deleteMadeApp('a');
    await undo();
    await laptopDb.setMadeValue('a', 'items/2', {'x': 2});
    await sync();
    await sync();
    const all = ['d:a/items/1', 'd:a/items/2', 'v:a/1'];
    expect(await paths(phoneDb), all);
    expect(await paths(laptopDb), all);
  });
}

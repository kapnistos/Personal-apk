import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/recently_deleted.dart';

/// Takes today's database back to before version 16, which keeps what is deleted.
Future<void> undoVersion16(AppDatabase db) async {
  for (final t
      in await db.customSelect("SELECT name FROM sqlite_master WHERE name LIKE '%\\_keep\\_%' ESCAPE '\\'").get()) {
    await db.customStatement('DROP TRIGGER ${t.read<String>('name')}');
  }
  await db.customStatement('DROP TABLE deleted_items');
}

void main() {
  test('a version 4 database upgrades and keeps its data', () async {
    final dir = Directory.systemTemp.createTempSync('hub');
    final file = File('${dir.path}/hub.db');
    File('test/fixtures/v4.db').copySync(file.path);
    final db = AppDatabase(NativeDatabase(file));
    final todos = await db.watchTodos().first;
    expect(todos.single.title, 'Old task');
    expect(todos.single.repeat, 'none');
    expect((await db.watchNotes().first).single.title, 'Old note');
    final spaces = await db.watchSpaces().first;
    expect(spaces.map((s) => s.name), ['Job', if (personalEdition) 'Lab research', 'University']);
    final cals = await db.watchCalendars().first;
    expect(cals.map((c) => c.name), containsAll(['Work', if (personalEdition) 'Lab', 'Study']));
    expect(cals.length, personalEdition ? 4 : 3);
    // New tables sync like the old ones.
    await db.addMove(await db.saveGoal(SavingsGoalsCompanion.insert(name: 'Trip', targetCents: 1000, color: 1)), 500);
    final gid = await db.customSelect('SELECT gid FROM savings_moves').getSingle();
    expect(gid.read<String?>('gid'), isNotNull);
    final spaceGid = await db.customSelect("SELECT gid FROM spaces WHERE name = 'Job'").getSingle();
    expect(spaceGid.read<String>('gid'), 'seed-job');
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('a version 5 database (the October 30 release) upgrades and keeps its data', () async {
    final dir = Directory.systemTemp.createTempSync('hub');
    final file = File('${dir.path}/hub.db');
    File('test/fixtures/v5.db').copySync(file.path);
    final db = AppDatabase(NativeDatabase(file));
    expect((await db.watchNotes().first).single.title, 'Kept note');
    expect((await db.watchTodos().first).single.title, 'Kept task');
    expect((await db.watchShopping().first).single.store, 'Albert Heijn');
    final abn = (await db.watchAccounts().first).first;
    expect(abn.balanceCents, 123456);
    // Habits are new in version 6 and sync like the rest.
    final h = await db.saveHabit(HabitsCompanion.insert(name: 'Read', color: 1));
    await db.setHabitDone(h, DateTime(2026, 10, 30), true);
    final gid = await db.customSelect('SELECT gid FROM habit_checks').getSingle();
    expect(gid.read<String?>('gid'), isNotNull);
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('a version 6 database gains the finance tables, which sync', () async {
    final dir = Directory.systemTemp.createTempSync('hub');
    final file = File('${dir.path}/hub.db');
    File('test/fixtures/v6.db').copySync(file.path);
    final db = AppDatabase(NativeDatabase(file));
    // The columns of later versions are there too.
    expect(
      (await db.customSelect("SELECT name FROM pragma_table_info('events')").get()).map((r) => r.data['name']),
      contains('skips'),
    );
    final abn = (await db.watchAccounts().first).first;
    expect(abn.provider, '');
    expect(abn.kind, 'current');
    await db.into(db.finConnections).insert(FinConnectionsCompanion.insert(provider: 'trading212', institution: 'T'));
    await db.into(db.syncRuns).insert(SyncRunsCompanion.insert(source: 'fx', startedAt: DateTime(2026, 12, 8)));
    for (final t in ['fin_connections', 'sync_runs']) {
      final gid = await db.customSelect('SELECT gid FROM $t').getSingle();
      expect(gid.read<String?>('gid'), isNotNull, reason: t);
    }
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('a version 14 database gains note archiving and keeps its notes in the list', () async {
    final dir = Directory.systemTemp.createTempSync('hub');
    final file = File('${dir.path}/hub.db');
    // Built here instead of a fixture file: today's database, taken back to version 14.
    final old = AppDatabase(NativeDatabase(file));
    await old.saveNote(title: 'Before the archive', body: 'still here');
    await undoVersion16(old);
    await old.customStatement('ALTER TABLE notes DROP COLUMN archived');
    await old.customStatement('PRAGMA user_version = 14');
    await old.close();

    final db = AppDatabase(NativeDatabase(file));
    final note = (await db.watchNotes().first).single;
    expect((note.title, note.body, note.archived), ('Before the archive', 'still here', false));
    expect(
      (await db.customSelect("SELECT name FROM pragma_table_info('notes')").get()).map((r) => r.data['name']),
      contains('archived'),
    );
    expect((await db.customSelect('PRAGMA user_version').getSingle()).data.values.single, 16);
    // The new column syncs like the rest: archiving counts as a change.
    final before = (await db.customSelect('SELECT modified FROM notes').getSingle()).read<int>('modified');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await db.setNoteArchived(note.id, true);
    final after = (await db.customSelect('SELECT modified FROM notes').getSingle()).read<int>('modified');
    expect(after, greaterThan(before));
    expect(await db.watchNotes().first, isEmpty);
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('a version 15 database starts keeping what is deleted, and keeps everything it had', () async {
    final dir = Directory.systemTemp.createTempSync('hub');
    final file = File('${dir.path}/hub.db');
    final old = AppDatabase(NativeDatabase(file));
    await old.addTodo('Kept task');
    await old.saveNote(title: 'Kept note', body: 'still here');
    await undoVersion16(old);
    await old.customStatement('PRAGMA user_version = 15');
    await old.close();

    final db = AppDatabase(NativeDatabase(file));
    final todo = (await db.watchTodos().first).single;
    expect((todo.title, (await db.watchNotes().first).single.title), ('Kept task', 'Kept note'));
    expect(await db.recentlyDeleted(), isEmpty);
    await db.deleteTodo(todo.id);
    expect((await db.recentlyDeleted()).single.label, 'Kept task');
    expect((await db.customSelect('PRAGMA user_version').getSingle()).data.values.single, 16);
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('finishing a repeating task adds the next one', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final today = dateOnly(DateTime.now());
    final id = await db.addTodo('Gym', due: today, remindAt: today.add(const Duration(hours: 18)), repeat: 'weekly');
    await db.setTodoDone(id, true);
    final todos = await db.watchTodos().first;
    final open = todos.where((t) => !t.done && t.title == 'Gym').single;
    expect(open.due, addDays(today, 7));
    expect(open.remindAt, DateTime(today.year, today.month, today.day + 7, 18));
    expect(open.repeat, 'weekly');
    await db.close();
  });

  test('work days are stored per day', () async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.setWorkDay(DateTime(2026, 10, 5), 'work', hours: 8);
    await db.setWorkDay(DateTime(2026, 10, 5), 'off');
    await db.setWorkDay(DateTime(2026, 10, 6), 'work');
    final days = await db.watchWorkDays(DateTime(2026, 10), DateTime(2026, 11)).first;
    expect({for (final d in days) d.day: d.status}, {'2026-10-05': 'off', '2026-10-06': 'work'});
    await db.close();
  });

  test('day math ignores summer time', () {
    // Summer time ended in Europe on 25 October 2026.
    expect(addDays(DateTime(2026, 10, 24), 7), DateTime(2026, 10, 31));
    expect(daysBetween(DateTime(2026, 10, 24), DateTime(2026, 10, 26)), 2);
    expect(nextRepeat(DateTime(2026, 10, 30, 9), 'weekdays'), DateTime(2026, 11, 2, 9));
    expect(nextRepeat(DateTime(2026, 1, 31), 'monthly'), DateTime(2026, 2, 28));
  });
}

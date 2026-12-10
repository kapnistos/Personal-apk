import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/db/database.dart';

/// On phones the newest saves sit in a log beside the database (hub.sqlite-wal) until it is tidied up. Nothing may
/// miss them: not a backup, and not the app after the phone ended it halfway.
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('ember-wal'));
  tearDown(() => dir.deleteSync(recursive: true));

  AppDatabase open(String path, {bool phone = true}) =>
      AppDatabase(NativeDatabase(File(path), setup: phone ? (db) => db.execute('PRAGMA journal_mode = WAL') : null));

  test('backups and a killed app keep what is only in the log', () async {
    final path = '${dir.path}/hub.sqlite';
    // A database from before the log was used, as on a phone that updates.
    final before = open(path, phone: false);
    await before.addTodo('Old task');
    await before.close();

    final db = open(path);
    await db.addTodo('New task');
    final log = File('$path-wal');
    expect(log.existsSync() && log.lengthSync() > 0, isTrue, reason: 'the new task is in the log');

    final backup = (await exportBackup(db))['tables'] as Map;
    expect([for (final t in backup['todos'] as List) t['title']], containsAll(['Old task', 'New task']));

    // The files as they are when the app is ended without closing anything.
    final left = '${dir.path}/left.sqlite';
    File(path).copySync(left);
    log.copySync('$left-wal');
    // An older Ember, which knows nothing of the log, opens them as well.
    final again = open(left, phone: false);
    expect([for (final t in await again.select(again.todos).get()) t.title], containsAll(['Old task', 'New task']));
    await again.close();

    // Restoring goes through the same connection.
    await restoreBackup(db, jsonEncode({'app': 'Hub', 'tables': backup}), replace: true);
    expect([for (final t in await db.select(db.todos).get()) t.title], containsAll(['Old task', 'New task']));
    await db.close();
  });
}

// The app was renamed from Hub to Oikos. People see the new name; files and other devices still understand each other.
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/brand.dart';
import 'package:hub/core/db/database.dart';

void main() {
  test('the app is called Oikos and exports are named after it', () {
    expect(appName, 'Oikos');
    expect(backupFileName(DateTime(2026, 12, 8)), 'oikos-backup-2026-12-08.json');
  });

  test('a backup made before the rename still imports, and a new one keeps the same marker', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(() async {
      await a.close();
      await b.close();
    });
    await a.addTodo('Water the plants');
    final json = await backupJson(a);
    // Older builds only accept files marked 'Hub', so new files keep that marker.
    expect((jsonDecode(json) as Map)['app'], 'Hub');
    await restoreBackup(b, json, replace: true);
    expect((await b.select(b.todos).get()).map((t) => t.title), contains('Water the plants'));
  });
}

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';

/// Writes an empty database with the app's own schema, for
/// `server/agent/scripts/mock-db.mjs` to fill with the demo life:
///
///   DEMO_DB=assets/demo/hub.sqlite flutter test test/demo_db_build_test.dart
void main() {
  test('writes a fresh schema', () async {
    final path = Platform.environment['DEMO_DB'];
    if (path == null || path.isEmpty) return;
    final file = File(path);
    for (final suffix in ['', '-wal', '-shm']) {
      final f = File('${file.path}$suffix');
      if (f.existsSync()) f.deleteSync();
    }
    file.parent.createSync(recursive: true);
    final db = AppDatabase(NativeDatabase(file));
    // Opening is not lazy: the created schema has to be read back once.
    await db.customSelect('SELECT count(*) AS n FROM calendars').getSingle();
    await db.close();
  });
}

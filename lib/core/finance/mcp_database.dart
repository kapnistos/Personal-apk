import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';

import '../db/database.dart';

/// Ember's database file opened only to look at it, for the MCP server.
///
/// The app owns the file: its version may be another than this copy of the code. Opening it the normal way would
/// upgrade it behind the app's back, without the safety copy the app makes first. So nothing is upgraded or set up
/// here, and SQLite itself refuses every write.
class ReadOnlyDatabase extends AppDatabase {
  ReadOnlyDatabase(File file)
    : super(
        NativeDatabase(
          file,
          enableMigrations: false,
          setup: (db) {
            // The app may be saving at this moment: wait for it rather than fail.
            db.execute('PRAGMA busy_timeout = 5000');
            db.execute('PRAGMA query_only = ON');
          },
        ),
      );

  @override
  MigrationStrategy get migration => MigrationStrategy(onCreate: (_) async {}, onUpgrade: (_, _, _) async {});

  /// Why this file can't be read, in words for the person; null when it can.
  Future<String?> problem() async {
    final int version;
    try {
      version = (await customSelect('PRAGMA user_version').getSingle()).read<int>('user_version');
    } catch (_) {
      return 'This file is not an Ember database.';
    }
    if (version == schemaVersion) return null;
    if (version == 0) return 'This file is not an Ember database.';
    return version < schemaVersion
        ? 'This database is from an older Ember. Open the newest Ember once, then try again.'
        : 'This database is from a newer Ember than this copy of the code. Update the code, then try again.';
  }
}

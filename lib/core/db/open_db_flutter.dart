import 'dart:io' show Platform;

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

/// Default database opener inside Flutter apps.
///
/// On phones, saves go to a log beside the database first, which takes one write to storage instead of several.
/// A computer keeps the single file, because the agent and the MCP server read it there from outside.
QueryExecutor openDefaultDb(String name) => driftDatabase(
  name: name,
  native: Platform.isAndroid || Platform.isIOS
      ? DriftNativeOptions(
          setup: (db) {
            db.execute('PRAGMA busy_timeout = 5000');
            db.execute('PRAGMA journal_mode = WAL');
          },
        )
      : null,
);

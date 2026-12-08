import 'package:drift/drift.dart';

/// Fallback used when running outside Flutter (e.g. `bin/ember_mcp.dart`).
QueryExecutor openDefaultDb(String name) =>
    throw UnsupportedError('Pass a QueryExecutor (e.g. NativeDatabase) when running outside Flutter.');

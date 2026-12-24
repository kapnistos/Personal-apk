import 'dart:io';

import 'package:hub/core/finance/mcp_database.dart';
import 'package:hub/core/finance/mcp_server.dart';

/// Read-only MCP server entrypoint for Claude Desktop / Claude Code.
///
/// Usage:
///   dart run bin/ember_mcp.dart --db /path/to/hub.sqlite
/// or set `EMBER_DB_PATH`.
Future<void> main(List<String> args) async {
  final dbPath = _resolveDbPath(args);
  if (dbPath == null) {
    stderr.writeln(
      'Ember database not found. Pass --db <path-to-hub.sqlite> or set EMBER_DB_PATH.',
    );
    exitCode = 2;
    return;
  }

  final file = File(dbPath);
  if (!file.existsSync()) {
    stderr.writeln('Ember database does not exist: ${file.path}');
    exitCode = 2;
    return;
  }

  final db = ReadOnlyDatabase(file);
  try {
    final problem = await db.problem();
    if (problem != null) {
      stderr.writeln('$problem (${file.path})');
      exitCode = 2;
      return;
    }
    await EmberFinanceMcpServer(db).serveStdio();
  } finally {
    await db.close();
  }
}

String? _resolveDbPath(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a == '--db' && i + 1 < args.length) return args[i + 1];
    if (a.startsWith('--db=')) return a.substring('--db='.length);
    if (!a.startsWith('-')) return a;
  }

  final envPath = Platform.environment['EMBER_DB_PATH'];
  if (envPath != null && envPath.trim().isNotEmpty) return envPath.trim();

  final candidates = <String>[];
  final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';
  final appData = Platform.environment['APPDATA'] ?? '';
  final localAppData = Platform.environment['LOCALAPPDATA'] ?? '';

  // Where the app keeps it: the Documents folder, which OneDrive may have moved.
  if (home.isNotEmpty) {
    final s = Platform.pathSeparator;
    candidates.addAll(['$home${s}Documents${s}hub.sqlite', '$home${s}OneDrive${s}Documents${s}hub.sqlite']);
  }

  if (Platform.isWindows) {
    for (final base in [appData, localAppData]) {
      if (base.isEmpty) continue;
      candidates.addAll([
        '$base\\com.example\\hub\\hub.sqlite',
        '$base\\com.example\\hub\\hub.db',
        '$base\\Ember\\hub.sqlite',
        '$base\\hub\\hub.sqlite',
      ]);
    }
  } else if (Platform.isMacOS && home.isNotEmpty) {
    candidates.addAll([
      '$home/Library/Application Support/com.example.hub/hub.sqlite',
      '$home/Library/Application Support/hub/hub.sqlite',
      '$home/Library/Containers/com.example.hub/Data/Library/Application Support/hub.sqlite',
    ]);
  } else if (home.isNotEmpty) {
    candidates.addAll([
      '$home/.local/share/com.example.hub/hub.sqlite',
      '$home/.local/share/hub/hub.sqlite',
      '$home/.local/share/ember/hub.sqlite',
    ]);
  }

  for (final path in candidates) {
    if (File(path).existsSync()) return path;
  }
  return null;
}

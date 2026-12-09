import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

import 'database.dart';

/// What this build does with the demo database, set at build time with
/// `--dart-define=EMBER_DEMO=seed|replace`:
///
/// - empty: a normal build, nothing happens;
/// - `seed`: the demo life is put in place only when there is no database yet, so a
///   fresh install or a side-by-side demo build opens on it;
/// - `replace`: the demo life replaces what is there, once. The settings already on the
///   phone — sync, the AI choice, the name, the theme — come across, so the demo build
///   still reaches the agent on your computer.
const _demoMode = String.fromEnvironment('EMBER_DEMO');

/// The demo database that ships with the app, written by
/// `server/agent/scripts/mock-db.mjs`.
const _demoAsset = 'assets/demo/hub.sqlite';

/// Whether this build carries the demo database at all.
bool get demoBuild => _demoMode.isNotEmpty;

/// Puts the demo life in place, per [_demoMode].
Future<void> seedDemoDatabase() async {
  if (!demoBuild) return;
  final dir = await getApplicationDocumentsDirectory();
  final file = File('${dir.path}/hub.sqlite');
  if (_demoMode != 'replace' && file.existsSync()) return;
  // A replaced phone is left alone after that, so what you do in the demo stays put.
  final done = File('${file.path}.demo');
  if (_demoMode == 'replace' && done.existsSync()) return;
  await dir.create(recursive: true);
  final kept = await _keptSettings(file);
  // The write-ahead log of an older database would otherwise be replayed over this one.
  for (final suffix in ['-wal', '-shm']) {
    final side = File('${file.path}$suffix');
    if (side.existsSync()) side.deleteSync();
  }
  final bytes = await rootBundle.load(_demoAsset);
  await file.writeAsBytes(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes), flush: true);
  if (kept.isNotEmpty) await _writeSettings(file, kept);
  await done.writeAsString('$_demoMode ${DateTime.now().toIso8601String()}\n', flush: true);
}

/// The settings already on the phone, read from a copy: the database being replaced is
/// never opened by the app's own class, so an older one is left as it is.
Future<Map<String, String>> _keptSettings(File file) async {
  if (!file.existsSync()) return const {};
  final temp = Directory.systemTemp.createTempSync('ember-demo');
  try {
    final copy = File('${temp.path}/hub.sqlite');
    file.copySync(copy.path);
    // Recent settings still sit in the log, not yet in the database file.
    final wal = File('${file.path}-wal');
    if (wal.existsSync()) wal.copySync('${copy.path}-wal');
    final db = AppDatabase(NativeDatabase(copy));
    try {
      return await db.readSettings();
    } finally {
      await db.close();
    }
  } catch (_) {
    return const {};
  } finally {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  }
}

Future<void> _writeSettings(File file, Map<String, String> kept) async {
  final db = AppDatabase(NativeDatabase(file));
  try {
    for (final entry in kept.entries) {
      await db.writeSetting(entry.key, entry.value);
    }
  } finally {
    await db.close();
  }
}

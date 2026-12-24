import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';

import '../apps/research/research_file_sync.dart';
import 'backup_crypto.dart';
import 'db/database.dart';
import 'sync/sync_addresses.dart' show syncKnownKey;
import 'edition.dart';
import 'format.dart';
import 'settings.dart';
import 'sync/sync_engine.dart';
import 'sync/sync_schema.dart';

/// Tables a backup leaves out: sync bookkeeping, caches that rebuild themselves and what was deleted.
const _skipTables = {'sync_state', 'sync_tombstones', 'sqlite_sequence', 'deleted_items'};
const _skipSettings = {'news.cache', 'ai.openrouter.models', ..._keys};

/// Keys that open something. An export is a plain file that may end up anywhere, so they are never in it.
const _keys = {'syncToken', 'googleWeatherKey'};

const _syncSettings = {'syncMode', 'syncUrl', 'syncToken', syncKnownKey};

/// Settings that are this device's own memory (when it last backed up, its sync attempts): never in an export,
/// never taken from an import, kept through a full restore.
const deviceMemoryPrefix = 'device.';

/// Settings an import never writes on this device, whatever the file holds.
bool _neverImported(Object? key) => _syncSettings.contains(key) || '$key'.startsWith(deviceMemoryPrefix);

/// Settings that belong to one device: how it syncs, its menu and bar, its look, its alarms and its lock.
/// Restoring another device's backup never overwrites them here (a new, empty device still takes them).
bool deviceSetting(String key) =>
    _syncSettings.contains(key) ||
    _keys.contains(key) ||
    const {'themeMode', 'asked-notifications'}.contains(key) ||
    key.startsWith('shell.') ||
    key.startsWith('look.') ||
    key.startsWith('clock.') ||
    key.startsWith('lock.') ||
    key.startsWith(deviceMemoryPrefix);

/// Everything in the database as JSON: every table, every row, including the
/// sync ids, so a restored row is the same row on every device.
///
/// With [withFiles] (the person's own Export), the research files (test
/// attachments, curves, PDFs) come along as `researchFiles`, so the file alone
/// rebuilds everything on a new device. The automatic daily and safety copies
/// leave them out: the files sit untouched in their own folder, which nothing
/// ever empties, so copying gigabytes of PDFs into every one of those copies
/// would only fill the disk.
Future<Map<String, dynamic>> exportBackup(AppDatabase db, {bool withFiles = false}) async {
  final tables = await db
      .customSelect("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
      .get();
  final out = <String, dynamic>{};
  for (final t in tables) {
    final name = t.read<String>('name');
    if (_skipTables.contains(name)) continue;
    // A phone's own calendars stay with that phone. Put back on another one, they would be added to it a second time.
    final not = syncNotSent[name];
    final rows = await db.customSelect('SELECT * FROM "$name"${not == null ? '' : ' WHERE NOT ($not)'}').get();
    out[name] = [
      for (final r in rows)
        if (name != 'settings' ||
            !_skipSettings.contains(r.data['key']) && !'${r.data['key']}'.startsWith(deviceMemoryPrefix))
          r.data,
    ];
  }
  // 'Hub' is the app's old name. It stays the file marker so Hub and Ember can read each other's backups.
  return {
    'app': 'Hub',
    'version': db.schemaVersion,
    'createdAt': DateTime.now().toIso8601String(),
    'tables': out,
    if (withFiles) 'researchFiles': await researchFilesForBackup(db),
  };
}

Future<String> backupJson(
  AppDatabase db, {
  bool withFiles = false,
  String? password,
  bool useStoredPassword = false,
}) async {
  final plain = jsonEncode(await exportBackup(db, withFiles: withFiles));
  final effectivePassword = password ?? (useStoredPassword ? await BackupPasswordStore.instance.read() : null);
  if (effectivePassword != null && effectivePassword.isNotEmpty) {
    return encryptBackupJson(plain, effectivePassword);
  }
  return plain;
}

/// Unwraps a backup string: returns [raw] as-is when unencrypted, or decrypts it with [password].
Future<String> unwrapBackupJson(String raw, {String? password}) async {
  if (!isEncryptedBackup(raw)) return raw;
  final effective = password ?? await BackupPasswordStore.forLocalCopy() ?? '';
  return decryptBackupJson(raw, effective);
}

/// Outcome of an automated restore-and-integrity verification test of a backup payload.
class BackupVerificationResult {
  const BackupVerificationResult({
    required this.ok,
    required this.encrypted,
    required this.tables,
    required this.rows,
    required this.integrityOk,
    required this.verifiedAt,
    this.error,
  });

  final bool ok;
  final bool encrypted;
  final int tables;
  final int rows;
  final bool integrityOk;
  final DateTime verifiedAt;
  final String? error;

  String toJson() => jsonEncode({
    'ok': ok,
    'encrypted': encrypted,
    'tables': tables,
    'rows': rows,
    'integrityOk': integrityOk,
    'verifiedAt': verifiedAt.toIso8601String(),
    if (error != null) 'error': error,
  });

  static BackupVerificationResult? fromJson(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final j = jsonDecode(raw) as Map;
      return BackupVerificationResult(
        ok: j['ok'] == true,
        encrypted: j['encrypted'] == true,
        tables: (j['tables'] as num?)?.toInt() ?? 0,
        rows: (j['rows'] as num?)?.toInt() ?? 0,
        integrityOk: j['integrityOk'] == true,
        verifiedAt: DateTime.tryParse('${j['verifiedAt'] ?? ''}') ?? DateTime.fromMillisecondsSinceEpoch(0),
        error: j['error'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

const lastVerifiedBackupKey = 'backup.lastVerified';

/// Runs a full dry-run restore of [raw] into a fresh in-memory SQLite database and runs
/// `PRAGMA integrity_check` to prove the backup is readable, decryptable, and restorable. Beside the app, not in it:
/// this is seconds of work for a big backup.
Future<BackupVerificationResult> verifyBackup(String raw, {String? password}) async {
  // The keystore can only be asked from here.
  final effective = password ?? await BackupPasswordStore.forLocalCopy() ?? '';
  return Isolate.run(() => _verify(raw, effective));
}

Future<BackupVerificationResult> _verify(String raw, String password) async {
  final now = DateTime.now();
  final encrypted = isEncryptedBackup(raw);
  try {
    final plain = await unwrapBackupJson(raw, password: password);
    final decoded = jsonDecode(plain);
    if (decoded is! Map<String, dynamic> || decoded['app'] != 'Hub' || decoded['tables'] is! Map) {
      return BackupVerificationResult(
        ok: false,
        encrypted: encrypted,
        tables: 0,
        rows: 0,
        integrityOk: false,
        verifiedAt: now,
        error: 'Not a valid Ember backup',
      );
    }
    final tableCount = (decoded['tables'] as Map).length;
    final testDb = AppDatabase(NativeDatabase.memory());
    try {
      final restoredRows = await _restoreRows(testDb, decoded, replace: true);
      final check = await testDb.customSelect('PRAGMA integrity_check').get();
      final integrityOk = check.length == 1 && check.first.data.values.first?.toString().toLowerCase() == 'ok';
      return BackupVerificationResult(
        ok: integrityOk,
        encrypted: encrypted,
        tables: tableCount,
        rows: restoredRows,
        integrityOk: integrityOk,
        verifiedAt: now,
        error: integrityOk ? null : 'SQLite integrity_check failed',
      );
    } finally {
      await testDb.close();
    }
  } catch (e) {
    return BackupVerificationResult(
      ok: false,
      encrypted: encrypted,
      tables: 0,
      rows: 0,
      integrityOk: false,
      verifiedAt: now,
      error: '$e',
    );
  }
}

Future<void> saveBackupVerification(AppSettings settings, BackupVerificationResult result) =>
    settings.setRaw(lastVerifiedBackupKey, result.toJson(), quiet: true);

BackupVerificationResult? readBackupVerification(AppSettings settings) =>
    BackupVerificationResult.fromJson(settings.raw(lastVerifiedBackupKey));

/// Puts every row from a backup back. Rows with the same id are replaced by the
/// backup's version; everything else already in the app stays. Returns the rows restored.
///
/// With [replace], the app is emptied first so it holds exactly what the backup holds.
Future<int> restoreBackup(AppDatabase db, String json, {bool replace = false}) async {
  final data = jsonDecode(json) as Map<String, dynamic>;
  if (data['app'] != 'Hub' || data['tables'] is! Map) throw const FormatException('Not an Ember backup');
  final count = await _restoreRows(db, data, replace: replace);
  // Drift's streams don't see raw SQL writes; tell them everything changed.
  db.notifyUpdates({for (final t in db.allTables) TableUpdate.onTable(t)});
  await checkImportedApps(db);
  await restoreResearchFiles(data['researchFiles']);
  return count;
}

/// The rows of [restoreBackup], without anything outside [db].
Future<int> _restoreRows(AppDatabase db, Map<String, dynamic> data, {required bool replace}) async {
  final tables = (data['tables'] as Map).cast<String, dynamic>();
  final existing = {
    for (final r in await db.customSelect("SELECT name FROM sqlite_master WHERE type = 'table'").get())
      r.read<String>('name'),
  };
  var count = 0;
  await db.transaction(() async {
    // This device's own settings (sync, menu and bar, look, alarms) stay, whatever the backup holds.
    final keep = <String>{
      if (existing.contains('settings'))
        for (final r in await db.customSelect('SELECT "key" FROM settings').get())
          if (deviceSetting(r.read<String>('key'))) r.read<String>('key'),
    };
    // Emptying the app to fill it again is no deletion to undo one by one: the safety copy made before it is for that.
    final deletedBefore = existing.contains('deleted_items')
        ? (await db.customSelect('SELECT coalesce(max(id), 0) AS n FROM deleted_items').getSingle()).read<int>('n')
        : null;
    if (replace) {
      for (final name in tables.keys) {
        if (!existing.contains(name) || _skipTables.contains(name)) continue;
        if (name == 'settings') {
          final kept = keep.toList();
          await db.customStatement(
            'DELETE FROM settings${kept.isEmpty ? '' : ' WHERE "key" NOT IN (${List.filled(kept.length, '?').join(', ')})'}',
            kept,
          );
        } else {
          await db.customStatement('DELETE FROM "$name"');
        }
      }
    }
    for (final entry in tables.entries) {
      if (!existing.contains(entry.key) || _skipTables.contains(entry.key)) continue;
      final columns = {
        for (final c in await db.customSelect('PRAGMA table_info("${entry.key}")').get()) c.read<String>('name'),
      };
      for (final raw in entry.value as List) {
        final row = (raw as Map).cast<String, dynamic>()..removeWhere((k, _) => !columns.contains(k));
        if (row.isEmpty) continue;
        // How a device syncs is never copied from another one: a laptop server must not turn into a client.
        if (entry.key == 'settings' && (keep.contains(row['key']) || _neverImported(row['key']))) continue;
        final keys = row.keys.toList();
        await db.customStatement(
          'INSERT OR REPLACE INTO "${entry.key}" (${keys.map((k) => '"$k"').join(', ')}) '
          'VALUES (${List.filled(keys.length, '?').join(', ')})',
          [for (final k in keys) row[k]],
        );
        count++;
      }
    }
    if (replace && deletedBefore != null) {
      await db.customStatement('DELETE FROM deleted_items WHERE id > ?', [deletedBefore]);
    }
    // Emptying the tables marked every row as deleted for sync; the ones that came straight back are not.
    if (replace && existing.contains('sync_tombstones')) {
      for (final name in tables.keys) {
        if (!existing.contains(name) || _skipTables.contains(name)) continue;
        final hasGid = (await db.customSelect('PRAGMA table_info("$name")').get()).any(
          (c) => c.read<String>('name') == 'gid',
        );
        if (hasGid) await db.customStatement('DELETE FROM sync_tombstones WHERE gid IN (SELECT gid FROM "$name")');
      }
    }
  });
  return count;
}

/// Combines a backup with what is already here, without losing anything on either side.
///
/// Rows are matched by their sync id, never by their number on the device, so a
/// note from the phone can't overwrite a different note on the PC that happens to
/// share its number. A row on both sides keeps the newest edit. Rows only in the
/// file are added; rows only here stay. Deletions are not copied over, and
/// settings and mail accounts already here are kept. Returns the rows added or updated.
Future<int> mergeBackup(AppDatabase db, String json) async {
  final data = jsonDecode(json) as Map<String, dynamic>;
  if (data['app'] != 'Hub' || data['tables'] is! Map) throw const FormatException('Not an Ember backup');
  final tables = (data['tables'] as Map).cast<String, dynamic>();
  List<Map<String, dynamic>> rowsOf(String t) => [
    for (final r in (tables[t] as List?) ?? const []) (r as Map).cast<String, dynamic>(),
  ];

  // The file's own numbers, turned into sync ids, so links between rows survive the move.
  String gidFor(String t, Map<String, dynamic> r) {
    final natural = syncNaturalKeys[t];
    final gid = r['gid'] ?? (natural == null ? null : r[natural]);
    if (gid != null) return '$gid';
    // Very old files have no sync ids: name the row after its content, so importing twice adds it once.
    final content = Map.of(r)
      ..remove('id')
      ..remove('srv')
      ..remove('modified');
    final key = jsonEncode(Map.fromEntries(content.entries.toList()..sort((a, b) => a.key.compareTo(b.key))));
    return 'imp-$t-${key.hashCode.toRadixString(16)}-${key.length}';
  }

  final gidById = <String, Map<Object?, String>>{
    for (final t in syncedTables) t: {for (final r in rowsOf(t)) r['id']: gidFor(t, r)},
  };
  final payload = <String, List<Map<String, Object?>>>{};
  for (final t in syncedTables) {
    final fks = syncForeignKeys[t] ?? const {};
    payload[t] = [
      for (final r in rowsOf(t))
        {
          for (final e in r.entries)
            if (e.key != 'id' && e.key != 'srv' && !fks.containsKey(e.key)) e.key: e.value,
          'gid': gidFor(t, r),
          for (final MapEntry(key: col, value: parent) in fks.entries)
            if (r.containsKey(col)) '${col}_gid': r[col] == null ? null : gidById[parent]![r[col]],
        },
    ];
  }

  final engine = SyncEngine(db);
  final role =
      (await db.customSelect('SELECT role FROM sync_state WHERE id = 1').getSingleOrNull())?.read<String>('role') ??
      'none';
  var count = 0;
  // While importing, rows count as changed on this device, so sync passes them on to the others.
  await engine.setRole('import');
  try {
    count += await engine.apply({'rows': payload, 'tombstones': const []});
  } finally {
    await engine.setRole(role);
  }

  await db.transaction(() async {
    for (final r in rowsOf('settings')) {
      if (r['key'] == null || _skipSettings.contains(r['key']) || _neverImported(r['key'])) continue;
      count += await db.customUpdate(
        'INSERT OR IGNORE INTO settings ("key", "value") VALUES (?, ?)',
        variables: [Variable.withString('${r['key']}'), Variable.withString('${r['value']}')],
      );
    }
    final mailColumns = {
      for (final c in await db.customSelect('PRAGMA table_info("mailbox_accounts")').get()) c.read<String>('name'),
    }..remove('id');
    for (final raw in rowsOf('mailbox_accounts')) {
      final r = Map.of(raw)..removeWhere((k, _) => !mailColumns.contains(k));
      final known = await db
          .customSelect(
            'SELECT 1 FROM mailbox_accounts WHERE email = ? AND provider = ?',
            variables: [Variable.withString('${r['email']}'), Variable.withString('${r['provider']}')],
          )
          .getSingleOrNull();
      if (known != null || r.isEmpty) continue;
      final keys = r.keys.toList();
      await db.customStatement(
        'INSERT INTO mailbox_accounts (${keys.map((k) => '"$k"').join(', ')}) '
        'VALUES (${List.filled(keys.length, '?').join(', ')})',
        [for (final k in keys) r[k]],
      );
      count++;
    }
  });
  db.notifyUpdates({for (final t in db.allTables) TableUpdate.onTable(t)});
  await checkImportedApps(db);
  await restoreResearchFiles(data['researchFiles']);
  return count;
}

/// Before something that can't be undone: no copy, no change.
class NoSafetyCopy implements Exception {
  const NoSafetyCopy();
  @override
  String toString() => 'Could not save a copy of how things are now, so nothing was changed. Is there space left?';
}

/// [safetyBackup], or [NoSafetyCopy] when it could not be written.
Future<File> requireSafetyBackup(AppDatabase db, String why) async =>
    await safetyBackup(db, why) ?? (throw const NoSafetyCopy());

/// A copy of everything right now, kept beside the daily copies, before a merge,
/// a replace, a schema upgrade, or a device's first sync. Always writes a new file. The last 10 are kept.
Future<File?> safetyBackup(AppDatabase db, String why, {String? password}) async {
  try {
    final dir = await backupFolder();
    final at = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final file = File(
      '${dir.path}${Platform.pathSeparator}hub-${AppDatabase.dayKey(at)}-$why-${two(at.hour)}${two(at.minute)}${two(at.second)}.json',
    );
    final part = File('${file.path}.part');
    final content = await backupJson(db, password: password ?? await BackupPasswordStore.forLocalCopy());
    await part.writeAsString(content, flush: true);
    await part.rename(file.path);
    final all = listBackupsSync(dir).where((f) => !_isDaily(f)).toList();
    for (final old in all.skip(10)) {
      await old.delete();
    }
    return file;
  } catch (_) {
    return null;
  }
}

bool _isDaily(File f) => RegExp(r'hub-\d{4}-\d{2}-\d{2}\.json$').hasMatch(f.path);

/// Where automatic backups go: inside the app's own folder, one file a day, the last two weeks kept.
Future<Directory> backupFolder() async {
  final base = await getApplicationSupportDirectory();
  final dir = Directory('${base.path}${Platform.pathSeparator}backups');
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

/// Writes today's backup if there isn't one yet, encrypting if a backup password is set
/// and running an automatic restore verification test on the written file. Safe to call on every start.
Future<File?> autoBackup(
  AppDatabase db, {
  int keep = 14,
  String? password,
  bool verify = true,
  AppSettings? settings,
}) async {
  try {
    final dir = await backupFolder();
    final today = AppDatabase.dayKey(DateTime.now());
    final file = File('${dir.path}${Platform.pathSeparator}hub-$today.json');
    if (!await file.exists()) {
      final effectivePassword = password ?? await BackupPasswordStore.forLocalCopy();
      final content = await backupJson(db, password: effectivePassword);
      // Written beside it first, so a crash mid-write never leaves a broken file that counts as today's backup.
      final part = File('${file.path}.part');
      await part.writeAsString(content, flush: true);
      await part.rename(file.path);
      if (verify) {
        final res = await verifyBackup(content, password: effectivePassword);
        if (settings != null) await saveBackupVerification(settings, res);
      }
    }
    final all = (await dir.list().toList()).whereType<File>().where(_isDaily).toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    for (final old in all.skip(keep)) {
      await old.delete();
    }
    await _clearHalfWritten(dir);
    return file;
  } catch (_) {
    return null;
  }
}

/// Backups in [dir], newest first. The reason stands before the time in a name, so the name alone would put a copy
/// from this evening behind another kind from this morning, and clearing out old ones would take it straight away.
List<File> listBackupsSync(Directory dir) {
  String when(File f) {
    final m = RegExp(r'(\d{4}-\d{2}-\d{2})(?:-.*-(\d{6}))?\.json$').firstMatch(f.path);
    // The daily one has no time and goes first, as the copy to pick when in doubt.
    return m == null ? '' : '${m[1]} ${m[2] ?? 'daily'}';
  }

  return dir.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()..sort((a, b) {
    final byTime = when(b).compareTo(when(a));
    return byTime != 0 ? byTime : b.path.compareTo(a.path);
  });
}

/// Half-written copies left by an app that was closed while writing one. Nothing reads them, and each can be as big as
/// a backup.
Future<void> _clearHalfWritten(Directory dir) async {
  final before = DateTime.now().subtract(const Duration(hours: 24));
  await for (final f in dir.list()) {
    if (f is! File || !f.path.endsWith('.json.part')) continue;
    try {
      if ((await f.lastModified()).isBefore(before)) await f.delete();
    } catch (_) {}
  }
}

String backupFileName([DateTime? at]) => 'ember-backup-${AppDatabase.dayKey(at ?? DateTime.now())}.json';

/// "30 Oct" from a backup file name.
String backupLabel(File f) {
  final m = RegExp(r'(\d{4})-(\d{2})-(\d{2})').firstMatch(f.path);
  if (m == null) return f.uri.pathSegments.last;
  final day = friendlyDay(DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!)));
  final upgrade = RegExp(r'-upgrade-v(\d+)-to-v(\d+)-(\d{2})(\d{2})\d{2}\.json$').firstMatch(f.path);
  if (upgrade != null) {
    return '$day, ${upgrade[3]}:${upgrade[4]} (before upgrade v${upgrade[1]}→v${upgrade[2]})';
  }
  final extra = RegExp(r'-(merge|replace|first-sync|big-delete)-(\d{2})(\d{2})\d{2}\.json$').firstMatch(f.path);
  if (extra == null) return day;
  final what = {
    'merge': 'before merge',
    'replace': 'before replace',
    'first-sync': 'before first sync',
    'big-delete': 'before many were deleted',
  }[extra[1]];
  return '$day, ${extra[2]}:${extra[3]} ($what)';
}

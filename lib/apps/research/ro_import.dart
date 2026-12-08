import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../../core/backup.dart';
import '../../core/db/database.dart';
import '../../core/sync/sync_engine.dart';
import 'research_schema.dart';
import 'research_store.dart';

/// Reading Research Organizer backups (format version 2) into Ember.
///
/// The file is read on this device only. Rows keep Research Organizer's ids (as
/// sync id `ro-<id>`) and edit times, so importing the same file twice, or a
/// newer one later, updates rows instead of doubling them, and the newest edit
/// wins on both sides, exactly like Research Organizer's own merge.

class RoLockedException implements Exception {
  const RoLockedException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Opens a backup file's text, decrypting it when it was saved with a password.
Future<Map<String, dynamic>> openRoBackup(String text, {String? password}) async {
  final Object? raw;
  try {
    raw = jsonDecode(text);
  } catch (_) {
    throw const FormatException('This is not a Research Organizer backup');
  }
  if (raw is! Map || raw['app'] != 'research-organizer') {
    throw const FormatException('This is not a Research Organizer backup');
  }
  final d = raw.cast<String, dynamic>();
  if (d['enc'] == null) return d;
  if (password == null || password.isEmpty) throw const RoLockedException('This backup is locked with a password');
  try {
    // Same as Research Organizer: PBKDF2-SHA256, 200,000 rounds, AES-GCM 256, 16-byte tag at the end.
    final key = await Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 200000,
      bits: 256,
    ).deriveKeyFromPassword(password: password, nonce: base64Decode(d['salt'] as String));
    final data = base64Decode(d['data'] as String);
    final box = SecretBox(
      data.sublist(0, data.length - 16),
      nonce: base64Decode(d['iv'] as String),
      mac: Mac(data.sublist(data.length - 16)),
    );
    final plain = await AesGcm.with256bits().decrypt(box, secretKey: key);
    return (jsonDecode(utf8.decode(plain)) as Map).cast<String, dynamic>();
  } catch (_) {
    throw const RoLockedException('Wrong password');
  }
}

/// What a backup holds, shown before anything is written.
class RoPreview {
  RoPreview(Map<String, dynamic> d)
    : sections = {for (final k in researchKeys) k: ((d['organizer'] as Map?)?[k] as List?)?.length ?? 0},
      tests = (d['tests'] as List?)?.length ?? 0,
      pdfs = (d['docs'] as List?)?.length ?? 0,
      types = (d['types'] as List?)?.length ?? 0,
      machines = (d['machines'] as List?)?.length ?? 0,
      hasProfile = d['profile'] is Map,
      exported = DateTime.tryParse('${d['exported']}');

  final Map<String, int> sections;
  final int tests, pdfs, types, machines;
  final bool hasProfile;
  final DateTime? exported;

  int get items => sections.values.fold(0, (a, b) => a + b);
}

int _ms(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
int? _secs(Object? v) {
  final ms = _ms(v);
  return ms > 0 ? ms ~/ 1000 : null;
}

/// The research rows of a backup as sync rows, newest edit time in `modified`.
List<Map<String, Object?>> roRows(Map<String, dynamic> d) {
  final org = (d['organizer'] as Map?) ?? const {};
  final now = DateTime.now().millisecondsSinceEpoch;
  return [
    for (final k in researchKeys)
      for (final raw in (org[k] as List?) ?? const [])
        if (raw is Map && raw['id'] != null)
          () {
            final it = raw.cast<String, dynamic>();
            final rest = Map<String, dynamic>.of(it)
              ..remove('id')
              ..remove('title')
              ..remove('created')
              ..remove('updated')
              ..remove('doneAt');
            final updated = _ms(it['updated']) > 0
                ? _ms(it['updated'])
                : (_ms(it['created']) > 0 ? _ms(it['created']) : 1);
            return <String, Object?>{
              'gid': 'ro-${it['id']}',
              'section': k,
              'title': '${it['title'] ?? ''}',
              'data': jsonEncode(rest),
              'created_at': _secs(it['created']) ?? _secs(it['updated']) ?? now ~/ 1000,
              'updated_at': _secs(it['updated']) ?? _secs(it['created']) ?? now ~/ 1000,
              'done_at': _secs(it['doneAt']),
              'modified': updated,
            };
          }(),
  ];
}

class RoImportResult {
  const RoImportResult({required this.changed, required this.preview});

  /// Rows added, updated or removed (by a deletion made in Research Organizer).
  final int changed;
  final RoPreview preview;
}

/// Merges a Research Organizer backup into the app. Nothing already here is lost:
/// a row on both sides keeps its newest edit, and a safety copy of the whole
/// app is written first.
Future<RoImportResult> importRoBackup(AppDatabase db, Map<String, dynamic> d) async {
  await safetyBackup(db, 'research-import');

  // Deletions Research Organizer remembers, so a row deleted there doesn't come back.
  final tomb = <String, int>{};
  final oldTomb = await db.readResearchMeta(metaTomb);
  if (oldTomb is Map) oldTomb.forEach((k, v) => tomb['$k'] = _ms(v));
  final fileTomb = d['tomb'];
  if (fileTomb is Map) {
    fileTomb.forEach((k, v) {
      if (_ms(v) > (tomb['$k'] ?? 0)) tomb['$k'] = _ms(v);
    });
  }
  final rows = [
    for (final r in roRows(d))
      if ((tomb[(r['gid'] as String).substring(3)] ?? -1) < (r['modified'] as int)) r,
  ];

  final engine = SyncEngine(db);
  final role =
      (await db.customSelect('SELECT role FROM sync_state WHERE id = 1').getSingleOrNull())?.read<String>('role') ??
      'none';
  var changed = 0;
  // Imported rows count as changed on this device, so sync passes them on.
  await engine.setRole('import');
  try {
    changed = await engine.apply({
      'rows': {'research_items': rows},
      'tombstones': [
        for (final e in tomb.entries) {'gid': 'ro-${e.key}', 'tbl': 'research_items', 'at': e.value},
      ],
    });
  } finally {
    await engine.setRole(role);
  }

  // Settings: specimen types and machines are joined by name, the newer profile wins.
  Future<void> joinByName(String key, Object? incoming) async {
    if (incoming is! List) return;
    final have = await db.readResearchMeta(key);
    final list = [if (have is List) ...have];
    final names = {
      for (final x in list)
        if (x is Map) '${x['name']}',
    };
    var added = false;
    for (final x in incoming) {
      if (x is Map && !names.contains('${x['name']}')) {
        list.add(x);
        names.add('${x['name']}');
        added = true;
      }
    }
    if (added || have == null) await db.writeResearchMeta(key, list);
  }

  await joinByName(metaTypes, d['types']);
  await joinByName(metaMachines, d['machines']);
  final profile = d['profile'];
  if (profile is Map) {
    final have = await db.readResearchMeta(metaProfile);
    if (have is! Map || _ms(profile['updated']) > _ms(have['updated'])) {
      await db.writeResearchMeta(metaProfile, {if (have is Map) ...have, ...profile});
    }
  }
  if (tomb.isNotEmpty) await db.writeResearchMeta(metaTomb, tomb);
  return RoImportResult(changed: changed, preview: RoPreview(d));
}

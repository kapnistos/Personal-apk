import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';

import '../../core/backup.dart';
import '../../core/db/database.dart';
import '../../core/sync/sync_engine.dart';
import 'research_csv.dart';
import 'research_files.dart';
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
  int get totalItems => items + tests + pdfs;
}

int _ms(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
int? _secs(Object? v) {
  final ms = _ms(v);
  return ms > 0 ? ms ~/ 1000 : null;
}

/// Ids Ember gives out itself. A backup made by Ember on another device carries them, and that device's rows can come
/// in through sync as well: with a prefix they would be different rows, and everything would be there twice.
final _emberId = RegExp(r'^[0-9a-f]{32}$');

String _gidForRoId(Object id) {
  final raw = '$id';
  return raw.startsWith('ember-') || _emberId.hasMatch(raw) ? raw : 'ro-$raw';
}

String _tombKeyForGid(String gid) => gid.startsWith('ro-') ? gid.substring(3) : gid;

Map<String, dynamic> _normalizeTestData(Map<String, dynamic> it) {
  final rest = Map<String, dynamic>.of(it)
    ..remove('id')
    ..remove('title')
    ..remove('created')
    ..remove('updated')
    ..remove('doneAt')
    ..remove('type')
    ..remove('params')
    ..remove('mopts')
    ..remove('checks')
    ..remove('teff')
    ..remove('files');

  void setIfPresent(String key, Object? value) {
    if (value != null && (value is! String || value.isNotEmpty)) {
      rest[key] = value;
    }
  }

  setIfPresent('specimenType', it['specimenType'] ?? it['type']);
  setIfPresent('parameters', it['parameters'] ?? it['params']);
  setIfPresent('machineOptions', it['machineOptions'] ?? it['mopts']);
  setIfPresent('checklist', it['checklist'] ?? it['checks']);
  setIfPresent('effectiveTemp', it['effectiveTemp'] ?? it['teff']);

  final rawFiles = (it['attachments'] as List?) ?? (it['files'] as List?) ?? const [];
  final attachments = <Map<String, dynamic>>[];
  for (final rawF in rawFiles) {
    if (rawF is! Map) continue;
    final f = rawF.cast<String, dynamic>();
    attachments.add({
      'id': '${f['id'] ?? newResearchUid('f')}',
      'name': '${f['name'] ?? 'file'}',
      'mime': '${f['mime'] ?? f['type'] ?? guessResearchMime('${f['name'] ?? ''}')}',
      'size': f['size'] ?? 0,
      if (f['relPath'] != null) 'relPath': '${f['relPath']}',
    });
  }
  if (attachments.isNotEmpty) rest['attachments'] = attachments;

  if (rest['curveSummary'] == null && it['curve'] != null) {
    final curve = ResearchCurve.fromJson(it['curve']);
    if (curve != null) {
      final summary = analyzeResearchCurve(curve);
      if (summary != null) rest['curveSummary'] = summary.toJson();
    }
  }
  return rest;
}

Map<String, dynamic> _normalizeDocData(Map<String, dynamic> it) {
  final rest = Map<String, dynamic>.of(it)
    ..remove('id')
    ..remove('title')
    ..remove('created')
    ..remove('updated')
    ..remove('doneAt')
    ..remove('b64')
    ..remove('type')
    ..remove('cat')
    ..remove('paper');

  final name = '${it['name'] ?? it['title'] ?? 'document.pdf'}';
  rest['name'] = name;
  rest['mime'] = '${it['mime'] ?? it['type'] ?? guessResearchMime(name)}';
  rest['size'] = it['size'] ?? 0;
  rest['category'] = '${it['category'] ?? it['cat'] ?? 'Paper'}';
  final paper = '${it['paperId'] ?? it['paper'] ?? ''}'.trim();
  if (paper.isNotEmpty) {
    rest['paperId'] = paper.startsWith('ro-') ? paper : _gidForRoId(paper);
  }
  return rest;
}

/// The research rows of a backup (8 organizer sections + `tests` + `docs`) as sync rows,
/// with newest edit time in `modified`. Binary `b64` blobs are stripped so SQLite stays light.
List<Map<String, Object?>> roRows(Map<String, dynamic> d) {
  final org = (d['organizer'] as Map?) ?? const {};
  final now = DateTime.now().millisecondsSinceEpoch;
  final out = <Map<String, Object?>>[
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
              'gid': _gidForRoId(it['id']!),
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

  for (final raw in (d['tests'] as List?) ?? const []) {
    if (raw is! Map || raw['id'] == null) continue;
    final it = raw.cast<String, dynamic>();
    final updated = _ms(it['updated']) > 0
        ? _ms(it['updated'])
        : (_ms(it['created']) > 0 ? _ms(it['created']) : 1);
    final rawTitle = '${it['title'] ?? ''}'.trim();
    final code = '${it['code'] ?? ''}'.trim();
    final title = rawTitle.isNotEmpty ? rawTitle : code;
    final doneAt = _secs(it['doneAt']) ?? (it['status'] == 'Done' ? _secs(it['updated']) : null);
    out.add({
      'gid': _gidForRoId(it['id']!),
      'section': 'tests',
      'title': title,
      'data': jsonEncode(_normalizeTestData(it)),
      'created_at': _secs(it['created']) ?? _secs(it['updated']) ?? now ~/ 1000,
      'updated_at': _secs(it['updated']) ?? _secs(it['created']) ?? now ~/ 1000,
      'done_at': doneAt,
      'modified': updated,
    });
  }

  for (final raw in (d['docs'] as List?) ?? const []) {
    if (raw is! Map || raw['id'] == null) continue;
    final it = raw.cast<String, dynamic>();
    final updated = _ms(it['updated']) > 0
        ? _ms(it['updated'])
        : (_ms(it['created']) > 0 ? _ms(it['created']) : 1);
    final title = '${it['title'] ?? it['name'] ?? ''}'.trim();
    out.add({
      'gid': _gidForRoId(it['id']!),
      'section': 'pdfs',
      'title': title,
      'data': jsonEncode(_normalizeDocData(it)),
      'created_at': _secs(it['created']) ?? _secs(it['updated']) ?? now ~/ 1000,
      'updated_at': _secs(it['updated']) ?? _secs(it['created']) ?? now ~/ 1000,
      'done_at': null,
      'modified': updated,
    });
  }

  return out;
}

Future<void> _materializeRoFiles(
  List<Map<String, Object?>> rows,
  Map<String, dynamic> d,
  Directory filesDir,
) async {
  final rawTests = <String, Map<String, dynamic>>{
    for (final raw in (d['tests'] as List?) ?? const [])
      if (raw is Map && raw['id'] != null) _gidForRoId(raw['id']!): raw.cast<String, dynamic>(),
  };
  final rawDocs = <String, Map<String, dynamic>>{
    for (final raw in (d['docs'] as List?) ?? const [])
      if (raw is Map && raw['id'] != null) _gidForRoId(raw['id']!): raw.cast<String, dynamic>(),
  };

  for (final row in rows) {
    final section = row['section'];
    final gid = row['gid'] as String;
    if (section == 'tests') {
      final src = rawTests[gid] ?? rawTests['ro-$gid'] ?? rawTests[_tombKeyForGid(gid)];
      if (src == null) continue;
      final srcFiles = ((src['attachments'] as List?) ?? (src['files'] as List?) ?? const []).whereType<Map>().toList();
      if (srcFiles.isEmpty) continue;
      final data = (jsonDecode(row['data'] as String) as Map).cast<String, dynamic>();
      final attachments = ((data['attachments'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
      var touched = false;
      for (var i = 0; i < srcFiles.length && i < attachments.length; i++) {
        final b64 = srcFiles[i]['b64'];
        if (b64 is String && b64.isNotEmpty) {
          try {
            final bytes = base64Decode(b64);
            final saved = await saveTestAttachmentBytes(
              testKey: gid,
              fileName: '${attachments[i]['name'] ?? 'file'}',
              bytes: bytes,
              mime: '${attachments[i]['mime'] ?? ''}',
              id: '${attachments[i]['id'] ?? newResearchUid('f')}',
              baseDir: filesDir,
            );
            attachments[i] = saved;
            touched = true;
          } catch (_) {}
        }
      }
      if (touched) {
        data['attachments'] = attachments;
        row['data'] = jsonEncode(data);
      }
    } else if (section == 'pdfs') {
      final src = rawDocs[gid] ?? rawDocs['ro-$gid'] ?? rawDocs[_tombKeyForGid(gid)];
      final b64 = src?['b64'];
      if (b64 is String && b64.isNotEmpty) {
        try {
          final data = (jsonDecode(row['data'] as String) as Map).cast<String, dynamic>();
          final saved = await savePdfFileBytes(
            fileName: '${data['name'] ?? row['title'] ?? 'document.pdf'}',
            bytes: base64Decode(b64),
            mime: '${data['mime'] ?? 'application/pdf'}',
            baseDir: filesDir,
          );
          data['relPath'] = saved['relPath'];
          data['size'] = saved['size'];
          row['data'] = jsonEncode(data);
        } catch (_) {}
      }
    }
  }
}

class RoImportResult {
  const RoImportResult({required this.changed, required this.preview});

  /// Rows added, updated or removed (by a deletion made in Research Organizer).
  final int changed;
  final RoPreview preview;
}

/// Merges a Research Organizer backup into the app. Nothing already here is lost:
/// a row on both sides keeps its newest edit, and a safety copy of the whole
/// app is written first. When [filesDir] is provided, base64 test attachments and
/// PDFs are decoded to disk under `<filesDir>/research_files/`.
Future<RoImportResult> importRoBackup(
  AppDatabase db,
  Map<String, dynamic> d, {
  Directory? filesDir,
}) async {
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
  // Found here with or without the prefix, they are the same rows, not new ones. Earlier versions gave Ember's own
  // ids the prefix too.
  final have = {
    for (final r in await db.customSelect('SELECT gid, modified FROM research_items WHERE gid IS NOT NULL').get())
      r.read<String>('gid'): r.read<int>('modified'),
  };
  String own(String gid) {
    final other = gid.startsWith('ro-') ? gid.substring(3) : 'ro-$gid';
    return !have.containsKey(gid) && have.containsKey(other) ? other : gid;
  }

  final all = roRows(d);
  for (final r in all) {
    r['gid'] = own(r['gid'] as String);
    if (r['section'] != 'pdfs') continue;
    final data = (jsonDecode(r['data'] as String) as Map).cast<String, dynamic>();
    final paper = data['paperId'];
    if (paper is String && own(paper) != paper) r['data'] = jsonEncode({...data, 'paperId': own(paper)});
  }
  final rows = [
    for (final r in all)
      if ((tomb[_tombKeyForGid(r['gid'] as String)] ?? -1) < (r['modified'] as int)) r,
  ];
  if (filesDir != null) {
    // Only for rows that go in: the same backup imported again would write every file once more for nothing.
    await _materializeRoFiles([
      for (final r in rows)
        if ((have[r['gid']] ?? -1) < (r['modified'] as int)) r,
    ], d, filesDir);
  }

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
        for (final e in tomb.entries) {'gid': own(_gidForRoId(e.key)), 'tbl': 'research_items', 'at': e.value},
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

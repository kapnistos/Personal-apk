import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import '../../core/db/database.dart';
import 'research_files.dart';
import 'research_schema.dart';
import 'research_store.dart';

String _roIdFromGid(String? gid, int dbId) {
  if (gid != null && gid.startsWith('ro-') && gid.length > 3) {
    return gid.substring(3);
  }
  if (gid != null && gid.isNotEmpty) return gid;
  return 'ember-$dbId';
}

int _toMs(int? epochSecs, DateTime fallback) =>
    epochSecs != null && epochSecs > 0 ? epochSecs * 1000 : fallback.millisecondsSinceEpoch;

/// Builds the full Research Organizer v2 backup map (`app: 'research-organizer'`, `version: 2`)
/// from Ember's `research_items` and `research_meta` tables.
Future<Map<String, dynamic>> buildRoBackupMap(
  AppDatabase db, {
  Directory? filesBaseDir,
  DateTime? exportedAt,
}) async {
  final rawRows = await db
      .customSelect(
        'SELECT id, gid, section, title, data, created_at, updated_at, done_at, modified FROM research_items',
      )
      .get();

  final organizer = <String, List<Map<String, dynamic>>>{for (final k in researchKeys) k: []};
  final tests = <Map<String, dynamic>>[];
  final docs = <Map<String, dynamic>>[];

  for (final r in rawRows) {
    final section = r.read<String>('section');
    final dbId = r.read<int>('id');
    final gid = r.readNullable<String>('gid');
    final roId = _roIdFromGid(gid, dbId);
    final title = r.read<String>('title');
    final rawData = r.read<String>('data');
    Map<String, dynamic> data;
    try {
      data = (jsonDecode(rawData) as Map).cast<String, dynamic>();
    } catch (_) {
      data = {};
    }

    final createdAt = r.readNullable<int>('created_at');
    final updatedAt = r.readNullable<int>('updated_at');
    final doneAt = r.readNullable<int>('done_at');
    final modified = r.read<int>('modified');
    final now = DateTime.now();
    final createdMs = _toMs(createdAt, now);
    final updatedMs = modified > 0 ? modified : _toMs(updatedAt, now);

    if (organizer.containsKey(section)) {
      organizer[section]!.add({
        ...data,
        'id': roId,
        'title': title,
        'created': createdMs,
        'updated': updatedMs,
        if (doneAt != null && doneAt > 0) 'doneAt': doneAt * 1000,
      });
    } else if (section == 'tests') {
      final attachments = (data['attachments'] as List?) ?? (data['files'] as List?) ?? const [];
      final packedFiles = <Map<String, dynamic>>[];
      for (final rawF in attachments) {
        if (rawF is! Map) continue;
        final f = rawF.cast<String, dynamic>();
        String? b64 = f['b64'] as String?;
        if ((b64 == null || b64.isEmpty) && filesBaseDir != null && f['relPath'] is String) {
          final diskFile = await resolveResearchFile('${f['relPath']}', baseDir: filesBaseDir);
          if (diskFile != null) {
            b64 = base64Encode(await diskFile.readAsBytes());
          }
        }
        packedFiles.add({
          'id': '${f['id'] ?? newResearchUid('f')}',
          'name': '${f['name'] ?? 'file'}',
          'type': '${f['mime'] ?? f['type'] ?? 'application/octet-stream'}',
          'size': f['size'] ?? 0,
          if (b64 != null && b64.isNotEmpty) 'b64': b64,
        });
      }

      final testOut = Map<String, dynamic>.of(data)
        ..remove('specimenType')
        ..remove('parameters')
        ..remove('machineOptions')
        ..remove('checklist')
        ..remove('effectiveTemp')
        ..remove('attachments');
      tests.add({
        ...testOut,
        'id': roId,
        'title': title,
        if (data['code'] != null) 'code': data['code'],
        if (data['specimenType'] != null || data['type'] != null) 'type': data['specimenType'] ?? data['type'],
        if (data['parameters'] != null || data['params'] != null) 'params': data['parameters'] ?? data['params'],
        if (data['machineOptions'] != null || data['mopts'] != null) 'mopts': data['machineOptions'] ?? data['mopts'],
        if (data['results'] != null) 'results': data['results'],
        if (data['checklist'] != null || data['checks'] != null) 'checks': data['checklist'] ?? data['checks'],
        if (data['effectiveTemp'] != null || data['teff'] != null) 'teff': data['effectiveTemp'] ?? data['teff'],
        'files': packedFiles,
        'created': createdMs,
        'updated': updatedMs,
      });
    } else if (section == 'pdfs') {
      String? b64 = data['b64'] as String?;
      if ((b64 == null || b64.isEmpty) && filesBaseDir != null && data['relPath'] is String) {
        final diskFile = await resolveResearchFile('${data['relPath']}', baseDir: filesBaseDir);
        if (diskFile != null) {
          b64 = base64Encode(await diskFile.readAsBytes());
        }
      }
      var paperRef = '${data['paperId'] ?? data['paper'] ?? ''}';
      if (paperRef.startsWith('ro-')) paperRef = paperRef.substring(3);
      final docOut = Map<String, dynamic>.of(data)
        ..remove('mime')
        ..remove('category')
        ..remove('paperId')
        ..remove('relPath')
        ..remove('b64');
      docs.add({
        ...docOut,
        'id': roId,
        'title': title,
        'name': '${data['name'] ?? title}',
        'type': '${data['mime'] ?? data['type'] ?? 'application/pdf'}',
        'size': data['size'] ?? 0,
        'cat': '${data['category'] ?? data['cat'] ?? 'Paper'}',
        'paper': paperRef,
        'added': data['added'] ?? createdMs,
        'created': createdMs,
        'updated': updatedMs,
        if (b64 != null && b64.isNotEmpty) 'b64': b64,
      });
    }
  }

  final types = await db.readResearchMeta(metaTypes);
  final machines = await db.readResearchMeta(metaMachines);
  final profile = await db.readResearchMeta(metaProfile);
  final tomb = await db.readResearchMeta(metaTomb);

  return {
    'app': 'research-organizer',
    'version': 2,
    'exported': (exportedAt ?? DateTime.now().toUtc()).toIso8601String(),
    'from': kIsWeb ? 'web' : Platform.operatingSystem,
    'types': types is List ? types : const [],
    'machines': machines is List ? machines : const [],
    'tests': tests,
    'docs': docs,
    'organizer': organizer,
    if (profile is Map) 'profile': profile,
    if (tomb is Map) 'tomb': tomb,
  };
}

/// Encrypts [plainJson] using PBKDF2-SHA256 (200,000 iterations) + AES-GCM 256
/// with a 16-byte random salt and 12-byte random IV, matching `openRoBackup`.
Future<String> sealRoBackupJson(Map<String, dynamic> backup, String password) async {
  final rng = Random.secure();
  final salt = List<int>.generate(16, (_) => rng.nextInt(256));
  final iv = List<int>.generate(12, (_) => rng.nextInt(256));

  final key = await Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: 200000,
    bits: 256,
  ).deriveKeyFromPassword(password: password, nonce: salt);

  final plainBytes = utf8.encode(jsonEncode(backup));
  final box = await AesGcm.with256bits().encrypt(plainBytes, secretKey: key, nonce: iv);
  final combined = <int>[...box.cipherText, ...box.mac.bytes];

  return jsonEncode({
    'app': 'research-organizer',
    'enc': 'aes-gcm-pbkdf2',
    'salt': base64Encode(salt),
    'iv': base64Encode(iv),
    'data': base64Encode(combined),
  });
}

/// Exports Ember's research data as a Research Organizer v2 JSON backup string.
/// When [password] is non-empty, encrypts the payload with PBKDF2-SHA256 + AES-GCM 256.
Future<String> exportRoBackup(
  AppDatabase db, {
  String? password,
  Directory? filesBaseDir,
  DateTime? exportedAt,
}) async {
  final backup = await buildRoBackupMap(db, filesBaseDir: filesBaseDir, exportedAt: exportedAt);
  if (password != null && password.isNotEmpty) {
    return sealRoBackupJson(backup, password);
  }
  return jsonEncode(backup);
}

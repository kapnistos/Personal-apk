import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/db/database.dart';
import '../../core/kept_files.dart';
import 'research_files.dart';

/// Moving research files (test attachments, raw curves, PDFs) and files kept in
/// spaces between devices and into backups.
///
/// Research rows already sync; they point at their files by `relPath`, a path
/// under the app's research_files folder. This module makes sure the bytes
/// follow: after every sync a device uploads the files the laptop lacks and
/// downloads the ones it lacks itself. A file is only ever added, never
/// overwritten or deleted, so a sync can't lose anything: if two devices made
/// different files under the same name, each keeps its own and the clash is
/// counted as a failure.

/// Largest single file that travels (a long video would not).
const researchFileMaxBytes = 300 * 1024 * 1024;

/// A file a research row points at.
class ResearchFileRef {
  const ResearchFileRef(this.relPath, this.size);
  final String relPath;

  /// Bytes the row says the file has, or null when it doesn't say.
  final int? size;
}

/// A relPath with nothing that could climb out of the research folder, or null.
String? cleanResearchPath(String? raw) {
  if (raw == null) return null;
  final parts = raw.replaceAll('\\', '/').split('/').where((p) => p.isNotEmpty && p != '.' && p != '..').toList();
  if (parts.isEmpty || parts.any((p) => p.contains(':'))) return null;
  return parts.join('/');
}

/// Every file any research row points at (maps with a `relPath`, at any depth of the row's data), and the files kept
/// in spaces.
Future<List<ResearchFileRef>> researchFileRefs(AppDatabase db) async {
  final out = <String, ResearchFileRef>{};
  void walk(Object? v) {
    if (v is Map) {
      final p = cleanResearchPath(v['relPath'] is String ? v['relPath'] as String : null);
      if (p != null) out[p] = ResearchFileRef(p, (v['size'] as num?)?.toInt());
      v.values.forEach(walk);
    } else if (v is List) {
      v.forEach(walk);
    }
  }

  for (final r in await db.select(db.researchItems).get()) {
    try {
      walk(jsonDecode(r.data));
    } catch (_) {}
  }
  final kept = await db.customSelect("SELECT url FROM space_items WHERE kind = 'file'").get();
  for (final r in kept) {
    final p = cleanResearchPath(KeptFiles.relOf(r.read<String>('url')));
    if (p != null) out[p] = ResearchFileRef(p, null);
  }
  return out.values.toList();
}

Future<File> _fileAt(String relPath, Directory? baseDir) async {
  // Files from spaces have a folder of their own, beside the research data.
  if (relPath.startsWith(KeptFiles.prefix)) return KeptFiles.fileAt(relPath, baseDir);
  final root = await researchFilesRoot(baseDir);
  return File('${root.path}${Platform.pathSeparator}${relPath.split('/').join(Platform.pathSeparator)}');
}

/// Writes a stream to [relPath] through a .part file, so a cut connection never
/// leaves a half file under the real name. Refuses to overwrite.
Future<bool> _writeNew(String relPath, Stream<List<int>> bytes, Directory? baseDir, {int? expected}) async {
  final f = await _fileAt(relPath, baseDir);
  if (await f.exists()) return false;
  await f.parent.create(recursive: true);
  final part = File('${f.path}.part');
  final sink = part.openWrite();
  var n = 0;
  try {
    await for (final chunk in bytes) {
      n += chunk.length;
      if (n > researchFileMaxBytes) throw const FileSystemException('File too large');
      sink.add(chunk);
    }
    await sink.flush();
    await sink.close();
  } catch (_) {
    await sink.close().catchError((_) {});
    if (await part.exists()) await part.delete();
    rethrow;
  }
  if (expected != null && expected > 0 && n != expected) {
    await part.delete();
    throw const FileSystemException('Size does not match');
  }
  if (await f.exists()) {
    await part.delete();
    return false;
  }
  await part.rename(f.path);
  return true;
}

// Server side (the laptop).

/// Answers /files requests on the sync server. Returns false when the request is not about files.
/// The caller has already checked the sync key.
Future<bool> handleResearchFiles(HttpRequest req, {Directory? baseDir}) async {
  if (!req.uri.path.startsWith('/files')) return false;
  final res = req.response;
  if (req.method == 'POST' && req.uri.path == '/files/missing') {
    final body = jsonDecode(await utf8.decoder.bind(req).join());
    final paths = [for (final p in ((body as Map)['paths'] as List? ?? const [])) cleanResearchPath('$p')];
    final missing = <String>[];
    for (final p in paths.whereType<String>()) {
      if (!await (await _fileAt(p, baseDir)).exists()) missing.add(p);
    }
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode({'missing': missing}));
    return true;
  }
  final path = cleanResearchPath(req.uri.queryParameters['path']);
  if (path == null) {
    res.statusCode = HttpStatus.badRequest;
    return true;
  }
  if (req.method == 'GET' && req.uri.path == '/files') {
    final f = await _fileAt(path, baseDir);
    if (!await f.exists()) {
      res.statusCode = HttpStatus.notFound;
      return true;
    }
    res.headers.contentType = ContentType.binary;
    res.contentLength = await f.length();
    await res.addStream(f.openRead());
    return true;
  }
  if (req.method == 'PUT' && req.uri.path == '/files') {
    final existing = await _fileAt(path, baseDir);
    if (await existing.exists()) {
      // Same name already here: fine if it is the same size, a clash otherwise. Never overwritten.
      res.statusCode = await existing.length() == req.contentLength ? HttpStatus.ok : HttpStatus.conflict;
      await req.drain<void>();
      return true;
    }
    if (req.contentLength > researchFileMaxBytes) {
      res.statusCode = HttpStatus.requestEntityTooLarge;
      await req.drain<void>();
      return true;
    }
    final ok = await _writeNew(path, req, baseDir, expected: req.contentLength > 0 ? req.contentLength : null);
    res.statusCode = ok ? HttpStatus.created : HttpStatus.conflict;
    return true;
  }
  res.statusCode = HttpStatus.methodNotAllowed;
  return true;
}

// Client side (phones, other PCs).

/// What one file pass did.
class ResearchFileSyncResult {
  const ResearchFileSyncResult({this.uploaded = 0, this.downloaded = 0, this.failed = 0});
  final int uploaded, downloaded, failed;
}

/// After a row sync: sends the laptop the files it lacks, then fetches the ones
/// this device lacks. Never throws; problems are counted in [ResearchFileSyncResult.failed].
Future<ResearchFileSyncResult> syncResearchFiles(
  AppDatabase db,
  Uri Function(String path, [Map<String, String>? query]) endpoint,
  String token, {
  Directory? baseDir,
  http.Client? client,
}) async {
  final c = client ?? http.Client();
  final auth = {'authorization': 'Bearer $token'};
  var up = 0, down = 0, failed = 0;
  try {
    final refs = await researchFileRefs(db);
    if (refs.isEmpty) return const ResearchFileSyncResult();
    final here = <String>[];
    final missingHere = <ResearchFileRef>[];
    for (final r in refs) {
      (await (await _fileAt(r.relPath, baseDir)).exists()) ? here.add(r.relPath) : missingHere.add(r);
    }

    if (here.isNotEmpty) {
      final res = await c
          .post(
            endpoint('/files/missing'),
            headers: {...auth, 'content-type': 'application/json'},
            body: jsonEncode({'paths': here}),
          )
          .timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) throw 'Server answered ${res.statusCode}';
      for (final p in ((jsonDecode(res.body) as Map)['missing'] as List? ?? const []).cast<String>()) {
        try {
          final f = await _fileAt(p, baseDir);
          final len = await f.length();
          if (len > researchFileMaxBytes) {
            failed++;
            continue;
          }
          final put = http.StreamedRequest('PUT', endpoint('/files', {'path': p}))
            ..headers.addAll(auth)
            ..contentLength = len;
          unawaited(f.openRead().pipe(put.sink).catchError((_) {}));
          final sent = await c.send(put).timeout(const Duration(minutes: 10));
          await sent.stream.drain<void>();
          if (sent.statusCode == 201 || sent.statusCode == 200) {
            up++;
          } else {
            failed++;
          }
        } catch (_) {
          failed++;
        }
      }
    }

    for (final r in missingHere) {
      try {
        final get = http.Request('GET', endpoint('/files', {'path': r.relPath}))..headers.addAll(auth);
        final res = await c.send(get).timeout(const Duration(minutes: 10));
        if (res.statusCode != 200) {
          await res.stream.drain<void>();
          // 404: the laptop doesn't have it yet either; the device that made it will send it.
          if (res.statusCode != 404) failed++;
          continue;
        }
        if (await _writeNew(r.relPath, res.stream, baseDir, expected: r.size)) down++;
      } catch (_) {
        failed++;
      }
    }
  } catch (_) {
    failed++;
  } finally {
    if (client == null) c.close();
  }
  return ResearchFileSyncResult(uploaded: up, downloaded: down, failed: failed);
}

// Backups.

/// The bytes of every research file, by relPath, for a full export. Files over
/// [researchFileMaxBytes] or missing on this device are left out.
Future<Map<String, String>> researchFilesForBackup(AppDatabase db, {Directory? baseDir}) async {
  final out = <String, String>{};
  for (final r in await researchFileRefs(db)) {
    final f = await _fileAt(r.relPath, baseDir);
    if (!await f.exists() || await f.length() > researchFileMaxBytes) continue;
    out[r.relPath] = base64Encode(await f.readAsBytes());
  }
  return out;
}

/// Puts files from a backup back. Files already here are kept as they are. Returns how many were written.
Future<int> restoreResearchFiles(Object? files, {Directory? baseDir}) async {
  if (files is! Map) return 0;
  var n = 0;
  for (final e in files.entries) {
    final p = cleanResearchPath('${e.key}');
    if (p == null || e.value is! String) continue;
    try {
      if (await _writeNew(p, Stream.value(base64Decode(e.value as String)), baseDir)) n++;
    } catch (_) {}
  }
  return n;
}

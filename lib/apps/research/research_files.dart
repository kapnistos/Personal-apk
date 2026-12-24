import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:hub/core/kept_files.dart';
import 'package:hub/core/snack.dart';

/// Replaces characters that are invalid in Windows/POSIX file or folder names.
String sanitizeResearchName(String raw, {String fallback = 'file'}) {
  final cleaned = raw.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') return fallback;
  if (cleaned.length <= 80) return cleaned;
  // Not through the middle of an emoji: half of one is no valid file name.
  final cut = (cleaned.codeUnitAt(79) & 0xFC00) == 0xD800 ? 79 : 80;
  return cleaned.substring(0, cut).trim();
}

/// Generates a compact unique id for attachments/records without external packages.
String newResearchUid([String prefix = 'r']) {
  final t = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  return '$prefix$t';
}

/// Root folder `<appDocs>/research_files` where test attachments and PDFs live on disk.
Future<Directory> researchFilesRoot([Directory? baseDir]) async {
  final base = baseDir ?? await getApplicationDocumentsDirectory();
  final dir = Directory('${base.path}${Platform.pathSeparator}research_files');
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

/// Folder `<appDocs>/research_files/<testId>` for one test's attachments.
Future<Directory> researchTestFilesDir(String testKey, {Directory? baseDir}) async {
  final root = await researchFilesRoot(baseDir);
  final safeKey = sanitizeResearchName(testKey, fallback: 'test');
  final dir = Directory('${root.path}${Platform.pathSeparator}$safeKey');
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

/// Folder `<appDocs>/research_files/pdfs` for the PDF library.
Future<Directory> researchPdfFilesDir({Directory? baseDir}) async {
  final root = await researchFilesRoot(baseDir);
  final dir = Directory('${root.path}${Platform.pathSeparator}pdfs');
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

/// The name a new file gets on disk: its own, with a random mark. Files sync by their path, so two devices that each
/// add "data.csv" must never end up with the same one. Paths written down earlier stay as they are.
String _storedFileName(String desiredName) {
  final dot = desiredName.lastIndexOf('.');
  final hasExt = dot > 0 && desiredName.length - dot <= 12;
  final stem = sanitizeResearchName(hasExt ? desiredName.substring(0, dot) : desiredName);
  final ext = hasExt ? sanitizeResearchName(desiredName.substring(dot), fallback: '') : '';
  const letters = '0123456789abcdefghijklmnopqrstuvwxyz';
  final mark = [for (var i = 0; i < 10; i++) letters[_random.nextInt(letters.length)]].join();
  return '${stem}_$mark$ext';
}

final _random = Random.secure();

/// Writes [bytes] to a new file in [dir] as they come in, so a large file never has to fit in memory. A copy that
/// stops halfway leaves nothing behind.
Future<(String, int)> _store(Directory dir, String fileName, Stream<List<int>> bytes) async {
  final storedName = _storedFileName(fileName);
  final file = File('${dir.path}${Platform.pathSeparator}$storedName');
  final sink = file.openWrite();
  var size = 0;
  try {
    await sink.addStream(
      bytes.map((chunk) {
        size += chunk.length;
        return chunk;
      }),
    );
    await sink.flush();
    await sink.close();
  } catch (_) {
    await sink.close().catchError((_) {});
    if (await file.exists()) await file.delete();
    rethrow;
  }
  return (storedName, size);
}

/// Writes an attachment to `<appDocs>/research_files/<testKey>/<filename>` and returns
/// the metadata map `{id, name, mime, size, relPath}` for SQLite JSON storage.
Future<Map<String, dynamic>> saveTestAttachment({
  required String testKey,
  required String fileName,
  required Stream<List<int>> bytes,
  String? mime,
  String? id,
  Directory? baseDir,
}) async {
  final safeKey = sanitizeResearchName(testKey, fallback: 'test');
  final dir = await researchTestFilesDir(safeKey, baseDir: baseDir);
  final (storedName, size) = await _store(dir, fileName, bytes);
  return {
    'id': id ?? newResearchUid('f'),
    'name': fileName,
    'mime': (mime != null && mime.isNotEmpty) ? mime : guessResearchMime(fileName),
    'size': size,
    'relPath': '$safeKey/$storedName',
  };
}

Future<Map<String, dynamic>> saveTestAttachmentBytes({
  required String testKey,
  required String fileName,
  required Uint8List bytes,
  String? mime,
  String? id,
  Directory? baseDir,
}) => saveTestAttachment(
  testKey: testKey,
  fileName: fileName,
  bytes: Stream.value(bytes),
  mime: mime,
  id: id,
  baseDir: baseDir,
);

/// Writes a PDF (or document) into `<appDocs>/research_files/pdfs/<filename>` and
/// returns `{name, mime, size, relPath}`.
Future<Map<String, dynamic>> savePdfFile({
  required String fileName,
  required Stream<List<int>> bytes,
  String? mime,
  Directory? baseDir,
}) async {
  final dir = await researchPdfFilesDir(baseDir: baseDir);
  final (storedName, size) = await _store(dir, fileName, bytes);
  return {
    'name': fileName,
    'mime': (mime != null && mime.isNotEmpty) ? mime : guessResearchMime(fileName),
    'size': size,
    'relPath': 'pdfs/$storedName',
  };
}

Future<Map<String, dynamic>> savePdfFileBytes({
  required String fileName,
  required Uint8List bytes,
  String? mime,
  Directory? baseDir,
}) => savePdfFile(fileName: fileName, bytes: Stream.value(bytes), mime: mime, baseDir: baseDir);

/// Largest single file that travels between devices (a long video would not).
const researchFileMaxBytes = 300 * 1024 * 1024;

/// A relPath with nothing that could climb out of the research folder, or null.
String? cleanResearchPath(String? raw) {
  if (raw == null) return null;
  final parts = raw.replaceAll('\\', '/').split('/').where((p) => p.isNotEmpty && p != '.' && p != '..').toList();
  if (parts.isEmpty || parts.any((p) => p.contains(':'))) return null;
  return parts.join('/');
}

/// Resolves a stored `relPath` (relative to `<appDocs>/research_files`) to a [File],
/// rejecting any path traversal attempts.
Future<File?> resolveResearchFile(String? relPath, {Directory? baseDir}) async {
  // The same reading as sync, which also knows the backslashes and drive letters Windows would follow.
  final parts = cleanResearchPath(relPath)?.split('/');
  if (parts == null) return null;
  final root = await researchFilesRoot(baseDir);
  final file = File('${root.path}${Platform.pathSeparator}${parts.join(Platform.pathSeparator)}');
  return await file.exists() ? file : null;
}

/// Opens a file stored under `<appDocs>/research_files` with the OS viewer.
Future<bool> openResearchFile(BuildContext context, String? relPath, {Directory? baseDir}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final file = await resolveResearchFile(relPath, baseDir: baseDir);
  if (file == null) {
    messenger?.showOnly(const SnackBar(persist: false, content: Text('File not found on this device')));
    return false;
  }
  if (await KeptFiles.open(file.path)) return true;
  if (!kIsWeb && Platform.isWindows) {
    try {
      await Process.run('explorer.exe', [file.path]);
      return true;
    } catch (_) {}
  }
  messenger?.showOnly(const SnackBar(persist: false, content: Text('No app available to open this file')));
  return false;
}

String guessResearchMime(String fileName) {
  final lower = fileName.toLowerCase();
  if (lower.endsWith('.pdf')) return 'application/pdf';
  if (lower.endsWith('.csv')) return 'text/csv';
  if (lower.endsWith('.txt') || lower.endsWith('.dat')) return 'text/plain';
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.json')) return 'application/json';
  return 'application/octet-stream';
}

/// [bytes] comes out of imported data, so it can be anything.
String formatResearchBytes(Object? raw) {
  final bytes = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}');
  if (bytes == null || bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

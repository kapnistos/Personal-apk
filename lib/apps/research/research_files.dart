import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:hub/core/snack.dart';

/// Replaces characters that are invalid in Windows/POSIX file or folder names.
String sanitizeResearchName(String raw, {String fallback = 'file'}) {
  final cleaned = raw.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') return fallback;
  return cleaned.length > 80 ? cleaned.substring(0, 80).trim() : cleaned;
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

/// Picks a non-colliding filename inside [dir], preserving the file extension.
Future<String> _uniqueFileName(Directory dir, String desiredName) async {
  final clean = sanitizeResearchName(desiredName);
  if (!await File('${dir.path}${Platform.pathSeparator}$clean').exists()) return clean;
  final dot = clean.lastIndexOf('.');
  final stem = dot > 0 ? clean.substring(0, dot) : clean;
  final ext = dot > 0 ? clean.substring(dot) : '';
  for (var i = 1; i < 1000; i++) {
    final cand = '${stem}_$i$ext';
    if (!await File('${dir.path}${Platform.pathSeparator}$cand').exists()) return cand;
  }
  return '${stem}_${DateTime.now().millisecondsSinceEpoch}$ext';
}

/// Writes an attachment to `<appDocs>/research_files/<testKey>/<filename>` and returns
/// the metadata map `{id, name, mime, size, relPath}` for SQLite JSON storage.
Future<Map<String, dynamic>> saveTestAttachmentBytes({
  required String testKey,
  required String fileName,
  required Uint8List bytes,
  String? mime,
  String? id,
  Directory? baseDir,
}) async {
  final safeKey = sanitizeResearchName(testKey, fallback: 'test');
  final dir = await researchTestFilesDir(safeKey, baseDir: baseDir);
  final storedName = await _uniqueFileName(dir, fileName);
  final file = File('${dir.path}${Platform.pathSeparator}$storedName');
  await file.writeAsBytes(bytes, flush: true);
  return {
    'id': id ?? newResearchUid('f'),
    'name': fileName,
    'mime': (mime != null && mime.isNotEmpty) ? mime : guessResearchMime(fileName),
    'size': bytes.length,
    'relPath': '$safeKey/$storedName',
  };
}

/// Writes a PDF (or document) into `<appDocs>/research_files/pdfs/<filename>` and
/// returns `{name, mime, size, relPath}`.
Future<Map<String, dynamic>> savePdfFileBytes({
  required String fileName,
  required Uint8List bytes,
  String? mime,
  Directory? baseDir,
}) async {
  final dir = await researchPdfFilesDir(baseDir: baseDir);
  final storedName = await _uniqueFileName(dir, fileName);
  final file = File('${dir.path}${Platform.pathSeparator}$storedName');
  await file.writeAsBytes(bytes, flush: true);
  return {
    'name': fileName,
    'mime': (mime != null && mime.isNotEmpty) ? mime : guessResearchMime(fileName),
    'size': bytes.length,
    'relPath': 'pdfs/$storedName',
  };
}

/// Resolves a stored `relPath` (relative to `<appDocs>/research_files`) to a [File],
/// rejecting any path traversal attempts.
Future<File?> resolveResearchFile(String? relPath, {Directory? baseDir}) async {
  if (relPath == null || relPath.trim().isEmpty) return null;
  final parts = relPath.split('/').where((p) => p.isNotEmpty && p != '.' && p != '..').toList();
  if (parts.isEmpty) return null;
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
  try {
    final launched = await launchUrl(Uri.file(file.path), mode: LaunchMode.externalApplication);
    if (launched) return true;
  } catch (_) {}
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

String formatResearchBytes(int? bytes) {
  if (bytes == null || bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

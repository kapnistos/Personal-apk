import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/db/database.dart';
import 'research_files.dart';
import 'ro_export.dart';

/// True only on Windows desktop (safe on web and mobile).
bool get isWindowsResearchHost => !kIsWeb && Platform.isWindows;

/// Default `Documents/Research Tests` folder on Windows.
Future<Directory> defaultWindowsResearchRoot() async {
  final home = Platform.environment['USERPROFILE'];
  if (home != null && home.isNotEmpty) {
    return Directory('$home${Platform.pathSeparator}Documents${Platform.pathSeparator}Research Tests');
  }
  final docs = await getApplicationDocumentsDirectory();
  return Directory('${docs.path}${Platform.pathSeparator}Research Tests');
}

String _testFolderTitle(Map<String, dynamic> fields) {
  final title = '${fields['title'] ?? ''}'.trim();
  final code = '${fields['code'] ?? ''}'.trim();
  final raw = title.isNotEmpty ? title : (code.isNotEmpty ? code : 'untitled');
  return sanitizeResearchName(raw, fallback: 'untitled');
}

String _formatTestMarkdown(Map<String, dynamic> fields) {
  final lines = <String>[
    '# ${'${fields['code'] ?? ''} ${fields['title'] ?? ''}'.trim()}',
    '',
    if ('${fields['date'] ?? ''}'.isNotEmpty) '- Date: ${fields['date']}',
    if ('${fields['status'] ?? ''}'.isNotEmpty) '- Status: ${fields['status']}',
    if ('${fields['specimenType'] ?? ''}'.isNotEmpty) '- Specimen type: ${fields['specimenType']}',
    if ('${fields['specimen'] ?? ''}'.isNotEmpty) '- Specimen ID: ${fields['specimen']}',
    if ('${fields['condition'] ?? ''}'.isNotEmpty) '- Condition: ${fields['condition']}',
    if ('${fields['effectiveTemp'] ?? ''}'.isNotEmpty) '- Effective temperature: ${fields['effectiveTemp']} °C',
    if ('${fields['machine'] ?? ''}'.isNotEmpty) '- Machine: ${fields['machine']}',
  ];

  void addList(String heading, Object? rawList) {
    if (rawList is! List || rawList.isEmpty) return;
    lines.add('');
    lines.add('## $heading');
    for (final item in rawList) {
      if (item is Map) {
        final name = '${item['n'] ?? ''}';
        final unit = '${item['u'] ?? ''}';
        final val = '${item['v'] ?? ''}';
        if (name.isNotEmpty) {
          lines.add('- $name${unit.isNotEmpty ? ' ($unit)' : ''}: $val');
        }
      }
    }
  }

  addList('Machine options', fields['machineOptions'] ?? fields['mopts']);
  addList('Parameters', fields['parameters'] ?? fields['params']);
  addList('Results', fields['results']);

  final obs = '${fields['obs'] ?? ''}'.trim();
  if (obs.isNotEmpty) {
    lines..add('')..add('## Observations')..add(obs);
  }
  final concl = '${fields['concl'] ?? ''}'.trim();
  if (concl.isNotEmpty) {
    lines..add('')..add('## Conclusion')..add(concl);
  }
  return lines.join('\n');
}

/// Creates `Documents/Research Tests/<sanitized-test-title>` with `test.json`,
/// `summary.md`, and copies of any attachment files on disk.
Future<Directory> ensureTestFolder(
  Map<String, dynamic> testFields, {
  Directory? rootDir,
  Directory? filesBaseDir,
}) async {
  final root = rootDir ?? await defaultWindowsResearchRoot();
  final folderName = _testFolderTitle(testFields);
  final dir = Directory('${root.path}${Platform.pathSeparator}$folderName');
  if (!await dir.exists()) await dir.create(recursive: true);

  final jsonFile = File('${dir.path}${Platform.pathSeparator}test.json');
  await jsonFile.writeAsString(const JsonEncoder.withIndent('  ').convert(testFields), flush: true);

  final mdFile = File('${dir.path}${Platform.pathSeparator}summary.md');
  await mdFile.writeAsString(_formatTestMarkdown(testFields), flush: true);

  final attachments = (testFields['attachments'] as List?) ?? const [];
  if (attachments.isNotEmpty) {
    final filesDir = Directory('${dir.path}${Platform.pathSeparator}files');
    for (final raw in attachments) {
      if (raw is! Map) continue;
      final relPath = raw['relPath'] as String?;
      final src = await resolveResearchFile(relPath, baseDir: filesBaseDir);
      if (src == null) continue;
      if (!await filesDir.exists()) await filesDir.create(recursive: true);
      final dest = File(
        '${filesDir.path}${Platform.pathSeparator}${sanitizeResearchName('${raw['name'] ?? 'file'}')}',
      );
      if (!await dest.exists()) {
        await src.copy(dest.path);
      }
    }
  }
  return dir;
}

/// Ensures the test folder exists on Windows and opens it in File Explorer.
Future<Directory> openTestFolderWindows(
  Map<String, dynamic> testFields, {
  Directory? rootDir,
  Directory? filesBaseDir,
}) async {
  final dir = await ensureTestFolder(testFields, rootDir: rootDir, filesBaseDir: filesBaseDir);
  if (isWindowsResearchHost) {
    try {
      await Process.run('explorer.exe', [dir.path]);
    } catch (_) {
      await launchUrl(Uri.file(dir.path), mode: LaunchMode.externalApplication);
    }
  }
  return dir;
}

final _dailyBackupRe = RegExp(r'research-backup-\d{4}-\d{2}-\d{2}\.json$');

/// Writes today's Research Organizer v2 JSON backup under
/// `Documents/Research Tests/_backups` and retains at most [keep] (default 7)
/// daily copies.
Future<File> writeRollingResearchBackup(
  AppDatabase db, {
  Directory? rootDir,
  Directory? filesBaseDir,
  DateTime? now,
  int keep = 7,
}) async {
  final root = rootDir ?? await defaultWindowsResearchRoot();
  final dir = Directory('${root.path}${Platform.pathSeparator}_backups');
  if (!await dir.exists()) await dir.create(recursive: true);

  final day = AppDatabase.dayKey(now ?? DateTime.now());
  final file = File('${dir.path}${Platform.pathSeparator}research-backup-$day.json');
  final part = File('${file.path}.part');
  final jsonText = await exportRoBackup(db, filesBaseDir: filesBaseDir, exportedAt: (now ?? DateTime.now()).toUtc());
  await part.writeAsString(jsonText, flush: true);
  if (await file.exists()) await file.delete();
  await part.rename(file.path);

  final all = (await dir.list().toList())
      .whereType<File>()
      .where((f) => _dailyBackupRe.hasMatch(f.path))
      .toList()
    ..sort((a, b) => b.path.compareTo(a.path));
  for (final old in all.skip(keep)) {
    await old.delete();
  }
  return file;
}

/// Lists existing daily rolling backups under `_backups`, newest first.
Future<List<File>> listRollingResearchBackups({Directory? rootDir}) async {
  final root = rootDir ?? await defaultWindowsResearchRoot();
  final dir = Directory('${root.path}${Platform.pathSeparator}_backups');
  if (!await dir.exists()) return const [];
  return (await dir.list().toList())
      .whereType<File>()
      .where((f) => _dailyBackupRe.hasMatch(f.path))
      .toList()
    ..sort((a, b) => b.path.compareTo(a.path));
}

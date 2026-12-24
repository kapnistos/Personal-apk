import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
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
    lines
      ..add('')
      ..add('## Observations')
      ..add(obs);
  }
  final concl = '${fields['concl'] ?? ''}'.trim();
  if (concl.isNotEmpty) {
    lines
      ..add('')
      ..add('## Conclusion')
      ..add(concl);
  }
  return lines.join('\n');
}

/// The folder of this test: named after its title, with a number when another test already has that one. The test.json
/// inside says whose it is. Folders from before it did are recognised by the test's code, or without one by its date.
Future<Directory> _folderOf(Directory root, Map<String, dynamic> fields, String? testId) async {
  final name = _testFolderTitle(fields);
  String of(Map<dynamic, dynamic> m, String key) => '${m[key] ?? ''}'.trim();
  for (var n = 1; ; n++) {
    final dir = Directory('${root.path}${Platform.pathSeparator}$name${n == 1 ? '' : ' ($n)'}');
    final json = File('${dir.path}${Platform.pathSeparator}test.json');
    if (!await json.exists()) return dir;
    try {
      final there = jsonDecode(await json.readAsString()) as Map;
      final owner = there[_testIdKey];
      if (owner != null && testId != null) {
        if (owner == testId) return dir;
      } else if (of(there, 'code') == of(fields, 'code') &&
          (of(fields, 'code').isNotEmpty || of(there, 'date') == of(fields, 'date'))) {
        return dir;
      }
    } catch (_) {
      // Not readable, so not known to be this test's.
    }
  }
}

const _testIdKey = 'emberId';

/// Where to copy [src] to: [name], or with a number when a different file has that name. Null when it is there already.
Future<File?> _copyTo(Directory dir, String name, File src) async {
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name, ext = dot > 0 ? name.substring(dot) : '';
  final size = await src.length();
  for (var n = 1; ; n++) {
    final dest = File('${dir.path}${Platform.pathSeparator}$stem${n == 1 ? '' : ' ($n)'}$ext');
    if (!await dest.exists()) return dest;
    if (await dest.length() != size) continue;
    // Above this it counts as the same file: reading both in full would hold up the folder.
    if (size > 20 * 1024 * 1024 || listEquals(await dest.readAsBytes(), await src.readAsBytes())) return null;
  }
}

/// Creates `Documents/Research Tests/<sanitized-test-title>` with `test.json`,
/// `summary.md`, and copies of any attachment files on disk.
Future<Directory> ensureTestFolder(
  Map<String, dynamic> testFields, {
  String? testId,
  Directory? rootDir,
  Directory? filesBaseDir,
}) async {
  final root = rootDir ?? await defaultWindowsResearchRoot();
  final dir = await _folderOf(root, testFields, testId);
  if (!await dir.exists()) await dir.create(recursive: true);

  final jsonFile = File('${dir.path}${Platform.pathSeparator}test.json');
  await jsonFile.writeAsString(
    const JsonEncoder.withIndent('  ').convert({...testFields, _testIdKey: ?testId}),
    flush: true,
  );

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
      final dest = await _copyTo(filesDir, sanitizeResearchName('${raw['name'] ?? 'file'}'), src);
      if (dest != null) await src.copy(dest.path);
    }
  }
  return dir;
}

/// Ensures the test folder exists on Windows and opens it in File Explorer.
Future<Directory> openTestFolderWindows(
  Map<String, dynamic> testFields, {
  String? testId,
  Directory? rootDir,
  Directory? filesBaseDir,
}) async {
  final dir = await ensureTestFolder(testFields, testId: testId, rootDir: rootDir, filesBaseDir: filesBaseDir);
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

  final all = (await dir.list().toList()).whereType<File>().where((f) => _dailyBackupRe.hasMatch(f.path)).toList()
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
  return (await dir.list().toList()).whereType<File>().where((f) => _dailyBackupRe.hasMatch(f.path)).toList()
    ..sort((a, b) => b.path.compareTo(a.path));
}

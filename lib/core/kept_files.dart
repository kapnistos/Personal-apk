import 'dart:io';

import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'db/database.dart';

/// Files on this device: keeping a picked or shared one for good, and opening one in another app.
class KeptFiles {
  KeptFiles._();

  static const channel = MethodChannel('app.hub.personal/files');

  @visibleForTesting
  static bool? debugOverrideAndroid;
  static bool get _android => debugOverrideAndroid ?? (!kIsWeb && Platform.isAndroid);

  /// Where a phone keeps them. Computers leave a picked file where it is: that is the person's own document.
  static Future<Directory> folder() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}${Platform.pathSeparator}space_files').create(recursive: true);
  }

  /// Copies the file at [path] into Ember's own folder and returns where it is now. Phones hand out picked and
  /// shared files as temporary copies, which the system may clear at any time.
  static Future<String> keep(String path, String name) async {
    final clean = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_').trim();
    final dir = await (Directory(
      '${(await folder()).path}${Platform.pathSeparator}${DateTime.now().microsecondsSinceEpoch}',
    )).create();
    // The name goes last and whole, so the app that opens it shows it as it was.
    final kept = '${dir.path}${Platform.pathSeparator}${clean.isEmpty ? 'file' : clean}';
    await File(path).copy(kept);
    return kept;
  }

  /// Keeps a picked file where that is needed, and returns its path.
  static Future<String> keepPicked(String path, String name) async =>
      _android || (!kIsWeb && Platform.isIOS) ? keep(path, name) : path;

  /// Moves files that spaces on this phone still have in temporary storage to safety. Runs after start-up.
  static Future<int> rescue(AppDatabase db) async {
    if (!_android) return 0;
    final temporary = (await getTemporaryDirectory()).path;
    var n = 0;
    final rows = await db.customSelect("SELECT id, title, url FROM space_items WHERE kind = 'file'").get();
    for (final r in rows) {
      final path = r.read<String>('url');
      if (!path.startsWith(temporary) || !await File(path).exists()) continue;
      final kept = await keep(path, File(path).uri.pathSegments.last);
      await db.customStatement('UPDATE space_items SET url = ? WHERE id = ?', [kept, r.read<int>('id')]);
      n++;
    }
    if (n > 0) db.notifyUpdates({const TableUpdate('space_items')});
    return n;
  }

  /// Opens [path] in the app for it. False when it is not on this device or no app can open it.
  static Future<bool> open(String path) async {
    try {
      if (!await File(path).exists()) return false;
      if (_android) {
        return await channel.invokeMethod<bool>('open', {'path': path, 'mime': mimeOf(path)}) ?? false;
      }
      return await launchUrl(Uri.file(path), mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  static String mimeOf(String path) {
    final dot = path.lastIndexOf('.');
    return _mimes[dot < 0 ? '' : path.substring(dot + 1).toLowerCase()] ?? 'application/octet-stream';
  }

  static const _mimes = {
    'pdf': 'application/pdf',
    'png': 'image/png',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'webp': 'image/webp',
    'gif': 'image/gif',
    'heic': 'image/heic',
    'txt': 'text/plain',
    'md': 'text/plain',
    'dat': 'text/plain',
    'csv': 'text/csv',
    'html': 'text/html',
    'json': 'application/json',
    'zip': 'application/zip',
    'doc': 'application/msword',
    'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls': 'application/vnd.ms-excel',
    'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'ppt': 'application/vnd.ms-powerpoint',
    'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'mp3': 'audio/mpeg',
    'm4a': 'audio/mp4',
    'mp4': 'video/mp4',
  };
}

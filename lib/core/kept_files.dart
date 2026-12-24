import 'dart:convert';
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

  /// A kept file is written down as `ember:~spaces/<number>/<name>`: the same on every device, so the row syncs and
  /// each device finds its own copy. Sync brings the file itself (see research_file_sync.dart).
  static const _scheme = 'ember:';
  static const prefix = '~spaces/';

  static Future<Directory> _folder([Directory? baseDir]) async {
    final base = baseDir ?? await getApplicationSupportDirectory();
    return Directory('${base.path}${Platform.pathSeparator}space_files');
  }

  /// The part of [url] that names a kept file ("~spaces/12/Plan.pdf"), or null for a plain path or a link.
  static String? relOf(String url) => url.startsWith('$_scheme$prefix') ? url.substring(_scheme.length) : null;

  /// Where the kept file [rel] is (or would be) on this device. Never outside Ember's own folder.
  static Future<File> fileAt(String rel, [Directory? baseDir]) async {
    final parts = rel
        .substring(prefix.length)
        .split(RegExp(r'[/\\]'))
        .where((p) => p.isNotEmpty && p != '.' && p != '..' && !p.contains(':'));
    return File([(await _folder(baseDir)).path, ...parts].join(Platform.pathSeparator));
  }

  /// The file an item points at: a kept one, or a plain path on this device.
  static Future<File> fileOf(String url) async {
    final rel = relOf(url);
    return rel == null ? File(url) : fileAt(rel);
  }

  static Future<bool> isHere(String url) async => (await fileOf(url)).exists();

  /// Copies the file at [path] into Ember's own folder and returns what to write down for it. Phones hand out picked
  /// and shared files as temporary copies, which the system may clear at any time.
  static Future<String> keep(String path, String name) async {
    // The name goes last and whole, so the app that opens it shows it as it was.
    final clean = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_').replaceAll(RegExp(r'[ .]+$'), '').trim();
    final rel = '$prefix${DateTime.now().microsecondsSinceEpoch}/${clean.isEmpty ? 'file' : fitName(clean)}';
    final kept = await fileAt(rel);
    await kept.parent.create(recursive: true);
    await File(path).copy(kept.path);
    return '$_scheme$rel';
  }

  /// [name], which has no signs in it that a file name can't have, made to work on every device: this file may sync to a
  /// Windows computer. What it ends in stays, as that says which app opens it.
  static String fitName(String name) {
    // Windows sends these to a device instead of a file, whatever comes after the dot.
    final safe = RegExp(r'^(con|prn|aux|nul|(com|lpt)[\d¹²³])\s*(\.|$)', caseSensitive: false).hasMatch(name)
        ? '_$name'
        : name;
    // Phones count a name in bytes, 255 at most, and a letter outside a-z takes two to four of them.
    if (safe.length <= 120 && utf8.encode(safe).length <= 240) return safe;
    final dot = safe.lastIndexOf('.');
    final end = dot > 0 && safe.length - dot <= 12 ? safe.substring(dot) : '';
    final room = 240 - utf8.encode(end).length;
    final kept = StringBuffer();
    var bytes = 0;
    for (final rune in safe.substring(0, safe.length - end.length).runes) {
      final c = String.fromCharCode(rune);
      bytes += utf8.encode(c).length;
      if (bytes > room || kept.length + c.length + end.length > 120) break;
      kept.write(c);
    }
    // Cut right after a space or a dot, Windows would drop that and then not find the file.
    return '$kept$end'.replaceAll(RegExp(r'[ .]+$'), '');
  }

  /// Whether a picked file is only a temporary copy, as on phones, so it has to be kept. On a computer it is the
  /// person's own document.
  static bool get picksAreTemporary => _android || (!kIsWeb && Platform.isIOS);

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

  /// Runs [job], which deletes things for good, and then removes the kept files of items that are gone now. A file
  /// that any item still points at stays, also when that item is in Recently deleted. Files outside Ember's own folder
  /// are never touched.
  static Future<T> forgetting<T>(AppDatabase db, Future<T> Function() job) async {
    Future<Set<String>> urls(String sql) async => {
      for (final r in await db.customSelect(sql).get())
        if (r.data['url'] case final String url when relOf(url) != null) url,
    };
    const inDeleted = "SELECT json_extract(data, '\$.url') AS url FROM deleted_items WHERE tbl = 'space_items'";
    final before = await urls(inDeleted);
    final result = await job();
    if (before.isEmpty) return result;
    final used = {...await urls(inDeleted), ...await urls("SELECT url FROM space_items WHERE kind = 'file'")};
    for (final url in before.difference(used)) {
      try {
        final file = await fileOf(url);
        if (!await file.exists()) continue;
        await file.delete();
        // Its own numbered folder, empty now. Fails harmlessly when something else is in it.
        if (file.parent.parent.path == (await _folder()).path) await file.parent.delete();
      } catch (e) {
        debugPrint('Kept file: $e');
      }
    }
    return result;
  }

  /// Opens the file [url] points at in the app for it. False when it is not on this device or no app can open it.
  static Future<bool> open(String url) async {
    try {
      final file = await fileOf(url);
      if (!await file.exists()) return false;
      final path = file.path;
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

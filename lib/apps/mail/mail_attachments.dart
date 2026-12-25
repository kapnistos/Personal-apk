import 'dart:io';

import 'package:enough_mail/enough_mail.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/kept_files.dart';
import '../../core/settings.dart';
import '../../core/snack.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../../shell/share_in.dart' show SharedText, pickSpace, saveSharedInSpace;
import '../spaces/space_page.dart' show SpacePage;
import 'mail_parts.dart';

/// A file that came with an email. Those of a large email stay on the server until someone asks for one.
class MailAttachment {
  MailAttachment(this.name, this.part);
  final String name;
  final MimePart part;

  /// Set while the file is still on the server.
  RemotePart? get remote => remoteOf(part);

  Uint8List? _bytes;
  Uint8List? get bytes => _bytes ??= _read();

  /// How large it is, or null when it can't be read.
  int? get size => remote?.size ?? bytes?.length;

  Uint8List? _read() {
    try {
      return part.decodeContentBinary();
    } catch (_) {
      return null;
    }
  }
}

/// Every file in [m]: attachments, and pictures or documents placed in the text that carry a name.
List<MailAttachment> attachmentsOf(MimeMessage m) {
  final out = <MailAttachment>[];
  void look(MimePart part) {
    final disposition = part.getHeaderContentDisposition()?.disposition;
    String? name;
    try {
      name = part.decodeFileName()?.trim();
    } catch (_) {}
    final named = name != null && name.isNotEmpty;
    final attached = disposition == ContentDisposition.attachment;
    if (!identical(part, m) || attached) {
      if (attached || (named && !part.mediaType.isMultipart)) {
        final what = part.mediaType.isMessage ? 'Email.eml' : 'Attachment ${out.length + 1}';
        out.add(MailAttachment(cleanFileName(named ? name : what), part));
        return;
      }
    }
    part.parts?.forEach(look);
  }

  look(m);
  return out;
}

/// A name from an email is anyone's to choose: only the last part of a path, without characters that files can't
/// have or that turn the reading direction around ("fdp.exe" shown as "exe.pdf").
String cleanFileName(String name) {
  final s = name
      .split(RegExp(r'[/\\]'))
      .last
      .replaceAll(RegExp('[\u061C\u200B-\u200F\u2028-\u202E\u2060-\u2069\uFEFF]'), '')
      .replaceAll(RegExp(r'[<>:"|?*\x00-\x1f\x7f-\x9f]'), '_')
      .replaceAll(RegExp(r'[ .]+$'), '')
      .trim();
  if (s.isEmpty) return 'file';
  return KeptFiles.fitName(s);
}

const _programs = {
  'exe', 'com', 'scr', 'pif', 'bat', 'cmd', 'ps1', 'ps1xml', 'psm1', 'psd1', 'vbs', 'vbe', 'vb', 'js', 'jse', //
  'mjs', 'ws', 'wsf', 'wsh', 'wsc', 'sct', 'hta', 'msi', 'msp', 'mst', 'msix', 'msixbundle', 'appx', 'appxbundle', //
  'appinstaller', 'application', 'gadget', 'cpl', 'dll', 'ocx', 'sys', 'drv', 'reg', 'inf', 'lnk', 'url', 'scf', //
  'jar', 'jnlp', 'chm', 'hlp', 'msc', 'library-ms', 'search-ms', 'settingcontent-ms', 'iso', 'img', 'vhd', 'vhdx', //
  'apk', 'apks', 'xapk', 'aab', 'sh', 'command', 'app', 'dmg', 'pkg', 'deb', 'rpm', 'py', 'pyw', 'pyc', 'pyz', //
  'xll', 'xlam', 'xla', 'wll', 'ppam', 'ppa', 'ade', 'adp', 'mde', 'accde', 'rdp', 'theme', 'diagcab', 'website', //
};

/// Files that run something when they are opened. Ember neither opens nor keeps those from an email.
bool isProgram(String name) {
  final dot = name.lastIndexOf('.');
  return dot >= 0 && _programs.contains(name.substring(dot + 1).trim().toLowerCase());
}

/// Writes [a] to temporary storage and returns the path. Android lets other apps read only a few folders, and
/// `shared` is one of them.
Future<String> attachmentToFile(MailAttachment a) async {
  final bytes = a.bytes;
  if (bytes == null) throw const FileSystemException('Nothing in this attachment');
  final s = Platform.pathSeparator;
  final base = Directory('${(await getTemporaryDirectory()).path}${s}shared${s}ember_mail');
  await _forgetOld(base);
  final folder = await Directory('${base.path}$s${DateTime.now().microsecondsSinceEpoch}').create(recursive: true);
  final file = await File('${folder.path}$s${a.name}').writeAsBytes(bytes, flush: true);
  if (Platform.isWindows) {
    try {
      // What browsers do too: Windows and Office then open it as something that came from outside.
      await File('${file.path}:Zone.Identifier').writeAsString('[ZoneTransfer]\r\nZoneId=3\r\n');
    } catch (_) {
      // Not every disk can hold the mark.
    }
  }
  return file.path;
}

/// Clears what was opened more than a day ago; anything newer may still be on screen in another app.
Future<void> _forgetOld(Directory base) async {
  try {
    final dayAgo = DateTime.now().subtract(const Duration(days: 1)).microsecondsSinceEpoch;
    await for (final e in base.list()) {
      final at = int.tryParse(e.path.split(RegExp(r'[/\\]')).last);
      if (e is Directory && at != null && at < dayAgo) await e.delete(recursive: true);
    }
  } catch (_) {}
}

IconData _iconOf(MimePart part, String name) => switch (part.mediaType.top) {
  MediaToptype.image => Icons.image_outlined,
  MediaToptype.audio => Icons.audiotrack_rounded,
  MediaToptype.video => Icons.movie_outlined,
  _ when name.toLowerCase().endsWith('.pdf') => Icons.picture_as_pdf_outlined,
  _ when isProgram(name) => Icons.block_rounded,
  _ => Icons.insert_drive_file_outlined,
};

String _size(int bytes) => bytes < 1024
    ? '$bytes B'
    : bytes < 1024 * 1024
    ? '${(bytes / 1024).round()} KB'
    : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

/// The files of an email, each opened with a tap or kept in a space.
class MailAttachments extends StatefulWidget {
  const MailAttachments({super.key, required this.files, required this.subject, required this.fetch});
  final List<MailAttachment> files;
  final String subject;

  /// Gets a file that is still on the server.
  final Future<void> Function(MimePart part) fetch;

  @override
  State<MailAttachments> createState() => _MailAttachmentsState();
}

class _MailAttachmentsState extends State<MailAttachments> {
  final _coming = <MailAttachment>{};

  /// Whether [a] is here to be used, after a download when it needs one.
  Future<bool> _here(BuildContext context, MailAttachment a) async {
    if (a.remote == null) return true;
    if (!_coming.add(a)) return false;
    final messenger = ScaffoldMessenger.of(context);
    setState(() {});
    try {
      await widget.fetch(a.part);
      // Closed in the meantime: nothing opens by itself on another page.
      return mounted;
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Not downloaded: $e')));
      return false;
    } finally {
      _coming.remove(a);
      if (mounted) setState(() {});
    }
  }

  Future<void> _open(BuildContext context, MailAttachment a) async {
    final messenger = ScaffoldMessenger.of(context);
    if (!await _here(context, a)) return;
    var opened = false;
    try {
      opened = await KeptFiles.open(await attachmentToFile(a));
    } catch (e) {
      debugPrint('Attachment: $e');
    }
    if (!opened) messenger.showOnly(const SnackBar(persist: false, content: Text('No app here can open that file')));
  }

  Future<void> _save(BuildContext context, MailAttachment a) async {
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    if (!await _here(context, a)) return;
    final spaces = await db.allSpaces().get();
    if (!context.mounted) return;
    if (spaces.isEmpty) {
      messenger.showOnly(const SnackBar(persist: false, content: Text('Make a space first, under Apps & Spaces')));
      return;
    }
    final space = spaces.length == 1 ? spaces.single : await pickSpace(context, spaces);
    if (space == null) return;
    final int id;
    try {
      final path = await attachmentToFile(a);
      id = await saveSharedInSpace(db, SharedText('From the email "${widget.subject}"', files: [path]), space.id);
    } catch (e) {
      debugPrint('Attachment: $e');
      messenger.showOnly(const SnackBar(persist: false, content: Text('Could not save that file')));
      return;
    }
    messenger.showOnly(
      SnackBar(
        persist: false,
        content: Text('Saved in ${space.name}'),
        action: SnackBarAction(
          label: 'Open',
          onPressed: () => navigator.push(
            MaterialPageRoute<void>(
              builder: (_) => SpacePage(spaceId: space.id, showItemId: id),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final files = widget.files;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionLabel(files.length == 1 ? '1 attachment' : '${files.length} attachments'),
        const SizedBox(height: 8),
        for (final a in files)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Material(
              color: p.surface,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: p.line),
              ),
              child: ListTile(
                contentPadding: const EdgeInsets.only(left: 14, right: 4),
                leading: Icon(_iconOf(a.part, a.name), color: p.muted),
                title: Text(a.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  isProgram(a.name)
                      ? 'This file can run a program, so it stays closed'
                      : a.size == null
                      ? 'This file could not be read'
                      : _coming.contains(a)
                      ? 'Downloading ${_size(a.size!)}…'
                      : _size(a.size!),
                  style: TextStyle(color: p.muted, fontSize: 13),
                ),
                onTap: isProgram(a.name) || a.size == null ? null : () => _open(context, a),
                trailing: isProgram(a.name) || a.size == null
                    ? null
                    : _coming.contains(a)
                    ? const Padding(
                        padding: EdgeInsets.all(14),
                        child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    : IconButton(
                        tooltip: 'Save to a space',
                        icon: const Icon(Icons.create_new_folder_outlined),
                        onPressed: () => _save(context, a),
                      ),
              ),
            ),
          ),
        const SizedBox(height: 12),
      ],
    );
  }
}

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../apps/ai/ai_chat_page.dart';
import '../apps/lists/lists_page.dart';
import '../apps/notes/notes_page.dart';
import '../apps/spaces/space_model.dart';
import '../apps/spaces/space_page.dart' show SpacePage;
import '../core/db/database.dart';
import '../core/kept_files.dart';
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/snack.dart';
import '../core/theme.dart';

/// Text, a link or files shared into Ember from another app ("Share" → Ember).
@immutable
class SharedText {
  const SharedText(this.text, {this.subject = '', this.files = const [], this.skipped = 0});
  final String text;

  /// The page or message title some apps send along (a browser sends the page title).
  final String subject;

  /// Temporary copies of the shared files, each under its own name.
  final List<String> files;
  bool get isFile => files.isNotEmpty;

  /// How many shared files could not be taken: too big, unreadable, or past the most Ember takes at once.
  final int skipped;
  bool get isEmpty => text.isEmpty && files.isEmpty;

  /// Says so, in the sheet or on its own when nothing is left to keep.
  String get skippedLine => skipped == 0
      ? ''
      : '${skipped == 1 ? '1 file was' : '$skipped files were'} left out: too big (over 200 MB), '
            'too many at once (over 50) or not readable.';

  static String nameOf(String path) => path.split(RegExp(r'[/\\]')).last;

  static final _url = RegExp(r'https?://\S+');

  /// The first web address in the text, if there is one.
  String? get link => _url.firstMatch(text)?.group(0);

  /// The text is only a web address.
  bool get onlyLink => link != null && text.trim() == link;

  /// A short title: the subject, or else the first line, without a bare address when there are words too.
  String get title {
    final s = subject.trim();
    if (s.isNotEmpty) return _short(s);
    if (isFile) return files.length == 1 ? _short(nameOf(files.single)) : '${files.length} files';
    final words = text.replaceAll(_url, ' ').trim();
    final first = (words.isEmpty ? text : words)
        .split('\n')
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => text.trim());
    return _short(first);
  }

  /// What goes under the title: everything shared, unless it is all in the title already.
  String get details {
    final t = text.trim();
    return t == title ? '' : t;
  }

  static String _short(String s) {
    final one = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return one.length <= 80 ? one : '${one.substring(0, 79).trimRight()}…';
  }
}

/// Saves [s] as a note and returns its id.
Future<int> saveSharedAsNote(AppDatabase db, SharedText s) => db.saveNote(title: s.title, body: s.details);

/// Adds [s] as an open task, with the full text under it, and returns its id.
Future<int> saveSharedAsTask(AppDatabase db, SharedText s) => db.addTodo(s.title, details: s.details);

/// Keeps [s] in a space, as files, a link when it has an address or else a note, and returns the
/// id (of the first file).
Future<int> saveSharedInSpace(AppDatabase db, SharedText s, int spaceId) async {
  if (s.isFile) {
    // All copied before the first is saved, so a full phone never leaves half of them.
    final kept = [for (final f in s.files) (SharedText.nameOf(f), await KeptFiles.keep(f, SharedText.nameOf(f)))];
    return db.transaction(() async {
      final ids = [
        for (final (name, url) in kept)
          await db.saveSpaceItem(
            SpaceItemsCompanion.insert(
              spaceId: spaceId,
              kind: 'file',
              title: Value(kept.length == 1 ? s.title : name),
              body: Value(s.text.trim()),
              url: Value(url),
            ),
          ),
      ];
      return ids.first;
    });
  }
  final link = s.link;
  final details = s.onlyLink ? '' : s.details;
  return db.saveSpaceItem(
    SpaceItemsCompanion.insert(
      spaceId: spaceId,
      kind: link == null ? 'note' : 'link',
      title: Value(s.title),
      body: Value(details),
      url: Value(link ?? ''),
    ),
  );
}

/// Asks which space; null when the sheet is closed.
Future<Space?> _pickSpace(BuildContext context, List<Space> spaces) => showSheet<Space>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheet) => SafeArea(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Which space?', style: Theme.of(sheet).textTheme.titleLarge),
          ),
          for (final s in spaces)
            ListTile(
              leading: Icon(spaceIcon(s.icon), color: Color(s.color)),
              title: Text(s.name),
              onTap: () => Navigator.pop(sheet, s),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  ),
);

/// Listens for text shared into Ember on Android and offers it with [show].
class ShareIn {
  ShareIn._();

  static const channel = MethodChannel('app.hub.personal/share');
  static bool? debugOverrideAndroid;

  /// Starts listening, and offers what was shared to open the app, if anything.
  static void start(void Function(SharedText shared) show) {
    if (!(debugOverrideAndroid ?? (!kIsWeb && Platform.isAndroid))) return;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'onShare') await _take(show);
      return null;
    });
    unawaited(_take(show));
  }

  static Future<void> _take(void Function(SharedText shared) show) async {
    try {
      final m = await channel.invokeMapMethod<String, dynamic>('takeShared');
      final text = '${m?['text'] ?? ''}'.trim();
      final files = [for (final f in m?['files'] as List? ?? const []) '$f'];
      final skipped = (m?['skipped'] as num?)?.toInt() ?? 0;
      if (text.isEmpty && files.isEmpty && skipped == 0) return;
      show(SharedText(text, subject: '${m?['subject'] ?? ''}', files: files, skipped: skipped));
    } catch (_) {
      // An older build without the share channel: nothing to offer.
    }
  }
}

/// None of the shared files could be taken. A dialog, as it may have to wait under the app lock.
Future<void> _showNothingShared(BuildContext context, SharedText shared) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('Nothing was saved'),
    content: Text(shared.skippedLine),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
  ),
);

/// "Save to Ember": what was shared, and what to make of it.
Future<void> showSharedSheet(BuildContext context, SharedText shared) {
  HapticFeedback.selectionClick();
  final db = context.db;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (shared.isEmpty) return _showNothingShared(context, shared);
  final nav = Navigator.of(context);
  void done(String what, VoidCallback open) => messenger?.showOnly(
    SnackBar(
      persist: false,
      content: Text('Saved as a $what'),
      action: SnackBarAction(label: 'Open', onPressed: open),
    ),
  );
  return showSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      final p = Palette.of(sheet);
      Widget row(IconData icon, String title, String subtitle, Future<void> Function() go) => ListTile(
        leading: Icon(icon),
        title: Text(title),
        subtitle: Text(subtitle),
        onTap: () async {
          Navigator.pop(sheet);
          await go();
        },
      );
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: Text('Save to Ember', style: Theme.of(sheet).textTheme.titleLarge),
              ),
              Container(
                margin: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: p.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(shared.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (shared.details.isNotEmpty && shared.details != shared.link) ...[
                      const SizedBox(height: 4),
                      Text(
                        shared.details,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.muted, fontSize: 13.5),
                      ),
                    ],
                    if (shared.link != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        Uri.tryParse(shared.link!)?.host ?? shared.link!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.accent, fontSize: 13.5),
                      ),
                    ],
                  ],
                ),
              ),
              if (shared.skipped > 0)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(shared.skippedLine, style: TextStyle(color: p.muted, fontSize: 13.5)),
                ),
              // A file goes to a space; notes and tasks hold only text.
              if (!shared.isFile)
                row(Icons.sticky_note_2_outlined, 'Note', 'Keep it in Notes', () async {
                  await saveSharedAsNote(db, shared);
                  done('note', () => nav.push(MaterialPageRoute(builder: (_) => const NotesPage())));
                }),
              if (!shared.isFile)
                row(Icons.check_circle_outline_rounded, 'Task', 'Add it to your to-do list', () async {
                  await saveSharedAsTask(db, shared);
                  done(
                    'task',
                    () => nav.push(MaterialPageRoute(builder: (_) => const ListsPage(initial: ListsView.todo))),
                  );
                }),
              row(Icons.folder_outlined, 'A space', 'Keep it with your studies, work or research', () async {
                final spaces = await db.allSpaces().get();
                if (!nav.mounted) return;
                if (spaces.isEmpty) {
                  messenger?.showOnly(const SnackBar(content: Text('Make a space first, under Apps & Spaces')));
                  return;
                }
                final space = spaces.length == 1 ? spaces.single : await _pickSpace(nav.context, spaces);
                if (space == null) return;
                final int id;
                try {
                  id = await saveSharedInSpace(db, shared, space.id);
                } catch (_) {
                  messenger?.showOnly(const SnackBar(content: Text('Could not save that file')));
                  return;
                }
                messenger?.showOnly(
                  SnackBar(
                    persist: false,
                    content: Text('Saved in ${space.name}'),
                    action: SnackBarAction(
                      label: 'Open',
                      onPressed: () => nav.push(
                        MaterialPageRoute(
                          builder: (_) => SpacePage(spaceId: space.id, showItemId: id),
                        ),
                      ),
                    ),
                  ),
                );
              }),
              if (!shared.isFile && context.settingsOnce.aiEnabled)
                row(Icons.auto_awesome_outlined, 'Ask Ember', 'Summarise it, plan it or add it for you', () async {
                  await nav.push(MaterialPageRoute(builder: (_) => AiChatPage(agent: true, initialText: shared.text)));
                }),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
    },
  );
}

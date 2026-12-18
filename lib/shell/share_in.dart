import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../apps/ai/ai_chat_page.dart';
import '../apps/lists/lists_page.dart';
import '../apps/notes/notes_page.dart';
import '../core/db/database.dart';
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/snack.dart';
import '../core/theme.dart';

/// Text or a link shared into Ember from another app ("Share" → Ember).
@immutable
class SharedText {
  const SharedText(this.text, {this.subject = ''});
  final String text;

  /// The page or message title some apps send along (a browser sends the page title).
  final String subject;

  static final _url = RegExp(r'https?://\S+');

  /// The first web address in the text, if there is one.
  String? get link => _url.firstMatch(text)?.group(0);

  /// The text is only a web address.
  bool get onlyLink => link != null && text.trim() == link;

  /// A short title: the subject, or else the first line, without a bare address when there are words too.
  String get title {
    final s = subject.trim();
    if (s.isNotEmpty) return _short(s);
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
      if (text.isEmpty) return;
      show(SharedText(text, subject: '${m?['subject'] ?? ''}'));
    } catch (_) {
      // An older build without the share channel: nothing to offer.
    }
  }
}

/// "Save to Ember": what was shared, and what to make of it.
Future<void> showSharedSheet(BuildContext context, SharedText shared) {
  HapticFeedback.selectionClick();
  final db = context.db;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final nav = Navigator.of(context);
  void done(String what, VoidCallback open) => messenger?.showOnly(
    SnackBar(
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
              row(Icons.sticky_note_2_outlined, 'Note', 'Keep it in Notes', () async {
                await saveSharedAsNote(db, shared);
                done('note', () => nav.push(MaterialPageRoute(builder: (_) => const NotesPage())));
              }),
              row(Icons.check_circle_outline_rounded, 'Task', 'Add it to your to-do list', () async {
                await saveSharedAsTask(db, shared);
                done(
                  'task',
                  () => nav.push(MaterialPageRoute(builder: (_) => const ListsPage(initial: ListsView.todo))),
                );
              }),
              if (context.settingsOnce.aiEnabled)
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

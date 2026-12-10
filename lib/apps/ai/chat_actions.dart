import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import 'chat_memory.dart';

import 'package:hub/core/snack.dart';

/// What a long press on a past chat offers: pin, rename, export, delete (with Undo). Used by the side menu
/// and the chat history. [changed] runs after anything changed, so the caller can redraw.
Future<void> showChatActions(BuildContext context, ChatSummary c, {VoidCallback? changed}) async {
  final settings = context.settingsOnce;
  final memory = ChatMemory(settings);
  final messenger = ScaffoldMessenger.of(context);
  final pinned = memory.isPinned(c.id);
  HapticFeedback.mediumImpact();
  final choice = await showSheet<String>(
    context: context,
    useSafeArea: true,
    builder: (ctx) {
      final p = Palette.of(ctx);
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                c.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(ctx).textTheme.titleMedium,
              ),
            ),
            ListTile(
              leading: Icon(pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined),
              title: Text(pinned ? 'Unpin' : 'Pin to the top'),
              onTap: () => Navigator.pop(ctx, 'pin'),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline_rounded),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(ctx, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('Copy as text'),
              onTap: () => Navigator.pop(ctx, 'copy'),
            ),
            ListTile(
              leading: const Icon(Icons.ios_share_rounded),
              title: const Text('Export to a file'),
              onTap: () => Navigator.pop(ctx, 'export'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: p.danger),
              title: Text('Delete', style: TextStyle(color: p.danger)),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      );
    },
  );
  if (choice == null) return;
  switch (choice) {
    case 'pin':
      await memory.setPinned(c.id, !pinned);
    case 'rename':
      if (!context.mounted) return;
      final title = await showDialog<String>(
        context: context,
        builder: (_) => RenameChatDialog(initial: c.name),
      );
      if (title == null) return;
      await memory.rename(c.id, title);
    case 'copy':
      await Clipboard.setData(ClipboardData(text: memory.exportText(c.id)));
      messenger.showOnly(const SnackBar(persist: false, content: Text('Chat copied')));
    case 'export':
      try {
        final safe = c.name.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '').trim();
        final where = await FilePicker.saveFile(
          dialogTitle: 'Export chat',
          fileName: '${safe.isEmpty ? 'chat' : safe}.txt',
          bytes: utf8.encode(memory.exportText(c.id)),
        );
        messenger.showOnly(SnackBar(persist: false, content: Text(where == null ? 'Not saved' : 'Chat exported')));
      } catch (e) {
        messenger.showOnly(SnackBar(persist: false, content: Text('Could not save: $e')));
      }
    case 'delete':
      final gone = await memory.delete(c.id);
      messenger
        ..hideCurrentSnackBar()
        ..showOnly(
          SnackBar(
            persist: false,
            content: const Text('Chat deleted'),
            action: gone == null
                ? null
                : SnackBarAction(
                    label: 'Undo',
                    onPressed: () async {
                      await memory.restore(gone);
                      changed?.call();
                    },
                  ),
          ),
        );
  }
  changed?.call();
}

class RenameChatDialog extends StatefulWidget {
  const RenameChatDialog({super.key, required this.initial});
  final String initial;

  @override
  State<RenameChatDialog> createState() => _RenameChatDialogState();
}

class _RenameChatDialogState extends State<RenameChatDialog> {
  late final _c = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Rename chat'),
    content: TextField(
      controller: _c,
      autofocus: true,
      textCapitalization: TextCapitalization.sentences,
      decoration: const InputDecoration(hintText: 'Name'),
      onSubmitted: (v) => Navigator.pop(context, v),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      TextButton(onPressed: () => Navigator.pop(context, _c.text), child: const Text('Save')),
    ],
  );
}

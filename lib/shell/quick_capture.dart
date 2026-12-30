import 'package:flutter/material.dart';

import '../apps/ai/talk_panel.dart';
import '../apps/calendar/event_editor.dart' show openEventEditor;
import '../apps/notes/notes_page.dart' show openNote;
import '../apps/todo/todo_page.dart' show parseQuickTask, quickTaskChips;
import '../apps/wallet/wallet_page.dart' show editEntry;
import '../core/format.dart';
import '../core/launch_actions.dart';
import '../core/press.dart';
import '../core/reminders.dart';
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/snack.dart';
import '../core/theme.dart';

/// Opens what a long-press shortcut or the Quick Settings tile asked for, on top of whatever is open.
Future<void> openLaunchAction(BuildContext context, LaunchAction action) async {
  switch (action) {
    case LaunchAction.newTask:
      await showQuickTask(context);
    case LaunchAction.newNote:
      openNote(context);
    case LaunchAction.addExpense:
      await editEntry(context);
    case LaunchAction.newEvent:
      await openEventEditor(context);
    case LaunchAction.talk:
      await showTalkPanel(context);
  }
}

/// A small sheet that adds one task, read like the to-do list's quick add ("Dentist friday 10:00"), then closes
/// and says what was added.
Future<void> showQuickTask(BuildContext context) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final db = context.db;
  final added = await showSheet<(int, String)>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const QuickTaskSheet(),
  );
  if (added == null) return;
  messenger?.showOnly(
    SnackBar(
      persist: false,
      content: Text(added.$2),
      action: SnackBarAction(label: 'Undo', onPressed: () => db.deleteTodo(added.$1)),
    ),
  );
}

class QuickTaskSheet extends StatefulWidget {
  const QuickTaskSheet({super.key});

  @override
  State<QuickTaskSheet> createState() => _QuickTaskSheetState();
}

class _QuickTaskSheetState extends State<QuickTaskSheet> {
  final _text = TextEditingController();
  List<(IconData, String)> _chips = const [];
  bool _saving = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final text = _text.text.trim();
    if (text.isEmpty || _saving) return;
    setState(() => _saving = true);
    final q = parseQuickTask(text);
    final id = await context.db.addTodo(
      q.title,
      due: q.due,
      remindAt: q.remindAt,
      repeat: q.repeat,
      important: q.important,
    );
    if (q.remindAt != null) await Reminders.instance.ensurePermission();
    if (!mounted) return;
    Navigator.pop(context, (id, 'Added "${q.title}"${q.due == null ? '' : ', ${dayInSentence(q.due!)}'}'));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = Palette.of(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 12 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('New task', style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _text,
                    autofocus: true,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.done,
                    onChanged: (raw) =>
                        setState(() => _chips = raw.trim().isEmpty ? const [] : quickTaskChips(parseQuickTask(raw))),
                    onSubmitted: (_) => _add(),
                    decoration: const InputDecoration(hintText: 'Dentist friday 10:00'),
                  ),
                ),
                const SizedBox(width: 8),
                RoundButton(
                  tooltip: 'Add',
                  onPressed: _saving ? null : _add,
                  icon: Icons.arrow_upward_rounded,
                  filled: true,
                ),
              ],
            ),
            if (_chips.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (icon, label) in _chips)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: ShapeDecoration(color: p.raised, shape: const StadiumBorder()),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, size: 14, color: p.muted),
                          const SizedBox(width: 5),
                          Text(
                            label,
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.ink),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 4),
          ],
        ),
      ),
    );
  }
}

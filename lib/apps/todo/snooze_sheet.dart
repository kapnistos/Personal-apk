import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/reminders.dart';
import '../../core/sheet.dart';
import '../../core/snoozes.dart';

/// "Later" on a task's notification: how much later.
Future<void> showSnoozeSheet(BuildContext context, AppDatabase db, int todoId) async {
  final todo = await db.todoById(todoId);
  if (todo == null || todo.done || !context.mounted) return;
  final at = await showSheet<DateTime>(
    context: context,
    showDragHandle: true,
    // Scrolls: with large text the choices are taller than the sheet may be.
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                todo.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(sheet).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            for (final (label, time) in snoozeChoices(DateTime.now()))
              ListTile(
                leading: const Icon(Icons.snooze_rounded),
                title: Text(label),
                trailing: Text(DateFormat.Hm().format(time)),
                onTap: () => Navigator.pop(sheet, time),
              ),
          ],
        ),
      ),
    ),
  );
  if (at == null) return;
  await snoozeTodo(db, todoId, at);
  await Reminders.instance.resync(db);
}

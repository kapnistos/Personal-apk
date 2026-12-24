import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/reminders.dart';
import '../../core/snack.dart';

/// The time a task has on the day it is due: that of its reminder. Null when it only has a day.
DateTime? timeOfTask(Todo t) =>
    t.due != null && t.remindAt != null && dateOnly(t.due!) == dateOnly(t.remindAt!) ? t.remindAt : null;

/// Gives [t] the time [at] and its day, or takes its time away when [at] is null. Undo puts the old ones back.
Future<void> planTask(AppDatabase db, ScaffoldMessengerState? messenger, Todo t, DateTime? at) async {
  // As it is now: the calendar may have been open for a while.
  final old = await db.todoById(t.id);
  if (old == null || (at == null ? old.remindAt == null : old.remindAt == at && timeOfTask(old) != null)) return;
  final sameDay = at == null || (old.due != null && dateOnly(old.due!) == dateOnly(at));
  await db.updateTodo(
    old.copyWith(
      due: sameDay ? const Value.absent() : Value(dateOnly(at)),
      remindAt: Value(at),
      // A monthly task given another date aims for that day from now on.
      repeatDay: sameDay ? const Value.absent() : const Value(null),
    ),
  );
  HapticFeedback.lightImpact();
  messenger?.showOnly(
    SnackBar(
      persist: false,
      content: Text(
        at == null ? '${old.title}: no time' : '${old.title}: ${friendlyDay(at)} at ${DateFormat.Hm().format(at)}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () async {
          final now = await db.todoById(old.id);
          if (now == null) return;
          await db.updateTodo(
            now.copyWith(due: Value(old.due), remindAt: Value(old.remindAt), repeatDay: Value(old.repeatDay)),
          );
        },
      ),
    ),
  );
  if (at != null && at.isAfter(DateTime.now())) await Reminders.instance.ensurePermission();
}

/// Asks for a time on the day [t] is due (today without one) and sets it: what dragging does, without dragging.
Future<void> pickTaskTime(BuildContext context, AppDatabase db, Todo t) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final now = DateTime.now();
  final had = timeOfTask(t);
  final picked = await showTimePicker(
    context: context,
    helpText: 'Time for this task',
    initialTime: had == null ? TimeOfDay(hour: (now.hour + 1) % 24, minute: 0) : TimeOfDay.fromDateTime(had),
    builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true), child: child!),
  );
  if (picked == null) return;
  final day = t.due ?? now;
  await planTask(db, messenger, t, DateTime(day.year, day.month, day.day, picked.hour, picked.minute));
}

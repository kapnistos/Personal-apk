import 'package:flutter/material.dart';

import '../../core/db/database.dart';
import '../../core/recently_deleted.dart';
import '../../core/snack.dart';

final _mark = RegExp(r'^\s*(?:[-*] \[[ xX]\] ?|[-*•] |#+ )');
final _item = RegExp(r'^\s*[-*] \[[ xX]\]');

/// What a note says as a task: its title, and the rest as details, where checklist lines are the task's steps. A note
/// without a title gives its first line, unless that is an item of its checklist: then the items stay together.
(String title, String details) noteAsTask(String title, String body) {
  if (title.trim().isNotEmpty) return (title.trim(), body.trim());
  final lines = body.trim().split('\n');
  final first = lines.first.replaceFirst(_mark, '').trim();
  if (_item.hasMatch(lines.first)) {
    final items = lines.where((l) => l.trim().isNotEmpty).length;
    return items == 1 ? (first, '') : ('Checklist', body.trim());
  }
  return (first.isEmpty ? 'Untitled' : first, lines.skip(1).join('\n').trim());
}

/// Turns a note into a task without a date. The note goes to Recently deleted, and Undo puts it back as it was.
Future<void> noteToTask(AppDatabase db, ScaffoldMessengerState? messenger, int id) async {
  // As it is now: the card that was held can be behind.
  final note = await (db.select(db.notes)..where((n) => n.id.equals(id))).getSingleOrNull();
  if (note == null) return;
  final (title, details) = noteAsTask(note.title, note.body);
  await _swap(
    db,
    messenger,
    'Now a task in To-do',
    make: () => db.addTodo(title, details: details),
    unmake: db.deleteTodo,
    remove: () => db.deleteNote(id),
  );
}

/// Turns a task into a note, with its steps as a checklist.
Future<void> taskToNote(AppDatabase db, ScaffoldMessengerState? messenger, int id) async {
  final t = await db.todoById(id);
  if (t == null) return;
  await _swap(
    db,
    messenger,
    'Now a note in Notes',
    make: () => db.saveNote(title: t.title, body: t.details),
    unmake: db.deleteNote,
    remove: () => db.deleteTodo(id),
  );
}

Future<void> _swap(
  AppDatabase db,
  ScaffoldMessengerState? messenger,
  String message, {
  required Future<int> Function() make,
  required Future<void> Function(int id) unmake,
  required Future<void> Function() remove,
}) async {
  // Both or neither: a crash in between must not lose the words or leave them twice.
  late int made;
  final gone = await db.transaction(() async {
    made = await make();
    return db.deletedBy(remove);
  });
  messenger?.showOnly(
    SnackBar(
      persist: false,
      content: Text(message),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () => db.transaction(() async {
          await unmake(made);
          await db.bringBackAll(gone);
        }),
      ),
    ),
  );
}

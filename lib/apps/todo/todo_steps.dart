/// The steps of a task: checklist lines ("- [ ] milk") kept in its details, the same way notes keep theirs. They need
/// no table of their own, so they sync, back up and come back from Recently deleted with the task.
library;

import 'package:drift/drift.dart' show BooleanExpressionOperators;

import '../../core/db/database.dart';

class TaskStep {
  const TaskStep(this.text, {this.done = false});
  final String text;
  final bool done;

  @override
  bool operator ==(Object other) => other is TaskStep && other.text == text && other.done == done;

  @override
  int get hashCode => Object.hash(text, done);
}

final _stepLine = RegExp(r'^\s*[-*] \[( |x|X)\] ?(.*)$');

/// The details of a task as its plain text and its steps.
(String, List<TaskStep>) splitSteps(String details) {
  if (!details.contains(']')) return (details, const []);
  final text = <String>[];
  final steps = <TaskStep>[];
  for (final line in details.split('\n')) {
    final m = _stepLine.firstMatch(line);
    if (m == null) {
      text.add(line);
    } else if (m[2]!.trim().isNotEmpty) {
      steps.add(TaskStep(m[2]!.trim(), done: m[1] != ' '));
    }
  }
  return (text.join('\n').trim(), steps);
}

/// Text first, then the steps. The other way round from [splitSteps].
String joinSteps(String text, List<TaskStep> steps) => [
  if (text.trim().isNotEmpty) text.trim(),
  for (final s in steps)
    // A step is one line; a pasted line break must not turn its rest into plain text.
    if (s.text.trim().isNotEmpty) '- [${s.done ? 'x' : ' '}] ${s.text.trim().replaceAll(RegExp(r'\s*\n\s*'), ' ')}',
].join('\n');

/// Ticks a task off, or back on. The next round of a repeating task starts with all its steps open.
Future<void> setTodoDoneFresh(AppDatabase db, int id, bool done) => db.transaction(() async {
  await db.setTodoDone(id, done);
  if (!done) return;
  final t = await db.todoById(id);
  if (t == null || t.repeat == 'none') return;
  final (text, steps) = splitSteps(t.details);
  if (!steps.any((s) => s.done)) return;
  final copies =
      await (db.select(db.todos)..where(
            (x) =>
                x.id.isNotValue(id) &
                x.done.equals(false) &
                x.title.equals(t.title) &
                x.repeat.equals(t.repeat) &
                x.details.equals(t.details),
          ))
          .get();
  if (copies.isEmpty) return;
  // The newest is the one this tick made.
  final next = copies.reduce((a, b) => a.id > b.id ? a : b);
  await db.updateTodo(next.copyWith(details: joinSteps(text, [for (final s in steps) TaskStep(s.text)])));
});

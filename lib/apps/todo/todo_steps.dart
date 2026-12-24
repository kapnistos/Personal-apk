/// The steps of a task: checklist lines ("- [ ] milk") kept in its details, the same way notes keep theirs. They need
/// no table of their own, so they sync, back up and come back from Recently deleted with the task.
library;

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

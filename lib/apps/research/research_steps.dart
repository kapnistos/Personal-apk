import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../todo/todo_page.dart' show TodoFilter;
import 'research_page.dart';
import 'research_schema.dart';
import 'research_store.dart';

import 'package:hub/core/snack.dart';

/// Research next steps that belong under a To-do filter, most urgent first.
List<ResearchItem> researchStepsFor(List<ResearchItem> rows, TodoFilter filter, {DateTime? now}) {
  final today = DateFormat('yyyy-MM-dd').format(now ?? DateTime.now());
  final next = researchSection('next')!;
  final out = <(ResearchItem, Map<String, dynamic>)>[];
  for (final r in rows) {
    final m = researchFields(r);
    final done = isDoneItem(m);
    final due = '${m['due'] ?? ''}';
    final keep = switch (filter) {
      TodoFilter.open => !done,
      TodoFilter.today => !done && due.isNotEmpty && due.compareTo(today) <= 0,
      TodoFilter.important => !done && m['priority'] == 'High',
      TodoFilter.done => done,
    };
    if (keep) out.add((r, m));
  }
  out.sort((a, b) => next.sort(a.$2, b.$2));
  return [for (final (r, _) in out) r];
}

/// A research next step on the To-do list: tick it off, or tap to open it in Research.
class ResearchStepTile extends StatelessWidget {
  const ResearchStepTile({super.key, required this.row});
  final ResearchItem row;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final m = researchFields(row);
    final done = isDoneItem(m);
    final section = researchSection('next')!;
    final line = researchMetaLine(section, m);
    return Press(
      child: ListTile(
        leading: IconButton(
          tooltip: done ? 'Mark as not done' : 'Mark as done',
          icon: Icon(
            done ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
            color: done ? p.positive : p.muted,
          ),
          onPressed: () => _toggle(context, m, done),
        ),
        title: Text(
          row.title,
          style: TextStyle(color: done ? p.muted : p.ink, decoration: done ? TextDecoration.lineThrough : null),
        ),
        subtitle: Text(line.isEmpty ? 'Research' : 'Research · $line', style: TextStyle(color: p.muted)),
        onTap: () => openResearchEditor(context, section, row: row),
      ),
    );
  }

  Future<void> _toggle(BuildContext context, Map<String, dynamic> m, bool done) async {
    final db = context.db;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final before = '${m['status'] ?? 'To do'}';
    if (!done) HapticFeedback.lightImpact();
    await db.saveResearch('next', {...m, 'status': done ? 'To do' : 'Done'}, id: row.id);
    if (done || messenger == null) return;
    messenger
      ..removeCurrentSnackBar()
      ..showOnly(
        SnackBar(
          persist: false,
          content: Text('Done: ${row.title}'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => db.saveResearch('next', {...m, 'status': before}, id: row.id),
          ),
        ),
      );
  }
}

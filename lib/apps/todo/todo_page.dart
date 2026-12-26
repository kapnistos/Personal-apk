import 'dart:async';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Expression, RawValuesInsertable, Value;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/recently_deleted.dart';
import '../../core/db/database.dart';
import '../../core/fold.dart';
import '../../core/format.dart';
import '../../core/motion.dart';
import '../../core/press.dart';
import '../../core/reminders.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import '../research/research_steps.dart';
import '../research/research_store.dart';
import '../spaces/space_model.dart';
import 'live_list.dart';
import 'plan_task.dart';
import 'task_note.dart';
import 'todo_steps.dart';

import 'package:hub/core/snack.dart';

enum TodoFilter { open, today, important, done }

/// How tasks are ordered inside each group.
enum TodoSort { smart, due, added, title }

const todoSortLabels = {
  TodoSort.smart: 'Important first',
  TodoSort.due: 'By date',
  TodoSort.added: 'Newest first',
  TodoSort.title: 'A to Z',
};

class TodoPage extends StatefulWidget {
  const TodoPage({super.key, this.spaceId, this.title});

  /// Shows only the tasks of one space when set.
  final int? spaceId;

  /// Replaces the plain "To-do" title, as Lists does with its To-do and Notes switch.
  final Widget? title;

  @override
  State<TodoPage> createState() => _TodoPageState();
}

class _TodoPageState extends State<TodoPage> {
  TodoFilter _filter = TodoFilter.open;
  TodoSort? _sort;

  /// Looks through the finished tasks. Only there, and only when there are more of them than fit on a page or two.
  final _find = TextEditingController();
  static const _manyDone = 20;

  /// The tasks picked while several are being selected; null the rest of the time.
  Set<int>? _picked;

  void _pick(int id) => setState(() {
    final picked = {...?_picked};
    if (!picked.remove(id)) picked.add(id);
    _picked = picked;
  });

  void _stopPicking() => setState(() => _picked = null);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Another tab or page took its place: what was being selected is let go, or going back would close that first.
    if (!TickerMode.valuesOf(context).enabled) _picked = null;
  }

  @override
  void dispose() {
    _find.dispose();
    super.dispose();
  }

  /// The rows as they were last drawn. One that says the same is handed over as it was and not built again, so ticking
  /// off a task redraws that task and not the two hundred others.
  var _rows = <int, TodoTile>{};
  String _rowsFor = '';

  /// The rows of [groups], by task.
  Map<int, TodoTile> _rowsOf(List<(String, List<Todo>)> groups, Map<int, Space> spaces) {
    final now = DateTime.now();
    // What a row says depends on the day ("Tomorrow") and on the clock its reminder is read from.
    final on = '${now.year}-${now.month}-${now.day} ${now.timeZoneOffset} ${now.timeZoneName}';
    final before = on == _rowsFor ? _rows : const <int, TodoTile>{};
    _rowsFor = on;
    // Only what is listed now is kept: a task that left and comes back (Undo) starts afresh.
    return _rows = {
      for (final (label, items) in groups)
        for (final t in items)
          t.id: _row(before[t.id], t, spaces[t.spaceId], const {'Today', 'Tomorrow', 'Yesterday'}.contains(label)),
    };
  }

  TodoTile _row(TodoTile? was, Todo t, Space? space, bool dayInHeader) {
    final picked = _picked?.contains(t.id);
    return was != null && was.todo == t && was.space == space && was.dayInHeader == dayInHeader && was.picked == picked
        ? was
        : TodoTile(key: ValueKey(t.id), todo: t, space: space, dayInHeader: dayInHeader, picked: picked, onPick: _pick);
  }

  Widget _findBox() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
    child: ContentWidth(
      child: TextField(
        controller: _find,
        textInputAction: TextInputAction.search,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          hintText: 'Search finished tasks',
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: _find.text.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Clear',
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => setState(_find.clear),
                ),
        ),
      ),
    ),
  );

  TodoSort get sort => _sort ?? TodoSort.values.asNameMap()[context.settings.raw('todo.sort')] ?? TodoSort.smart;

  void _setSort(TodoSort s) {
    setState(() => _sort = s);
    context.settings.setRaw('todo.sort', s.name, quiet: true);
  }

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    return PopScope(
      canPop: _picked == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _picked != null) _stopPicking();
      },
      child: _page(context, db),
    );
  }

  Widget _page(BuildContext context, AppDatabase db) {
    return Scaffold(
      appBar: HubBar(
        title: widget.title ?? const Text('To-do'),
        actions: [
          PopupMenuButton<TodoSort>(
            tooltip: 'Sort',
            icon: const Icon(Icons.sort_rounded),
            initialValue: sort,
            onSelected: _setSort,
            itemBuilder: (_) => [
              for (final s in TodoSort.values)
                CheckedPopupMenuItem(value: s, checked: s == sort, child: Text(todoSortLabels[s]!)),
            ],
          ),
          if (_filter == TodoFilter.done)
            TextButton(
              onPressed: () async {
                final sure = await showDialog<bool>(
                  context: context,
                  builder: (d) => AlertDialog(
                    title: const Text('Clear completed tasks?'),
                    content: const Text(
                      'All finished tasks go to Recently deleted, where they stay for $keepDeletedDays days.',
                    ),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
                      FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Clear')),
                    ],
                  ),
                );
                if (sure != true) return;
                final gone = await db.deletedBy(db.clearCompletedTodos);
                final n = gone.length;
                if (context.mounted && n > 0) {
                  ScaffoldMessenger.of(context).showOnly(
                    SnackBar(
                      persist: false,
                      content: Text('Cleared $n completed ${n == 1 ? 'task' : 'tasks'}'),
                      action: SnackBarAction(label: 'Undo', onPressed: () => db.bringBackAll(gone)),
                    ),
                  );
                }
              },
              child: const Text('Clear all'),
            ),
          const SizedBox(width: 8),
        ],
      ),
      // Built again when the minute (and so the day) turns, so "Today" never stays on yesterday.
      body: ClockBuilder(
        builder: (context, _) => WatchBuilder<List<Space>>(
          watch: () => db.watchSpaces(),
          builder: (context, spaceSnap) {
            final spaces = {for (final s in spaceSnap.data ?? const <Space>[]) s.id: s};
            // Opened once, not on every rebuild: before, each tap that redrew the page asked the database again.
            return WatchBuilder<List<Todo>>(
              watch: () => widget.spaceId == null ? db.watchTodos() : db.watchSpaceTodos(widget.spaceId!),
              args: widget.spaceId,
              builder: (context, snap) => WatchBuilder<List<ResearchItem>>(
                // Research's next steps show here too (not on a space's own list).
                watch: () =>
                    widget.spaceId == null ? db.watchResearch('next') : const Stream<List<ResearchItem>>.empty(),
                args: widget.spaceId,
                builder: (context, researchSnap) {
                  if (!snap.hasData) return const SizedBox.shrink();
                  final all = snap.data!;
                  // Done shows no number, so it is not counted (that would sort every finished task on each redraw).
                  final counts = {
                    for (final f in TodoFilter.values)
                      if (f != TodoFilter.done)
                        f: applyTodoFilter(all, f).length + researchStepsFor(researchSnap.data ?? const [], f).length,
                  };
                  final onDone = _filter == TodoFilter.done;
                  final matching = applyTodoFilter(all, _filter);
                  final canFind = onDone && matching.length > _manyDone;
                  final q = canFind ? _find.text.trim() : '';
                  final shown = q.isEmpty ? matching : findTodos(matching, q);
                  final research = [
                    for (final r in researchStepsFor(researchSnap.data ?? const [], _filter))
                      if (q.isEmpty || foldWords(q).every(foldText(r.title).contains)) r,
                  ];
                  final groups = onDone ? groupFinished(shown) : groupTodos(shown, sort: sort);
                  final picked = [
                    for (final t in shown)
                      if (_picked?.contains(t.id) ?? false) t.id,
                  ];
                  final rows = _rowsOf(groups, spaces);
                  return Column(
                    children: [
                      PillTabs<TodoFilter>(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                        options: [
                          for (final f in TodoFilter.values)
                            (
                              f,
                              '${switch (f) {
                                TodoFilter.open => 'Open',
                                TodoFilter.today => 'Today',
                                TodoFilter.important => 'Important',
                                TodoFilter.done => 'Done',
                              }}${(counts[f] ?? 0) > 0 ? '  ${counts[f]}' : ''}',
                            ),
                        ],
                        value: _filter,
                        onChanged: (f) => setState(() {
                          _filter = f;
                          _picked = null;
                          _find.clear();
                        }),
                      ),
                      if (canFind) _findBox(),
                      Expanded(
                        // Isolate the task list layer so typing/cursor blinks in _QuickAdd never repaint it.
                        child: RepaintBoundary(
                          // A quick cross-fade when switching filters, so the list does not jump.
                          child: SwapFade(
                            scale: 1,
                            child: KeyedSubtree(
                              key: ValueKey((_filter, groups.isEmpty && research.isEmpty)),
                              child: groups.isEmpty && research.isEmpty
                                  ? q.isNotEmpty
                                        ? const EmptyState(
                                            icon: Icons.search_off_rounded,
                                            title: 'Nothing found',
                                            message: 'No finished task matches that search',
                                          )
                                        : EmptyState(
                                            icon: switch (_filter) {
                                              TodoFilter.done => Icons.history_rounded,
                                              TodoFilter.important => Icons.star_outline_rounded,
                                              TodoFilter.today => Icons.wb_sunny_outlined,
                                              TodoFilter.open => Icons.check_circle_outline_rounded,
                                            },
                                            title: switch (_filter) {
                                              TodoFilter.done => 'Nothing completed yet',
                                              TodoFilter.important => 'Nothing starred',
                                              TodoFilter.today => 'Nothing left for today',
                                              TodoFilter.open => 'All clear',
                                            },
                                            message: switch (_filter) {
                                              TodoFilter.done => 'Finished tasks show up here',
                                              TodoFilter.important =>
                                                'Tap the star on a task, or end it with "!" when you add it.',
                                              TodoFilter.today => 'Enjoy the rest of the day',
                                              TodoFilter.open => 'Add a task below. Try "Call the bank tomorrow 10:00" or "Gym every monday 18:00".',
                                            },
                                          )
                                  : ContentWidth(
                                      child: CustomScrollView(
                                        primary: true,
                                        slivers: [
                                          SliverPadding(
                                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                                            sliver: LiveList(
                                              indent: 56,
                                              rows: [
                                                for (final (label, items) in groups) ...[
                                                  LiveRow(
                                                    id: 'heading $label',
                                                    child: _Heading(
                                                      label,
                                                      items.length,
                                                      onAll: _picked == null
                                                          ? null
                                                          : () => setState(() {
                                                              final ids = {for (final t in items) t.id};
                                                              _picked = _picked!.containsAll(ids)
                                                                  ? _picked!.difference(ids)
                                                                  : _picked!.union(ids);
                                                            }),
                                                    ),
                                                  ),
                                                  for (final t in items)
                                                    LiveRow(id: t.id, card: label, child: rows[t.id]!),
                                                ],
                                                if (research.isNotEmpty)
                                                  LiveRow(
                                                    id: 'heading Research',
                                                    child: _Heading('Research', research.length),
                                                  ),
                                                for (final r in research)
                                                  LiveRow(
                                                    id: 'research ${r.id}',
                                                    card: 'Research',
                                                    child: Material(
                                                      type: MaterialType.transparency,
                                                      child: ResearchStepTile(row: r),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                            ),
                          ),
                        ),
                      ),
                      // Out of sight but still there while selecting, so half a typed task is not lost.
                      Offstage(
                        offstage: _picked != null,
                        child: _QuickAdd(spaceId: widget.spaceId, filter: _filter),
                      ),
                      if (_picked != null) _PickBar(picked: picked, finished: onDone, onClose: _stopPicking),
                    ],
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

/// What a page shows under the tasks while several are being selected: where to move them, and done or delete.
class _PickBar extends StatelessWidget {
  const _PickBar({required this.picked, required this.finished, required this.onClose});
  final List<int> picked;

  /// On the Done list: these can be put back or deleted, but not moved.
  final bool finished;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final today = dateOnly(DateTime.now());
    VoidCallback? then(Future<void> Function() act) => picked.isEmpty
        ? null
        : () {
            onClose();
            act();
          };
    return Container(
      color: p.background,
      padding: EdgeInsets.fromLTRB(12, 4, 12, 12 + MediaQuery.paddingOf(context).bottom),
      child: ContentWidth(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconButton(tooltip: 'Stop selecting', icon: const Icon(Icons.close_rounded), onPressed: onClose),
                Expanded(
                  child: Text('${picked.length} selected', style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                IconButton(
                  tooltip: finished ? 'Mark not done' : 'Done',
                  icon: Icon(finished ? Icons.undo_rounded : Icons.check_rounded),
                  onPressed: then(() => finishTasks(context, picked, !finished)),
                ),
                IconButton(
                  tooltip: 'Delete',
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: then(() => deleteTasks(context, picked)),
                ),
              ],
            ),
            if (!finished)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final (label, day) in [
                      ('Today', today),
                      ('Tomorrow', addDays(today, 1)),
                      ('Next week', addDays(today, 8 - today.weekday)),
                    ])
                      ActionChip(label: Text(label), onPressed: then(() => moveTasks(context, picked, day))),
                    ActionChip(
                      label: const Text('Pick a day'),
                      onPressed: picked.isEmpty
                          ? null
                          : () async {
                              final day = await showDatePicker(
                                context: context,
                                initialDate: today,
                                firstDate: today,
                                lastDate: DateTime(today.year + 5),
                              );
                              if (day == null || !context.mounted) return;
                              onClose();
                              await moveTasks(context, picked, day);
                            },
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.label, this.count, {this.onAll});
  final String label;
  final int count;

  /// Picks everything under this heading, or nothing when all of it is. Set while several tasks are being selected.
  final VoidCallback? onAll;

  @override
  Widget build(BuildContext context) => Padding(
    padding: onAll == null ? const EdgeInsets.fromLTRB(4, 16, 4, 8) : const EdgeInsets.fromLTRB(4, 0, 0, 0),
    child: Row(
      children: [
        Expanded(
          child: Row(
            children: [
              Flexible(child: SectionLabel(label)),
              const SizedBox(width: 6),
              Text('$count', style: TextStyle(fontSize: 13, color: Palette.of(context).muted)),
            ],
          ),
        ),
        if (onAll != null)
          TextButton(
            onPressed: onAll,
            child: Text('All', semanticsLabel: 'Select all under $label'),
          ),
      ],
    ),
  );
}

/// True when the task is due, or has a reminder, before the end of today.
bool isTodayTask(Todo t, {DateTime? now}) {
  final tomorrow = addDays(dateOnly(now ?? DateTime.now()), 1);
  return !t.done &&
      ((t.due != null && t.due!.isBefore(tomorrow)) || (t.remindAt != null && t.remindAt!.isBefore(tomorrow)));
}

List<Todo> applyTodoFilter(List<Todo> all, TodoFilter f) => switch (f) {
  TodoFilter.open => all.where((t) => !t.done).toList(),
  TodoFilter.today => all.where((t) => isTodayTask(t)).toList(),
  TodoFilter.important => all.where((t) => !t.done && t.important).toList(),
  TodoFilter.done =>
    all.where((t) => t.done).toList()
      ..sort((a, b) => (b.completedAt ?? b.createdAt).compareTo(a.completedAt ?? a.createdAt)),
};

/// The tasks of [all] that have every word of [query] in their title, details or steps, in any order.
List<Todo> findTodos(List<Todo> all, String query) {
  final split = foldWords(query);
  final words = split.isEmpty ? [foldText(query.trim())] : split;
  return [
    for (final t in all)
      if (foldText('${t.title}\n${t.details}') case final text when words.every(text.contains)) t,
  ];
}

/// Finished tasks, newest first, by when they were finished: today, yesterday, the last seven days, then by month.
List<(String, List<Todo>)> groupFinished(List<Todo> done, {DateTime? now}) {
  final today = dateOnly(now ?? DateTime.now());
  final out = <String, List<Todo>>{};
  for (final t in done) {
    final at = t.completedAt ?? t.createdAt;
    final ago = daysBetween(at, today);
    final label = switch (ago) {
      <= 0 => 'Today',
      1 => 'Yesterday',
      < 7 => 'Last 7 days',
      _ => DateFormat(at.year == today.year ? 'MMMM' : 'MMMM y').format(at),
    };
    (out[label] ??= []).add(t);
  }
  return [for (final MapEntry(:key, :value) in out.entries) (key, value)];
}

/// Splits tasks into Overdue, Today, Tomorrow, This week, Later and No date.
List<(String, List<Todo>)> groupTodos(List<Todo> todos, {DateTime? now, TodoSort sort = TodoSort.smart}) {
  if (todos.isEmpty) return const [];
  final today = dateOnly(now ?? DateTime.now());
  final buckets = <String, List<Todo>>{};
  for (final t in todos) {
    final when = t.due ?? t.remindAt;
    final String key;
    if (when == null) {
      key = 'No date';
    } else {
      final d = daysBetween(today, when);
      key = d < 0
          ? 'Overdue'
          : d == 0
          ? 'Today'
          : d == 1
          ? 'Tomorrow'
          : d < 7
          ? 'This week'
          : 'Later';
    }
    (buckets[key] ??= []).add(t);
  }
  const order = ['Overdue', 'Today', 'Tomorrow', 'This week', 'Later', 'No date'];
  return [
    for (final k in order)
      if (buckets[k] != null) (k, buckets[k]!..sort((a, b) => compareTodos(a, b, sort))),
  ];
}

int compareTodos(Todo a, Todo b, TodoSort sort) {
  int byWhen() {
    final x = a.remindAt ?? a.due, y = b.remindAt ?? b.due;
    if (x != null && y != null) return x.compareTo(y);
    if (x != null || y != null) return x != null ? -1 : 1;
    return 0;
  }

  int newest() => b.createdAt.compareTo(a.createdAt);
  int r;
  switch (sort) {
    case TodoSort.smart:
      if (a.important != b.important) return a.important ? -1 : 1;
      r = byWhen();
    case TodoSort.due:
      r = byWhen();
    case TodoSort.added:
      r = newest();
    case TodoSort.title:
      r = a.title.toLowerCase().compareTo(b.title.toLowerCase());
  }
  return r != 0 ? r : newest();
}

/// Moves a task to [day], keeping its reminder at the same time of day.
Todo moveTodoTo(Todo t, DateTime? day) {
  if (day == null) return t.copyWith(due: const Value(null), remindAt: const Value(null));
  final r = t.remindAt;
  return t.copyWith(
    due: Value(dateOnly(day)),
    remindAt: Value(r == null ? null : DateTime(day.year, day.month, day.day, r.hour, r.minute)),
  );
}

String _tasks(int n) => '$n ${n == 1 ? 'task' : 'tasks'}';

/// Moves tasks to [day], or takes their date away, with one Undo for all of them. Only the date and the reminder are
/// written, so a title changed on another device meanwhile stays.
Future<void> moveTasks(BuildContext context, List<int> ids, DateTime? day) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.maybeOf(context);
  Future<void> put(Todo t) => (db.update(
    db.todos,
  )..where((x) => x.id.equals(t.id))).write(TodosCompanion(due: Value(t.due), remindAt: Value(t.remindAt)));
  final before = <Todo>[];
  await db.transaction(() async {
    for (final id in ids) {
      final t = await db.todoById(id);
      if (t == null) continue;
      before.add(t);
      await put(moveTodoTo(t, day));
    }
  });
  if (before.isEmpty) return;
  final many = before.length > 1;
  messenger?.showOnly(
    SnackBar(
      persist: false,
      content: Text(switch (day) {
        null => many ? 'Date removed from ${_tasks(before.length)}' : 'Date removed',
        final d => '${many ? '${_tasks(before.length)} moved' : 'Moved'} to ${dayInSentence(d)}',
      }),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () => db.transaction(() async {
          for (final t in before) {
            await put(t);
          }
        }),
      ),
    ),
  );
}

/// Ticks several tasks off, or back on, with one Undo.
Future<void> finishTasks(BuildContext context, List<int> ids, bool done) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final changed = <int>[];
  HapticFeedback.lightImpact();
  await db.transaction(() async {
    for (final id in ids) {
      final t = await db.todoById(id);
      if (t == null || t.done == done) continue;
      await db.setTodoDone(id, done);
      changed.add(id);
    }
  });
  if (changed.isEmpty) return;
  messenger?.showOnly(
    SnackBar(
      persist: false,
      content: Text('${_tasks(changed.length)} ${done ? 'done' : 'open again'}'),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () => db.transaction(() async {
          for (final id in changed.reversed) {
            await db.setTodoDone(id, !done);
          }
        }),
      ),
    ),
  );
}

/// Deletes several tasks, with one Undo.
Future<void> deleteTasks(BuildContext context, List<int> ids) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final gone = await db.deletedBy(() => (db.delete(db.todos)..where((t) => t.id.isIn(ids))).go());
  if (gone.isEmpty) return;
  messenger?.showOnly(
    SnackBar(
      persist: false,
      content: Text('${_tasks(gone.length)} deleted'),
      action: SnackBarAction(label: 'Undo', onPressed: () => db.bringBackAll(gone)),
    ),
  );
}

/// Ticks a task off (or back on) and offers to undo it.
Future<void> toggleTodoDone(BuildContext context, Todo todo) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final done = !todo.done;
  if (done) HapticFeedback.lightImpact();
  await db.setTodoDone(todo.id, done);
  if (!done || messenger == null) return;
  messenger
    ..removeCurrentSnackBar()
    ..showOnly(
      SnackBar(
        persist: false,
        content: Text(
          todo.repeat != 'none'
              ? 'Done. It repeats ${todoRepeatLabels[todo.repeat]!.toLowerCase()}.'
              : 'Done: ${todo.title}',
        ),
        // Undo also takes away the next copy of a repeating task.
        action: SnackBarAction(label: 'Undo', onPressed: () => db.setTodoDone(todo.id, false)),
      ),
    );
}

/// Long-press actions: move the date, star, duplicate or delete. [onSelect] starts selecting several, on a page that
/// can do that.
Future<void> showTodoActions(BuildContext context, Todo todo, {VoidCallback? onSelect}) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final today = dateOnly(DateTime.now());
  final nextMonday = addDays(today, 8 - today.weekday);
  HapticFeedback.selectionClick();
  final action = await showSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (context) {
      final p = Palette.of(context);
      Widget item(String key, IconData icon, String label, {Color? color}) => Press(
        child: ListTile(
          leading: Icon(icon, color: color ?? p.muted),
          title: Text(label, style: color == null ? null : TextStyle(color: color)),
          onTap: () => Navigator.pop(context, key),
        ),
      );
      return SafeArea(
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
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (key, label) in [
                      ('today', 'Today'),
                      ('tomorrow', 'Tomorrow'),
                      ('monday', 'Next week'),
                      if (todo.due != null || todo.remindAt != null) ('nodate', 'No date'),
                    ])
                      ActionChip(label: Text(label), onPressed: () => Navigator.pop(context, key)),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              item('done', todo.done ? Icons.undo_rounded : Icons.check_rounded, todo.done ? 'Mark not done' : 'Done'),
              item(
                'star',
                todo.important ? Icons.star_rounded : Icons.star_outline_rounded,
                todo.important ? 'Unmark important' : 'Mark important',
              ),
              if (!todo.done) item('time', Icons.schedule_rounded, 'Set a time…'),
              if (!todo.done && timeOfTask(todo) != null) item('notime', Icons.timer_off_outlined, 'Take the time off'),
              item('copy', Icons.copy_rounded, 'Duplicate'),
              item('note', Icons.sticky_note_2_outlined, 'Make it a note'),
              if (onSelect != null) item('select', Icons.checklist_rounded, 'Select several'),
              item('delete', Icons.delete_outline_rounded, 'Delete', color: p.danger),
            ],
          ),
        ),
      );
    },
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case 'today' || 'tomorrow' || 'monday' || 'nodate':
      final day = switch (action) {
        'today' => today,
        'tomorrow' => addDays(today, 1),
        'monday' => nextMonday,
        _ => null,
      };
      await moveTasks(context, [todo.id], day);
    case 'done':
      await toggleTodoDone(context, todo);
    case 'star':
      await db.updateTodo(todo.copyWith(important: !todo.important));
    case 'time':
      await pickTaskTime(context, db, todo);
    case 'notime':
      await planTask(db, messenger, todo, null);
    case 'copy':
      await db.addTodo(
        todo.title,
        due: todo.due,
        remindAt: todo.remindAt,
        repeat: todo.repeat,
        important: todo.important,
        spaceId: todo.spaceId,
        details: todo.details,
      );
    case 'note':
      await taskToNote(db, messenger, todo.id);
    case 'select':
      onSelect!();
    case 'delete':
      await db.deleteTodo(todo.id);
      messenger
        ?..removeCurrentSnackBar()
        ..showOnly(
          SnackBar(
            persist: false,
            content: const Text('Task deleted'),
            action: SnackBarAction(label: 'Undo', onPressed: () => db.restoreTodo(todo)),
          ),
        );
  }
}

class TodoTile extends StatelessWidget {
  const TodoTile({
    super.key,
    required this.todo,
    this.dense = false,
    this.space,
    this.dayInHeader = false,
    this.onOpen,
    this.picked,
    this.onPick,
  });
  final Todo todo;
  final bool dense;
  final Space? space;

  /// What a tap does instead of opening the task's editor, as Search does to jump to a space's tasks first.
  final VoidCallback? onOpen;

  /// Whether the task is among those selected; null when nothing is being selected.
  final bool? picked;

  /// Selects the task or lets it go, on a page where several can be selected.
  final ValueChanged<int>? onPick;

  /// True under a "Today" or "Tomorrow" heading, which already says the day: the line then shows only the time.
  final bool dayInHeader;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final db = context.db;
    final now = DateTime.now();
    final overdue = !todo.done && todo.due != null && daysBetween(now, todo.due!) < 0;
    final remind = todo.remindAt;
    final (text, steps) = splitSteps(todo.details);
    final parts = <List<InlineSpan>>[
      if (space != null)
        [
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsets.only(right: 3),
              child: Icon(spaceIcon(space!.icon), size: 13, color: Color(space!.color)),
            ),
          ),
          TextSpan(text: space!.name),
        ],
      if (todo.done)
        // When it was finished says more by now than when it was due.
        [if (!dayInHeader) TextSpan(text: 'Done ${dayInSentence(todo.completedAt ?? todo.createdAt)}')]
      else if (todo.due != null && !dayInHeader)
        [
          TextSpan(
            text: friendlyDay(todo.due!),
            style: overdue ? TextStyle(color: p.danger) : null,
          ),
        ],
      if (remind != null && !todo.done)
        [
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsets.only(right: 2),
              child: Icon(Icons.notifications_none_rounded, size: 13, color: p.muted),
            ),
          ),
          TextSpan(
            text: (todo.due != null && daysBetween(todo.due!, remind) == 0) || (dayInHeader && todo.due == null)
                ? DateFormat.Hm().format(remind)
                : '${friendlyDay(remind)} ${DateFormat.Hm().format(remind)}',
          ),
        ],
      if (todo.repeat != 'none')
        [
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Icon(Icons.repeat_rounded, size: 13, color: p.muted),
          ),
        ],
      if (steps.isNotEmpty)
        [
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsets.only(right: 3),
              child: Icon(Icons.checklist_rounded, size: 13, color: p.muted),
            ),
          ),
          TextSpan(
            text: '${steps.where((s) => s.done).length}/${steps.length}',
            semanticsLabel: '${steps.where((s) => s.done).length} of ${steps.length} steps done',
          ),
        ],
      if (text.isNotEmpty) [TextSpan(text: text.split('\n').first)],
    ];
    parts.removeWhere((x) => x.isEmpty);
    final spans = <InlineSpan>[
      for (var i = 0; i < parts.length; i++) ...[if (i > 0) const TextSpan(text: '  ·  '), ...parts[i]],
    ];
    final pick = onPick == null ? null : () => onPick!(todo.id);
    Widget tile(bool done, VoidCallback ask) => Material(
      color: Colors.transparent,
      child: Press(
        child: InkWell(
          onTap: picked != null ? pick : onOpen ?? () => editTodo(context, todo),
          onLongPress: picked != null ? pick : () => showTodoActions(context, todo, onSelect: pick),
          child: Padding(
            padding: EdgeInsets.fromLTRB(dense ? 0 : 4, dense ? 2 : 5, dense ? 0 : 2, dense ? 2 : 5),
            child: Row(
              children: [
                if (picked case final on?)
                  // Square: this one selects, the round one finishes the task.
                  Checkbox(
                    value: on,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
                    semanticLabel: 'Select',
                    onChanged: (_) => pick?.call(),
                  )
                else
                  Checkbox(
                    value: done,
                    shape: const CircleBorder(),
                    activeColor: TileColors.todo,
                    onChanged: (_) {
                      ask();
                      toggleTodoDone(context, todo);
                    },
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        todo.title,
                        maxLines: dense ? 1 : 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          decoration: done ? TextDecoration.lineThrough : null,
                          color: done ? p.muted : p.ink,
                        ),
                      ),
                      if (spans.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text.rich(
                            TextSpan(children: spans),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13.5, color: p.muted),
                          ),
                        ),
                    ],
                  ),
                ),
                if (picked == null)
                  IconButton(
                    tooltip: todo.important ? 'Unmark important' : 'Mark important',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      todo.important ? Icons.star_rounded : Icons.star_outline_rounded,
                      color: todo.important ? const Color(0xFFE0A526) : p.muted,
                    ),
                    onPressed: () => db.updateTodo(todo.copyWith(important: !todo.important)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return Ticked(
      value: todo.done,
      builder: (context, done, ask) =>
          dense || picked != null ? tile(done, ask) : _swipes(context, p, db, ask, tile(done, ask)),
    );
  }

  Widget _swipes(BuildContext context, Palette p, AppDatabase db, VoidCallback ask, Widget tile) {
    return Dismissible(
      key: ValueKey(todo.id),
      background: Container(
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 20),
        color: TileColors.todo,
        child: Icon(Icons.check_rounded, color: textOn(TileColors.todo)),
      ),
      secondaryBackground: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        color: p.danger,
        child: Icon(Icons.delete_outline_rounded, color: textOn(p.danger)),
      ),
      confirmDismiss: (dir) async {
        if (dir == DismissDirection.startToEnd) {
          ask();
          await toggleTodoDone(context, todo);
          return false;
        }
        return true;
      },
      onDismissed: (_) {
        db.deleteTodo(todo.id);
        showUndo(context, 'Task deleted', () => db.restoreTodo(todo));
      },
      child: tile,
    );
  }
}

/// What quick-add understood from a line of text.
class QuickTask {
  const QuickTask(this.title, {this.due, this.remindAt, this.repeat = 'none', this.important = false});
  final String title;
  final DateTime? due;
  final DateTime? remindAt;
  final String repeat;
  final bool important;

  /// As typed while looking at [filter]: a task added under Today is for today, one under Important is important, so
  /// it does not vanish from the list it was added to.
  QuickTask under(TodoFilter filter, {DateTime? now}) => QuickTask(
    title,
    due: due ?? (filter == TodoFilter.today ? dateOnly(now ?? DateTime.now()) : null),
    remindAt: remindAt,
    repeat: repeat,
    important: important || filter == TodoFilter.important,
  );
}

const _weekdays = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];

const _months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
const _monthNames = [
  'january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', //
  'december',
];

int? _month(String? w) {
  if (w == 'sept') return 9;
  final i = w == null ? -1 : math.max(_months.indexOf(w), _monthNames.indexOf(w));
  return i < 0 ? null : i + 1;
}

/// The date at the end of [words] ("1 nov", "nov 1", "the 1st of november 2027") and how many words it takes. The
/// first word is always title. Without a year it is the next time that date comes.
(DateTime, int)? _dateAtEnd(List<String> words, DateTime today) {
  final w = [for (final x in words.skip(1)) x.toLowerCase()];
  var used = 0;
  String? last([int back = 0]) => w.length > used + back ? w[w.length - 1 - used - back] : null;
  final year = RegExp(r'^20\d\d$').hasMatch(last() ?? '') ? int.parse(last()!) : null;
  if (year != null) used++;
  int? day(String? x) => int.tryParse(RegExp(r'^(\d{1,2})(?:st|nd|rd|th)?$').firstMatch(x ?? '')?[1] ?? '');
  final int? d, m;
  if (_month(last()) case final month?) {
    m = month;
    final of = last(1) == 'of' ? 1 : 0;
    d = day(last(1 + of));
    used += 2 + of;
  } else {
    m = _month(last(1));
    d = day(last());
    used += 2;
  }
  if (d == null || m == null || d < 1) return null;
  bool real(int y) => d! <= DateTime(y, m! + 1, 0).day;
  var y = year ?? today.year;
  if (year == null) {
    // 29 February waits for a leap year.
    for (var i = 0; i < 9 && (!real(y) || DateTime(y, m, d).isBefore(today)); i++) {
      y++;
    }
  }
  if (!real(y)) return null;
  if (last() == 'the') used++;
  if (last() == 'on') used++;
  return (DateTime(y, m, d), used);
}

/// "12.50" is a time after "at" or next to a day. Anywhere else it is an amount, unless a day follows and the task is
/// not about paying.
bool _dotIsTime(List<String> words, {required bool dayNamed}) {
  if (words.length > 2 && words[words.length - 2].toLowerCase() == 'at') return true;
  final prev = words[words.length - 2].toLowerCase();
  final besideDay =
      prev == 'today' ||
      prev == 'tomorrow' ||
      _weekday(prev) != null ||
      RegExp(r'^\d{1,2}(st|nd|rd|th)$').hasMatch(prev) ||
      _dateAtEnd(words.sublist(0, words.length - 1), DateTime(2000)) != null;
  if (besideDay) return true;
  // "Pay Alex 12.50 friday"
  const paying = {'pay', 'owe', 'send', 'transfer', 'lend', 'refund', 'return', 'buy'};
  return dayNamed && !paying.contains(words.first.toLowerCase());
}

int? _weekday(String w) {
  if (w.length < 3) return null;
  final i = _weekdays.indexWhere((d) => d == w || d.substring(0, 3) == w);
  return i < 0 ? null : i + 1;
}

/// Reads "18:00", "9.30", "6pm" or "9am".
(int, int)? _time(String w) {
  var m = RegExp(r'^(\d{1,2})[:.](\d{2})$').firstMatch(w);
  if (m != null) {
    final h = int.parse(m[1]!), min = int.parse(m[2]!);
    return h < 24 && min < 60 ? (h, min) : null;
  }
  m = RegExp(r'^(\d{1,2})(?::(\d{2}))?(am|pm)$').firstMatch(w);
  if (m != null) {
    var h = int.parse(m[1]!);
    final min = int.parse(m[2] ?? '0');
    if (h < 1 || h > 12 || min > 59) return null;
    if (m[3] == 'pm' && h != 12) h += 12;
    if (m[3] == 'am' && h == 12) h = 0;
    return (h, min);
  }
  return null;
}

/// The minutes in "in 30 minutes", "in 2 hours", "in an hour" and "in half an hour" at the end of [words], and how
/// many words that takes.
(int, int)? _minutesAtEnd(List<String> words) {
  // "Run 5 km in 30 minutes" says how fast, not when.
  final m = RegExp(
    r'(?<!\d ?(?:k|km|miles?|laps?)) in (?:(half an)|an?|(\d{1,3})) (?:(min|mins|minutes?)|(?:h|hrs?|hours?))$',
  ).firstMatch(words.join(' ').toLowerCase());
  if (m == null) return null;
  final n = int.parse(m[2] ?? '1');
  if (m[1] != null && m[3] != null) return null;
  final minutes = m[1] != null ? 30 : n * (m[3] != null ? 1 : 60);
  return (minutes, m[0]!.trim().split(' ').length);
}

/// Takes the "on" of "on friday", the "by" of "by friday" and the "this" of "this friday" out of the title, now that
/// the day is known: [said] was the word for it. "Stop by friday" and "Carry on friday" keep theirs, and so do "Finish
/// this tomorrow" and "Lights on tomorrow", as nobody says "this tomorrow" or "on tomorrow".
void _dropPreposition(List<String> words, String said) {
  if (words.length > 1 && words.last.toLowerCase() == 'this' && _weekday(said) != null) words.removeLast();
  if (words.length < 2) return;
  if (words.last.toLowerCase() == 'on' && _nearDays.contains(said)) return;
  final before = words[words.length - 2].toLowerCase();
  const verbs = {
    'by': {'stop', 'drop', 'come', 'pass', 'swing', 'go', 'stand'},
    'on': {'carry', 'move', 'go', 'hold', 'follow', 'keep', 'turn', 'switch', 'put', 'try'},
  };
  final kept = verbs[words.last.toLowerCase()];
  if (kept != null && !kept.contains(before)) words.removeLast();
}

const _nearDays = {'today', 'tonight', 'tomorrow', 'tmrw', 'tmr'};

/// Whether "sun", "sat" or "wed" after [prev] is a word and not a day: "get some sun", "study for the SAT".
bool _shortDayIsWord(String word, String? prev) => switch (word.toLowerCase()) {
  'sun' => const {'the', 'some', 'more', 'in', 'get', 'midnight'}.contains(prev),
  'wed' => const {'get', 'be'}.contains(prev),
  'sat' => word == 'SAT',
  _ => false,
};

/// How the title is left when the words after it ([said] the last of them) are taken as a day or time.
enum _Left {
  /// It still reads right: "Dentist | friday".
  whole,

  /// The words belong in it, but the day is meant too: "Slides for | monday", "Call before | noon".
  cut,

  /// They do not say when: "Notes from | monday", "Black | friday", "Mom's | 60th".
  elsewhere,
}

_Left _leftBy(List<String> words, String said, {required bool timed, required bool repeats}) {
  final last = words.last.toLowerCase();
  if (const {'for', 'before', 'is', 'are'}.contains(last)) return repeats ? _Left.elsewhere : _Left.cut;
  // "Plan the sat"
  if (last == 'the' && _weekday(said) != null) return _Left.cut;
  if (timed && const {'until', 'till', 'after', 'around', 'to'}.contains(last)) return _Left.cut;
  if (const {
    'from', 'until', 'till', 'since', 'after', 'to', 'of', 'about', 'than', 'between', 'and', 'or', 'last', //
    'the', 'a', 'my', "it's", 'it’s',
  }.contains(last)) {
    return _Left.elsewhere;
  }
  if (_weekday(said) != null && const {'black', 'good', 'palm', 'easter', 'ash', 'cyber'}.contains(last)) {
    return _Left.elsewhere;
  }
  if (RegExp(r"^\d+(st|nd|rd|th)$").hasMatch(said) &&
      (RegExp(r"['’]s$").hasMatch(last) || const {'in', 'his', 'her', 'our', 'your', 'their'}.contains(last))) {
    return _Left.elsewhere;
  }
  return _Left.whole;
}

/// Understands trailing words like "tomorrow", "fri 18:00", "at 9am", "every week" and "!", and also
/// "next friday", "next week", "in 3 days", "in 2 weeks", "in 30 minutes", "tonight at 8", "on the 15th",
/// "every other friday" and "every 1st".
/// [on] is the day that is meant when none is named.
QuickTask parseQuickTask(String input, {DateTime? now, DateTime? on}) {
  final clock = now ?? DateTime.now();
  final today = dateOnly(clock);
  final words = input.trim().split(RegExp(r'\s+'));
  DateTime? day;
  (int, int)? time;
  var repeat = 'none';
  var important = false;
  var everyWeekday = false;
  var tonight = false;
  // Whole-number words, so "in a week" and "every two weeks" read like "in 1 week" and "every 2 weeks".
  bool everyOther(String? w) => w == 'other' || w == '2' || w == 'two';
  int? count(String w) => w == 'a' || w == 'an' ? 1 : (RegExp(r'^\d{1,3}$').hasMatch(w) ? int.parse(w) : null);
  // As it was before the last words were taken, for when they turn out to belong to the title.
  var before = (words: [...words], day: day, time: time, repeat: repeat);
  // Eat recognised words from the end, keeping at least one word of title.
  while (true) {
    if (words.length < before.words.length) {
      final said = before.words.last.toLowerCase();
      final timed = before.time == null && time != null && day == before.day;
      // "Lunch from 12:00"
      if (timed && words.length > 1 && words.last.toLowerCase() == 'from') words.removeLast();
      final left = _leftBy(words, said, timed: timed, repeats: repeat != before.repeat);
      if (left == _Left.elsewhere) (day, time, repeat) = (before.day, before.time, before.repeat);
      if (left != _Left.whole) {
        words
          ..clear()
          ..addAll(before.words);
        break;
      }
    }
    if (words.length < 2) break;
    before = (words: [...words], day: day, time: time, repeat: repeat);
    final w = words.last.toLowerCase();
    final prev = words.length > 2 ? words[words.length - 2].toLowerCase() : null;
    final prev2 = words.length > 3 ? words[words.length - 3].toLowerCase() : null;
    final ordinal = RegExp(r'^(\d{1,2})(st|nd|rd|th)$').firstMatch(w);
    final hadDay = day != null;
    if (w == '!' && !important) {
      important = true;
    } else if (time == null && (w == 'am' || w == 'pm') && prev != null && _time('$prev$w') != null) {
      // "9 am"
      words.removeLast();
      words.last = '$prev$w';
      continue;
    } else if (day == null && time == null && _minutesAtEnd(words) != null) {
      final (minutes, used) = _minutesAtEnd(words)!;
      // Real time, not the clock's: half an hour stays half an hour when summer time starts.
      final at = clock.add(Duration(minutes: minutes));
      day = dateOnly(at);
      time = (at.hour, at.minute);
      words.length -= used;
      continue;
    } else if (time == null && w == 'noon' && (prev == 'at' || day != null)) {
      time = (12, 0);
      if (prev == 'at') words.removeLast();
    } else if (time == null && _time(w) != null && (!w.contains('.') || _dotIsTime(words, dayNamed: day != null))) {
      time = _time(w);
      if (prev == 'at') words.removeLast();
    } else if (time == null && prev == 'at' && RegExp(r'^\d{1,2}$').hasMatch(w) && int.parse(w) < 24) {
      time = (int.parse(w), 0);
      words.removeLast();
    } else if (day == null && _dateAtEnd(words, today) != null) {
      final (date, used) = _dateAtEnd(words, today)!;
      day = date;
      words.length -= used;
      // "every 5 march"
      if (repeat == 'none' && words.length > 1 && words.last.toLowerCase() == 'every') {
        repeat = 'yearly';
        words.removeLast();
      }
      _dropPreposition(words, w);
      continue;
    } else if (repeat == 'none' && prev2 == 'every' && everyOther(prev) && (w == 'week' || w == 'weeks')) {
      // "every other week", "every 2 weeks"
      repeat = 'biweekly';
      words.removeLast();
      words.removeLast();
    } else if (repeat == 'none' && day == null && prev2 == 'every' && everyOther(prev) && _weekday(w) != null) {
      // "every other friday"
      repeat = 'biweekly';
      day = addDays(today, (_weekday(w)! - today.weekday) % 7);
      everyWeekday = true;
      words.removeLast();
      words.removeLast();
    } else if (day == null && prev2 == 'in' && prev != null && count(prev) != null) {
      // "in 3 days", "in 2 weeks", "in a month"
      final n = count(prev)!;
      final d = switch (w) {
        // "Rome in a day" says how long, not when.
        'day' || 'days' when prev == '$n' => addDays(today, n),
        'week' || 'weeks' => addDays(today, 7 * n),
        'month' || 'months' => addMonths(today, n),
        _ => null,
      };
      if (d == null) break;
      day = d;
      words.removeLast();
      words.removeLast();
    } else if (day == null && prev == 'next' && (_weekday(w) != null || w == 'week' || w == 'month')) {
      // "next friday" is that day in next week; "next week" its Monday; "next month" its first day.
      final monday = addDays(today, 8 - today.weekday);
      day = switch (w) {
        'week' => monday,
        'month' => DateTime(today.year, today.month + 1),
        _ => addDays(monday, _weekday(w)! - 1),
      };
      words.removeLast();
    } else if (day == null && ordinal != null && int.parse(ordinal[1]!) >= 1 && int.parse(ordinal[1]!) <= 31) {
      // "the 15th": this month's, or next month's once it has passed. A short month uses its last day.
      final n = int.parse(ordinal[1]!);
      DateTime inMonth(DateTime m) {
        final last = DateTime(m.year, m.month + 1, 0).day;
        return DateTime(m.year, m.month, n > last ? last : n);
      }

      var d = inMonth(today);
      if (d.isBefore(today)) d = inMonth(DateTime(today.year, today.month + 1));
      day = d;
      if (prev == 'the' && words.length > 2) {
        words.removeLast();
      } else if (prev == 'every' && words.length > 2 && repeat == 'none') {
        // "Rent every 1st"
        repeat = 'monthly';
        words.removeLast();
      }
    } else if (repeat == 'none' && prev == 'every' && (day == null || _weekday(w) == null)) {
      final wd = _weekday(w);
      final r = switch (w) {
        'day' => 'daily',
        'weekday' => 'weekdays',
        'week' => 'weekly',
        'month' => 'monthly',
        'year' => 'yearly',
        _ => wd != null ? 'weekly' : null,
      };
      if (r == null) break;
      repeat = r;
      if (wd != null) {
        var delta = wd - today.weekday;
        if (delta < 0) delta += 7;
        day = addDays(today, delta);
        everyWeekday = true;
      }
      words.removeLast();
    } else if (day == null && (w == 'today' || w == 'tonight')) {
      day = today;
      tonight = w == 'tonight';
    } else if (day == null && _nearDays.contains(w)) {
      day = addDays(today, 1);
    } else if (day == null &&
        _weekday(w) != null &&
        !_shortDayIsWord(words.last, words[words.length - 2].toLowerCase())) {
      var delta = _weekday(w)! - today.weekday;
      if (delta <= 0) delta += 7;
      day = addDays(today, delta);
    } else {
      break;
    }
    words.removeLast();
    if (!hadDay && day != null) _dropPreposition(words, w);
  }
  // "tonight at 8" is not eight in the morning.
  if (tonight && time != null && time.$1 >= 1 && time.$1 < 12) time = (time.$1 + 12, time.$2);
  if (day == null && time == null && repeat == 'none' && !important) return QuickTask(input.trim());
  DateTime? remind;
  if (time != null) {
    final d = day ?? on ?? today;
    remind = DateTime(d.year, d.month, d.day, time.$1, time.$2);
    // "18:00" alone, when it's already later than that, means tomorrow.
    if (day == null && on == null && remind.isBefore(clock)) remind = addDays(remind, 1);
    // "every monday 7:30", typed on Monday at ten, starts next Monday.
    if (everyWeekday && remind.isBefore(clock)) {
      remind = addDays(remind, 7);
      day = dateOnly(remind);
    }
    // "every weekday 9:00", typed on Friday afternoon, does not start on Saturday.
    if (repeat == 'weekdays' && day == null && remind.weekday > DateTime.friday) {
      remind = addDays(remind, 8 - remind.weekday);
    }
    day ??= dateOnly(remind);
  }
  // A repeating task needs a date to repeat from.
  if (repeat != 'none' && day == null) {
    day = on ?? today;
    // "every weekday", typed at the weekend, starts on Monday.
    if (repeat == 'weekdays' && day.weekday > DateTime.friday) day = addDays(day, 8 - day.weekday);
  }
  return QuickTask(words.join(' '), due: day, remindAt: remind, repeat: repeat, important: important);
}

/// Kept for older callers: just the title and due day.
(String, DateTime?) parseQuickDue(String input, {DateTime? now}) {
  final q = parseQuickTask(input, now: now);
  return (q.title, q.due);
}

/// The bits quick-add understood, shown as chips while typing.
List<(IconData, String)> quickTaskChips(QuickTask q, {DateTime? now}) => [
  if (q.due != null) (Icons.event_outlined, friendlyDay(q.due!, now: now)),
  if (q.remindAt != null) (Icons.notifications_none_rounded, DateFormat.Hm().format(q.remindAt!)),
  if (q.repeat != 'none') (Icons.repeat_rounded, todoRepeatLabels[q.repeat]!),
  if (q.important) (Icons.star_rounded, 'Important'),
];

class _QuickAdd extends StatefulWidget {
  const _QuickAdd({this.spaceId, required this.filter});
  final int? spaceId;
  final TodoFilter filter;

  @override
  State<_QuickAdd> createState() => _QuickAddState();
}

class _QuickAddState extends State<_QuickAdd> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  final _chips = ValueNotifier<List<(IconData, String)>>(const []);

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    _chips.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_QuickAdd old) {
    super.didUpdateWidget(old);
    if (widget.filter != old.filter) _updatePreview(_controller.text);
  }

  void _updatePreview(String raw) {
    final next = raw.trim().isEmpty
        ? const <(IconData, String)>[]
        : quickTaskChips(parseQuickTask(raw).under(widget.filter));
    final cur = _chips.value;
    if (next.length == cur.length) {
      var same = true;
      for (var i = 0; i < next.length; i++) {
        if (next[i] != cur[i]) {
          same = false;
          break;
        }
      }
      if (same) return;
    }
    _chips.value = next;
  }

  Future<void> _submit() async {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    final q = parseQuickTask(text).under(widget.filter);
    // Emptied before anything is waited for: a second tap must not add the task twice, and what is typed while the
    // permission question is open must not be wiped.
    _controller.clear();
    _chips.value = const [];
    _focus.requestFocus();
    await context.db.addTodo(
      q.title,
      due: q.due,
      remindAt: q.remindAt,
      repeat: q.repeat,
      important: q.important,
      spaceId: widget.spaceId,
    );
    if (q.remindAt != null) await Reminders.instance.ensurePermission();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return RepaintBoundary(
      child: Container(
        color: p.background,
        padding: EdgeInsets.fromLTRB(16, 8, 16, 12 + MediaQuery.paddingOf(context).bottom),
        child: ContentWidth(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ValueListenableBuilder<List<(IconData, String)>>(
                valueListenable: _chips,
                builder: (context, chips, _) => MakeRoom(
                  alignment: Alignment.topLeft,
                  child: chips.isEmpty
                      ? const SizedBox(width: double.infinity)
                      : Padding(
                          padding: const EdgeInsets.only(left: 4, bottom: 8),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final (icon, label) in chips)
                                Container(
                                  key: ValueKey('quick-$label'),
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
                        ),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      focusNode: _focus,
                      textCapitalization: TextCapitalization.sentences,
                      textInputAction: TextInputAction.done,
                      onChanged: _updatePreview,
                      onSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        hintText: 'Add a task',
                        prefixIcon: const Icon(Icons.add_rounded),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: p.line),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: p.line),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: p.accent, width: 1.2),
                        ),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  RoundButton(tooltip: 'Add', onPressed: _submit, icon: Icons.arrow_upward_rounded, filled: true),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> editTodo(BuildContext context, Todo todo) {
  // Read now, not in the builder: the sheet is built again (when the keyboard opens, say) after the task's row
  // may have left the list, and looking them up through that row's old context then throws.
  final db = context.db;
  final settings = context.settings;
  return showSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => Hub(
      db: db,
      settings: settings,
      child: _TodoEditor(todo: todo),
    ),
  );
}

class _TodoEditor extends StatefulWidget {
  const _TodoEditor({required this.todo});
  final Todo todo;

  @override
  State<_TodoEditor> createState() => _TodoEditorState();
}

class _TodoEditorState extends State<_TodoEditor> with WidgetsBindingObserver {
  late final _title = TextEditingController(text: widget.todo.title);
  late final _details = TextEditingController(text: splitSteps(widget.todo.details).$1);
  late List<TaskStep> _steps = splitSteps(widget.todo.details).$2;
  final _newStep = TextEditingController();
  final _newStepFocus = FocusNode();
  late DateTime? _due = widget.todo.due;
  late bool _important = widget.todo.important;
  late DateTime? _remind = widget.todo.remindAt;
  late String _repeat = widget.todo.repeat;
  late int? _spaceId = widget.todo.spaceId;

  /// Set once Save or Delete has dealt with the task, so closing the sheet does nothing more.
  bool _closed = false;
  late AppDatabase _db;

  /// What is in the database now: the task as opened, or as last saved when the app went to the background.
  late Todo _stored = widget.todo;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _db = context.db;
  }

  /// The phone may close the app while it is in the background, so what was typed is saved as it leaves.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.paused && state != AppLifecycleState.hidden) return;
    _keep();
  }

  void _keep() {
    final edited = _closed ? null : _edited();
    if (edited == null || edited == _stored) return;
    unawaited(_write(edited));
  }

  /// Writes only what was changed here. The task may have been ticked off from its notification, or starred on another
  /// device, while this sheet was open, and that must not be turned back.
  Future<void> _write(Todo edited) async {
    final before = _stored.toColumns(false);
    _stored = edited;
    final changed = <String, Expression>{
      for (final MapEntry(:key, :value) in edited.toColumns(false).entries)
        if (before[key] != value) key: value,
    };
    if (changed.isEmpty) return;
    await (_db.update(_db.todos)..where((t) => t.id.equals(edited.id))).write(RawValuesInsertable(changed));
  }

  void _addStep() {
    final text = _newStep.text.trim();
    if (text.isEmpty) return;
    setState(() => _steps = [..._steps, TaskStep(text)]);
    _newStep.clear();
    _newStepFocus.requestFocus();
  }

  /// The text and the steps as one. Untouched details stay letter for letter what they were.
  String _allDetails() {
    final steps = [..._steps, if (_newStep.text.trim().isNotEmpty) TaskStep(_newStep.text.trim())];
    final (text, before) = splitSteps(widget.todo.details);
    if (_details.text.trim() == text.trim() && listEquals(steps, before)) return widget.todo.details;
    return joinSteps(_details.text, steps);
  }

  Todo? _edited() {
    final title = _title.text.trim();
    if (title.isEmpty) return null;
    return widget.todo.copyWith(
      title: title,
      details: _allDetails(),
      due: Value(_due),
      remindAt: Value(_remind),
      important: _important,
      repeat: _repeat,
      // A monthly task given another date aims for that day from now on.
      repeatDay: Value(_due == widget.todo.due && _repeat == widget.todo.repeat ? widget.todo.repeatDay : null),
      spaceId: Value(_spaceId),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Swiped down or tapped outside: keep what was typed rather than losing it.
    _keep();
    _title.dispose();
    _details.dispose();
    _newStep.dispose();
    _newStepFocus.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final first = DateTime(now.year - 1);
    final picked = await showDatePicker(
      context: context,
      initialDate: _due ?? now,
      // An old due date must still be inside the picker's range, or it throws.
      firstDate: _due != null && _due!.isBefore(first) ? dateOnly(_due!) : first,
      lastDate: _due != null && _due!.isAfter(DateTime(now.year + 5)) ? dateOnly(_due!) : DateTime(now.year + 5),
    );
    if (picked != null && mounted) setState(() => _due = picked);
  }

  Future<void> _pickReminder() async {
    final now = DateTime.now();
    final base =
        _remind ?? (_due != null ? DateTime(_due!.year, _due!.month, _due!.day, 9) : now.add(const Duration(hours: 1)));
    final last = DateTime(now.year + 5);
    final day = await showDatePicker(
      context: context,
      initialDate: base.isBefore(now) ? now : base,
      firstDate: dateOnly(now),
      // A reminder further ahead (quick add takes "in 400 weeks") must still be inside the range, or it throws.
      lastDate: base.isAfter(last) ? dateOnly(base) : last,
    );
    if (day == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(base));
    if (time == null || !mounted) return;
    setState(() => _remind = DateTime(day.year, day.month, day.day, time.hour, time.minute));
  }

  Future<void> _save() async {
    final edited = _edited();
    if (edited == null) return;
    _closed = true;
    await _write(edited);
    if (_remind != null && _remind != widget.todo.remindAt) await Reminders.instance.ensurePermission();
    if (mounted) Navigator.of(context).pop();
  }

  Widget _stepList(Palette p) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ReorderableListView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        buildDefaultDragHandles: false,
        proxyDecorator: (child, _, _) =>
            Material(color: p.raised, borderRadius: BorderRadius.circular(8), child: child),
        onReorderItem: (from, to) {
          HapticFeedback.selectionClick();
          setState(() {
            final list = [..._steps];
            list.insert(to, list.removeAt(from));
            _steps = list;
          });
        },
        children: [
          for (final (i, s) in _steps.indexed)
            Row(
              key: ValueKey((s.text, _steps.take(i).where((x) => x.text == s.text).length)),
              children: [
                Expanded(
                  child: MergeSemantics(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _tickStep(i),
                      child: Row(
                        children: [
                          Checkbox(
                            value: s.done,
                            shape: const CircleBorder(),
                            activeColor: TileColors.todo,
                            onChanged: (_) => _tickStep(i),
                          ),
                          Expanded(
                            child: Text(
                              s.text,
                              style: TextStyle(
                                fontSize: 15,
                                color: s.done ? p.muted : p.ink,
                                decoration: s.done ? TextDecoration.lineThrough : null,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Remove step',
                  icon: Icon(Icons.close_rounded, size: 18, color: p.muted),
                  onPressed: () => setState(() => _steps = [..._steps]..removeAt(i)),
                ),
                if (_steps.length > 1)
                  ReorderableDragStartListener(
                    index: i,
                    child: Semantics(
                      label: 'Drag to move',
                      child: SizedBox(width: 40, height: 44, child: Icon(Icons.drag_indicator_rounded, color: p.muted)),
                    ),
                  ),
              ],
            ),
        ],
      ),
      TextField(
        controller: _newStep,
        focusNode: _newStepFocus,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.next,
        // Next adds the step and stays here for the one after it.
        onEditingComplete: _addStep,
        decoration: InputDecoration(
          hintText: 'Add a step',
          prefixIcon: Icon(Icons.checklist_rounded, size: 20, color: p.muted),
          suffixIcon: IconButton(tooltip: 'Add step', icon: const Icon(Icons.add_rounded), onPressed: _addStep),
        ),
      ),
    ],
  );

  void _tickStep(int i) {
    HapticFeedback.selectionClick();
    setState(() => _steps = [..._steps]..[i] = TaskStep(_steps[i].text, done: !_steps[i].done));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final now = DateTime.now();
    final evening = DateTime(now.year, now.month, now.day, 18);
    final presets = <String, DateTime>{
      'In 1 hour': DateTime(now.year, now.month, now.day, now.hour + 1, now.minute),
      if (evening.isAfter(now.add(const Duration(minutes: 30)))) 'This evening': evening,
      'Tomorrow 9:00': DateTime(now.year, now.month, now.day + 1, 9),
      if (_due != null && DateTime(_due!.year, _due!.month, _due!.day, 9).isAfter(now))
        'On the day 9:00': DateTime(_due!.year, _due!.month, _due!.day, 9),
    };
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _title,
              textCapitalization: TextCapitalization.sentences,
              style: Theme.of(context).textTheme.titleMedium,
              decoration: const InputDecoration(hintText: 'Task'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _details,
              minLines: 2,
              maxLines: 6,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'Details'),
            ),
            const SizedBox(height: 6),
            _stepList(p),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                InputChip(
                  avatar: Icon(Icons.event_outlined, size: 18, color: p.muted),
                  label: Text(_due == null ? 'Add due date' : friendlyDay(_due!)),
                  onPressed: _pickDate,
                  onDeleted: _due == null ? null : () => setState(() => _due = null),
                ),
                InputChip(
                  avatar: Icon(Icons.notifications_none_rounded, size: 18, color: p.muted),
                  label: Text(
                    _remind == null ? 'Remind me' : '${friendlyDay(_remind!)} ${DateFormat.Hm().format(_remind!)}',
                  ),
                  onPressed: _pickReminder,
                  onDeleted: _remind == null ? null : () => setState(() => _remind = null),
                ),
                FilterChip(
                  avatar: Icon(
                    _important ? Icons.star_rounded : Icons.star_outline_rounded,
                    size: 18,
                    color: _important ? const Color(0xFFE0A526) : p.muted,
                  ),
                  showCheckmark: false,
                  label: const Text('Important'),
                  selected: _important,
                  onSelected: (v) => setState(() => _important = v),
                ),
              ],
            ),
            if (_remind == null) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final MapEntry(key: label, value: at) in presets.entries)
                    ActionChip(label: Text(label), onPressed: () => setState(() => _remind = at)),
                ],
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: _repeat,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Repeat'),
                    items: [
                      for (final MapEntry(key: k, value: v) in todoRepeatLabels.entries)
                        DropdownMenuItem(
                          value: k,
                          child: Text(v, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) => setState(() => _repeat = v ?? 'none'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: WatchBuilder<List<Space>>(
                    watch: () => _db.watchSpaces(),
                    builder: (context, snap) {
                      final spaces = snap.data ?? const <Space>[];
                      return DropdownButtonFormField<int?>(
                        key: ValueKey(spaces.length),
                        initialValue: spaces.any((s) => s.id == _spaceId) ? _spaceId : null,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Part of'),
                        items: [
                          const DropdownMenuItem(value: null, child: Text('Nothing')),
                          for (final s in spaces)
                            DropdownMenuItem(
                              value: s.id,
                              child: Text(s.name, overflow: TextOverflow.ellipsis),
                            ),
                        ],
                        onChanged: (v) => setState(() => _spaceId = v),
                      );
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            // One below the other when large text leaves no room side by side.
            OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              overflowAlignment: OverflowBarAlignment.end,
              children: [
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: p.danger),
                  onPressed: () {
                    final db = context.db;
                    final messenger = ScaffoldMessenger.of(context);
                    _closed = true;
                    // As last saved, which can be newer than what the sheet opened with.
                    final last = _stored;
                    db.deleteTodo(widget.todo.id);
                    Navigator.of(context).pop();
                    messenger
                      ..removeCurrentSnackBar()
                      ..showOnly(
                        SnackBar(
                          persist: false,
                          content: const Text('Task deleted'),
                          action: SnackBarAction(label: 'Undo', onPressed: () => db.restoreTodo(last)),
                        ),
                      );
                  },
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Delete'),
                ),
                FilledButton(onPressed: _save, child: const Text('Save')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

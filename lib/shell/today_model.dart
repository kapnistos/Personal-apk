import 'package:drift/drift.dart' show BooleanExpressionOperators, NullsOrder, OrderingTerm;
import 'package:intl/intl.dart';

import '../apps/calendar/calendar_model.dart';
import '../apps/todo/todo_page.dart' show isTodayTask;
import '../core/db/database.dart';
import '../core/format.dart';

/// Every open task, in the order of the to-do list. Finished ones pile up for years and Home never shows them, so they
/// are not read again with every tick.
Stream<List<Todo>> watchOpenTodos(AppDatabase db) =>
    (db.select(db.todos)
          ..where((t) => t.done.not())
          ..orderBy([
            (t) => OrderingTerm(expression: t.due, nulls: NullsOrder.last),
            (t) => OrderingTerm.desc(t.important),
            (t) => OrderingTerm.desc(t.createdAt),
          ]))
        .watch();

/// Something with a time on it today: an event, or a task with a reminder.
class DayItem {
  DayItem.event(Occurrence this.event, DateTime today)
    : task = null,
      // An event that began yesterday starts today at midnight.
      at = event.start.isBefore(today) ? today : event.start,
      end = event.end;
  DayItem.task(Todo this.task) : event = null, at = task.remindAt!, end = task.remindAt!;

  final Occurrence? event;
  final Todo? task;
  final DateTime at;
  final DateTime end;

  String get title {
    final t = (event?.event.title ?? task!.title).trim();
    return t.isEmpty ? (event == null ? 'Task' : 'Event') : t;
  }
}

/// A row between [DayPlan.now] and the evening: an item, or free time before the next one.
typedef DayRow = ({DayItem? item, String? free});

/// Free time shorter than this is not worth a line of its own.
const _worthNaming = Duration(hours: 2);

/// How many items still to come are shown before the rest folds away.
const _shownAhead = 4;

/// Today, sorted into what the Today screen shows: what is over, what is on or coming up, and what can happen any time.
class DayPlan {
  DayPlan._({
    required this.now,
    required this.past,
    required this.ongoing,
    required this.ahead,
    required this.allDay,
    required this.anytime,
    required this.nextDay,
    required this.ideas,
  });

  /// [occurrences] are the events of today and the days after it, [todos] every task in the order of the to-do list.
  factory DayPlan.of({required DateTime now, required List<Occurrence> occurrences, required List<Todo> todos}) {
    final today = dateOnly(now), tomorrow = addDays(today, 1);
    final todays = occurrences.where((o) => o.touches(today)).toList();
    final timed = [
      for (final o in todays)
        if (!o.allDay) DayItem.event(o, today),
    ];
    bool over(DayItem i) => !i.end.isAfter(now) && i.at.isBefore(now);

    final open = todos.where((t) => isTodayTask(t, now: now)).toList();
    // A reminder that has gone by leaves its task with the open ones: it is late, not done.
    bool onTheLine(Todo t) => t.remindAt != null && !t.remindAt!.isBefore(now) && t.remindAt!.isBefore(tomorrow);

    int byTime(DayItem a, DayItem b) {
      final c = a.at.compareTo(b.at);
      return c != 0 ? c : a.end.compareTo(b.end);
    }

    final live = timed.where((i) => !over(i));
    final ahead = [
      ...live.where((i) => !i.at.isBefore(now)),
      for (final t in open)
        if (onTheLine(t)) DayItem.task(t),
    ]..sort(byTime);
    final ongoing = live.where((i) => i.at.isBefore(now)).toList()..sort(byTime);
    final anytime = open.where((t) => !onTheLine(t)).toList();

    final later = occurrences.where((o) => !o.allDay && !o.start.isBefore(tomorrow)).toList()
      ..sort((a, b) => a.start.compareTo(b.start));

    return DayPlan._(
      now: now,
      past: timed.where(over).toList()..sort(byTime),
      ongoing: ongoing,
      ahead: ahead,
      allDay: todays.where((o) => o.allDay).toList(),
      anytime: anytime,
      nextDay: ahead.isEmpty && ongoing.isEmpty ? later.firstOrNull : null,
      ideas: ahead.isEmpty && ongoing.isEmpty && anytime.isEmpty ? _ideas(todos, open) : const [],
    );
  }

  final DateTime now;
  final List<DayItem> past;
  final List<DayItem> ongoing;
  final List<DayItem> ahead;
  final List<Occurrence> allDay;

  /// Tasks due today (or late) without a time still to come.
  final List<Todo> anytime;

  /// The first event after today, once nothing with a time is left today.
  final Occurrence? nextDay;

  /// On a day with nothing to do: up to two open tasks that could be done today.
  final List<Todo> ideas;

  /// Important tasks first, then the soonest, then those without a date. A repeating task keeps its own days.
  static List<Todo> _ideas(List<Todo> todos, List<Todo> today) {
    final taken = {for (final t in today) t.id};
    final free = todos.where((t) => !t.done && t.repeat == 'none' && !taken.contains(t.id)).toList();
    int rank(Todo t) => t.important ? 0 : (t.due != null ? 1 : 2);
    final sorted = [for (final (i, t) in free.indexed) (i, t)]
      ..sort((a, b) {
        final r = rank(a.$2).compareTo(rank(b.$2));
        if (r != 0) return r;
        final x = a.$2.due, y = b.$2.due;
        if (x != null && y != null && x != y) return x.compareTo(y);
        return a.$1.compareTo(b.$1);
      });
    return [for (final (_, t) in sorted.take(2)) t];
  }

  /// Items to come that are shown at once. One more than fits is shown too: a fold for one row saves nothing.
  int get _shown {
    final room = ongoing.length >= _shownAhead ? 1 : _shownAhead - ongoing.length;
    return ahead.length <= room + 1 ? ahead.length : room;
  }

  /// What is still to come, with the free time in between named.
  List<DayRow> get soon => _rows(ahead.take(_shown), from: _busyUntil(ongoing));

  /// What folds away on a busy day.
  List<DayRow> get folded => _rows(ahead.skip(_shown), from: _busyUntil([...ongoing, ...ahead.take(_shown)]));

  int get foldedCount => ahead.length - _shown;

  String get foldedLabel => '$foldedCount more ${ahead[_shown].at.hour >= 18 ? 'tonight' : 'later'}';

  DateTime _busyUntil(Iterable<DayItem> items) => items.fold(now, (t, i) => i.end.isAfter(t) ? i.end : t);

  List<DayRow> _rows(Iterable<DayItem> items, {required DateTime from}) {
    final out = <DayRow>[];
    var busy = from;
    for (final i in items) {
      final gap = i.at.difference(busy);
      if (gap > _worthNaming) out.add((item: null, free: freeLabel(gap)));
      out.add((item: i, free: null));
      if (i.end.isAfter(busy)) busy = i.end;
    }
    return out;
  }

  bool get nothingTimed => past.isEmpty && ongoing.isEmpty && ahead.isEmpty;

  /// The line under the greeting: what is on or next, in one sentence.
  String get summary {
    String hm(DateTime t) => DateFormat.Hm().format(t);
    if (ongoing.isNotEmpty) {
      final i = ongoing.first;
      final until = i.end.isBefore(addDays(dateOnly(now), 1)) ? ' until ${hm(i.end)}' : ' for the rest of the day';
      return '${i.title}$until.';
    }
    if (ahead.isNotEmpty) {
      final i = ahead.first;
      final minutes = (i.at.difference(now).inSeconds / 60).ceil();
      if (minutes > 60) return 'Free until ${hm(i.at)}.';
      final soon = minutes <= 0 ? '${i.title} now' : '${i.title} in $minutes ${minutes == 1 ? 'minute' : 'minutes'}';
      if (ahead.length == 1) return '$soon, then nothing more today.';
      final then = ahead[1];
      return then.at.difference(i.end) > _worthNaming ? '$soon, then free until ${hm(then.at)}.' : '$soon.';
    }
    final open = anytime.length;
    final tasks = open == 0 ? '' : ', $open ${open == 1 ? 'task' : 'tasks'} to do';
    return past.isEmpty ? 'Nothing planned today$tasks.' : 'Nothing more planned today$tasks.';
  }
}

/// "6½ hours free", rounded down to the half hour.
String freeLabel(Duration d) {
  final halves = d.inMinutes ~/ 30;
  return '${halves ~/ 2}${halves.isOdd ? '½' : ''} hours free';
}

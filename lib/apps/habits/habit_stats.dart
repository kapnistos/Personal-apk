import '../../core/db/database.dart';
import '../../core/format.dart';

bool _habitDueOn(Habit h, DateTime d) => h.days.length != 7 || h.days[d.weekday - 1] == '1';

/// The first day that counts for [h]: when it was added, or earlier when older days were ticked. Days before that
/// were never missed, so they must not pull a new habit's percentage down.
DateTime habitCountsFrom(Habit h, Iterable<String> done) {
  var from = dateOnly(h.createdAt);
  for (final key in done) {
    final d = DateTime.tryParse(key);
    if (d != null && d.isBefore(from)) from = dateOnly(d);
  }
  return from;
}

/// How many of the days [h] applied to in the last [days] days (ending on [today]) it was done, and how many there were.
({int completed, int due}) habitConsistency(Habit h, Set<String> done, DateTime today, {int days = 30}) {
  final end = dateOnly(today);
  final from = habitCountsFrom(h, done);
  var completed = 0, due = 0;
  for (var i = 0; i < days; i++) {
    final d = addDays(end, -i);
    if (d.isBefore(from)) break;
    if (!_habitDueOn(h, d)) continue;
    due++;
    if (done.contains(AppDatabase.dayKey(d))) completed++;
  }
  return (completed: completed, due: due);
}

int _bestStreakForHabit(Habit h, Set<String> done, DateTime today) {
  if (done.isEmpty) return 0;
  DateTime? first;
  for (final key in done) {
    final parsed = DateTime.tryParse(key);
    if (parsed == null) continue;
    final day = dateOnly(parsed);
    if (first == null || day.isBefore(first)) first = day;
  }
  if (first == null || first.isAfter(today)) return 0;

  var best = 0;
  var run = 0;
  final span = daysBetween(first, today);
  for (var i = 0; i <= span; i++) {
    final d = addDays(first, i);
    if (!_habitDueOn(h, d)) continue;
    if (done.contains(AppDatabase.dayKey(d))) {
      run++;
      if (run > best) best = run;
    } else if (d != today) {
      run = 0;
    }
  }
  return best;
}

/// Computes overall consistency over the last [days] calendar days (ending on [today])
/// and the longest streak achieved across [habits].
({int completed, int due, int percent, int bestStreak}) computeHabitOverview(
  List<Habit> habits,
  Set<(int, String)> doneKeys,
  DateTime today, {
  int days = 30,
}) {
  if (habits.isEmpty) {
    return (completed: 0, due: 0, percent: 0, bestStreak: 0);
  }

  final end = dateOnly(today);
  final byHabit = <int, Set<String>>{};
  for (final (habitId, day) in doneKeys) {
    (byHabit[habitId] ??= <String>{}).add(day);
  }

  var completed = 0;
  var due = 0;
  var bestStreak = 0;
  for (final h in habits) {
    final done = byHabit[h.id];
    final c = habitConsistency(h, done ?? const {}, end, days: days);
    completed += c.completed;
    due += c.due;
    if (done == null || done.isEmpty) continue;
    final streak = _bestStreakForHabit(h, done, end);
    if (streak > bestStreak) bestStreak = streak;
  }

  final percent = due == 0 ? 0 : ((completed * 100) / due).round();
  return (completed: completed, due: due, percent: percent, bestStreak: bestStreak);
}

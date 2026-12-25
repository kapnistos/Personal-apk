import '../../core/db/database.dart';
import '../../core/format.dart';

bool _habitDueOn(Habit h, DateTime d) => h.days.length != 7 || h.days[d.weekday - 1] == '1';

/// The day of [d], as midnight in UTC. Years of days are gone through below, and on this device's own clock each of them
/// has to look up summer time first.
DateTime dayInUtc(DateTime d) => DateTime.utc(d.year, d.month, d.day);

/// The day a tick is kept under ([AppDatabase.dayKey]), as midnight in UTC. Null when it is no day.
DateTime? dayOfKey(String key) {
  if (key.length == 10 && key[4] == '-' && key[7] == '-') {
    final y = _number(key, 0, 4), m = _number(key, 5, 7), d = _number(key, 8, 10);
    if (y >= 0 && m >= 0 && d >= 0) return DateTime.utc(y, m, d);
  }
  final d = DateTime.tryParse(key);
  return d == null ? null : dayInUtc(d);
}

/// The digits of [s] from [from] to [to], or -1 when there is anything else.
int _number(String s, int from, int to) {
  var n = 0;
  for (var i = from; i < to; i++) {
    final c = s.codeUnitAt(i) - 0x30;
    if (c < 0 || c > 9) return -1;
    n = n * 10 + c;
  }
  return n;
}

/// The first day that counts for [h], as midnight in UTC: when it was added, or earlier when older days were ticked. Days before that
/// were never missed, so they must not pull a new habit's percentage down.
DateTime habitCountsFrom(Habit h, Iterable<String> done) {
  var from = dayInUtc(h.createdAt);
  for (final key in done) {
    final d = dayOfKey(key);
    if (d != null && d.isBefore(from)) from = d;
  }
  return from;
}

/// How many of the days [h] applied to in the last [days] days (ending on [today]) it was done, and how many there were.
({int completed, int due}) habitConsistency(Habit h, Set<String> done, DateTime today, {int days = 30}) {
  final end = dayInUtc(today);
  final from = habitCountsFrom(h, done);
  var completed = 0, due = 0;
  for (var i = 0; i < days; i++) {
    final d = DateTime.utc(end.year, end.month, end.day - i);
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
    final day = dayOfKey(key);
    if (day == null) continue;
    if (first == null || day.isBefore(first)) first = day;
  }
  final last = dayInUtc(today);
  if (first == null || first.isAfter(last)) return 0;

  var best = 0;
  var run = 0;
  final span = daysBetween(first, last);
  for (var i = 0; i <= span; i++) {
    final d = DateTime.utc(first.year, first.month, first.day + i);
    if (!_habitDueOn(h, d)) continue;
    if (done.contains(AppDatabase.dayKey(d))) {
      run++;
      if (run > best) best = run;
    } else if (d != last) {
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

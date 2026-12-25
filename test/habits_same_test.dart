// Streaks and percentages of habits, worked out faster since December 2026, have to be exactly what they were.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/habits/habit_stats.dart';
import 'package:hub/apps/habits/habits_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';

// How it was, kept as it was.

int oldStreak(Habit h, Set<String> done, {DateTime? now}) {
  var d = dateOnly(now ?? DateTime.now());
  if (!done.contains(AppDatabase.dayKey(d))) d = addDays(d, -1);
  if (done.isEmpty) return 0;
  // Back to the first tick, however long ago: a streak has no longest length.
  final first = done.reduce((a, b) => a.compareTo(b) < 0 ? a : b);
  var n = 0;
  while (AppDatabase.dayKey(d).compareTo(first) >= 0) {
    if (habitDueOn(h, d)) {
      if (!done.contains(AppDatabase.dayKey(d))) break;
      n++;
    }
    d = addDays(d, -1);
  }
  return n;
}

int oldBestStreak(Habit h, Set<String> done, {DateTime? now}) {
  if (done.isEmpty) return 0;
  final first = DateTime.parse(done.reduce((a, b) => a.compareTo(b) < 0 ? a : b));
  final today = dateOnly(now ?? DateTime.now());
  var best = 0, run = 0;
  for (var d = first; !d.isAfter(today); d = addDays(d, 1)) {
    if (!habitDueOn(h, d)) continue;
    if (done.contains(AppDatabase.dayKey(d))) {
      run++;
      if (run > best) best = run;
    } else if (d != today) {
      run = 0;
    }
  }
  return best;
}

DateTime _countsFrom(Habit h, Iterable<String> done) {
  var from = dateOnly(h.createdAt);
  for (final key in done) {
    final d = DateTime.tryParse(key);
    if (d != null && d.isBefore(from)) from = dateOnly(d);
  }
  return from;
}

({int completed, int due}) oldConsistency(Habit h, Set<String> done, DateTime today, {int days = 30}) {
  final end = dateOnly(today);
  final from = _countsFrom(h, done);
  var completed = 0, due = 0;
  for (var i = 0; i < days; i++) {
    final d = addDays(end, -i);
    if (d.isBefore(from)) break;
    if (!habitDueOn(h, d)) continue;
    due++;
    if (done.contains(AppDatabase.dayKey(d))) completed++;
  }
  return (completed: completed, due: due);
}

int oldLongest(Habit h, Set<String> done, DateTime today) {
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
    if (!habitDueOn(h, d)) continue;
    if (done.contains(AppDatabase.dayKey(d))) {
      run++;
      if (run > best) best = run;
    } else if (d != today) {
      run = 0;
    }
  }
  return best;
}

void main() {
  test('random habits have the same streaks and percentages, also over clock changes', () {
    final r = Random(4);
    var streaks = 0;
    for (var i = 0; i < 300; i++) {
      // Around the last Sundays of March and October too.
      final today = DateTime(
        2024 + r.nextInt(3),
        const [1, 3, 4, 10, 11][r.nextInt(5)],
        1 + r.nextInt(31),
        r.nextInt(24),
      );
      final habit = Habit(
        id: 1,
        name: 'Read',
        icon: 'book',
        color: 0,
        days: const ['1111111', '1111100', '1010101', '0000011', ''][r.nextInt(5)],
        remindAt: '',
        archived: false,
        position: 0,
        createdAt: DateTime(today.year, today.month, today.day - r.nextInt(500), r.nextInt(24), 30),
      );
      final missed = 1 + r.nextInt(40);
      final done = {
        for (var d = r.nextInt(3) - 1; d < r.nextInt(700); d++)
          if (r.nextInt(missed) > 0) AppDatabase.dayKey(DateTime(today.year, today.month, today.day - d)),
        // What another version or a hand-made backup may hold.
        if (r.nextInt(10) == 0) 'someday',
        if (r.nextInt(10) == 0) '2023-02-31',
      };
      final end = dateOnly(today);
      final streak = oldStreak(habit, done, now: today);
      streaks += streak;
      expect(habitStreak(habit, done, now: today), streak);
      if (!done.contains('someday')) {
        expect(habitBestStreak(habit, done, now: today), oldBestStreak(habit, done, now: today));
      }
      expect(habitConsistency(habit, done, today), oldConsistency(habit, done, today));
      final all = computeHabitOverview([habit], {for (final d in done) (1, d)}, today);
      expect(all.bestStreak, oldLongest(habit, done, end));
      expect((completed: all.completed, due: all.due), oldConsistency(habit, done, end));
    }
    expect(streaks, greaterThan(1000));
  });
}

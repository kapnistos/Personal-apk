import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/habits/habit_stats.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';

Habit _habit(int id, {String name = 'Habit', String days = '1111111'}) => Habit(
  id: id,
  name: name,
  icon: 'check',
  color: 0xFFD9822B,
  days: days,
  remindAt: '',
  archived: false,
  position: 0,
  createdAt: DateTime(2026, 1, 1),
);

void main() {
  group('computeHabitOverview', () {
    test('returns zeros when habits list is empty', () {
      final today = DateTime(2026, 5, 15);
      final res = computeHabitOverview(const [], const {}, today);
      expect(res, (completed: 0, due: 0, percent: 0, bestStreak: 0));
    });

    test('returns 0% and 0 streak when no check-ins exist', () {
      final today = DateTime(2026, 5, 15);
      final res = computeHabitOverview([_habit(1)], const {}, today);
      expect(res, (completed: 0, due: 30, percent: 0, bestStreak: 0));
    });

    test('computes full 30-day consistency and 30-day streak', () {
      final today = DateTime(2026, 5, 15, 14, 30);
      final base = dateOnly(today);
      final done = <(int, String)>{for (var i = 0; i < 30; i++) (1, AppDatabase.dayKey(addDays(base, -i)))};
      final res = computeHabitOverview([_habit(1)], done, today);
      expect(res, (completed: 30, due: 30, percent: 100, bestStreak: 30));
    });

    test('computes partial 30-day consistency across multiple habits', () {
      final today = DateTime(2026, 5, 15);
      final done = <(int, String)>{
        // 15 days done for habit 1 within the 30-day window
        for (var i = 0; i < 15; i++) (1, AppDatabase.dayKey(addDays(today, -i))),
        // 15 days done for habit 2 (every other day within 30-day window)
        for (var i = 0; i < 30; i += 2) (2, AppDatabase.dayKey(addDays(today, -i))),
        // Older check-in outside the 30-day window should not count toward completed
        (1, AppDatabase.dayKey(addDays(today, -45))),
      };
      final res = computeHabitOverview([_habit(1), _habit(2)], done, today);
      expect(res.completed, 30);
      expect(res.due, 60);
      expect(res.percent, 50);
      expect(res.bestStreak, 15);
    });

    test('handles weekday-scheduled habits without breaking streaks over weekends', () {
      // 2026-05-15 is a Friday.
      final friday = DateTime(2026, 5, 15);
      final weekdayHabit = _habit(1, name: 'Study', days: '1111100');

      // Completed previous Friday (May 8) + Mon..Fri (May 11..15) = 6 due days in a row.
      final done = <(int, String)>{
        (1, AppDatabase.dayKey(DateTime(2026, 5, 8))),
        for (var i = 0; i < 5; i++) (1, AppDatabase.dayKey(addDays(friday, -i))),
      };

      final res = computeHabitOverview([weekdayHabit], done, friday, days: 7);
      // In the last 7 days (Sat May 9 .. Fri May 15), 5 weekdays are due and all 5 are done.
      expect(res.due, 5);
      expect(res.completed, 5);
      expect(res.percent, 100);
      expect(res.bestStreak, 6);
    });

    test('picks the highest multi-day streak across habits including historical streaks', () {
      final today = DateTime(2026, 5, 15);
      final done = <(int, String)>{
        // Habit 1: historical 8-day streak, then gap, then 2-day active streak.
        for (var i = 20; i < 28; i++) (1, AppDatabase.dayKey(addDays(today, -i))),
        (1, AppDatabase.dayKey(addDays(today, -1))),
        (1, AppDatabase.dayKey(today)),
        // Habit 2: 5-day active streak.
        for (var i = 0; i < 5; i++) (2, AppDatabase.dayKey(addDays(today, -i))),
      };

      final res = computeHabitOverview([_habit(1), _habit(2)], done, today);
      expect(res.bestStreak, 8);
      expect(res.completed, 15);
      expect(res.due, 60);
      expect(res.percent, 25);
    });
  });
}

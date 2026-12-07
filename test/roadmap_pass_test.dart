// Tests for the roadmap pass of December 2026: repeats that keep their day, and a smarter quick add.
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/todo/todo_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';

void main() {
  group('monthly repeats keep their day', () {
    test('nextRepeat goes back to the 31st after February', () {
      final feb = nextRepeat(DateTime(2027, 1, 31), 'monthly', anchorDay: 31);
      expect(feb, DateTime(2027, 2, 28));
      expect(nextRepeat(feb, 'monthly', anchorDay: 31), DateTime(2027, 3, 31));
      // Without an anchor it behaves as before.
      expect(nextRepeat(feb, 'monthly'), DateTime(2027, 3, 28));
      // Yearly on 29 February comes back on the 29th in a leap year.
      final y = nextRepeat(DateTime(2028, 2, 29), 'yearly', anchorDay: 29);
      expect(y, DateTime(2029, 2, 28));
      expect(
        nextRepeat(
          nextRepeat(nextRepeat(y, 'yearly', anchorDay: 29), 'yearly', anchorDay: 29),
          'yearly',
          anchorDay: 29,
        ),
        DateTime(2032, 2, 29),
      );
    });

    test('every two weeks', () {
      expect(nextRepeat(DateTime(2027, 3, 25), 'biweekly'), DateTime(2027, 4, 8));
      expect(todoRepeatLabels['biweekly'], 'Every two weeks');
    });

    test('ticking a task on the 31st twice lands on the 28th, then the 31st again', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final id = await db.addTodo('Pay rent', due: DateTime(2027, 1, 31), repeat: 'monthly');
      await db.setTodoDone(id, true);
      var open = await (db.select(db.todos)..where((t) => t.done.equals(false))).get();
      expect(open.single.due, DateTime(2027, 2, 28));
      expect(open.single.repeatDay, 31);
      await db.setTodoDone(open.single.id, true);
      open = await (db.select(db.todos)..where((t) => t.done.equals(false))).get();
      expect(open.single.due, DateTime(2027, 3, 31));
      await db.close();
    });
  });

  test('a removed city comes back in its place with Undo', () async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.addCity('Athens', 'Greece', 37.98, 23.73);
    await db.addCity('Utrecht', 'Netherlands', 52.09, 5.12);
    final before = (await db.watchCities().first).map((c) => c.name).toList();
    final athens = (await db.watchCities().first).firstWhere((c) => c.name == 'Athens');
    await db.deleteCity(athens.id);
    expect((await db.watchCities().first).map((c) => c.name), isNot(contains('Athens')));
    await db.restoreCity(athens);
    expect((await db.watchCities().first).map((c) => c.name), before);
    await db.close();
  });

  group('quick add understands more', () {
    // A Wednesday.
    final now = DateTime(2026, 12, 9, 10);

    test('next friday is the Friday of next week', () {
      final q = parseQuickTask('Dentist next friday', now: now);
      expect(q.title, 'Dentist');
      expect(q.due, DateTime(2026, 12, 18));
    });

    test('next week and next month', () {
      expect(parseQuickTask('Plan trip next week', now: now).due, DateTime(2026, 12, 14));
      expect(parseQuickTask('Pay taxes next month', now: now).due, DateTime(2027, 1, 1));
    });

    test('in 3 days, in 2 weeks', () {
      final a = parseQuickTask('Call mum in 3 days', now: now);
      expect(a.title, 'Call mum');
      expect(a.due, DateTime(2026, 12, 12));
      expect(parseQuickTask('Return book in 2 weeks', now: now).due, DateTime(2026, 12, 23));
    });

    test('the 15th, and a day that has passed this month', () {
      final a = parseQuickTask('Rent on the 15th', now: now);
      expect(a.title, 'Rent');
      expect(a.due, DateTime(2026, 12, 15));
      expect(parseQuickTask('Haircut the 3rd', now: now).due, DateTime(2027, 1, 3));
    });

    test('every other week', () {
      final q = parseQuickTask('Clean the fridge every other week', now: now);
      expect(q.title, 'Clean the fridge');
      expect(q.repeat, 'biweekly');
      expect(q.due, DateTime(2026, 12, 9));
    });

    test('plain titles stay as they are', () {
      expect(parseQuickTask('Read chapter in the book', now: now).title, 'Read chapter in the book');
      expect(parseQuickTask('next', now: now).title, 'next');
    });
  });
}

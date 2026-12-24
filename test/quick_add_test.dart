// What quick add reads from a line of text, and what adding does to the box itself.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/todo/todo_page.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';

import 'tasks_test.dart' show pumpWithDb, settle;

void main() {
  // A Wednesday.
  final now = DateTime(2026, 12, 9, 10, 15, 40);
  QuickTask q(String s, [DateTime? at]) => parseQuickTask(s, now: at ?? now);

  test('the little word before a day goes with it', () {
    expect((q('Dentist on friday 10:00').title, q('Dentist on friday 10:00').due), ('Dentist', DateTime(2026, 12, 11)));
    expect(q('Report by friday').title, 'Report');
    expect(q('Report by 15 jan').title, 'Report');
    expect(q('Barber this friday').title, 'Barber');
    expect(q('Rent on the 15th').title, 'Rent');
    // Here it belongs to the verb.
    expect(q('Stop by tomorrow').title, 'Stop by');
    expect(q('Carry on tomorrow').title, 'Carry on');
    // Never the whole title.
    expect(q('On friday').title, 'On');
  });

  test('in 30 minutes, in 2 hours, in an hour', () {
    expect(
      (q('Laundry in 30 minutes').title, q('Laundry in 30 minutes').remindAt),
      ('Laundry', DateTime(2026, 12, 9, 10, 45)),
    );
    expect(q('Call mum in 2 hours').remindAt, DateTime(2026, 12, 9, 12, 15));
    expect(q('Call mum in an hour').remindAt, DateTime(2026, 12, 9, 11, 15));
    expect(q('Oven off in half an hour !').remindAt, DateTime(2026, 12, 9, 10, 45));
    final late = q('Oven off in 1 hour', DateTime(2026, 12, 9, 23, 30));
    expect((late.due, late.remindAt), (DateTime(2026, 12, 10), DateTime(2026, 12, 10, 0, 30)));
    expect(q('Return book in a week').due, DateTime(2026, 12, 16));
    expect(q('Read chapter in the book').title, 'Read chapter in the book');
  });

  test('9 am, noon and tonight', () {
    final am = q('Call the bank at 9 am tomorrow');
    expect((am.title, am.remindAt), ('Call the bank', DateTime(2026, 12, 10, 9)));
    expect(q('Lunch friday 1:30 pm').remindAt, DateTime(2026, 12, 11, 13, 30));
    expect(q('What I am').title, 'What I am');
    expect(q('Lunch tomorrow at noon').remindAt, DateTime(2026, 12, 10, 12));
    expect(
      (q('Film tonight').title, q('Film tonight').due, q('Film tonight').remindAt),
      ('Film', DateTime(2026, 12, 9), null),
    );
    expect(q('Film tonight at 8').remindAt, DateTime(2026, 12, 9, 20));
    expect(q('Film at 8 tonight').remindAt, DateTime(2026, 12, 9, 20));
  });

  test('more ways to repeat', () {
    final bins = q('Bins every other thursday 7:00');
    expect((bins.title, bins.repeat, bins.due), ('Bins', 'biweekly', DateTime(2026, 12, 10)));
    expect(q('Clean every two weeks').repeat, 'biweekly');
    final rent = q('Rent every 1st');
    expect((rent.title, rent.repeat, rent.due), ('Rent', 'monthly', DateTime(2027)));
    final day = q('Birthday every 5 march');
    expect((day.title, day.repeat, day.due), ('Birthday', 'yearly', DateTime(2027, 3, 5)));
  });

  test('every weekday, typed on Saturday, starts on Monday', () {
    expect(q('Standup every weekday', DateTime(2026, 12, 12, 10)).due, DateTime(2026, 12, 14));
    expect(q('Standup every weekday').due, DateTime(2026, 12, 9));
  });

  test('the sun is not a Sunday', () {
    expect((q('Sit in the sun').title, q('Sit in the sun').due), ('Sit in the sun', null));
    expect(q('Run sun').due, DateTime(2026, 12, 13));
  });

  test('ordinary titles stay whole and get no day', () {
    for (final s in [
      'Read 1984', 'Call mom about the sun', 'Buy 2 by 4 wood', 'May the force', 'second draft', 'Finish the second', //
      'Get some sun', 'Walk in sun', 'Take the SAT', 'Study for SAT', 'Get wed', 'Notes from monday',
      'Email about tuesday', 'Shop Black Friday', 'Review last friday', 'Sort photos of last sunday',
      'Rent car until friday', 'Return book after monday', "Gift for Anna's 30th", 'Plan my 30th', 'Come in 1st',
      'See Paris in a day', 'Run 5 km in 30 minutes', 'Run 5k in 30 minutes', 'Photos of 3 may 2019',
      'Cards for every day', "Thank god it's friday", 'Watch High Noon', 'Email the pm', 'Holiday in march',
      'Watch 28 days later', 'Work from 9 to 5', 'Read it every now and then', 'Update to 10.15', 'Gym mon and tue',
    ]) {
      final t = q(s);
      expect((t.title, t.due, t.remindAt, t.repeat, t.important), (s, null, null, 'none', false), reason: s);
    }
  });

  test('words the title needs stay in it, also when the day counts', () {
    for (final (s, title, due) in [
      ('Slides for friday', 'Slides for friday', DateTime(2026, 12, 11)),
      ('Slides for friday !', 'Slides for friday', DateTime(2026, 12, 11)),
      ('Finish report before friday', 'Finish report before friday', DateTime(2026, 12, 11)),
      ('Exam is friday', 'Exam is friday', DateTime(2026, 12, 11)),
      ('Finish this tomorrow', 'Finish this', DateTime(2026, 12, 10)),
      ('Do this today', 'Do this', DateTime(2026, 12, 9)),
      ('Christmas lights on tomorrow', 'Christmas lights on', DateTime(2026, 12, 10)),
    ]) {
      expect((q(s).title, q(s).due), (title, due), reason: s);
    }
    final noon = q('Call before noon tomorrow');
    expect((noon.title, noon.remindAt), ('Call before noon', DateTime(2026, 12, 10, 12)));
    final lunch = q('Lunch from 12:00');
    expect((lunch.title, lunch.remindAt), ('Lunch', DateTime(2026, 12, 9, 12)));
  });

  test('any mix of words keeps its beginning, and a title without a day is untouched', () {
    const words = [
      'call', 'mom', 'the', 'sun', 'sat', 'may', 'mar', '5', '2nd', '30th', 'in', 'on', 'by', 'at', 'for', 'every', //
      'other', 'a', 'week', 'day', 'minutes', 'hour', 'noon', 'tonight', 'today', 'friday', 'next', 'this', 'of', //
      '2027', '9', 'pm', '18:00', '3.50', '!', 'half', 'an', 'from', 'until', 'before', 'and',
    ];
    final random = math.Random(7);
    for (var i = 0; i < 20000; i++) {
      final s = [for (var n = 1 + random.nextInt(7); n > 0; n--) words[random.nextInt(words.length)]].join(' ');
      final t = q(s);
      expect(t.title, isNotEmpty, reason: s);
      // "9 pm" is read as "9pm".
      expect(s.replaceAll(' ', ''), startsWith(t.title.replaceAll(' ', '')), reason: s);
      if (t.due == null && t.repeat == 'none' && !t.important) expect(t.title, s, reason: s);
    }
  });

  testWidgets('two quick taps on Add make one task, and Today keeps what is added there', (tester) async {
    await pumpWithDb(
      tester,
      (db, s) => Hub(
        db: db,
        settings: s,
        child: const MaterialApp(home: TodoPage()),
      ),
      (db) async {
        await settle(tester);
        await tester.tap(find.text('Today'));
        await settle(tester);
        await tester.enterText(find.byType(TextField), 'Buy milk');
        await tester.tap(find.byTooltip('Add'));
        await tester.tap(find.byTooltip('Add'));
        await settle(tester);
        final all = (await tester.runAsync(() => db.select(db.todos).get()))!.where((t) => t.title == 'Buy milk');
        expect(all, hasLength(1));
        expect(all.single.due, dateOnly(DateTime.now()));
        expect(find.text('Buy milk'), findsOneWidget);
      },
    );
  });
}

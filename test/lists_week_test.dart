// A week with To-do, Notes and Shopping: long lists, several tasks at once, finished ones found again, a note that
// should have been a task, the same thing to buy from two devices, and a word in a long note.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/notes/note_find.dart';
import 'package:hub/apps/notes/notes_page.dart';
import 'package:hub/apps/shopping/shopping_model.dart';
import 'package:hub/apps/shopping/shopping_page.dart';
import 'package:hub/apps/todo/task_note.dart';
import 'package:hub/apps/todo/todo_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';

import '../screenshots/screenshots_test.dart' show loadFonts;
import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(390, 844), false, 1.0);

final _list = find.byType(CustomScrollView);

final _today = dateOnly(DateTime.now());

Finder _row(String title) => find.widgetWithText(TodoTile, title);

Future<Map<String, Todo>> _todos(WidgetTester t, AppDatabase db) async =>
    (await t.runAsync(() async => {for (final x in await db.select(db.todos).get()) x.title: x}))!;

Future<AppDatabase> _todoPage(WidgetTester t, Future<void> Function(AppDatabase db) fill, {Widget? page}) =>
    pumpPage(t, _phone, () => page ?? const TodoPage(), demo: false, before: (s) => fill(s.database));

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.tap(f);
  await settle(t);
}

Future<void> _startSelecting(WidgetTester t, String title) async {
  await t.longPress(_row(title));
  await settle(t);
  await t.ensureVisible(find.text('Select several'));
  await _tap(t, find.text('Select several'));
}

void main() {
  setUpAll(loadFonts);

  group('a long list', () {
    Future<void> many(AppDatabase db) => db.batch(
      (b) => b.insertAll(db.todos, [
        for (var i = 0; i < 200; i++)
          TodosCompanion.insert(title: 'Task ${'$i'.padLeft(3, '0')}', due: Value(addDays(_today, i ~/ 20))),
      ]),
    );

    testWidgets('builds what is on screen, and every task is there on the way down', (t) async {
      final db = await _todoPage(t, many);
      expect(find.byType(TodoTile, skipOffstage: false).evaluate().length, lessThan(30));
      final seen = <String>{};
      for (var i = 0; i < 60; i++) {
        for (final e in find.byType(TodoTile, skipOffstage: false).evaluate()) {
          seen.add((e.widget as TodoTile).todo.title);
        }
        await t.drag(_list, const Offset(0, -400));
        await t.pump(const Duration(milliseconds: 400));
      }
      expect(seen, hasLength(200));
      await done(t, db);
    });

    testWidgets('a new row opens up, a finished one closes, and a new order slides', (t) async {
      final db = await _todoPage(t, (db) async {
        for (final title in ['Bread', 'Apples', 'Cheese']) {
          await db.addTodo(title);
        }
      });
      double top(String title) => t.getTopLeft(_row(title)).dy;
      Future<void> write(Future<void> Function() job) async {
        await t.runAsync(() async {
          await job();
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
        await t.pump();
        await t.pump();
      }

      final names = ['Bread', 'Apples', 'Cheese']..sort((a, b) => top(a).compareTo(top(b)));
      final height = top(names[1]) - top(names[0]);
      // The first one leaves: the others come up bit by bit, and end one row higher.
      final was = top(names[1]);
      final all = await _todos(t, db);
      await write(() => db.setTodoDone(all[names[0]]!.id, true));
      await t.pump(const Duration(milliseconds: 40));
      expect(top(names[1]), inExclusiveRange(was - height, was));
      await settle(t);
      expect(top(names[1]), moreOrLessEquals(was - height, epsilon: 1.5));
      expect(_row(names[0]), findsNothing);

      // The last one becomes important and goes to the top: it slides there.
      final from = top(names[2]), to = top(names[1]);
      await write(() => db.updateTodo(all[names[2]]!.copyWith(important: true)));
      await t.pump(const Duration(milliseconds: 40));
      expect(top(names[2]), inExclusiveRange(to, from));
      await settle(t);
      expect(top(names[2]), moreOrLessEquals(to, epsilon: 1.5));
      expect(top(names[1]), greaterThan(to));

      // A new one opens.
      final before = top(names[1]);
      await write(() => db.addTodo('New', important: true, due: _today));
      await settle(t);
      expect(_row('New'), findsOneWidget);
      expect(top(names[1]), greaterThan(before));
      await done(t, db);
    });

    testWidgets('finishing, deleting and Undo work far down the list', (t) async {
      final db = await _todoPage(t, many);
      await t.scrollUntilVisible(
        _row('Task 150'),
        600,
        scrollable: find.descendant(of: _list, matching: find.byType(Scrollable)),
      );
      await settle(t);
      await t.ensureVisible(_row('Task 150'));
      await settle(t);
      await t.drag(_row('Task 150'), const Offset(-500, 0));
      await settle(t, 8);
      expect(_row('Task 150'), findsNothing);
      await _tap(t, find.text('Undo'));
      expect(_row('Task 150'), findsOneWidget);
      await _tap(t, find.descendant(of: _row('Task 150'), matching: find.byType(Checkbox)));
      expect(_row('Task 150').hitTestable(), findsNothing);
      expect((await _todos(t, db))['Task 150']!.done, isTrue);
      await done(t, db);
    });
  });

  group('several tasks', () {
    Future<void> late(AppDatabase db) async {
      await db.addTodo('Report', due: addDays(_today, -3));
      final nine = addDays(_today, -2);
      await db.addTodo('Call', due: nine, remindAt: DateTime(nine.year, nine.month, nine.day, 9, 30));
      await db.addTodo('Laundry', due: addDays(_today, 1));
    }

    testWidgets('everything overdue moves to another day, and one Undo puts it all back', (t) async {
      final db = await _todoPage(t, late);
      final before = await _todos(t, db);
      expect(find.text('All'), findsNothing);
      await _startSelecting(t, 'Report');
      expect(find.text('1 selected'), findsOneWidget);
      expect(find.text('Add a task').hitTestable(), findsNothing);
      await _tap(t, find.text('All').first);
      expect(find.text('2 selected'), findsOneWidget);
      await _tap(t, find.widgetWithText(ActionChip, 'Tomorrow'));

      final tomorrow = addDays(_today, 1);
      var now = await _todos(t, db);
      expect(now['Report']!.due, tomorrow);
      expect(now['Call']!.due, tomorrow);
      expect(now['Call']!.remindAt, DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 9, 30));
      expect(now['Laundry'], before['Laundry']);
      expect(find.text('2 tasks moved to tomorrow'), findsOneWidget);
      expect(find.textContaining('selected'), findsNothing);

      await _tap(t, find.text('Undo'));
      now = await _todos(t, db);
      expect(now, before);
      await done(t, db);
    });

    testWidgets('Undo of a move leaves a title that sync changed meanwhile', (t) async {
      final db = await _todoPage(t, late);
      await t.longPress(_row('Report'));
      await settle(t);
      await _tap(t, find.widgetWithText(ActionChip, 'Today'));
      expect(find.text('Moved to today'), findsOneWidget);
      await t.runAsync(
        () => (db.update(
          db.todos,
        )..where((x) => x.title.equals('Report'))).write(const TodosCompanion(title: Value('Lab report'))),
      );
      await _tap(t, find.text('Undo'));
      expect((await _todos(t, db))['Lab report']!.due, addDays(_today, -3));
      await done(t, db);
    });

    testWidgets('done and delete, with a repeating task among them', (t) async {
      final db = await _todoPage(t, (db) async {
        await late(db);
        await db.addTodo('Gym', due: _today, repeat: 'weekly');
      });
      await _startSelecting(t, 'Gym');
      await _tap(t, _row('Report'));
      await _tap(t, find.byTooltip('Done'));
      Future<List<Todo>> gym() async =>
          (await t.runAsync(() => (db.select(db.todos)..where((x) => x.title.equals('Gym'))).get()))!;
      expect((await gym()).map((x) => (x.done, x.due)), [(true, _today), (false, addDays(_today, 7))]);
      await _tap(t, find.text('Undo'));
      expect((await gym()).map((x) => x.done), [false]);

      await _startSelecting(t, 'Gym');
      await _tap(t, _row('Call'));
      await _tap(t, find.byTooltip('Delete'));
      expect((await _todos(t, db)).keys, {'Report', 'Laundry'});
      await _tap(t, find.text('Undo'));
      expect((await _todos(t, db)).keys, {'Report', 'Laundry', 'Gym', 'Call'});
      await done(t, db);
    });

    testWidgets('back ends the selecting and keeps half a typed task', (t) async {
      final db = await _todoPage(t, late);
      await t.enterText(find.byType(TextField), 'Buy sta');
      await _startSelecting(t, 'Report');
      await t.binding.handlePopRoute();
      await settle(t);
      expect(find.textContaining('selected'), findsNothing);
      expect(find.text('Buy sta').hitTestable(), findsOneWidget);
      expect(_row('Report'), findsOneWidget);
      await done(t, db);
    });

    testWidgets('fits a small phone with the largest text', (t) async {
      final db = await pumpPage(
        t,
        const (Size(320, 568), true, 2.0),
        () => const TodoPage(),
        demo: false,
        before: (s) => late(s.database),
      );
      await _startSelecting(t, 'Report');
      expect(find.text('1 selected'), findsOneWidget);
      expect(t.takeException(), isNull);
      await done(t, db);
    });
  });

  group('finished tasks', () {
    test('stand under the day or month they were finished in', () {
      final now = DateTime(2026, 12, 25, 12);
      Todo at(int id, DateTime d) => Todo(
        id: id,
        title: '$id',
        details: '',
        done: true,
        important: false,
        createdAt: d,
        completedAt: d,
        repeat: 'none',
      );
      final groups = groupFinished([
        at(1, DateTime(2026, 12, 25, 8)),
        at(2, DateTime(2026, 12, 24, 23, 59)),
        at(3, DateTime(2026, 12, 19)),
        at(4, DateTime(2026, 12, 18)),
        at(5, DateTime(2026, 11, 2)),
        at(6, DateTime(2025, 11, 2)),
      ], now: now);
      expect(
        [for (final (label, items) in groups) (label, items.single.id)],
        [('Today', 1), ('Yesterday', 2), ('Last 7 days', 3), ('December', 4), ('November', 5), ('November 2025', 6)],
      );
    });

    testWidgets('are found by a word, once there are many', (t) async {
      final db = await _todoPage(t, (db) async {
        for (var i = 0; i < 40; i++) {
          await db
              .into(db.todos)
              .insert(
                TodosCompanion.insert(
                  title: i == 33 ? 'Café invoice' : 'Old $i',
                  details: Value(i == 33 ? '- [x] send to Alex' : ''),
                  done: const Value(true),
                  completedAt: Value(addDays(_today, -i)),
                ),
              );
        }
      });
      expect(find.byType(TextField), findsOneWidget);
      await _tap(t, find.text('Done'));
      final box = find.widgetWithText(TextField, 'Search finished tasks');
      expect(box, findsOneWidget);
      await t.enterText(box, 'alex cafe');
      await settle(t);
      expect(find.byType(TodoTile), findsOneWidget);
      expect(_row('Café invoice'), findsOneWidget);
      await t.enterText(box, 'nowhere');
      await settle(t);
      expect(find.text('Nothing found'), findsOneWidget);
      await _tap(t, find.byTooltip('Clear'));
      expect(_row('Old 0'), findsOneWidget);
      await done(t, db);
    });

    testWidgets('no search box for a handful', (t) async {
      final db = await _todoPage(t, (db) async {
        await db.setTodoDone(await db.addTodo('One'), true);
      });
      await _tap(t, find.text('Done'));
      expect(_row('One'), findsOneWidget);
      expect(find.text('Search finished tasks'), findsNothing);
      await done(t, db);
    });
  });

  group('a note and a task', () {
    test('what a note says as a task', () {
      expect(noteAsTask(' Move out ', '- [ ] boxes\n- [x] keys\n'), ('Move out', '- [ ] boxes\n- [x] keys'));
      expect(noteAsTask('', '\n# Call the landlord\nabout the sink'), ('Call the landlord', 'about the sink'));
      expect(noteAsTask('', '- [ ] boxes\n- [x] keys'), ('Checklist', '- [ ] boxes\n- [x] keys'));
      expect(noteAsTask('', '- [ ] boxes'), ('boxes', ''));
      expect(noteAsTask('', ''), ('Untitled', ''));
    });

    testWidgets('a note becomes a task with its steps, and Undo brings the same note back', (t) async {
      final db = await pumpPage(
        t,
        _phone,
        () => const NotesPage(),
        demo: false,
        before: (s) async {
          final id = await s.database.saveNote(title: 'Move out', body: '- [ ] boxes\n- [x] keys');
          await s.database.setNotePinned(id, true);
          await s.database.setNoteColor(id, 2);
        },
      );
      Future<List<Note>> notes() async => (await t.runAsync(() => db.select(db.notes).get()))!;
      final before = await notes();
      await t.longPress(find.text('Move out'));
      await settle(t);
      await _tap(t, find.text('Make it a task'));
      expect(await notes(), isEmpty);
      expect((await _todos(t, db))['Move out']!.details, '- [ ] boxes\n- [x] keys');
      await _tap(t, find.text('Undo'));
      expect(await notes(), before);
      expect(await _todos(t, db), isEmpty);
      await done(t, db);
    });

    testWidgets('a task becomes a note, and Undo brings its day back', (t) async {
      final db = await _todoPage(t, (db) => db.addTodo('Ideas', details: 'for the talk\n- [ ] demo', due: _today));
      final before = await _todos(t, db);
      await t.longPress(_row('Ideas'));
      await settle(t);
      await t.ensureVisible(find.text('Make it a note'));
      await _tap(t, find.text('Make it a note'));
      final note = (await t.runAsync(() => db.select(db.notes).getSingle()))!;
      expect((note.title, note.body), ('Ideas', 'for the talk\n- [ ] demo'));
      expect(await _todos(t, db), isEmpty);
      await _tap(t, find.text('Undo'));
      expect(await _todos(t, db), before);
      expect(await t.runAsync(() => db.select(db.notes).get()), isEmpty);
      await done(t, db);
    });
  });

  group('the same thing to buy', () {
    Future<List<ShoppingItem>> items(WidgetTester t, AppDatabase db) async =>
        (await t.runAsync(() => db.select(db.shoppingItems).get()))!;

    // As sync leaves it: two rows, one from each device.
    Future<AppDatabase> two(WidgetTester t) => pumpPage(
      t,
      _phone,
      () => const ShoppingPage(),
      demo: false,
      before: (s) async {
        await s.database.addShoppingItem('Milk', quantity: '2', category: 'Dairy & eggs', store: 'Lidl');
        await s.database.addShoppingItem('milk ', category: 'Dairy & eggs', store: 'Aldi');
        await s.database.addShoppingItem('Bread', category: 'Bakery', store: 'Lidl');
      },
    );

    testWidgets('from two devices is one line, ticked and removed as one', (t) async {
      final db = await two(t);
      expect(find.text('Milk'), findsOneWidget);
      expect(find.text('milk '), findsNothing);
      await _tap(t, find.text('Milk'));
      expect((await items(t, db)).map((i) => i.done), [true, true, false]);
      await t.runAsync(() => db.customStatement('UPDATE shopping_items SET done = 0'));
      db.markTablesUpdated({db.shoppingItems});
      await settle(t);

      await t.drag(find.text('Milk'), const Offset(-500, 0));
      await settle(t, 8);
      expect((await items(t, db)).map((i) => i.name), ['Bread']);
      await _tap(t, find.text('Undo'));
      expect(await items(t, db), hasLength(3));
      expect(find.text('Milk'), findsOneWidget);
      await done(t, db);
    });

    testWidgets('typed again is not put on the list twice, and an amount is added', (t) async {
      final db = await two(t);
      final box = find.byType(TextField).first;
      await t.enterText(box, 'bread, eggs');
      await _tap(t, find.byTooltip('Add to the list'));
      expect((await items(t, db)).map((i) => i.name), ['Milk', 'milk ', 'Bread', 'eggs']);
      expect(find.text('bread is already on the list'), findsOneWidget);
      await t.enterText(box, '3 bread');
      await _tap(t, find.byTooltip('Add to the list'));
      expect(await items(t, db), hasLength(5));
      expect(find.text('Bread'), findsOneWidget);
      expect(find.text('bread'), findsNothing);
      expect(find.textContaining('3'), findsWidgets);
      await done(t, db);
    });

    test('amounts add up in words, and what is in the basket stays apart', () {
      ShoppingItem item(int id, String name, String qty, {bool done = false}) => ShoppingItem(
        id: id,
        name: name,
        quantity: qty,
        store: '',
        category: '',
        done: done,
        createdAt: DateTime(2026, 12, id),
      );
      final lines = shoppingLines([
        item(2, 'crème  fraîche', '1'),
        item(1, 'Creme fraiche', '200g'),
        item(3, 'Creme fraiche', '9', done: true),
        item(4, 'Creme fraiche', '8', done: true),
      ]);
      expect(lines.map((l) => '${l.ids} ${l.item.quantity}'), ['[1, 2] 200g + 1', '[3] 9', '[4] 8']);
    });
  });

  group('a word in a long note', () {
    test('is found without capitals and accents, at its own place', () {
      String cut(String text, TextRange r) => text.substring(r.start, r.end);
      const text = 'Straße 😀 CAFÉ, cafe\u0301 and café';
      expect(findInText(text, 'cafe').map((r) => cut(text, r)), ['CAFÉ', 'cafe', 'café']);
      expect(cut(text, findInText(text, 'strasse').single), 'Straße');
      expect(findInText(text, ' '), isEmpty);
      expect(findInText('aaaa', 'aa'), hasLength(2));
    });

    testWidgets('comes into view, one after the other, and nothing is written', (t) async {
      final body = [for (var i = 0; i < 300; i++) i == 120 || i == 280 ? 'The Exam is in room $i' : 'Line $i']
          .join('\n');
      final note = Note(
        id: 1,
        title: 'Course',
        body: body,
        pinned: false,
        color: 0,
        archived: false,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      );
      final db = await pumpPage(
        t,
        _phone,
        () => NoteEditor(note: note),
        demo: false,
        before: (s) => s.database.into(s.database.notes).insert(note),
      );
      await _tap(t, find.byType(PopupMenuButton<String>));
      await _tap(t, find.text('Find in this note'));
      final page = t.state<ScrollableState>(
        find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first,
      );
      await t.enterText(find.widgetWithText(TextField, 'Find in this note'), 'exam');
      await settle(t);
      expect(find.text('1 of 2'), findsOneWidget);
      final first = page.position.pixels;
      expect(first, greaterThan(500));
      await _tap(t, find.byTooltip('Next'));
      expect(find.text('2 of 2'), findsOneWidget);
      expect(page.position.pixels, greaterThan(first + 1000));
      await _tap(t, find.byTooltip('Next'));
      expect(page.position.pixels, lessThan(first + 1000));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t);
      expect(find.text('1 of 2'), findsNothing);
      expect(await t.runAsync(() => db.select(db.notes).getSingle()), note);
      await done(t, db);
    });

    testWidgets('is not offered in a short one', (t) async {
      final db = await pumpPage(t, _phone, () => const NoteEditor(startWith: 'Short'), demo: false);
      await _tap(t, find.byType(PopupMenuButton<String>));
      expect(find.text('Find in this note'), findsNothing);
      await done(t, db);
    });
  });
}

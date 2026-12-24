// The task editor: steps, what it writes, and long lists of finished tasks.
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/todo/snooze_sheet.dart';
import 'package:hub/apps/todo/todo_page.dart';
import 'package:hub/apps/todo/todo_steps.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';

import 'tasks_test.dart' show pumpWithDb, settle;

Widget page(AppDatabase db, AppSettings s) => Hub(
  db: db,
  settings: s,
  child: const MaterialApp(home: TodoPage()),
);

void main() {
  test('details split into text and steps, and back', () {
    const details = 'Bring the bag\n- [ ] passport\n- [x] tickets';
    final (text, steps) = splitSteps(details);
    expect(text, 'Bring the bag');
    expect(steps, const [TaskStep('passport'), TaskStep('tickets', done: true)]);
    expect(joinSteps(text, steps), details);
    expect(splitSteps('see [1] and\nmore').$1, 'see [1] and\nmore');
    expect(splitSteps('see [1] and\nmore').$2, isEmpty);
    expect(joinSteps('', const [TaskStep('one\ntwo')]), '- [ ] one two');
  });

  test('the next round of a repeating task starts with its steps open; undo takes it away', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final id = await db.addTodo(
      'Clean',
      repeat: 'weekly',
      due: DateTime(2026, 12, 9),
      details: 'Both floors\n- [x] kitchen\n- [ ] bath',
    );
    Future<List<Todo>> all() async => [
      for (final t in await db.select(db.todos).get())
        if (t.title == 'Clean') t,
    ];
    await setTodoDoneFresh(db, id, true);
    expect((await all()).singleWhere((t) => !t.done).details, 'Both floors\n- [ ] kitchen\n- [ ] bath');
    expect((await all()).singleWhere((t) => t.done).details, contains('- [x] kitchen'));
    await setTodoDoneFresh(db, id, false);
    expect((await all()).single.id, id);
  });

  testWidgets('steps are added, ticked and shown on the row', (tester) async {
    await pumpWithDb(tester, page, (db) async {
      final id = (await tester.runAsync(() => db.addTodo('Pack', important: true, details: 'For Alex')))!;
      await settle(tester);
      await tester.tap(find.text('Pack'));
      await settle(tester);
      final add = find.widgetWithText(TextField, 'Add a step');
      await tester.enterText(add, 'Passport');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pump();
      await tester.tap(find.text('Passport'));
      await tester.pump();
      // Left in the box: it still counts.
      await tester.enterText(add, 'Tickets');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await settle(tester);
      final t = (await tester.runAsync(() => db.todoById(id)))!;
      expect(t.details, 'For Alex\n- [x] Passport\n- [ ] Tickets');
      await settle(tester);
      expect(find.textContaining('1 of 2 steps done', findRichText: true), findsWidgets);
    });
  });

  testWidgets('a task ticked off elsewhere while its editor is open stays done', (tester) async {
    await pumpWithDb(tester, page, (db) async {
      final id = (await tester.runAsync(() => db.addTodo('Pills', important: true)))!;
      await settle(tester);
      await tester.tap(find.text('Pills'));
      await settle(tester);
      await tester.enterText(find.widgetWithText(TextField, 'Pills'), 'Pills with water');
      await tester.runAsync(() => db.setTodoDone(id, true));
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await settle(tester);
      final t = (await tester.runAsync(() => db.todoById(id)))!;
      expect((t.title, t.done), ('Pills with water', true));
    });
  });

  testWidgets('Done shows the newest sixty first', (tester) async {
    await pumpWithDb(tester, page, (db) async {
      await tester.runAsync(
        () => db.batch(
          (b) => b.insertAll(db.todos, [
            for (var i = 0; i < 100; i++)
              TodosCompanion.insert(
                title: 'Old $i',
                done: const Value(true),
                completedAt: Value(DateTime(2026, 1, 1, 0, i)),
              ),
          ]),
        ),
      );
      await settle(tester);
      await tester.tap(find.text('Done'));
      await settle(tester);
      expect(find.byType(TodoTile, skipOffstage: false), findsNWidgets(60));
      expect(find.text('Old 99', skipOffstage: false), findsOneWidget);
      expect(find.text('100', skipOffstage: false), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -9000));
      await settle(tester);
      await tester.tap(find.text('Show older (40)'));
      await settle(tester);
      expect(find.byType(TodoTile, skipOffstage: false), findsNWidgets(100));
    });
  });

  testWidgets('editor and "Later" fit a small phone with the largest text', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpWithDb(tester, page, (db) async {
      final id = (await tester.runAsync(
        () => db.addTodo(
          'Pack for the long trip home',
          important: true,
          remindAt: DateTime(2030),
          details: '- [ ] passport and tickets\n- [x] charger',
        ),
      ))!;
      await settle(tester);
      final context = tester.element(find.byType(TodoPage));
      await tester.runAsync(() async {
        showSnoozeSheet(context, db, id);
        await Future.delayed(const Duration(milliseconds: 100));
      });
      await settle(tester);
      expect(find.text('Tomorrow morning'), findsOneWidget);
      Navigator.of(context).pop();
      await settle(tester);
      final todo = (await tester.runAsync(() => db.todoById(id)))!;
      editTodo(context, todo);
      await settle(tester);
      expect(find.text('passport and tickets'), findsOneWidget);
    });
  });
}

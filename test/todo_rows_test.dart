// The To-do list draws a row again only when it says something else: with hundreds of open tasks, ticking one off
// redrew all of them.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/todo/todo_page.dart';

import 'flows_test.dart' show done, pumpPage, settle;

void main() {
  testWidgets('a change redraws its own row, and Undo brings a row back unticked', (tester) async {
    final db = await pumpPage(
      tester,
      (const Size(390, 844), false, 1),
      () => const TodoPage(),
      demo: false,
      before: (settings) async {
        for (final t in ['One', 'Two', 'Three']) {
          await settings.database.customStatement('INSERT INTO todos (title) VALUES (?)', [t]);
        }
      },
    );
    await settle(tester);
    TodoTile row(String title) => tester.widget(find.widgetWithText(TodoTile, title));
    final one = row('One'), two = row('Two');

    await tester.runAsync(() => db.updateTodo(two.todo.copyWith(important: true)));
    await settle(tester);
    expect(row('One'), same(one));
    expect(row('Two').todo.important, isTrue);
    expect(find.byIcon(Icons.star_rounded), findsOneWidget);

    await tester.tap(find.descendant(of: find.widgetWithText(TodoTile, 'One'), matching: find.byType(Checkbox)));
    await settle(tester);
    expect(find.widgetWithText(TodoTile, 'One').hitTestable(), findsNothing);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(row('One').todo.done, isFalse);
    expect(
      tester
          .widget<Checkbox>(find.descendant(of: find.widgetWithText(TodoTile, 'One'), matching: find.byType(Checkbox)))
          .value,
      isFalse,
    );
    await done(tester, db);
  });
}

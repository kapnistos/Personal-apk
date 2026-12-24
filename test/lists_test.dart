import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/lists/lists_page.dart';
import 'package:hub/apps/notes/notes_page.dart';
import 'package:hub/apps/shopping/shopping_page.dart';
import 'package:hub/apps/todo/todo_page.dart';
import 'package:hub/core/settings.dart';

import 'flows_test.dart' show done, pumpPage, settle;
import 'widget_test.dart' show pumpWithDb;

void main() {
  bool onStage(WidgetTester t, Type type) {
    final stack = t.widget<IndexedStack>(
      find.descendant(of: find.byType(ListsPage), matching: find.byType(IndexedStack)).first,
    );
    return stack.index == (type == TodoPage ? 0 : 1);
  }

  testWidgets('Lists switches between To-do and Notes from its title, and remembers the choice', (tester) async {
    late AppSettings settings;
    await pumpWithDb(
      tester,
      (db, s) {
        settings = s;
        return Hub(
          db: db,
          settings: s,
          child: const MaterialApp(home: ListsPage()),
        );
      },
      (db) async {
        await tester.pump(const Duration(milliseconds: 300));
        expect(onStage(tester, TodoPage), isTrue);
        await tester.tap(find.text('Notes').first);
        await tester.pump(const Duration(milliseconds: 300));
        expect(onStage(tester, NotesPage), isTrue);
        expect(settings.raw(listsViewKey), 'notes');
        await tester.tap(find.text('To-do').last);
        await tester.pump(const Duration(milliseconds: 300));
        expect(onStage(tester, TodoPage), isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  });

  testWidgets('Lists opens on the half it is asked for', (tester) async {
    await pumpWithDb(
      tester,
      (db, s) => Hub(
        db: db,
        settings: s,
        child: const MaterialApp(home: ListsPage(initial: ListsView.notes)),
      ),
      (db) async {
        await tester.pump(const Duration(milliseconds: 300));
        expect(onStage(tester, NotesPage), isTrue);
      },
    );
  });

  testWidgets('Lists lazily mounts tabs and preserves To-do input across switches', (tester) async {
    await pumpWithDb(
      tester,
      (db, s) => Hub(
        db: db,
        settings: s,
        child: const MaterialApp(home: ListsPage()),
      ),
      (db) async {
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(TodoPage), findsOneWidget);
        expect(find.byType(NotesPage), findsNothing);
        expect(find.byType(ShoppingPage), findsNothing);

        final todoField = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.hintText == 'Add a task',
        );
        await tester.enterText(todoField, 'Buy milk tomorrow !');
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('quick-Tomorrow')), findsOneWidget);
        expect(find.byKey(const ValueKey('quick-Important')), findsOneWidget);

        await tester.tap(find.text('Shopping').last);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(ShoppingPage), findsOneWidget);
        expect(find.byType(NotesPage), findsNothing);

        await tester.tap(find.text('Notes').last);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(NotesPage), findsOneWidget);

        await tester.tap(find.text('To-do').last);
        await tester.pump(const Duration(milliseconds: 300));
        expect(onStage(tester, TodoPage), isTrue);
        expect(tester.widget<TextField>(todoField).controller?.text, 'Buy milk tomorrow !');
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('checklist order', () {
    const body = 'Groceries\n- [ ] milk\n- [x] eggs\n- [ ] bread\nThen\n- [x] post\n- [ ] bank';

    test('moving an item keeps the other lines where they are', () {
      expect(checklistLines(body), [1, 2, 3, 5, 6]);
      expect(
        moveChecklistItem(body, 0, 2),
        'Groceries\n- [x] eggs\n- [ ] bread\n- [ ] milk\nThen\n- [x] post\n- [ ] bank',
      );
      expect(
        moveChecklistItem(body, 4, 0),
        'Groceries\n- [ ] bank\n- [ ] milk\n- [x] eggs\nThen\n- [ ] bread\n- [x] post',
      );
      expect(moveChecklistItem(body, 1, 1), body);
      expect(moveChecklistItem(body, 0, 9), body);
    });

    test('ticked items go to the bottom of their own list', () {
      expect(moveTickedToBottom(body), 'Groceries\n- [ ] milk\n- [ ] bread\n- [x] eggs\nThen\n- [ ] bank\n- [x] post');
      expect(moveTickedToBottom('plain text'), 'plain text');
    });
  });

  const phone = (Size(412, 915), false, 1.0);
  TextEditingController noteBody(WidgetTester t) => t
      .widget<TextField>(find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Start writing'))
      .controller!;

  testWidgets('checklist items can be ticked and dragged into a new order, then edited as text again', (t) async {
    final db = await pumpPage(t, phone, () => const NotesPage(), demo: false);
    final id = (await t.runAsync(
      () => db.saveNote(title: 'Packing', body: 'Bag\n- [ ] socks\n- [ ] charger\n- [ ] book'),
    ))!;
    await settle(t);
    await t.tap(find.text('Packing'));
    await settle(t);
    await t.tap(find.byTooltip('Tick and reorder items'));
    await settle(t);
    expect(find.text('Start writing'), findsNothing);
    expect(find.text('Other lines stay where they are. Switch to text to edit them.'), findsOneWidget);
    // Drag socks below charger by its handle.
    final handle = find.byIcon(Icons.drag_indicator_rounded).first;
    final g = await t.startGesture(t.getCenter(handle));
    await t.pump(const Duration(milliseconds: 100));
    // Rows are 44 high: a little over one row down. It used to take almost three, as rows lost their keys on the way.
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(0, 10));
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await settle(t);
    expect(t.getCenter(find.text('charger')).dy, lessThan(t.getCenter(find.text('socks')).dy));
    // Tick book.
    await t.tap(find.text('book'));
    await settle(t);
    expect(find.textContaining('1 of 3 done'), findsOneWidget);
    await t.tap(find.byTooltip('Edit as text'));
    await settle(t);
    expect(noteBody(t).text, 'Bag\n- [ ] charger\n- [ ] socks\n- [x] book');
    await t.pageBack();
    await settle(t);
    final note = (await t.runAsync(() => (db.select(db.notes)..where((n) => n.id.equals(id))).getSingle()))!;
    expect(note.body, 'Bag\n- [ ] charger\n- [ ] socks\n- [x] book');
    await done(t, db);
  });

  testWidgets('Move ticked items to the bottom is in the note menu', (t) async {
    final db = await pumpPage(t, phone, () => const NotesPage(), demo: false);
    await t.runAsync(() => db.saveNote(title: 'Errands', body: '- [x] post\n- [ ] bank\n- [ ] shoes'));
    await settle(t);
    await t.tap(find.text('Errands'));
    await settle(t);
    await t.tap(find.byType(PopupMenuButton<String>));
    await settle(t);
    await t.tap(find.text('Move ticked items to the bottom'));
    await settle(t);
    expect(noteBody(t).text, '- [ ] bank\n- [ ] shoes\n- [x] post');
    await t.pageBack();
    await settle(t);
    await done(t, db);
  });
}

// Writing checklists: adding items while ticking, and turning lines into items.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/notes/notes_page.dart';
import 'package:hub/core/db/database.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(360, 740), false, 2.0);

void main() {
  test('a new item goes below the last one, or fills an empty one', () {
    expect(addChecklistItem('Hi\n  - [x] a\nBye', 'b'), 'Hi\n  - [x] a\n  - [ ] b\nBye');
    expect(addChecklistItem('- [ ] ', 'b'), '- [ ] b');
    expect(addChecklistItem('Hi\n', 'b'), 'Hi\n- [ ] b');
  });

  test('every selected line becomes an item, and goes back again', () {
    const text = 'top\nmilk\n\n- tea\nend';
    final on = toggleLines(text, 5, 13, '- [ ] ');
    expect(on.text, 'top\n- [ ] milk\n\n- [ ] tea\nend');
    expect(toggleLines(on.text, 5, on.end, '- [ ] ').text, 'top\nmilk\n\ntea\nend');
    // A selection up to the start of the next line leaves that line alone.
    expect(toggleLines('a\nb', 0, 2, '- ').text, '- a\nb');
  });

  test('a bullet for a checklist item makes it a bullet', () {
    expect(toggleLines('- [x] milk', 4, 4, '- ').text, '- milk');
    expect(toggleLines('- milk', 4, 4, '- ').text, 'milk');
    expect(toggleLines('\nx', 0, 0, '- [ ] ').text, '- [ ] \nx');
  });

  testWidgets('items can be added while ticking, and words left in the box are kept', (t) async {
    final db = await pumpPage(t, _phone, () => const NotesPage(), demo: false);
    await t.runAsync(() => db.saveNote(title: 'Shop', body: '- [ ] milk'));
    await settle(t);
    await t.tap(find.text('Shop'));
    await settle(t);
    await t.tap(find.byTooltip('Tick and reorder items'));
    await settle(t);
    final box = find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Add an item');
    await t.enterText(box, 'tea');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t);
    expect(find.text('tea'), findsOneWidget);
    await t.enterText(box, 'eggs');
    await t.pageBack();
    await settle(t, 6);
    final Note n = (await t.runAsync(() => db.select(db.notes).getSingle()))!;
    expect(n.body, '- [ ] milk\n- [ ] tea\n- [ ] eggs');
    expect(t.takeException(), isNull);
    await done(t, db);
  });

  testWidgets('unticking everything can be undone', (t) async {
    final db = await pumpPage(t, _phone, () => const NotesPage(), demo: false);
    await t.runAsync(() => db.saveNote(title: 'Shop', body: '- [x] milk\n- [ ] tea'));
    await settle(t);
    await t.tap(find.text('Shop'));
    await settle(t);
    await t.tap(find.byType(PopupMenuButton<String>));
    await settle(t);
    await t.tap(find.text('Untick all items'));
    await settle(t);
    await t.tap(find.text('Undo'));
    await settle(t, 14);
    expect((await t.runAsync(() => db.select(db.notes).getSingle()))!.body, '- [x] milk\n- [ ] tea');
    await done(t, db);
  });
}

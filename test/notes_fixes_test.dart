// The note page while the same note changes elsewhere, and unsaved things in spaces.
import 'package:drift/drift.dart' hide Column, isNotNull, isNull;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/notes/notes_page.dart';
import 'package:hub/apps/spaces/space_page.dart' show editSpaceItem;
import 'package:hub/apps/spaces/work_log.dart';
import 'package:hub/core/db/database.dart';

import 'calendar_test.dart' show background;
import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);

void main() {
  TextEditingController body(WidgetTester t) => t
      .widget<TextField>(find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Start writing'))
      .controller!;
  final bodyField = find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Start writing');

  Future<AppDatabase> openShop(WidgetTester t, [String text = 'milk']) async {
    final db = await pumpPage(t, _phone, () => const NotesPage(), demo: false);
    await t.runAsync(() => db.saveNote(title: 'Shop', body: text));
    await settle(t);
    await t.tap(find.text('Shop'));
    await settle(t);
    return db;
  }

  /// A write as sync makes it: straight to the table, then one notice.
  Future<void> elsewhere(WidgetTester t, AppDatabase db, String sql) async {
    await t.runAsync(() => db.customStatement(sql));
    db.notifyUpdates({const TableUpdate('notes')});
    await settle(t, 6);
  }

  Future<List<Note>> notes(WidgetTester t, AppDatabase db) async =>
      (await t.runAsync(() => (db.select(db.notes)..orderBy([(n) => OrderingTerm.asc(n.id)])).get()))!;

  testWidgets('a change from another device shows in the open note and is not overwritten', (t) async {
    final db = await openShop(t);
    await elsewhere(t, db, "UPDATE notes SET body = 'milk and bread'");
    expect(body(t).text, 'milk and bread');
    await t.enterText(bodyField, 'milk, bread, eggs');
    await t.pageBack();
    await settle(t, 6);
    expect((await notes(t, db)).map((n) => n.body), ['milk, bread, eggs']);
    await done(t, db);
  });

  testWidgets('changed here and elsewhere at once keeps both versions', (t) async {
    final db = await openShop(t);
    await t.enterText(bodyField, 'milk and eggs');
    await t.runAsync(() => db.customStatement("UPDATE notes SET body = 'milk and bread'"));
    await t.pump(const Duration(seconds: 1));
    await settle(t, 8);
    final all = await notes(t, db);
    expect(all.map((n) => (n.title, n.body)), [('Shop', 'milk and eggs'), ('Shop (other version)', 'milk and bread')]);
    expect(find.textContaining('also changed on another device'), findsOneWidget);
    // Typing on makes no more copies.
    await t.enterText(bodyField, 'milk and eggs, tea');
    await t.pageBack();
    await settle(t, 6);
    expect((await notes(t, db)).map((n) => n.body), ['milk and eggs, tea', 'milk and bread']);
    await done(t, db);
  });

  testWidgets('typing in a note that was deleted elsewhere keeps the words', (t) async {
    final db = await openShop(t);
    await elsewhere(t, db, 'DELETE FROM notes');
    await t.enterText(bodyField, 'milk and eggs');
    await t.pageBack();
    await settle(t, 6);
    expect((await notes(t, db)).single.body, 'milk and eggs');
    await done(t, db);
  });

  testWidgets('one failed save does not stop the next', (t) async {
    final db = await openShop(t);
    await t.runAsync(
      () => db.customStatement("CREATE TRIGGER full BEFORE UPDATE ON notes BEGIN SELECT RAISE(ABORT, 'full'); END"),
    );
    await t.enterText(bodyField, 'milk and eggs');
    await t.pump(const Duration(seconds: 1));
    await settle(t, 6);
    expect(find.textContaining('Could not save this note'), findsOneWidget);
    expect((await notes(t, db)).single.body, 'milk');
    await t.runAsync(() => db.customStatement('DROP TRIGGER "full"'));
    // Tried again by itself, without typing.
    await t.pump(const Duration(seconds: 6));
    await settle(t, 6);
    expect((await notes(t, db)).single.body, 'milk and eggs');
    await done(t, db);
  });

  testWidgets('Enter before the words of an item puts a new item above it', (t) async {
    final db = await openShop(t, '- [ ] milk\n- [ ] ');
    void enterAt(int at) {
      final c = body(t);
      c.value = TextEditingValue(
        text: '${c.text.substring(0, at)}\n${c.text.substring(at)}',
        selection: TextSelection.collapsed(offset: at + 1),
      );
    }

    enterAt(6);
    expect(body(t).text, '- [ ] \n- [ ] milk\n- [ ] ');
    // An item that really is empty still ends the list.
    enterAt(body(t).text.length);
    expect(body(t).text, '- [ ] \n- [ ] milk\n');
    await done(t, db);
  });

  testWidgets('unsaved notes in two spaces and an unsaved link are all offered back', (t) async {
    late List<Space> spaces;
    final db = await pumpPage(
      t,
      _phone,
      () => Builder(
        builder: (context) => Scaffold(
          body: Column(
            children: [
              for (var i = 0; i < 2; i++)
                for (final kind in ['note', 'link'])
                  TextButton(
                    onPressed: () => editSpaceItem(context, spaces[i], kind: kind),
                    child: Text('$kind $i'),
                  ),
            ],
          ),
        ),
      ),
      demo: false,
    );
    await t.runAsync(() async {
      await db.saveSpace(SpacesCompanion.insert(name: 'Gym', color: 0xFF1F9D6B));
      await db.saveSpace(SpacesCompanion.insert(name: 'Study', color: 0xFF1F9D6B));
      final all = await db.watchSpaces().first;
      spaces = [all.firstWhere((s) => s.name == 'Gym'), all.firstWhere((s) => s.name == 'Study')];
    });
    Future<void> close() async {
      await t.tapAt(const Offset(390, 300));
      await settle(t);
    }

    Finder title(String kind) => find.widgetWithText(TextField, kind == 'link' ? 'Name (optional)' : 'Title');
    const all = ['note 0', 'link 0', 'note 1'];
    for (final b in all) {
      await t.tap(find.text(b));
      await settle(t);
      expect(find.textContaining('Restore your unsaved'), findsNothing);
      await t.enterText(title(b.split(' ').first), 'About $b');
      await t.pump();
      await close();
    }
    for (final b in all) {
      await t.tap(find.text(b));
      await settle(t);
      await t.tap(find.text('Restore'));
      await settle(t);
      expect(find.text('About $b'), findsOneWidget);
      // Kept in the background and then emptied: not wanted any more.
      background(t);
      await t.enterText(title(b.split(' ').first), '');
      await t.pump();
      await close();
      await t.tap(find.text(b));
      await settle(t);
      expect(find.textContaining('Restore your unsaved'), findsNothing);
      await close();
    }
    await done(t, db);
  });

  testWidgets('a tap that wipes the hours and note of a work day can be undone', (t) async {
    final now = DateTime.now();
    final db = await pumpPage(
      t,
      _phone,
      () => Scaffold(
        body: ListView(children: const [WorkLogCard(color: Color(0xFF1F7A5A))]),
      ),
      demo: false,
      before: null,
    );
    final day = DateTime(now.year, now.month, 15);
    Future<WorkDay?> saved() async => t.runAsync<WorkDay?>(() => db.select(db.workDays).getSingleOrNull());
    Future<void> tap() async {
      await t.tap(find.text('15').first);
      await settle(t);
    }

    await t.runAsync(() => db.setWorkDay(day, 'remote', hours: 7.5, note: 'Demo day'));
    await settle(t);
    await tap();
    expect((await saved())!.hours, isNull);
    await t.tap(find.text('Undo'));
    await settle(t);
    final back = (await saved())!;
    expect((back.status, back.hours, back.note), ('remote', 7.5, 'Demo day'));
    await done(t, db);
  });
}

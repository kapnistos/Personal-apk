// Nothing typed in a note may get lost: long stretches of typing, a page that closes on a failed save, sync that
// lands meanwhile, and taps on cards that are a moment behind.
import 'package:drift/drift.dart' hide Column, isNotNull, isNull;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/notes/notes_page.dart';
import 'package:hub/core/db/database.dart';

import 'flows_test.dart' show done, pumpPage, settle;

/// Every different order of [of].
Set<List<String>> _orders(List<String> of) {
  if (of.length < 2) return {of};
  return {
    for (final first in of.toSet())
      for (final rest in _orders([...of]..remove(first))) [first, ...rest],
  };
}

const _phone = (Size(412, 915), false, 1.0);

void main() {
  final bodyField = find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Start writing');

  Future<AppDatabase> open(WidgetTester t, {String text = 'milk', bool pinned = false}) async {
    final db = await pumpPage(t, _phone, () => const NotesPage(), demo: false);
    await t.runAsync(() => db.saveNote(title: 'Shop', body: text));
    await settle(t);
    if (pinned) {
      await t.runAsync(() => db.setNotePinned(1, true));
      await settle(t);
    }
    await t.tap(find.text('Shop'));
    await settle(t);
    return db;
  }

  Future<List<Note>> notes(WidgetTester t, AppDatabase db) async =>
      (await t.runAsync(() => (db.select(db.notes)..orderBy([(n) => OrderingTerm.asc(n.id)])).get()))!;

  Future<void> elsewhere(WidgetTester t, AppDatabase db, String sql) async {
    await t.runAsync(() => db.customStatement(sql));
    db.notifyUpdates({const TableUpdate('notes')});
    await settle(t, 6);
  }

  testWidgets('typing on without a pause is saved every few seconds', (t) async {
    final db = await open(t);
    for (var i = 0; i < 25; i++) {
      await t.enterText(bodyField, 'milk ${'x' * i}');
      await t.pump(const Duration(milliseconds: 200));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
    }
    expect((await notes(t, db)).single.body, startsWith('milk xxxxx'));
    await done(t, db);
  });

  testWidgets('a save that fails as the page closes is tried again', (t) async {
    final db = await open(t);
    await t.runAsync(
      () => db.customStatement("CREATE TRIGGER full BEFORE UPDATE ON notes BEGIN SELECT RAISE(ABORT, 'full'); END"),
    );
    await t.enterText(bodyField, 'milk and eggs');
    await t.pageBack();
    await settle(t, 6);
    expect((await notes(t, db)).single.body, 'milk');
    await t.runAsync(() => db.customStatement('DROP TRIGGER "full"'));
    await t.pump(const Duration(seconds: 3));
    await settle(t, 6);
    expect((await notes(t, db)).single.body, 'milk and eggs');
    await done(t, db);
  });

  testWidgets('words typed here that sync replaced can be kept', (t) async {
    final db = await open(t);
    await t.enterText(bodyField, 'milk\ntea');
    await t.pump(const Duration(seconds: 1));
    await settle(t, 6);
    await elsewhere(t, db, "UPDATE notes SET body = 'milk' || char(10) || 'bread'");
    await t.tap(find.text('Keep mine too'));
    await settle(t, 6);
    expect((await notes(t, db)).map((n) => (n.title, n.body)), [
      ('Shop', 'milk\nbread'),
      ('Shop (my version)', 'milk\ntea'),
    ]);
    await done(t, db);
  });

  testWidgets('a title typed here that sync replaced can be kept too', (t) async {
    final db = await open(t);
    await t.enterText(find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Title'), 'For Sunday');
    await t.pump(const Duration(seconds: 1));
    await settle(t, 6);
    await elsewhere(t, db, "UPDATE notes SET title = 'Shop', body = 'milk' || char(10) || 'bread'");
    await t.tap(find.text('Keep mine too'));
    await settle(t, 6);
    expect((await notes(t, db)).map((n) => n.title), ['Shop', 'For Sunday (my version)']);
    expect(find.text('Keep mine too'), findsNothing);
    await done(t, db);
  });

  testWidgets('replaced words nobody decided about are kept, however long it took and whatever came next', (t) async {
    final db = await open(t);
    await t.enterText(bodyField, 'milk\ntea');
    await t.pump(const Duration(seconds: 1));
    await settle(t, 6);
    await elsewhere(t, db, "UPDATE notes SET body = 'bread'");
    // Longer than any message at the bottom stays, and with other messages in between.
    await t.tap(find.byTooltip('Copy note'));
    await t.pump(const Duration(seconds: 30));
    await settle(t, 6);
    expect(find.text('Keep mine too'), findsOneWidget);
    // Typed on, and replaced again.
    await t.enterText(bodyField, 'bread\nhoney');
    await t.pump(const Duration(seconds: 1));
    await settle(t, 6);
    await elsewhere(t, db, "UPDATE notes SET body = 'bread and jam'");
    await t.pageBack();
    await settle(t, 6);
    expect((await notes(t, db)).map((n) => n.body), ['bread and jam', 'milk\ntea', 'bread\nhoney']);
    await done(t, db);
  });

  testWidgets('their version can be taken, and then nothing extra is kept', (t) async {
    final db = await open(t);
    await t.enterText(bodyField, 'milk\ntea');
    await t.pump(const Duration(seconds: 1));
    await settle(t, 6);
    await elsewhere(t, db, "UPDATE notes SET body = 'bread'");
    await t.tap(find.text('Use theirs'));
    await settle(t, 6);
    await t.pageBack();
    await settle(t, 6);
    expect((await notes(t, db)).map((n) => n.body), ['bread']);
    await done(t, db);
  });

  testWidgets('a change that lands just as the page closes does not take the words typed there', (t) async {
    final db = await open(t);
    await t.enterText(bodyField, 'milk\ntea');
    await t.pump(const Duration(seconds: 1));
    await settle(t, 6);
    // Without a notice yet: the page has not heard of it when it closes.
    await t.runAsync(() => db.customStatement("UPDATE notes SET body = 'bread'"));
    await t.pageBack();
    await settle(t, 6);
    expect((await notes(t, db)).map((n) => n.body), ['bread', 'milk\ntea']);
    await done(t, db);
  });

  // Every order of typing, a change by sync, waiting for the save, and closing: each word typed has to be in some note.
  for (final steps in _orders(['type', 'type', 'sync', 'sync', 'wait'])) {
    testWidgets('no word is lost: ${steps.join(', ')}, close', (t) async {
      final db = await open(t);
      final typed = <String>[];
      var n = 0;
      for (final s in steps) {
        n++;
        switch (s) {
          case 'type':
            typed.add('here$n');
            final now = t.widget<TextField>(bodyField).controller!.text;
            await t.enterText(bodyField, '$now\nhere$n');
          case 'sync':
            typed.add('there$n');
            await elsewhere(t, db, "UPDATE notes SET body = 'milk' || char(10) || 'there$n' WHERE id = 1");
          case 'wait':
            await t.pump(const Duration(seconds: 1));
            await settle(t, 6);
        }
      }
      await t.pageBack();
      await settle(t, 8);
      final all = (await notes(t, db)).map((n) => n.body).join('\n');
      final last = steps.lastIndexOf('sync') + 1;
      for (final w in typed) {
        // What sync itself replaces with its next change was never typed here.
        if (w.startsWith('there') && w != 'there$last') continue;
        expect(all, contains(w));
      }
      await done(t, db);
    });
  }

  testWidgets('a change that kept the words typed here asks nothing', (t) async {
    final db = await open(t);
    await t.enterText(bodyField, 'milk\ntea');
    await t.pump(const Duration(seconds: 1));
    await settle(t, 6);
    await elsewhere(t, db, "UPDATE notes SET body = body || char(10) || 'bread'");
    expect(find.text('Keep mine too'), findsNothing);
    await done(t, db);
  });

  testWidgets('a note unpinned on another device stays unpinned while typing', (t) async {
    final db = await open(t, pinned: true);
    await elsewhere(t, db, 'UPDATE notes SET pinned = 0');
    expect(find.byTooltip('Pin'), findsOneWidget);
    await t.enterText(bodyField, 'milk and eggs');
    await t.pump(const Duration(seconds: 1));
    await settle(t, 6);
    expect((await notes(t, db)).single.pinned, isFalse);
    await done(t, db);
  });

  testWidgets('ticking from a card that is behind keeps the newer words', (t) async {
    final db = await pumpPage(t, _phone, () => const NotesPage(), demo: false);
    await t.runAsync(() => db.saveNote(title: 'Shop', body: '- [ ] milk\n- [ ] tea'));
    await settle(t);
    // Written without a notice, so the card still shows the old words.
    await t.runAsync(() => db.customStatement("UPDATE notes SET body = 'For Sunday' || char(10) || body"));
    await t.tap(find.text('tea'));
    await settle(t);
    expect((await notes(t, db)).single.body, 'For Sunday\n- [ ] milk\n- [x] tea');
    await done(t, db);
  });

  test('the cursor stays next to the same words when lines above it change', () {
    expect(movedCursor('ab\ncd', 'xx\nab\ncd', 4), 7);
    expect(movedCursor('ab\ncd', 'ab\ncd\nef', 1), 1);
    expect(movedCursor('ab\ncd', 'ab', 5), 2);
    expect(movedCursor('abc', '', 2), 0);
  });
}

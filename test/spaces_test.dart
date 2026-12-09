import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/registry.dart';
import 'package:hub/apps/spaces/my_spaces.dart';
import 'package:hub/apps/spaces/space_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';

import 'calendar_test.dart' show background;
import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);

void main() {
  test('the public build shows Internships only once imported data has some', () async {
    final was = personalEdition;
    personalEdition = false;
    addTearDown(() {
      personalEdition = was;
      hasInternshipData = false;
    });
    final db = AppDatabase(NativeDatabase.memory());
    await checkImportedApps(db);
    expect(miniApps.map((a) => a.id), isNot(contains('internships')));
    await db.customStatement(
      "INSERT INTO applications (company, role, status, updated_at) VALUES ('Acme', 'Intern', 'applied', 0)",
    );
    await checkImportedApps(db);
    expect(miniApps.map((a) => a.id), contains('internships'));
    expect(miniApps.map((a) => a.id), isNot(contains('lab')));
    await db.close();
  });

  test('a Lab space imported into the public build shows up as your own space', () {
    const lab = Space(id: 9, name: 'Lab research', icon: 'science', color: 0, position: 3);
    final was = personalEdition;
    personalEdition = false;
    addTearDown(() => personalEdition = was);
    expect(spaceShown(lab), isTrue);
    expect(customSpaceApps([lab]).map((a) => a.title), ['Lab research']);
  });

  test('your own spaces become Home apps; built-in ones do not', () async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.saveSpace(SpacesCompanion.insert(name: 'Gym', icon: const Value('sport'), color: 0xFF1F9D6B));
    final apps = customSpaceApps(await db.watchSpaces().first);
    expect(apps.map((a) => a.title), ['Gym']);
    expect(apps.single.id, startsWith('space:'));
    await db.close();
  });

  group('saved notes and links in a space', () {
    late Space space;
    SpaceItem? item;
    Widget opener() => Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => editSpaceItem(context, space, item: item, kind: 'note'),
            child: const Text('open'),
          ),
        ),
      ),
    );

    Future<AppDatabase> start(WidgetTester t, {bool withNote = false}) async {
      item = null;
      final db = await pumpPage(t, _phone, opener, demo: false);
      await t.runAsync(() async {
        final id = await db.saveSpace(SpacesCompanion.insert(name: 'Gym', color: 0xFF1F9D6B));
        space = (await db.watchSpaces().first).firstWhere((s) => s.id == id);
        if (withNote) {
          await db.saveSpaceItem(
            SpaceItemsCompanion.insert(
              spaceId: id,
              kind: 'note',
              title: const Value('Plan'),
              body: const Value('Legs'),
            ),
          );
          item = (await db.select(db.spaceItems).get()).single;
        }
      });
      return db;
    }

    testWidgets('an edited note saves when the app goes to the background and when swiped away', (t) async {
      final db = await start(t, withNote: true);
      await t.tap(find.text('open'));
      await settle(t);
      await t.enterText(find.widgetWithText(TextField, 'Legs'), 'Legs and back');
      await t.pump();
      background(t);
      await settle(t);
      expect((await t.runAsync(() => db.select(db.spaceItems).getSingle()))!.body, 'Legs and back');

      await t.enterText(find.widgetWithText(TextField, 'Plan'), 'Monday plan');
      await t.pump();
      // Tapping above the sheet closes it without Save.
      await t.tapAt(const Offset(200, 40));
      await settle(t);
      expect(find.text('open'), findsOneWidget);
      expect((await t.runAsync(() => db.select(db.spaceItems).getSingle()))!.title, 'Monday plan');
      await done(t, db);
    });

    testWidgets('a new note left unsaved is offered back', (t) async {
      final db = await start(t);
      await t.tap(find.text('open'));
      await settle(t);
      await t.enterText(find.widgetWithText(TextField, 'Title'), 'Stretches');
      await t.pump();
      background(t);
      await t.tapAt(const Offset(200, 40));
      await settle(t);
      expect((await t.runAsync(() => db.select(db.spaceItems).get()))!, isEmpty, reason: 'nothing half-saved');

      await t.tap(find.text('open'));
      await settle(t);
      expect(find.text('Restore your unsaved note?'), findsOneWidget);
      await t.tap(find.text('Restore'));
      await settle(t);
      await t.tap(find.text('Save'));
      await settle(t);
      expect((await t.runAsync(() => db.select(db.spaceItems).getSingle()))!.title, 'Stretches');
      expect((await t.runAsync(db.readSettings))!['draft.spaceItem'], isEmpty);
      await done(t, db);
    });
  });
}

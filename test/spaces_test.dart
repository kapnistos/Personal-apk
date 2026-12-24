import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/registry.dart';
import 'package:hub/apps/spaces/my_spaces.dart';
import 'package:hub/apps/spaces/space_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/format.dart';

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

  group('a space with a lot in it', () {
    late int id;
    Future<AppDatabase> start(WidgetTester t, {int items = 40, double scale = 1}) async {
      late Widget page;
      final db = await pumpPage(
        t,
        (const Size(360, 740), false, scale),
        () => Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page)),
            child: const Text('open'),
          ),
        ),
        demo: false,
      );
      await t.runAsync(() async {
        final cal = await db.saveCalendar(CalendarsCompanion.insert(name: 'Trips', color: 0xFF1F9D6B));
        id = await db.saveSpace(SpacesCompanion.insert(name: 'Trips', color: 0xFF1F9D6B, calendarId: Value(cal)));
        final today = dateOnly(DateTime.now());
        await db.saveEvent(
          EventsCompanion.insert(
            title: 'Long trip',
            start: addDays(today, -3),
            end: addDays(today, 3),
            allDay: const Value(true),
            calendarId: cal,
          ),
        );
        for (var i = 0; i < items; i++) {
          await db.saveSpaceItem(
            SpaceItemsCompanion.insert(
              spaceId: id,
              kind: 'note',
              title: Value('Item $i.'),
              body: Value(i == 0 ? 'Ferry to the island' : ''),
            ),
          );
          await db.customStatement('UPDATE space_items SET updated_at = $i WHERE id = (SELECT MAX(id) FROM space_items)');
        }
      });
      page = SpacePage(spaceId: id);
      await t.tap(find.text('open'));
      await settle(t);
      return db;
    }

    Future<void> down(WidgetTester t, Finder f) async {
      await t.scrollUntilVisible(f, 300, scrollable: find.byType(Scrollable).first);
      await t.ensureVisible(f);
      await settle(t);
    }

    testWidgets('a trip that is going on says so instead of a negative count', (t) async {
      final db = await start(t, items: 0);
      expect(find.text('Long trip'), findsOneWidget);
      expect(find.text('Now'), findsOneWidget);
      expect(find.text('-3'), findsNothing);
      await done(t, db);
    });

    testWidgets('shows the first saved items, finds any of them, and all on request', (t) async {
      final db = await start(t, scale: 2);
      await down(t, find.text('Find in 40 saved'));
      expect(find.text('Item 39.'), findsOneWidget);
      expect(find.text('Item 0.'), findsNothing);
      await t.enterText(find.widgetWithText(TextField, 'Find in 40 saved'), 'ISLAND ferry');
      await settle(t);
      expect(find.text('Item 0.'), findsOneWidget);
      expect(find.text('Item 39.'), findsNothing);
      await t.enterText(find.widgetWithText(TextField, 'Find in 40 saved'), 'nowhere');
      await settle(t);
      expect(find.text('Nothing saved here matches.'), findsOneWidget);
      await t.tap(find.byTooltip('Clear search'));
      await settle(t);
      await down(t, find.text('Show all 40'));
      await t.tap(find.text('Show all 40'));
      await settle(t);
      expect(find.text('Item 0.'), findsOneWidget);
      expect(t.takeException(), isNull);
      await done(t, db);
    });

    testWidgets('two taps on the arrow add one task', (t) async {
      final db = await start(t, items: 0);
      final field = find.widgetWithText(TextField, 'Things to do');
      await down(t, field);
      await t.enterText(field, 'Pack bags');
      // Both before the first one is stored: two calls of t.tap leave time for that in between.
      final arrow = t.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.arrow_upward_rounded));
      arrow.onPressed!();
      arrow.onPressed!();
      await settle(t);
      expect(await t.runAsync(() => db.watchSpaceTodos(id).first), hasLength(1));
      await done(t, db);
    });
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

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/calendar_page.dart';
import 'package:hub/apps/spaces/space_page.dart';
import 'package:hub/apps/todo/todo_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/shell/search_page.dart';

import 'ai_test.dart' show settle;
import 'widget_test.dart' show pumpWithDb;

/// Search tapping a result opens the place it lives in, not only the item itself.
void main() {
  Future<void> search(WidgetTester tester, String q) async {
    await tester.enterText(find.byType(TextField), q);
    await tester.pump(const Duration(milliseconds: 250));
    await settle(tester);
  }

  Future<void> run(WidgetTester tester, Future<void> Function(AppDatabase db) body) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    await pumpWithDb(
      tester,
      (db, s) => Hub(
        db: db,
        settings: s,
        child: const MaterialApp(home: SearchPage()),
      ),
      body,
    );
  }

  testWidgets('an event opens the Calendar on its day with its details', (tester) async {
    await run(tester, (db) async {
      await tester.runAsync(() async {
        final cal = (await db.watchCalendars().first).first;
        await db.saveEvent(
          EventsCompanion.insert(
            calendarId: cal.id,
            title: 'Dentist check-up',
            start: DateTime(2027, 3, 10, 10),
            end: DateTime(2027, 3, 10, 11),
          ),
        );
      });
      await search(tester, 'dentist');
      await tester.tap(find.text('Dentist check-up'));
      await settle(tester);
      expect(find.byType(CalendarPage), findsOneWidget);
      expect(tester.widget<CalendarPage>(find.byType(CalendarPage)).initialDay, DateTime(2027, 3, 10, 10));
      // The details sheet sits on top, so the title shows there.
      expect(find.text('Dentist check-up'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('a saved space item opens its space with the item marked', (tester) async {
    late SpaceItem item;
    late Space space;
    await run(tester, (db) async {
      await tester.runAsync(() async {
        space = (await db.watchSpaces().first).first;
        final id = await db.saveSpaceItem(
          SpaceItemsCompanion.insert(spaceId: space.id, kind: 'link', title: const Value('Course portal')),
        );
        item = (await db.itemsOfSpace(space.id).get()).firstWhere((i) => i.id == id);
      });
      await search(tester, 'portal');
      await tester.tap(find.text('Course portal'));
      await settle(tester);
      final page = tester.widget<SpacePage>(find.byType(SpacePage));
      expect(page.spaceId, space.id);
      expect(page.showItemId, item.id);
      // The item sits in the space's Saved section, marked in the space's colour.
      final tile = tester.widget<ListTile>(
        find.ancestor(of: find.text('Course portal'), matching: find.byType(ListTile)).first,
      );
      expect(tile.tileColor, isNotNull);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets("a space's task opens that space's task list", (tester) async {
    await run(tester, (db) async {
      late Space space;
      await tester.runAsync(() async {
        space = (await db.watchSpaces().first).first;
        await db.addTodo('Hand in lab report', spaceId: space.id);
        await db.addTodo('Lab coat to dry cleaner');
      });
      await search(tester, 'lab');
      await tester.tap(find.text('Hand in lab report'));
      await settle(tester);
      expect(find.byType(TodoPage), findsOneWidget);
      expect(tester.widget<TodoPage>(find.byType(TodoPage)).spaceId, space.id);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('a task outside any space still opens just the task', (tester) async {
    await run(tester, (db) async {
      await tester.runAsync(() => db.addTodo('Lab coat to dry cleaner'));
      await search(tester, 'coat');
      await tester.tap(find.text('Lab coat to dry cleaner'));
      await settle(tester);
      expect(find.byType(TodoPage), findsNothing);
      expect(find.byType(SearchPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

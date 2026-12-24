import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/made/made_model.dart';
import 'package:hub/apps/spaces/pins.dart';
import 'package:hub/apps/spaces/spaces_grid.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/motion.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/main.dart';

import 'ai_tools_test.dart' show settle;
import 'made_test.dart' show addMade;

void main() {
  test('ages are as short as they get', () {
    final now = DateTime(2026, 12, 10, 12);
    String ago(Duration d) => shortAge(now.subtract(d), now: now);
    expect(
      [
        for (final m in [0, 5, 70, 60 * 25, 60 * 24 * 6]) ago(Duration(minutes: m)),
      ],
      ['now', '5m', '1h', '1d', '6d'],
    );
    expect(ago(const Duration(days: 34)), '6 Nov');
  });

  test('the order is the owner\'s, and what is new comes before it', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final s = AppSettings(db);
    await s.load();
    expect(arrangeSpaces(s, ['a', 'b', 'c']), ['a', 'b', 'c']);
    await togglePin(s, 'c');
    await saveSpaceOrder(s, ['c', 'b', 'a']);
    expect(arrangeSpaces(s, ['new', 'a', 'b', 'c']), ['c', 'new', 'b', 'a']);
    expect(arrangeSpaces(s, ['a', 'b']), ['b', 'a']);
    await togglePin(s, 'c');
    expect(arrangeSpaces(s, ['a', 'b', 'c']), ['c', 'b', 'a']);
    await db.close();
  });

  group('cards of any height', () {
    Widget grid(List<(String, double)> cards, {int columns = 2, bool still = false, void Function(String)? onTap}) =>
        MediaQuery(
          data: MediaQueryData(disableAnimations: still),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 212,
                child: Masonry(
                  columns: columns,
                  children: [
                    for (final (id, h) in cards)
                      GestureDetector(
                        key: ValueKey(id),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onTap?.call(id),
                        child: SizedBox(height: h),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
    Offset at(WidgetTester t, String id) => t.getTopLeft(find.byKey(ValueKey(id)));

    testWidgets('each goes to the shortest column', (t) async {
      await t.pumpWidget(grid([('a', 100), ('b', 40), ('c', 30), ('d', 10)]));
      expect(
        [for (final id in 'abcd'.split('')) at(t, id)],
        const [Offset.zero, Offset(112, 0), Offset(112, 52), Offset(112, 94)],
      );
      expect(t.getSize(find.byType(Masonry)), const Size(212, 104));
    });

    testWidgets('they slide to a new order, take taps on the way, and can turn round', (t) async {
      final tapped = <String>[];
      await t.pumpWidget(grid([('a', 50), ('b', 50)], onTap: tapped.add));
      await t.pumpWidget(grid([('b', 50), ('a', 50)], onTap: tapped.add));
      expect(at(t, 'a'), Offset.zero);
      await t.pump(const Duration(milliseconds: 40));
      final half = at(t, 'a').dx;
      expect(half, inExclusiveRange(10, 110));
      await t.tapAt(Offset(at(t, 'a').dx + 95, 10));
      expect(tapped, isNotEmpty);
      // Back again: it goes on from where it is, without a jump.
      await t.pumpWidget(grid([('a', 50), ('b', 50)], onTap: tapped.add));
      expect(at(t, 'a').dx, closeTo(half, 0.01));
      await t.pumpAndSettle();
      expect((at(t, 'a').dx, at(t, 'b').dx), (0, 112));
    });

    testWidgets('a taller card pushes the next one at once, and less motion means none', (t) async {
      await t.pumpWidget(grid([('a', 50), ('b', 50)], columns: 1));
      await t.pumpWidget(grid([('a', 80), ('b', 50)], columns: 1));
      expect(at(t, 'b').dy, 92);
      await t.pumpWidget(grid([('a', 80), ('b', 50)], columns: 1, still: true));
      await t.pumpWidget(grid([('b', 50), ('a', 80)], columns: 1, still: true));
      expect((at(t, 'b').dy, at(t, 'a').dy), (0, 62));
    });
  });

  test('a card says what a space holds, in the order of its page', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final a = await db.saveSpace(SpacesCompanion.insert(name: 'Big', color: 0xFF1F9D6B));
    final b = await db.saveSpace(SpacesCompanion.insert(name: 'Other', color: 0xFF1F9D6B));
    for (var i = 0; i < 5; i++) {
      await db.saveSpaceItem(
        SpaceItemsCompanion.insert(
          spaceId: a,
          kind: 'note',
          body: Value('\n  Note $i\nmore of it'),
          pinned: Value(i == 0),
        ),
      );
      await db.customStatement("UPDATE space_items SET updated_at = $i WHERE body LIKE '%Note $i%'");
    }
    await db.into(db.todos).insert(TodosCompanion.insert(title: 'Later', spaceId: Value(b)));
    await db
        .into(db.todos)
        .insert(TodosCompanion.insert(title: 'Done', spaceId: Value(b), done: const Value(true)));
    final cards = {for (final c in await watchSpaceCards(db).first) c.title: c};
    expect(cards['Big']!.text, '5 saved');
    expect(cards['Big']!.card!.rows.map((r) => r.text), ['Note 0', 'Note 4', 'Note 3']);
    expect(cards['Other']!.text, '1 task');
    expect(cards['Other']!.card!.rows.map((r) => r.text), ['Later']);
  });

  testWidgets('apps and spaces share one grid, and a pinned one comes first', (tester) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    late int travel;
    await tester.runAsync(() async {
      await settings.load();
      await addMade(db);
      await db.setMadeValue('gym', madeStatusKey, '3 sets today');
      await db.setMadeValue('gym', madeCardKey, {'big': '82.5', 'label': 'best squat'});
      final cal = await db.saveCalendar(CalendarsCompanion.insert(name: 'Travel', color: 0xFF1F9D6B));
      travel = await db.saveSpace(
        SpacesCompanion.insert(name: 'Travel', color: 0xFF1F9D6B, calendarId: Value(cal), position: const Value(9)),
      );
      final day = addDays(dateOnly(DateTime.now()), 1);
      await db.saveEvent(
        EventsCompanion.insert(
          title: 'Fly home',
          start: day,
          end: addDays(day, 1),
          allDay: const Value(true),
          calendarId: cal,
        ),
      );
      await db.into(db.todos).insert(TodosCompanion.insert(title: 'Pack', spaceId: Value(travel)));
    });
    await tester.pumpWidget(HubApp(db: db, settings: settings));
    await tester.pump(const Duration(milliseconds: 50));
    navigatorKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: SingleChildScrollView(child: SpacesGrid())),
      ),
    );
    await settle(tester, 30);

    // What each has to say.
    for (final text in ['82.5', 'best squat', '3 sets today', 'Fly home', 'Tomorrow', 'Pack', '1 date · 1 task']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    Offset at(String title) => tester.getTopLeft(find.text(title));
    expect(at('Travel').dy, greaterThan(at('Gym log').dy));

    await tester.longPress(find.text('Travel'));
    await settle(tester, 20);
    await tester.tap(find.text('Pin to the top'));
    await settle(tester, 40);
    expect(pinnedSpaces(settings), ['space:$travel']);
    expect(at('Travel').dx, lessThan(at('Gym log').dx));
    expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);

    // Held and moved, it changes places with another; pinned ones stay among themselves.
    await tester.runAsync(() => togglePin(settings, 'made:gym'));
    await settle(tester, 20);
    expect(at('Gym log').dx, greaterThan(at('Travel').dx));
    final finger = await tester.startGesture(tester.getCenter(find.text('Gym log')));
    await tester.pump(const Duration(milliseconds: 600));
    for (var i = 0; i < 12; i++) {
      await finger.moveBy(const Offset(-16, 0));
      await tester.pump(const Duration(milliseconds: 30));
    }
    // Let go, it lands from where it is: no jump on the first frame.
    final held = tester.getTopLeft(find.text('Gym log').last).dx;
    await finger.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('Gym log'), findsNWidgets(2), reason: 'the lifted one is still on its way');
    expect(tester.getTopLeft(find.text('Gym log').last).dx, closeTo(held, 12));
    await settle(tester, 40);
    expect(pinnedSpaces(settings), ['made:gym', 'space:$travel']);
    expect(at('Gym log').dx, lessThan(at('Travel').dx));
    expect(find.text('Gym log'), findsOneWidget);
    await tester.runAsync(() => togglePin(settings, 'made:gym'));
    await settle(tester, 20);

    // Open from the card and come back to it.
    await tester.tap(find.text('Travel'));
    await settle(tester, 40);
    expect(find.byTooltip('Add'), findsWidgets);
    await tester.tap(find.byTooltip('More').last);
    await settle(tester, 20);
    await tester.tap(find.text('Unpin'));
    await settle(tester, 20);
    navigatorKey.currentState!.pop();
    await settle(tester, 40);
    expect(pinnedSpaces(settings), isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    await tester.runAsync(db.close);
  });
}

// Search finds Greek and accented words however they are typed, in everything it searches.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/fold.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/shell/search_page.dart';

import 'ai_test.dart' show settle;
import 'widget_test.dart' show pumpWithDb;

void main() {
  test('folding', () {
    expect(foldText('ΨΏΝΙΑ Καφές'), 'ψωνια καφεσ');
    expect(foldText('ΚΑΦΕΣ'), foldText('καφές'));
    expect(foldText('Crème Brûlée Straße Łódź'), 'creme brulee strasse lodz');
    expect(foldText('e\u0301te\u0301'), 'ete');
    expect(foldWords('Καφές, 50% (x)'), ['καφεσ', '50', 'x']);
  });

  test('a place with a Greek name is found', () {
    final g = GoTo('app:x', 'Συνταγές', 'Μαγειρική', Icons.apps, '', (_) {});
    expect(g.matches('συνταγεσ'), isTrue);
    expect(g.matches('ΜΑΓ'), isTrue);
    expect(g.matches('ψωνια'), isFalse);
  });

  testWidgets('every kind is found without its capitals and accents', (tester) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpWithDb(
      tester,
      (db, s) => Hub(
        db: db,
        settings: s,
        child: const MaterialApp(home: SearchPage()),
      ),
      (db) async {
        await tester.runAsync(() async {
          final now = DateTime.now();
          final cal = (await db.watchCalendars().first).first;
          final space = (await db.watchSpaces().first).first;
          await db.saveNote(title: 'Καφές σημείωση', body: '');
          await db.addTodo('Καφές εργασία');
          await db.saveEvent(EventsCompanion.insert(calendarId: cal.id, title: 'Καφές ραντεβού', start: now, end: now));
          await db
              .into(db.entries)
              .insert(
                EntriesCompanion.insert(
                  amountCents: 300,
                  kind: EntryKind.expense,
                  category: 'Food',
                  note: const Value('Καφές έξοδο'),
                  date: now,
                ),
              );
          await db
              .into(db.subscriptions)
              .insert(
                SubscriptionsCompanion.insert(
                  name: 'Καφές συνδρομή',
                  kind: EntryKind.expense,
                  category: 'Food',
                  amountCents: 900,
                  nextDate: now,
                ),
              );
          await db.saveSpaceItem(
            SpaceItemsCompanion.insert(spaceId: space.id, kind: 'note', title: const Value('Καφές χώρος')),
          );
          await db.into(db.shoppingItems).insert(ShoppingItemsCompanion.insert(name: 'Καφές ψώνια'));
          await db.into(db.habits).insert(HabitsCompanion.insert(name: 'Καφές συνήθεια', color: 0xff888888));
        });
        Future<void> search(String q) async {
          await tester.enterText(find.byType(TextField), q);
          await tester.pump(const Duration(milliseconds: 250));
          await settle(tester);
          await settle(tester);
        }

        await search('ΚΑΦΕΣ');
        for (final w in ['σημείωση', 'εργασία', 'ραντεβού', 'έξοδο', 'συνδρομή', 'χώρος', 'ψώνια', 'συνήθεια']) {
          expect(find.text('Καφές $w'), findsOneWidget, reason: w);
        }
        await search('καφες ψωνια');
        expect(find.text('Καφές ψώνια'), findsOneWidget);
        expect(find.text('Καφές εργασία'), findsNothing);
        // What is added while Search is open is found too.
        await tester.runAsync(() => db.addTodo('Crème kopen'));
        await tester.pump(const Duration(milliseconds: 250));
        await settle(tester);
        await search('creme');
        expect(find.text('Crème kopen'), findsOneWidget);
      },
    );
  });
}

// Search finds every word in any order, puts the best first, counts everything and answers sums about money.
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/weather/weather_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/format.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/shell/quick_money.dart';
import 'package:hub/shell/search_index.dart';
import 'package:hub/shell/search_page.dart';

import 'ai_test.dart' show settle;
import 'widget_test.dart' show pumpWithDb;

void main() {
  test('every word counts, in any order, and the best comes first', () {
    final rows = [
      IndexedRow(1, 'Buy things', 'oat milk for the week'),
      IndexedRow(2, 'Smilk', 'oats'),
      IndexedRow(3, 'Fresh milk, oat', ''),
      IndexedRow(4, 'Oat milk', ''),
      IndexedRow(5, 'Oat milk', '', later: true),
      IndexedRow(6, 'Oat bread', ''),
    ];
    expect(findRows(rows, searchWords('Milk OAT')), [3, 4, 1, 2, 5]);
    expect(findRows(rows, searchWords('oat')).first, 4);
    expect(findRows(rows, searchWords('milk oat'), ranked: false), [1, 2, 3, 4, 5]);
    expect(findRows(rows, searchWords('  ')), isEmpty);
  });

  test('money is converted with the rates kept here', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await tryQuickMoney(db, '20 usd'), isNull); // No rates yet.
    for (final (day, c, r) in [('2026-12-22', 'USD', 2.0), ('2026-12-23', 'USD', 1.25), ('2026-12-23', 'GBP', 0.5)]) {
      await db.into(db.fxRates).insert(FxRatesCompanion.insert(day: day, currency: c, rate: r));
    }
    expect((await tryQuickMoney(db, '20 usd to eur'))?.copyValue, '16.00');
    expect((await tryQuickMoney(db, r'$20'))?.copyValue, '16.00');
    expect((await tryQuickMoney(db, '12,50 eur in usd'))?.copyValue, '15.63');
    expect((await tryQuickMoney(db, '10 gbp to usd'))?.copyValue, '25.00');
    for (final q in ['20 eur', '80 lbs', '20', 'usd', '5 kg to eur', '20 dogs']) {
      expect(await tryQuickMoney(db, q), isNull, reason: q);
    }
  });

  Future<void> run(WidgetTester tester, Future<void> Function(AppDatabase db) body) async {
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
      body,
    );
  }

  Future<void> search(WidgetTester tester, String q) async {
    await tester.enterText(find.byType(TextField), q);
    await tester.pump(const Duration(milliseconds: 250));
    await settle(tester);
    await settle(tester);
  }

  testWidgets('a bank payment is found by who was paid, all are counted, and the year is added up', (tester) async {
    await run(tester, (db) async {
      final now = DateTime.now();
      await tester.runAsync(() async {
        for (var i = 0; i < 12; i++) {
          await db
              .into(db.entries)
              .insert(
                EntriesCompanion.insert(
                  amountCents: 1000,
                  kind: EntryKind.expense,
                  category: 'Groceries',
                  note: Value('CARD 00$i'),
                  counterparty: const Value('Corner Shop'),
                  // Two of them longer than a year ago.
                  date: i < 10 ? now.subtract(Duration(hours: i + 1)) : DateTime(now.year - 2, 5, i),
                ),
              );
        }
        await db.saveNote(title: 'Shop hours of the corner bakery', body: '');
      });
      await search(tester, 'corner shop');
      expect(find.text('CARD 000'), findsOneWidget);
      expect(find.text('CARD 009'), findsNothing);
      expect(find.text('Money 12'), findsOneWidget);
      expect(find.textContaining('100.00 spent in the last 12 months, in 10 payments'), findsOneWidget);
      // Words in another order, in a note's title.
      expect(find.text('Shop hours of the corner bakery'), findsOneWidget);

      await tester.tap(find.text('Show all 12'));
      await settle(tester);
      await settle(tester);
      expect(find.text('CARD 0011'), findsOneWidget);
      expect(find.text('Shop hours of the corner bakery'), findsNothing);
    });
  });

  testWidgets('a recurring payment keeps the capital of its month', (tester) async {
    await run(tester, (db) async {
      final next = DateTime(DateTime.now().year + 1, 1, 1 + 14);
      await tester.runAsync(
        () => db
            .into(db.subscriptions)
            .insert(
              SubscriptionsCompanion.insert(
                name: 'Quokka club',
                amountCents: 500,
                kind: EntryKind.subscription,
                category: 'Other',
                nextDate: next,
              ),
            ),
      );
      await search(tester, 'quokka');
      expect(find.textContaining('Next ${dayInSentence(next)} ·'), findsOneWidget);
    });
  });

  testWidgets('money moved to an own account is not spent, also when only one half holds the words', (tester) async {
    await run(tester, (db) async {
      final now = DateTime.now().subtract(const Duration(hours: 1));
      Future<void> pay(EntryKind kind, String account, int cents, String note) => db
          .into(db.entries)
          .insert(
            EntriesCompanion.insert(
              amountCents: cents,
              kind: kind,
              category: 'Other',
              account: Value(account),
              note: Value(note),
              date: now,
            ),
          );
      await tester.runAsync(() async {
        await pay(EntryKind.expense, 'Daily', 5000, 'Quokka holiday pot');
        await pay(EntryKind.income, 'Pot', 5000, 'Received');
        await pay(EntryKind.expense, 'Daily', 700, 'Quokka coffee');
      });
      await search(tester, 'quokka');
      expect(find.textContaining('7.00 spent in the last 12 months, in 1 payment'), findsOneWidget);

      // Another payment while the page is open counts at once.
      await tester.runAsync(() => pay(EntryKind.expense, 'Daily', 300, 'Quokka tea'));
      await tester.pump(const Duration(milliseconds: 300));
      await settle(tester);
      await settle(tester);
      expect(find.textContaining('10.00 spent in the last 12 months, in 2 payments'), findsOneWidget);
    });
  });

  testWidgets('what comes next is above what was, and research, internships and spaces are found', (tester) async {
    await run(tester, (db) async {
      final now = DateTime.now();
      await tester.runAsync(() async {
        final cal = (await db.watchCalendars().first).first;
        for (final (name, days) in [('far', 300), ('last', -2), ('soon', 3), ('long ago', -400)]) {
          final at = now.add(Duration(days: days));
          await db.saveEvent(
            EventsCompanion.insert(
              calendarId: cal.id,
              title: 'Quokka $name',
              start: at,
              end: at.add(const Duration(hours: 1)),
            ),
          );
        }
        await db
            .into(db.researchItems)
            .insert(
              ResearchItemsCompanion.insert(
                section: 'notes',
                title: const Value('Microscope day'),
                data: const Value('{"notes":"saw a quokka"}'),
              ),
            );
        await db.into(db.applications).insert(ApplicationsCompanion.insert(company: 'Quokka Labs'));
        await db.saveSpace(SpacesCompanion.insert(name: 'Quokka club', color: 0xff888888, position: const Value(9)));
      });
      await search(tester, 'quokka');
      double y(String t) => tester.getTopLeft(find.text(t)).dy;
      final order = [
        for (final n in ['soon', 'far', 'last', 'long ago']) y('Quokka $n'),
      ];
      expect(order, [...order]..sort());
      expect(find.text('Microscope day'), findsOneWidget);
      expect(find.text('Quokka Labs'), findsOneWidget);
      expect(find.text('Quokka club'), findsOneWidget);
      // The name of a field in a research row is not something it says.
      await search(tester, 'notes');
      expect(find.text('Microscope day'), findsNothing);
    });
  });

  testWidgets('Enter opens the first result on a computer and only searches on a phone', (tester) async {
    await run(tester, (db) async {
      await tester.enterText(find.byType(TextField), 'weath');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await settle(tester);
      expect(find.byType(WeatherPage), findsNothing);

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await tester.enterText(find.byType(TextField), 'weathe');
      // Without waiting for the results to appear.
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await settle(tester);
      await settle(tester);
      await settle(tester);
      debugDefaultTargetPlatformOverride = null;
      expect(find.byType(WeatherPage), findsOneWidget);
    });
  });
}

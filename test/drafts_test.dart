// The internship editor keeps what was typed: a new one as a draft, an existing one straight in the database.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/internships/internships_page.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';

import 'calendar_test.dart' show background;
import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);

void main() {
  personalEdition = false;

  group('internship editor', () {
    Application? application;
    Widget opener() => Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => editApplication(context, application: application),
            child: const Text('open'),
          ),
        ),
      ),
    );

    Future<AppDatabase> start(WidgetTester t, {bool existing = false}) async {
      application = null;
      final db = await pumpPage(t, _phone, opener, demo: false);
      if (existing) {
        await t.runAsync(() async {
          await db.saveApplication(
            ApplicationsCompanion.insert(company: 'Acme', role: const Value('Intern'), status: const Value('wishlist')),
          );
          application = (await db.select(db.applications).get()).single;
        });
      }
      return db;
    }

    Future<List<Application>> rows(WidgetTester t, AppDatabase db) async =>
        (await t.runAsync(() => db.select(db.applications).get()))!;
    Future<Map<String, String>> stored(WidgetTester t, AppDatabase db) async => (await t.runAsync(db.readSettings))!;
    // The phone's back, as the editor has no back arrow of its own.
    Future<void> back(WidgetTester t) => t.state<NavigatorState>(find.byType(Navigator).first).maybePop();
    Future<void> open(WidgetTester t) async {
      await t.tap(find.text('open'));
      await settle(t);
    }

    testWidgets('a new one left unsaved is kept as a draft and offered back', (t) async {
      final db = await start(t);
      await open(t);
      expect(find.text('Restore your unsaved internship?'), findsNothing);
      await t.enterText(find.widgetWithText(TextField, 'Company or lab'), 'Globex');
      await t.pump();
      background(t);
      await settle(t);
      expect((await stored(t, db))['draft.application'], contains('Globex'));
      await back(t);
      await settle(t);
      expect(find.text('open'), findsOneWidget);
      expect(await rows(t, db), isEmpty, reason: 'nothing half-saved');

      await open(t);
      expect(find.text('Restore your unsaved internship?'), findsOneWidget);
      await t.tap(find.text('Restore'));
      await settle(t);
      expect(find.widgetWithText(TextField, 'Globex'), findsOneWidget);
      await t.tap(find.text('Save'));
      await settle(t);
      expect(find.text('open'), findsOneWidget);
      expect((await rows(t, db)).single.company, 'Globex');
      expect((await stored(t, db))['draft.application'], isEmpty);
      await done(t, db);
    });

    testWidgets('a draft that is discarded is gone', (t) async {
      final db = await start(t);
      await open(t);
      await t.enterText(find.widgetWithText(TextField, 'Role'), 'Data intern');
      await t.pump();
      await back(t);
      await settle(t);
      await open(t);
      await t.tap(find.text('Discard'));
      await settle(t);
      expect(find.widgetWithText(TextField, 'Data intern'), findsNothing);
      await back(t);
      await settle(t);
      expect((await stored(t, db))['draft.application'], isEmpty);
      expect(await rows(t, db), isEmpty);
      await done(t, db);
    });

    testWidgets('a new one kept on background and then cleared is not offered back', (t) async {
      final db = await start(t);
      await open(t);
      await t.enterText(find.widgetWithText(TextField, 'Company or lab'), 'Globex');
      await t.pump();
      background(t);
      await settle(t);
      expect((await stored(t, db))['draft.application'], contains('Globex'));
      await t.enterText(find.widgetWithText(TextField, 'Globex'), '');
      await t.pump();
      await back(t);
      await settle(t);
      expect((await stored(t, db))['draft.application'], isEmpty);
      await open(t);
      expect(find.text('Restore your unsaved internship?'), findsNothing);
      expect(await rows(t, db), isEmpty);
      await done(t, db);
    });

    testWidgets('only a star on a new one is not kept', (t) async {
      final db = await start(t);
      await open(t);
      await t.tap(find.byTooltip('Favourite'));
      await t.pump();
      background(t);
      await back(t);
      await settle(t);
      expect(await stored(t, db), isNot(contains('draft.application')));
      expect(await rows(t, db), isEmpty);
      await open(t);
      expect(find.text('Restore your unsaved internship?'), findsNothing);
      await done(t, db);
    });

    testWidgets('an existing one saves on background and on back', (t) async {
      final db = await start(t, existing: true);
      await open(t);
      expect(find.text('Restore your unsaved internship?'), findsNothing);
      await t.enterText(find.widgetWithText(TextField, 'Intern'), 'Research intern');
      await t.pump();
      background(t);
      await settle(t);
      expect((await rows(t, db)).single.role, 'Research intern');

      await t.enterText(find.widgetWithText(TextField, 'Acme'), 'Acme Labs');
      await t.pump();
      await back(t);
      await settle(t);
      final row = (await rows(t, db)).single;
      expect(row.company, 'Acme Labs');
      expect(row.role, 'Research intern');
      expect(await stored(t, db), isNot(contains('draft.application')), reason: 'an existing one keeps no draft');
      await done(t, db);
    });

    testWidgets('deleting an existing one is not undone by closing', (t) async {
      final db = await start(t, existing: true);
      await open(t);
      await t.enterText(find.widgetWithText(TextField, 'Intern'), 'Research intern');
      await t.pump();
      await t.tap(find.byTooltip('Delete'));
      await settle(t);
      expect(find.text('open'), findsOneWidget);
      expect(await rows(t, db), isEmpty);
      background(t);
      await settle(t);
      expect(await rows(t, db), isEmpty);
      await done(t, db);
    });
  });
}

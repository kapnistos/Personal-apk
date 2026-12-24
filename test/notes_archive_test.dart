// Archiving notes: put away from the Notes list without deleting, found again in Archive and in search.
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/hub_tools.dart';
import 'package:hub/apps/notes/notes_page.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/ai_access.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/sync/sync_engine.dart';

import 'flows_test.dart' show done, pumpPage, settle;
import 'sync_test.dart' show roundTrip, tick;

const _phone = (Size(412, 915), false, 1.0);

Future<Note> _note(WidgetTester t, AppDatabase db, int id) async =>
    (await t.runAsync(() => (db.select(db.notes)..where((n) => n.id.equals(id))).getSingle()))!;

void main() {
  personalEdition = false;

  group('database', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('the list hides archived notes, Archive shows only them, null shows all', () async {
      final kept = await db.saveNote(title: 'Kept', body: '');
      final away = await db.saveNote(title: 'Away', body: '');
      final before = (await db.watchNotes(archived: null).first).firstWhere((n) => n.id == away).updatedAt;
      await db.setNoteArchived(away, true);
      expect((await db.watchNotes().first).map((n) => n.id), [kept]);
      expect((await db.watchNotes(archived: true).first).map((n) => n.id), [away]);
      expect((await db.watchNotes(archived: null).first).length, 2);
      // Archiving is not an edit.
      final after = (await db.watchNotes(archived: true).first).single;
      expect(after.updatedAt, before);
    });

    test('the AI lists active notes, but finds archived ones when it searches', () async {
      await db.saveNote(title: 'Boiler', body: 'serviced in March');
      final away = await db.saveNote(title: 'Old boiler', body: 'the one before');
      await db.setNoteArchived(away, true);
      final tools = HubTools(db, access: AiAccess.legacy({}));
      final list = (await tools.notes())['notes'] as List;
      expect(list.map((n) => (n as Map)['title']), ['Boiler']);
      final found = (await tools.notes(query: 'boiler'))['notes'] as List;
      expect(found.map((n) => (n as Map)['title']), containsAll(['Boiler', 'Old boiler']));
      expect(found.firstWhere((n) => (n as Map)['title'] == 'Old boiler')['archived'], true);
      final searched = (await tools.search('old boiler'))['notes'] as List;
      expect(searched.single['archived'], true);
    });
  });

  group('sync and backup', () {
    late AppDatabase server, phone, pc;
    late SyncEngine s, a, b;
    setUp(() async {
      server = AppDatabase(NativeDatabase.memory());
      phone = AppDatabase(NativeDatabase.memory());
      pc = AppDatabase(NativeDatabase.memory());
      s = SyncEngine(server);
      a = SyncEngine(phone);
      b = SyncEngine(pc);
      await s.setRole('server');
      await a.setRole('client');
      await b.setRole('client');
    });
    tearDown(() async {
      await server.close();
      await phone.close();
      await pc.close();
    });

    test('archiving on the phone reaches the PC, and so does unarchiving', () async {
      final id = await phone.saveNote(title: 'Receipts', body: '');
      await tick();
      await roundTrip(a, s);
      await roundTrip(b, s);
      await tick();
      await phone.setNoteArchived(id, true);
      await tick();
      await roundTrip(a, s);
      await roundTrip(b, s);
      expect(await pc.watchNotes().first, isEmpty);
      expect((await pc.watchNotes(archived: true).first).single.title, 'Receipts');
      final onPc = (await pc.watchNotes(archived: true).first).single.id;
      await tick();
      await pc.setNoteArchived(onPc, false);
      await tick();
      await roundTrip(b, s);
      await roundTrip(a, s);
      expect((await phone.watchNotes().first).single.title, 'Receipts');
    });

    test('a sync row with archived 1 is kept; one from an older device without the key stays in Notes', () async {
      final now = SyncEngine.now();
      Map<String, Object?> row(String gid, String title, {int? archived}) => {
        'gid': gid,
        'modified': now,
        'title': title,
        'body': '',
        'pinned': 0,
        'color': 0,
        'created_at': now ~/ 1000,
        'updated_at': now ~/ 1000,
        'archived': ?archived,
      };
      await pc.customStatement("UPDATE sync_state SET role = 'server' WHERE id = 1");
      await SyncEngine(pc).apply({
        'rows': {
          'notes': [row('n-new', 'From a new phone', archived: 1), row('n-old', 'From an old phone')],
        },
        'tombstones': const [],
      });
      expect((await pc.watchNotes(archived: true).first).single.title, 'From a new phone');
      expect((await pc.watchNotes().first).single.title, 'From an old phone');
      // And it goes out again with the flag.
      final out = ((await SyncEngine(pc).collect(0))['rows'] as Map)['notes'] as List;
      expect(out.firstWhere((r) => (r as Map)['gid'] == 'n-new')['archived'], 1);
    });

    test('a backup keeps archived notes archived; an older backup without the column lands in Notes', () async {
      final id = await phone.saveNote(title: 'Away', body: '');
      await phone.saveNote(title: 'Here', body: '');
      await phone.setNoteArchived(id, true);
      final json = await backupJson(phone);
      await restoreBackup(pc, json, replace: true);
      expect((await pc.watchNotes(archived: true).first).single.title, 'Away');
      expect((await pc.watchNotes().first).single.title, 'Here');

      // A file from before schema 15 has no archived key at all.
      final data = jsonDecode(json) as Map<String, dynamic>;
      for (final r in (data['tables'] as Map)['notes'] as List) {
        (r as Map).remove('archived');
      }
      final fresh = AppDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);
      await restoreBackup(fresh, jsonEncode(data));
      expect((await fresh.watchNotes().first).map((n) => n.title).toSet(), {'Away', 'Here'});
      final merged = AppDatabase(NativeDatabase.memory());
      addTearDown(merged.close);
      await mergeBackup(merged, jsonEncode(data));
      expect((await merged.watchNotes().first).map((n) => n.title).toSet(), {'Away', 'Here'});
    });
  });

  group('screens', () {
    testWidgets('archive from the long-press sheet, Undo, then archive again and unarchive from Archive', (t) async {
      final db = await pumpPage(t, _phone, () => const NotesPage(), demo: false);
      final id = (await t.runAsync(() => db.saveNote(title: 'Old receipts', body: 'shoebox')))!;
      await settle(t);
      await t.longPress(find.text('Old receipts'));
      await settle(t);
      await t.tap(find.text('Archive'));
      await settle(t);
      expect(find.text('Note archived'), findsOneWidget);
      expect(find.text('Old receipts'), findsNothing);
      expect((await _note(t, db, id)).archived, isTrue);

      await t.tap(find.text('Undo'));
      await settle(t);
      expect(find.text('Old receipts'), findsOneWidget);
      expect((await _note(t, db, id)).archived, isFalse);

      await t.longPress(find.text('Old receipts'));
      await settle(t);
      await t.tap(find.text('Archive'));
      await settle(t);
      await t.tap(find.byTooltip('Archived notes'));
      await settle(t);
      expect(find.text('Archive'), findsOneWidget, reason: 'the page title');
      expect(find.byTooltip('New note'), findsNothing);
      expect(find.text('Old receipts'), findsOneWidget);

      await t.longPress(find.text('Old receipts'));
      await settle(t);
      await t.tap(find.text('Unarchive'));
      await settle(t);
      expect(find.text('Note moved back to Notes'), findsOneWidget);
      expect(find.text('No archived notes'), findsOneWidget);
      await t.pageBack();
      await settle(t);
      expect(find.text('Old receipts'), findsOneWidget);
      expect((await _note(t, db, id)).archived, isFalse);
      await done(t, db);
    });

    testWidgets('archiving from the note editor keeps what was just typed', (t) async {
      final db = await pumpPage(t, _phone, () => const NotesPage(), demo: false);
      final id = (await t.runAsync(() => db.saveNote(title: 'Ideas', body: 'one')))!;
      await settle(t);
      await t.tap(find.text('Ideas'));
      await settle(t);
      // Typed and archived straight away, before the save after typing would run.
      await t.enterText(find.widgetWithText(TextField, 'one'), 'one and two');
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      await t.tap(find.text('Archive'));
      await settle(t);
      expect(find.byType(NoteEditor), findsNothing);
      expect(find.text('Note archived'), findsOneWidget);
      expect(find.text('Ideas'), findsNothing);
      final n = await _note(t, db, id);
      expect((n.archived, n.body), (true, 'one and two'));

      await t.tap(find.byTooltip('Archived notes'));
      await settle(t);
      await t.tap(find.text('Ideas'));
      await settle(t);
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Unarchive'));
      await settle(t);
      expect(find.text('No archived notes'), findsOneWidget);
      expect((await _note(t, db, id)).archived, isFalse);
      await done(t, db);
    });

    testWidgets('the Archive page has its own empty state', (t) async {
      final db = await pumpPage(t, _phone, () => const NotesPage(archived: true), demo: false);
      expect(find.text('No archived notes'), findsOneWidget);
      expect(find.text('Archive a note from its menu to put it away without deleting it.'), findsOneWidget);
      expect(find.byTooltip('Archived notes'), findsNothing);
      await done(t, db);
    });
  });
}

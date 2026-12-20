// Recently deleted: everything that is deleted can come back for 30 days, also what sync deleted.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show TableUpdate, Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/recently_deleted.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_service.dart';
import 'package:hub/shell/recently_deleted_page.dart';

import 'flows_test.dart' show done, pumpPage, settle;
import 'sync_test.dart' show roundTrip, tick;

const _phone = (Size(412, 915), false, 1.0);

Future<List<String>> _labels(AppDatabase db) async => [for (final d in await db.recentlyDeleted()) d.label];

void main() {
  personalEdition = false;

  group('on one device', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('a deleted task comes back exactly as it was, as the same task', () async {
      await db.addTodo('Dentist', due: DateTime(2026, 12, 24, 10), repeat: 'monthly', important: true);
      final before = (await db.watchTodos().first).single;
      final gid = (await db.customSelect('SELECT gid FROM todos').getSingle()).read<String>('gid');
      await db.deleteTodo(before.id);
      expect(await _labels(db), ['Dentist']);

      expect(await db.bringBack((await db.recentlyDeleted()).single), isTrue);
      expect((await db.watchTodos().first).single, before);
      expect((await db.customSelect('SELECT gid FROM todos').getSingle()).read<String>('gid'), gid);
      expect(await db.recentlyDeleted(), isEmpty);
      expect(await db.customSelect('SELECT * FROM sync_tombstones').get(), isEmpty);
    });

    test('Undo takes it off the list, also after a later edit', () async {
      await db.addTodo('Milk');
      final t = (await db.watchTodos().first).single;
      await db.deleteTodo(t.id);
      await db.restoreTodo(t);
      await db.updateTodo(t.copyWith(title: 'Oat milk'));
      expect(await db.recentlyDeleted(), isEmpty);
    });

    test('a space comes back with what was in it, but not with what was deleted from it before', () async {
      final id = await db.saveSpace(SpacesCompanion.insert(name: 'Thesis', color: 1));
      final early = await db.saveSpaceItem(
        SpaceItemsCompanion.insert(spaceId: id, kind: 'note', title: const Value('Old')),
      );
      await db.saveSpaceItem(SpaceItemsCompanion.insert(spaceId: id, kind: 'note', title: const Value('Plan')));
      await db.deleteSpaceItem(early);
      await db.customStatement('UPDATE deleted_items SET at = at - 3600000');
      await db.deleteSpace(id);
      // One line for the space; what went with it is not listed apart.
      expect(await _labels(db), ['Thesis', 'Old']);

      await db.bringBack((await db.recentlyDeleted()).first);
      expect((await db.watchSpaces().first).map((s) => s.name), contains('Thesis'));
      expect((await db.watchSpaceItems(id).first).map((i) => i.title), ['Plan']);
      expect(await _labels(db), ['Old']);
    });

    test('a habit comes back with its history, and unticking a day is never listed', () async {
      final id = await db.saveHabit(HabitsCompanion.insert(name: 'Read', color: 1));
      for (final day in [1, 2, 3]) {
        await db.setHabitDone(id, DateTime(2026, 12, day), true);
      }
      await db.setHabitDone(id, DateTime(2026, 12, 2), false);
      expect(await db.recentlyDeleted(), isEmpty);
      await db.customStatement('UPDATE deleted_items SET at = at - 3600000');
      await db.deleteHabit(id);
      await db.bringBack((await db.recentlyDeleted()).single);
      expect((await db.watchHabitChecks(DateTime(2026, 12)).first).map((c) => c.day), ['2026-12-01', '2026-12-03']);
    });

    test('an event whose calendar is gone too brings the calendar back, or goes to an own one', () async {
      final cal = await db.saveCalendar(CalendarsCompanion.insert(name: 'Trips', color: 1));
      Future<int> event(String title) => db.saveEvent(
        EventsCompanion.insert(
          calendarId: cal,
          title: title,
          start: DateTime(2026, 12, 24),
          end: DateTime(2026, 12, 25),
        ),
      );
      final id = await event('Train');
      await db.deleteEvent(id);
      await db.customStatement('UPDATE deleted_items SET at = at - 3600000');
      await db.deleteCalendar(cal);
      expect(await _labels(db), ['Trips', 'Train']);
      await db.bringBack((await db.recentlyDeleted()).last);
      expect((await db.watchCalendars().first).map((c) => c.name), contains('Trips'));
      expect((await db.eventsOf(cal)).single.title, 'Train');

      await db.deleteCalendar(cal);
      await db.customStatement("DELETE FROM deleted_items WHERE tbl = 'calendars'");
      final train = (await db.recentlyDeleted()).singleWhere((d) => d.label == 'Train');
      expect(await db.bringBack(train), isTrue);
      final back = (await db.select(db.events).get()).single;
      expect(back.calendarId, (await db.ownCalendar()).id);
    });

    test('events from a link and empty notes are not kept', () async {
      final cal = await db.saveCalendar(
        CalendarsCompanion.insert(name: 'Feed', color: 1, icsUrl: const Value('https://example.com/a.ics')),
      );
      final e = EventsCompanion.insert(
        calendarId: cal,
        title: 'Lecture',
        start: DateTime(2026, 12, 24),
        end: DateTime(2026, 12, 24, 2),
        uid: const Value('u1'),
      );
      await db.replaceFeedEvents(cal, [e]);
      await db.replaceFeedEvents(cal, [e]);
      await db.deleteCalendar(cal);
      await db.deleteNote(await db.saveNote(title: '', body: ' '));
      expect(await db.recentlyDeleted(), isEmpty);
    });

    test('a bank entry that was read again is not doubled, and one that is refused stays in the list', () async {
      EntriesCompanion entry(String key) => EntriesCompanion.insert(
        amountCents: 1200,
        kind: EntryKind.expense,
        category: 'Food',
        date: DateTime(2026, 12, 3),
        importKey: Value(key),
      );
      await db.deleteEntry(await db.addEntry(entry('bank-1')));
      final gone = (await db.recentlyDeleted()).single;
      await db.addEntry(entry('bank-1'));
      expect(await db.bringBack(gone), isTrue);
      expect(await db.select(db.entries).get(), hasLength(1));
      expect(await db.recentlyDeleted(), isEmpty);

      await db.addTodo('Damaged');
      await db.deleteTodo((await db.watchTodos().first).single.id);
      await db.customStatement("UPDATE deleted_items SET data = json_set(data, '\$.title', NULL)");
      expect(await db.bringBack((await db.recentlyDeleted()).single), isFalse);
      expect(await _labels(db), ['Damaged']);
      // Still known as deleted to the other devices too.
      expect(await db.customSelect("SELECT * FROM sync_tombstones WHERE tbl = 'todos'").get(), hasLength(1));
    });

    test('everything comes back at once', () async {
      for (var i = 0; i < 20; i++) {
        await db.addTodo('Task $i');
        await db.addShoppingItem('Thing $i');
      }
      await db.customStatement('DELETE FROM todos');
      await db.customStatement('DELETE FROM shopping_items');
      final gone = await db.recentlyDeleted();
      expect(gone, hasLength(40));
      expect(await db.bringBackAll(gone), 40);
      expect(await db.watchTodos().first, hasLength(20));
      expect(await db.watchShopping().first, hasLength(20));
      expect(await db.recentlyDeleted(), isEmpty);
    });

    test('clearing the basket or finished tasks can be undone, and only that', () async {
      await db.addShoppingItem('Deleted earlier');
      await db.deleteShoppingItem((await db.watchShopping().first).single.id);
      for (final name in ['Milk', 'Bread', 'Still to buy']) {
        await db.addShoppingItem(name);
      }
      await db.customStatement("UPDATE shopping_items SET done = 1 WHERE name <> 'Still to buy'");
      final before = await db.watchShopping().first;
      final gone = await db.deletedBy(db.clearBoughtShopping);
      expect(gone.map((d) => d.label), unorderedEquals(['Milk', 'Bread']));
      expect((await db.watchShopping().first).single.name, 'Still to buy');
      expect(await db.bringBackAll(gone), 2);
      expect(await db.watchShopping().first, unorderedEquals(before));
      expect(await _labels(db), ['Deleted earlier']);
    });

    test('after 30 days it is gone for good', () async {
      await db.addTodo('Old');
      await db.deleteTodo((await db.watchTodos().first).single.id);
      expect(await db.forgetOldDeleted(now: addTestDays(29)), 0);
      expect(await db.forgetOldDeleted(now: addTestDays(31)), 1);
    });

    test('deleted things are not in an export, and replacing everything is not a pile of deletions', () async {
      await db.addTodo('Secret');
      await db.deleteTodo((await db.watchTodos().first).single.id);
      await db.addTodo('Kept');
      final json = await backupJson(db);
      expect(json, isNot(contains('Secret')));
      await db.addTodo('After the backup');
      await restoreBackup(db, json, replace: true);
      expect(await _labels(db), ['Secret']);
    });
  });

  group('through sync', () {
    late AppDatabase server, phone;
    late SyncEngine s, a;
    setUp(() async {
      server = AppDatabase(NativeDatabase.memory());
      phone = AppDatabase(NativeDatabase.memory());
      s = SyncEngine(server);
      a = SyncEngine(phone);
      await s.setRole('server');
      await a.setRole('client');
    });
    tearDown(() async {
      await server.close();
      await phone.close();
    });

    for (final onPhone in [true, false]) {
      test('deleted on the phone, brought back on the ${onPhone ? 'phone' : 'laptop'}: both have it again', () async {
        await phone.addTodo('Call the bank');
        await tick();
        await roundTrip(a, s);
        await tick();
        await phone.deleteTodo((await phone.watchTodos().first).single.id);
        await tick();
        await roundTrip(a, s);
        expect(await server.watchTodos().first, isEmpty);
        // The laptop kept its own copy of what sync deleted there.
        expect(await _labels(server), ['Call the bank']);

        await tick();
        final db = onPhone ? phone : server;
        expect(await db.bringBack((await db.recentlyDeleted()).single), isTrue);
        for (var i = 0; i < 2; i++) {
          await tick();
          await roundTrip(a, s);
        }
        expect((await phone.watchTodos().first).single.title, 'Call the bank');
        expect((await server.watchTodos().first).single.title, 'Call the bank');
        expect(await phone.recentlyDeleted(), isEmpty);
        expect(await server.recentlyDeleted(), isEmpty);
      });
    }

    test('added on the phone to a space the laptop deleted meanwhile: it can come back with the space', () async {
      await phone.saveSpace(SpacesCompanion.insert(name: 'Thesis', color: 1));
      await tick();
      await roundTrip(a, s);
      await tick();
      // Offline from each other: one deletes the space, the other adds to it.
      await server.deleteSpace((await server.watchSpaces().first).singleWhere((x) => x.name == 'Thesis').id);
      final onPhone = (await phone.watchSpaces().first).singleWhere((x) => x.name == 'Thesis');
      await phone.saveSpaceItem(
        SpaceItemsCompanion.insert(spaceId: onPhone.id, kind: 'note', title: const Value('New idea')),
      );
      await phone.addTodo('Read chapter 3', spaceId: onPhone.id);
      await tick();
      await roundTrip(a, s);
      expect((await phone.watchSpaces().first).map((x) => x.name), isNot(contains('Thesis')));

      // Nothing is left pointing at a space that is gone.
      Future<int> lost(AppDatabase db, String table) async =>
          (await db
                  .customSelect(
                    'SELECT count(*) AS n FROM $table WHERE space_id IS NOT NULL '
                    'AND space_id NOT IN (SELECT id FROM spaces)',
                  )
                  .getSingle())
              .read<int>('n');
      expect((await lost(phone, 'space_items'), await lost(phone, 'todos')), (0, 0));
      expect((await phone.watchTodos().first).single.title, 'Read chapter 3');
      expect((await server.watchTodos().first).single.title, 'Read chapter 3');

      await tick();
      expect(await _labels(phone), ['Thesis']);
      await phone.bringBack((await phone.recentlyDeleted()).single);
      for (var i = 0; i < 2; i++) {
        await tick();
        await roundTrip(a, s);
      }
      for (final db in [phone, server]) {
        final back = (await db.watchSpaces().first).singleWhere((x) => x.name == 'Thesis');
        expect((await db.watchSpaceItems(back.id).first).map((i) => i.title), ['New idea']);
      }
    });

    test('an event added to a calendar that was deleted elsewhere goes with the calendar', () async {
      await phone.saveCalendar(CalendarsCompanion.insert(name: 'Trips', color: 1));
      await tick();
      await roundTrip(a, s);
      await tick();
      await server.deleteCalendar((await server.watchCalendars().first).singleWhere((c) => c.name == 'Trips').id);
      final cal = (await phone.watchCalendars().first).singleWhere((c) => c.name == 'Trips').id;
      await phone.saveEvent(
        EventsCompanion.insert(
          calendarId: cal,
          title: 'Train',
          start: DateTime(2026, 12, 24),
          end: DateTime(2026, 12, 25),
        ),
      );
      await tick();
      await roundTrip(a, s);
      expect(await phone.eventsOf(cal), isEmpty);
      await phone.bringBack((await phone.recentlyDeleted()).singleWhere((d) => d.label == 'Trips'));
      final back = (await phone.watchCalendars().first).singleWhere((c) => c.name == 'Trips').id;
      expect((await phone.eventsOf(back)).single.title, 'Train');
    });

    test('counts what another device would really delete here', () async {
      for (var i = 0; i < 12; i++) {
        await phone.addTodo('Task $i');
      }
      await tick();
      await roundTrip(a, s);
      await tick();
      // Edited here after the phone deletes it: it stays, so it does not count.
      await phone.customStatement('DELETE FROM todos');
      final changes = await a.collect((await a.state())['lastPush']!);
      await tick();
      final first = (await server.watchTodos().first).first;
      await server.updateTodo(first.copyWith(title: 'Edited'));
      expect(await server.countDeletions(changes['tombstones'] as List), 11);
      // Clearing what was ticked is tidying, not a loss.
      await server.customStatement("UPDATE todos SET done = 1, modified = 1 WHERE title = 'Task 5'");
      await server.customStatement("UPDATE sync_state SET applying = 1");
      await server.customStatement("UPDATE todos SET modified = 1 WHERE title = 'Task 5'");
      await server.customStatement("UPDATE sync_state SET applying = 0");
      expect(await server.countDeletions(changes['tombstones'] as List), 10);
      await s.apply(changes);
      expect((await server.watchTodos().first).single.title, 'Edited');
      expect(await server.recentlyDeleted(), hasLength(11));
    });
  });

  test('a big deletion through the real server is noted, a small one is not', () async {
    final fakeHttp = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = fakeHttp);
    final server = AppDatabase(NativeDatabase.memory());
    addTearDown(server.close);
    final engine = SyncEngine(server);
    await engine.setRole('server');
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => http.close(force: true));
    http.listen((req) => SyncService.instance.handle(req, engine, 'secret'));
    SyncService.instance.bigDeletion.value = null;
    addTearDown(() => SyncService.instance.bigDeletion.value = null);

    Future<void> deleteThrough(int n) async {
      for (var i = 0; i < n; i++) {
        await server.addTodo('Task $i');
      }
      final rows = await server.customSelect('SELECT gid FROM todos').get();
      final at = SyncEngine.now() + 1000;
      final client = HttpClient();
      final req = await client.postUrl(Uri.parse('http://127.0.0.1:${http.port}/sync'));
      req.headers
        ..set('authorization', 'Bearer secret')
        ..contentType = ContentType.json;
      req.write(
        jsonEncode({
          'since': 1,
          'changes': {
            'rows': <String, Object?>{},
            'tombstones': [
              for (final r in rows) {'gid': r.read<String>('gid'), 'tbl': 'todos', 'at': at},
            ],
          },
        }),
      );
      final res = await req.close();
      await res.drain<void>();
      client.close();
      expect(res.statusCode, 200);
      expect(await server.watchTodos().first, isEmpty);
    }

    await deleteThrough(bigDeletionFrom - 1);
    expect(SyncService.instance.bigDeletion.value, isNull);
    await deleteThrough(bigDeletionFrom);
    expect(SyncService.instance.bigDeletion.value?.count, bigDeletionFrom);
    // Remembered over a restart, until it is looked at.
    expect(readBigDeletion((await server.readSettings())[bigDeletionKey])?.count, bigDeletionFrom);
    await SyncService.instance.seenBigDeletion(server);
    expect(readBigDeletion((await server.readSettings())[bigDeletionKey]), isNull);
  });

  test('the note about a big deletion is read back, and not after 30 days', () {
    String at(DateTime d) => jsonEncode({'count': 12, 'at': d.millisecondsSinceEpoch});
    expect(readBigDeletion(at(DateTime.now()))?.count, 12);
    expect(readBigDeletion(at(addTestDays(-31))), isNull);
    expect(readBigDeletion(''), isNull);
    expect(readBigDeletion('{broken'), isNull);
  });

  testWidgets('the page lists, filters and brings back', (t) async {
    SyncService.instance.bigDeletion.value = (count: 12, at: DateTime.now());
    final db = await pumpPage(t, _phone, () => const RecentlyDeletedPage(), demo: false);
    expect(find.text('Nothing deleted'), findsOneWidget);
    await t.runAsync(() async {
      await db.customStatement("INSERT INTO todos (title) VALUES ('Buy stamps')");
      await db.customStatement("INSERT INTO notes (title, body) VALUES ('Recipe', 'flour')");
      await db.customStatement('DELETE FROM todos');
      await db.customStatement('DELETE FROM notes');
      db.notifyUpdates({const TableUpdate('todos'), const TableUpdate('notes')});
    });
    await settle(t);
    expect(find.text('Buy stamps'), findsOneWidget);
    expect(find.text('Recipe'), findsOneWidget);
    // Looking here is what the note asked for.
    expect(SyncService.instance.bigDeletion.value, isNull);

    await t.tap(find.widgetWithText(ChoiceChip, 'Notes'));
    await settle(t);
    expect(find.text('Buy stamps'), findsNothing);
    await t.tap(find.byTooltip('Bring back Recipe'));
    await settle(t);
    expect(find.text('Recipe is back'), findsOneWidget);
    expect(find.text('Buy stamps'), findsOneWidget);
    expect((await t.runAsync(() => db.watchNotes().first))!.single.title, 'Recipe');
    await done(t, db);
  });

  testWidgets('the note in Settings says how many, and goes away', (t) async {
    SyncService.instance.bigDeletion.value = (count: 154, at: DateTime.now());
    final db = await pumpPage(t, _phone, () => const Scaffold(body: BigDeletionCard()), demo: false);
    expect(find.text('154 things were deleted'), findsOneWidget);
    await t.tap(find.text('That\'s fine'));
    await settle(t);
    expect(find.byKey(const ValueKey('big-deletion')), findsNothing);
    await done(t, db);
  });
}

DateTime addTestDays(int n) {
  final d = DateTime.now();
  return DateTime(d.year, d.month, d.day + n, d.hour, d.minute);
}

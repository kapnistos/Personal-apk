import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/recently_deleted.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_schema.dart';

/// Simulates the HTTP round trip between a client and the server.
Future<void> roundTrip(SyncEngine client, SyncEngine server) async {
  final state = await client.state();
  // Of the device itself: in some tests their clocks differ.
  final pushStart =
      (await client.db
              .customSelect("SELECT CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER) AS n")
              .getSingle())
          .read<int>('n');
  // In memory all of a sync fits in one millisecond, and what it changes would count as sent before. A real one takes
  // longer than that to reach the other device.
  await Future<void>.delayed(const Duration(milliseconds: 2));
  final changes = await client.collect(state['lastPush']!);
  await server.apply(changes);
  final now = await server.serve();
  final back = await server.collect(state['lastPull']!);
  await client.apply(back);
  await client.saveState(lastPull: now, lastPush: pushStart);
}

Future<void> tick() => Future.delayed(const Duration(milliseconds: 5));

void main() {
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

  test('a note written on the phone reaches the PC', () async {
    await phone.saveNote(title: 'Hello', body: 'from the phone');
    await tick();
    await roundTrip(a, s);
    await roundTrip(b, s);
    final notes = await pc.watchNotes().first;
    expect(notes.single.title, 'Hello');
  });

  test('starter city and calendars merge instead of doubling', () async {
    await roundTrip(a, s);
    await roundTrip(b, s);
    await roundTrip(a, s);
    expect((await phone.watchCities().first).length, 1);
    expect((await pc.watchCalendars().first).length, personalEdition ? 4 : 3);
    expect((await server.watchCalendars().first).length, personalEdition ? 4 : 3);
  });

  test('a renamed starter calendar wins over the untouched copies', () async {
    final work = (await phone.watchCalendars().first).firstWhere((c) => c.name == 'Work');
    await phone.saveCalendar(work.toCompanion(false).copyWith(name: const Value('Job')));
    await tick();
    await roundTrip(a, s);
    await roundTrip(b, s);
    expect((await pc.watchCalendars().first).map((c) => c.name), containsAll(['Personal', 'Job', 'Study']));
  });

  test('a deletion in any synced table reaches the other device', () async {
    for (final t in syncedTables) {
      final payload = {
        'rows': <String, Object?>{},
        'tombstones': [
          {'gid': 'gone-$t', 'tbl': t, 'at': SyncEngine.now()},
        ],
      };
      await a.apply(payload);
    }
    // With a row there to delete, in the tables that have no id of their own.
    await phone.setBudget('Food', 20000);
    await phone.setWorkDay(DateTime(2026, 12, 1), 'work');
    await tick();
    await roundTrip(a, s);
    await tick();
    await phone.setBudget('Food', null);
    await phone.setWorkDay(DateTime(2026, 12, 1), null);
    await tick();
    await roundTrip(a, s);
    expect(await server.watchBudgets().first, isEmpty);
    expect(await server.select(server.workDays).get(), isEmpty);
  });

  test('a space deleted on one device and renamed on another: its task is the same everywhere', () async {
    await roundTrip(a, s);
    await roundTrip(b, s);
    await tick();
    final job = (await phone.watchSpaces().first).firstWhere((x) => x.name == 'Job');
    await phone.addTodo('Fill in hours', spaceId: job.id);
    await tick();
    await roundTrip(a, s);
    await tick();
    await pc.deleteSpace((await pc.watchSpaces().first).firstWhere((x) => x.name == 'Job').id);
    await tick();
    await phone.customStatement("UPDATE spaces SET name = 'Work' WHERE id = ?", [job.id]);
    await tick();
    for (final e in [b, a, b, a]) {
      await roundTrip(e, s);
      await tick();
    }
    Future<String?> spaceOfTask(AppDatabase db) async =>
        (await db.customSelect('SELECT (SELECT gid FROM spaces WHERE id = t.space_id) AS g FROM todos t').getSingle())
            .read<String?>('g');
    for (final db in [server, phone, pc]) {
      expect((await db.watchSpaces().first).map((x) => x.name), contains('Work'));
    }
    expect({await spaceOfTask(server), await spaceOfTask(phone), await spaceOfTask(pc)}, hasLength(1));
  });

  test('deleting a calendar takes it off its space, on every device', () async {
    await roundTrip(a, s);
    await tick();
    final space = (await phone.watchSpaces().first).firstWhere((x) => x.calendarId != null);
    await phone.deleteCalendar(space.calendarId!);
    await tick();
    await roundTrip(a, s);
    for (final db in [phone, server]) {
      expect((await db.watchSpaces().first).firstWhere((x) => x.name == space.name).calendarId, isNull);
    }
  });

  test('a habit ticked on two devices ends under one id, also when one tick never reached the computer', () async {
    final habit = await phone.saveHabit(HabitsCompanion.insert(name: 'Read', color: 1));
    await tick();
    await roundTrip(a, s);
    await roundTrip(b, s);
    final day = DateTime(2026, 12, 4);
    Future<void> tickAs(AppDatabase db, int habitId, String gid) async {
      await db.setHabitDone(habitId, day, true);
      await db.customStatement('UPDATE habit_checks SET gid = ?', [gid]);
    }

    // The PC's tick has the id that wins, but counts as sent while the computer never got it.
    await tickAs(pc, (await pc.watchHabits().first).single.id, 'a-from-pc');
    await tick();
    await b.saveState(lastPush: SyncEngine.now());
    await tick();
    await tickAs(phone, habit, 'b-from-phone');
    await tick();
    for (final e in [a, b, b, a]) {
      await roundTrip(e, s);
      await tick();
    }
    for (final db in [server, phone, pc]) {
      final rows = await db.customSelect('SELECT gid FROM habit_checks').get();
      expect(rows.map((r) => r.read<String>('gid')), ['a-from-pc']);
    }
    // So unticking it on one takes it off everywhere.
    await phone.setHabitDone(habit, day, false);
    await tick();
    await roundTrip(a, s);
    await roundTrip(b, s);
    expect(await pc.select(pc.habitChecks).get(), isEmpty);
  });

  group('a space deleted on one device and changed later on another comes back', () {
    late int onServer, onPhone, onPc;
    Future<int> uni(AppDatabase db) async =>
        (await db.watchSpaces().first).firstWhere((x) => x.name.startsWith('University')).id;
    Future<void> item(AppDatabase db, int space, String title) =>
        db.saveSpaceItem(SpaceItemsCompanion.insert(spaceId: space, kind: 'note', title: Value(title)));
    Future<List<String>> items(AppDatabase db) async =>
        [for (final i in await db.watchSpaceItems(await uni(db)).first) i.title]..sort();
    Future<void> everyone() async {
      for (final e in [a, b, a, b, a]) {
        await tick();
        await roundTrip(e, s);
      }
      await tick();
    }

    setUp(() async {
      await item(phone, await uni(phone), 'Known to all');
      await everyone();
      (onServer, onPhone, onPc) = (await uni(server), await uni(phone), await uni(pc));
      // The phone deletes it while offline.
      await phone.deleteSpace(onPhone);
      await tick();
    });
    Future<void> changeOnPc() =>
        pc.customStatement("UPDATE spaces SET name = 'University, year 3' WHERE id = ?", [onPc]);

    test('with what the laptop had added to it, which the phone never knew', () async {
      await item(server, onServer, 'Added on the laptop');
      await tick();
      await roundTrip(b, s);
      await tick();
      await changeOnPc();
      await everyone();
      // What was deleted on purpose stays deleted; what only went along is back everywhere.
      for (final db in [server, phone, pc]) {
        expect(await items(db), ['Added on the laptop']);
      }
    });

    test('with what another phone had added to it, and its newest text', () async {
      await item(pc, onPc, 'Draft');
      await tick();
      await roundTrip(b, s);
      await tick();
      await roundTrip(a, s);
      await tick();
      await changeOnPc();
      await pc.customStatement("UPDATE space_items SET title = 'Final' WHERE title = 'Draft'");
      await everyone();
      for (final db in [server, phone, pc]) {
        expect(await items(db), ['Final']);
      }
    });

    test('also when the one who added it was offline all along', () async {
      await roundTrip(a, s);
      await tick();
      // The PC does not know yet that the space is gone on the laptop.
      await item(pc, onPc, 'Offline idea');
      await tick();
      await roundTrip(b, s);
      await tick();
      // Brought back on the phone.
      await phone.bringBack((await phone.recentlyDeleted()).singleWhere((d) => d.tbl == 'spaces'));
      await everyone();
      for (final db in [server, phone, pc]) {
        expect(await items(db), ['Known to all', 'Offline idea']);
      }
    });
  });

  test('later edit wins and deletes propagate', () async {
    final id = await phone.saveNote(title: 'Draft', body: '');
    await tick();
    await roundTrip(a, s);
    await roundTrip(b, s);
    final onPc = (await pc.watchNotes().first).single;

    await tick();
    await phone.saveNote(id: id, title: 'Phone edit', body: '');
    await tick();
    await pc.saveNote(id: onPc.id, title: 'PC edit', body: '');
    await tick();
    await roundTrip(a, s);
    await roundTrip(b, s);
    await roundTrip(a, s);
    expect((await phone.watchNotes().first).single.title, 'PC edit');
    expect((await server.watchNotes().first).single.title, 'PC edit');

    await tick();
    await pc.deleteNote(onPc.id);
    await tick();
    await roundTrip(b, s);
    await roundTrip(a, s);
    expect(await phone.watchNotes().first, isEmpty);
    expect(await server.watchNotes().first, isEmpty);
  });

  test('events keep their calendar across devices', () async {
    final cal = await phone.saveCalendar(CalendarsCompanion.insert(name: 'Trips', color: 0xFF000000));
    await phone.saveEvent(
      EventsCompanion.insert(
        calendarId: cal,
        title: 'Flight',
        start: DateTime(2026, 11, 1, 9),
        end: DateTime(2026, 11, 1, 12),
      ),
    );
    await tick();
    await roundTrip(a, s);
    await roundTrip(b, s);
    final cals = await pc.watchCalendars().first;
    final trips = cals.firstWhere((c) => c.name == 'Trips');
    final ev = await pc.watchEventsBetween(DateTime(2026, 10, 1), DateTime(2026, 12, 1)).first;
    expect(ev.single.calendarId, trips.id);
  });

  test('applied rows are not sent back by the client', () async {
    await server.saveNote(title: 'From server', body: '');
    await tick();
    await roundTrip(a, s);
    final changes = await a.collect((await a.state())['lastPush']!);
    final rows = changes['rows'] as Map;
    expect(rows['notes'], isNull);
  });

  test('feed events stay local', () async {
    final cal = await phone.saveCalendar(
      CalendarsCompanion.insert(name: 'Proton', color: 0xFF000000, icsUrl: const Value('https://x/y.ics')),
    );
    await phone.replaceFeedEvents(cal, [
      EventsCompanion.insert(
        calendarId: cal,
        title: 'Feed',
        start: DateTime(2026, 11, 2),
        end: DateTime(2026, 11, 2, 1),
        uid: const Value('u1'),
      ),
    ]);
    await tick();
    await roundTrip(a, s);
    final ev = await server.watchEventsBetween(DateTime(2026, 10, 1), DateTime(2026, 12, 1)).first;
    expect(ev, isEmpty);
    expect((await server.watchCalendars().first).any((c) => c.icsUrl == 'https://x/y.ics'), isTrue);
  });

  group('the same thing made on two devices', () {
    const key = 'sub:rent:2026-12-01';

    /// The same recurring payment, booked by a device on its own.
    Future<void> book(AppDatabase db, {String category = 'Housing'}) => db
        .into(db.entries)
        .insert(
          EntriesCompanion.insert(
            amountCents: 50000,
            kind: EntryKind.expense,
            category: category,
            date: DateTime(2026, 12),
            importKey: const Value(key),
          ),
        );

    Future<(String, String)> entry(AppDatabase db) async {
      final r = await db.customSelect('SELECT gid, category FROM entries').getSingle();
      return (r.read<String>('gid'), r.read<String>('category'));
    }

    Future<void> setGid(AppDatabase db, String gid) => db.customStatement('UPDATE entries SET gid = ?', [gid]);

    // Whichever device happens to hold the id that stays.
    for (final (onPhone, onServer) in [('aaa', 'bbb'), ('bbb', 'aaa')]) {
      test('becomes one row with one id, newest edit kept (phone $onPhone, server $onServer)', () async {
        await book(phone, category: 'Old');
        await setGid(phone, onPhone);
        await tick();
        await book(server, category: 'New');
        await setGid(server, onServer);
        await tick();
        await book(pc, category: 'Old');
        await setGid(pc, 'ccc');
        await tick();
        await pc.customStatement("UPDATE entries SET category = 'Newest'");
        await tick();
        await roundTrip(a, s);
        expect(await entry(phone), ('aaa', 'New'));
        expect(await entry(server), ('aaa', 'New'));
        await roundTrip(b, s);
        await tick();
        await roundTrip(a, s);
        for (final db in [phone, server, pc]) {
          expect(await entry(db), ('aaa', 'Newest'));
        }
      });

      test('then edits and deletes reach the other device (phone $onPhone, server $onServer)', () async {
        await book(phone);
        await setGid(phone, onPhone);
        await book(server);
        await setGid(server, onServer);
        await tick();
        await roundTrip(a, s);
        await tick();
        await phone.customStatement("UPDATE entries SET category = 'Edited'");
        await tick();
        await roundTrip(a, s);
        expect((await entry(server)).$2, 'Edited');
        await tick();
        await server.customStatement('DELETE FROM entries');
        await tick();
        await roundTrip(a, s);
        expect(await phone.select(phone.entries).get(), isEmpty);
      });

      test('a mismatch from before is healed by one full check (phone $onPhone, server $onServer)', () async {
        await book(phone);
        await setGid(phone, onPhone);
        await book(server);
        await setGid(server, onServer);
        await tick();
        // Both sides already think this row was sent and received.
        await a.saveState(lastPull: SyncEngine.now(), lastPush: SyncEngine.now());
        await tick();
        await roundTrip(a, s);
        expect((await entry(phone)).$1, isNot((await entry(server)).$1));

        expect(await a.recheckOnce(), isTrue);
        await roundTrip(a, s);
        expect((await entry(phone)).$1, 'aaa');
        expect((await entry(server)).$1, 'aaa');
        expect(await a.recheckOnce(), isFalse, reason: 'only once');
      });
    }

    test('a full check does not bring deleted things back', () async {
      final id = await phone.saveNote(title: 'Gone', body: '');
      await tick();
      await roundTrip(a, s);
      await roundTrip(b, s);
      await tick();
      await phone.deleteNote(id);
      await tick();
      await roundTrip(a, s);
      await b.recheckOnce();
      await roundTrip(b, s);
      await a.recheckOnce();
      await roundTrip(a, s);
      for (final db in [phone, server, pc]) {
        expect(await db.watchNotes().first, isEmpty);
      }
    });

    test('an edit made while the answer was on its way is kept and sent', () async {
      await book(phone, category: 'Mine');
      await setGid(phone, 'bbb');
      await tick();
      await book(server, category: 'Theirs');
      await setGid(server, 'aaa');
      final answer = await s.collect(0);
      await tick();
      await phone.customStatement("UPDATE entries SET category = 'Just now'");
      await tick();
      final before = SyncEngine.now();
      await tick();
      await a.apply(answer);
      expect(await entry(phone), ('aaa', 'Just now'));
      await a.saveState(lastPush: before);
      await tick();
      await roundTrip(a, s);
      expect(await entry(server), ('aaa', 'Just now'));
    });

    test('a habit ticked on both devices is one tick', () async {
      final habit = await phone.into(phone.habits).insert(HabitsCompanion.insert(name: 'Walk', color: 0xFF000000));
      await tick();
      await roundTrip(a, s);
      final there = (await server.select(server.habits).get()).single.id;
      await phone.into(phone.habitChecks).insert(HabitChecksCompanion.insert(habitId: habit, day: '2026-12-19'));
      await server.into(server.habitChecks).insert(HabitChecksCompanion.insert(habitId: there, day: '2026-12-19'));
      await tick();
      await roundTrip(a, s);
      Future<String> gid(AppDatabase db) async =>
          (await db.customSelect('SELECT gid FROM habit_checks').getSingle()).read<String>('gid');
      expect(await gid(phone), await gid(server));
    });
  });
}

// Random changes on three devices that sync in any order: nothing may fail, stay behind or end up different.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, Variable, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/recently_deleted.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_schema.dart';
// ignore: depend_on_referenced_packages, drift brings it; only for [AllowedArgumentCount].
import 'package:sqlite3/sqlite3.dart' show AllowedArgumentCount;

import 'sync_test.dart' show roundTrip;

/// How many random stories to play; more with STRESS=400, and others with STRESS_FROM=400.
final _stories = int.tryParse(Platform.environment['STRESS'] ?? '') ?? 25;
final _from = int.tryParse(Platform.environment['STRESS_FROM'] ?? '') ?? 0;

const _tables = [
  'todos',
  'notes',
  'spaces',
  'space_items',
  'calendars',
  'events',
  'habits',
  'habit_checks',
  'entries',
  'subscriptions',
  'budgets',
  'work_days',
  'shopping_items',
  'savings_goals',
  'savings_moves',
];

/// A database whose sync ids come from [r], so the same story can be played again.
NativeDatabase _repeatable(Random r) => NativeDatabase.memory(
  setup: (raw) => raw.createFunction(
    functionName: 'randomblob',
    argumentCount: const AllowedArgumentCount(1),
    // The sync triggers call it.
    directOnly: false,
    function: (args) => Uint8List.fromList([for (var i = 0; i < (args[0]! as int); i++) r.nextInt(256)]),
  ),
);

class _Device {
  _Device(this.name, this.db) : engine = SyncEngine(db);
  final String name;
  final AppDatabase db;
  final SyncEngine engine;

  Future<int?> any(String table, Random r) async {
    final rows = await db.customSelect('SELECT id FROM $table ORDER BY gid').get();
    return rows.isEmpty ? null : rows[r.nextInt(rows.length)].read<int>('id');
  }

  /// One random change, as a person would make it. Returns what it was.
  Future<String> change(Random r, int n) async {
    final day = DateTime(2026, 12, 1 + r.nextInt(5));
    switch (r.nextInt(22)) {
      case 0:
        await db.addTodo('task $n', spaceId: await any('spaces', r));
        return 'add task $n';
      case 1:
        final id = await any('todos', r);
        if (id != null) await db.customStatement('UPDATE todos SET title = ? WHERE id = ?', ['edited $n', id]);
        return 'edit task';
      case 2:
        final id = await any('todos', r);
        if (id != null) await db.deleteTodo(id);
        return 'delete task';
      case 3:
        final id = await any('todos', r);
        if (id != null) await db.setTodoDone(id, r.nextBool());
        return 'tick task';
      case 4:
        await db.saveNote(title: 'note $n', body: 'x');
        return 'add note $n';
      case 5:
        final id = await any('notes', r);
        if (id != null) await (r.nextBool() ? db.deleteNote(id) : db.setNoteArchived(id, r.nextBool()));
        return 'delete or archive note';
      case 6:
        await db.saveSpace(SpacesCompanion.insert(name: 'space $n', color: 1));
        return 'add space $n';
      case 7:
        final id = await any('spaces', r);
        if (id != null) await db.deleteSpace(id);
        return 'delete space';
      case 8 || 9:
        final id = await any('spaces', r);
        if (id != null) {
          await db.saveSpaceItem(SpaceItemsCompanion.insert(spaceId: id, kind: 'note', title: Value('item $n')));
        }
        return 'add item $n';
      case 10:
        await db.saveCalendar(CalendarsCompanion.insert(name: 'cal $n', color: 1));
        return 'add calendar $n';
      case 11:
        final id = await any('calendars', r);
        if (id != null) await db.deleteCalendar(id);
        return 'delete calendar';
      case 12 || 13:
        final cal = await db.ownCalendar(await any('calendars', r));
        await db.saveEvent(EventsCompanion.insert(calendarId: cal.id, title: 'event $n', start: day, end: day));
        return 'add event $n';
      case 14:
        await db.saveHabit(HabitsCompanion.insert(name: 'habit $n', color: 1));
        return 'add habit $n';
      case 15:
        final id = await any('habits', r);
        if (id != null) await db.setHabitDone(id, day, r.nextInt(3) > 0);
        return 'tick habit';
      case 16:
        final id = await any('habits', r);
        if (id != null && r.nextBool()) await db.deleteHabit(id);
        return 'delete habit';
      case 17:
        // The same booking made on several devices.
        final key = 'due-${r.nextInt(6)}';
        final known = await db
            .customSelect('SELECT id FROM entries WHERE import_key = ?', variables: [Variable.withString(key)])
            .get();
        if (known.isEmpty) {
          await db.addEntry(
            EntriesCompanion.insert(
              amountCents: n,
              kind: EntryKind.expense,
              category: 'Food',
              date: day,
              importKey: Value(key),
            ),
          );
        } else {
          await db.customStatement('UPDATE entries SET amount_cents = ? WHERE import_key = ?', [n, key]);
        }
        return 'book $key';
      case 18:
        final id = await any('entries', r);
        if (id != null) await db.deleteEntry(id);
        return 'delete entry';
      case 19:
        await db.setBudget('cat ${r.nextInt(3)}', r.nextBool() ? n + 1 : null);
        await db.setWorkDay(day, r.nextBool() ? 'work' : null);
        return 'budget and work day';
      case 20:
        final goal = await db.saveGoal(SavingsGoalsCompanion.insert(name: 'goal $n', targetCents: 100, color: 1));
        await db.addMove(goal, 10);
        return 'add goal $n';
      default:
        final gone = await db.recentlyDeleted();
        if (gone.isNotEmpty) await db.bringBack(gone[r.nextInt(gone.length)]);
        return 'bring back';
    }
  }

  /// What a person sees, by sync id, with links as sync ids too.
  Future<Map<String, String>> content() async {
    final out = <String, String>{};
    for (final t in _tables) {
      final links = syncForeignKeys[t] ?? const <String, String>{};
      for (final row in await db.customSelect('SELECT * FROM $t').get()) {
        final m = Map.of(row.data)
          ..remove('id')
          ..remove('srv');
        for (final MapEntry(key: column, value: parent) in links.entries) {
          final id = m[column];
          if (id == null) continue;
          final p = await db
              .customSelect('SELECT gid FROM $parent WHERE id = ?', variables: [Variable.withInt(id as int)])
              .getSingleOrNull();
          m[column] = p?.data['gid'] ?? 'NOTHING';
        }
        out['$t ${m.remove('gid')}'] = '$m';
      }
    }
    return out;
  }
}

void main() {
  personalEdition = false;
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('$_stories random stories on three devices end the same everywhere', () async {
    final problems = <String>[];
    Future<void> play(int seed) async {
      final r = Random(seed);
      final devices = [
        for (final n in ['laptop', 'phone', 'pc']) _Device(n, AppDatabase(_repeatable(Random('$seed $n'.hashCode)))),
      ];
      final [laptop, phone, pc] = devices;
      await laptop.engine.setRole('server');
      await phone.engine.setRole('client');
      await pc.engine.setRole('client');
      final story = <String>[];
      Future<void> sync(_Device d) async {
        story.add('${d.name} syncs');
        await Future<void>.delayed(const Duration(milliseconds: 2));
        await roundTrip(d.engine, laptop.engine);
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }

      try {
        await sync(phone);
        await sync(pc);
        for (var n = 0; n < 40; n++) {
          if (r.nextInt(4) == 0) {
            await sync(r.nextBool() ? phone : pc);
          } else {
            final d = devices[r.nextInt(3)];
            story.add('${d.name}: ${await d.change(r, n)}');
            // Two edits in the same millisecond have no order.
            await Future<void>.delayed(const Duration(milliseconds: 2));
          }
        }
        for (var i = 0; i < 3; i++) {
          await sync(phone);
          await sync(pc);
        }
        final base = await laptop.content();
        for (final d in [phone, pc]) {
          final other = await d.content();
          for (final k in {...base.keys, ...other.keys}) {
            if (base[k] != other[k]) problems.add('seed $seed ${d.name} $k\n  laptop ${base[k]}\n  here   ${other[k]}');
          }
        }
        for (final d in devices) {
          for (final MapEntry(:key, :value) in (await d.content()).entries) {
            if (value.contains('NOTHING')) problems.add('seed $seed ${d.name} $key points at nothing: $value');
          }
        }
      } catch (e) {
        problems.add(
          'seed $seed failed: ${'$e'.split('\n').take(3).join(' ')}\n  ${story.reversed.take(4).join(' < ')}',
        );
      } finally {
        // Playing one story again (STRESS=1 STRESS_FROM=its number): tell it.
        if (_stories == 1) printOnFailure(story.join('\n'));
        for (final d in devices) {
          await d.db.close();
        }
      }
    }

    // Each story has its own databases, so several can go at once: most of the time is waiting for the clock.
    for (var first = 0; first < _stories; first += 20) {
      await Future.wait([for (var seed = first; seed < min(first + 20, _stories); seed++) play(_from + seed)]);
    }
    // One example of each kind, so a rare one is not hidden behind a common one.
    final kinds = <String, List<String>>{};
    for (final p in problems) {
      final words = p.split(' ');
      final kind = words.length > 3 && words[2] != 'failed:' ? words[3] : 'failed';
      (kinds[p.contains('points at nothing') ? '$kind points at nothing' : kind] ??= []).add(p);
    }
    expect(
      problems,
      isEmpty,
      reason: kinds.entries.map((k) => '${k.value.length} x ${k.key}: ${k.value.first}').join('\n'),
    );
  }, timeout: Timeout(Duration(minutes: 5 + _stories ~/ 25)));
}

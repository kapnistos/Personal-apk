import 'dart:convert';

import 'package:drift/drift.dart';

import 'db/database.dart';
import 'db/deleted_tables.dart';
import 'format.dart';
import 'sync/sync_schema.dart';

/// How long something deleted can still be brought back.
const keepDeletedDays = 30;

/// From this many at once, deletions that arrive through sync get a safety copy and a note in Settings.
const bigDeletionFrom = 10;

/// Holds the last big deletion that came in through sync, until it has been seen. This device's own memory.
const bigDeletionKey = 'device.deleted.big';

/// Things that went away together with the thing they belong to: they are not listed, and come back with it.
const deletedParents = {
  'events': ('calendar_id', 'calendars'),
  'space_items': ('space_id', 'spaces'),
  'habit_checks': ('habit_id', 'habits'),
  'savings_moves': ('goal_id', 'savings_goals'),
};

/// Never listed by themselves: a habit that was unticked, or a move of a savings goal, means nothing alone.
const deletedOnlyWithParent = {'habit_checks', 'savings_moves'};

/// Deleted within this time of each other counts as deleted together.
const _together = 60 * 1000;

/// What a deleted thing is called in the list.
String deletedKind(String table, Map<String, Object?> row) => switch (table) {
  'todos' => row['done'] == 1 ? 'Finished task' : 'Task',
  'notes' => 'Note',
  'events' => 'Event',
  'calendars' => 'Calendar',
  'shopping_items' => 'Shopping',
  'spaces' => 'Space',
  'space_items' => 'Saved in a space',
  'habits' => 'Habit',
  'entries' => 'Wallet entry',
  'subscriptions' => 'Recurring payment',
  'savings_goals' => 'Goal',
  'holdings' => 'Investment',
  'applications' => 'Internship',
  'accounts' => 'Account',
  _ => 'Item',
};

/// The heading it is listed under.
String deletedGroup(String table, Map<String, Object?> row) =>
    table == 'todos' && row['done'] == 1 ? 'Finished tasks' : deletedGroupNames[table] ?? 'Other';

const deletedGroupNames = {
  'todos': 'Tasks',
  'notes': 'Notes',
  'events': 'Events',
  'calendars': 'Calendars',
  'shopping_items': 'Shopping',
  'spaces': 'Spaces',
  'space_items': 'In spaces',
  'habits': 'Habits',
  'entries': 'Wallet',
  'subscriptions': 'Recurring',
  'savings_goals': 'Goals',
  'holdings': 'Investments',
  'applications': 'Internships',
  'accounts': 'Accounts',
};

extension RecentlyDeleted on AppDatabase {
  static int _ms() => DateTime.now().millisecondsSinceEpoch;

  /// A delete anywhere writes to [deletedItems] in a trigger, which drift can't see, so the list also follows the
  /// tables the rows come from.
  Set<ResultSetImplementation> get _deletedSources => {
    deletedItems,
    for (final t in allTables)
      if (deletedLabels.containsKey(t.actualTableName)) t,
  };

  /// Everything that can still be brought back, newest first, without the parts that go with a bigger thing.
  Stream<List<DeletedItem>> watchRecentlyDeleted() => customSelect(
    'SELECT * FROM deleted_items WHERE at > ? ORDER BY at DESC, id DESC',
    variables: [Variable.withInt(addDays(DateTime.now(), -keepDeletedDays).millisecondsSinceEpoch)],
    readsFrom: _deletedSources,
  ).watch().map((rows) => _withoutParts([for (final r in rows) deletedItems.map(r.data)]));

  Future<List<DeletedItem>> recentlyDeleted() => watchRecentlyDeleted().first;

  List<DeletedItem> _withoutParts(List<DeletedItem> all) {
    final whole = <(String, int), List<int>>{};
    for (final d in all) {
      (whole[(d.tbl, d.rowNumber)] ??= []).add(d.at);
    }
    return [
      for (final d in all)
        if (!deletedOnlyWithParent.contains(d.tbl) && !_wentWith(d, whole)) d,
    ];
  }

  bool _wentWith(DeletedItem d, Map<(String, int), List<int>> whole) {
    final parent = deletedParents[d.tbl];
    if (parent == null) return false;
    final id = (jsonDecode(d.data) as Map)[parent.$1];
    return id is int && (whole[(parent.$2, id)] ?? const []).any((at) => (at - d.at).abs() <= _together);
  }

  /// Puts [d] back as the same thing it was, with everything that was deleted together with it. Sync takes it to the
  /// other devices as a new change, which beats the deletion there. Returns false when that can't be done.
  Future<bool> bringBack(DeletedItem d) async {
    final ok = await transaction(() => _bringBack(d));
    notifyUpdates({TableUpdate.onTable(deletedItems), for (final t in deletedLabels.keys) TableUpdate(t)});
    return ok;
  }

  /// Brings back all of [items]; returns how many came back.
  Future<int> bringBackAll(Iterable<DeletedItem> items) async {
    // Calendars and spaces first, so what was in them finds them again.
    final order = deletedLabels.keys.toList();
    int rank(String t) => deletedParents.values.any((p) => p.$2 == t) ? -1 : order.indexOf(t);
    final sorted = items.toList()..sort((a, b) => rank(a.tbl).compareTo(rank(b.tbl)));
    var back = 0;
    await transaction(() async {
      for (final d in sorted) {
        if (await _bringBack(d)) back++;
      }
    });
    notifyUpdates({TableUpdate.onTable(deletedItems), for (final t in deletedLabels.keys) TableUpdate(t)});
    return back;
  }

  /// Undo of [bringBackAll]: deletes [items] again, with what came back with them.
  Future<void> deleteAgain(Iterable<DeletedItem> items) async {
    await transaction(() async {
      for (final d in items) {
        for (final MapEntry(key: child, value: link) in deletedParents.entries) {
          if (link.$2 != d.tbl) continue;
          await customStatement('DELETE FROM "$child" WHERE ${link.$1} = (SELECT id FROM "${d.tbl}" WHERE gid = ?)', [
            d.gid,
          ]);
        }
        await customStatement('DELETE FROM "${d.tbl}" WHERE gid = ?', [d.gid]);
      }
    });
    notifyUpdates({TableUpdate.onTable(deletedItems), for (final t in deletedLabels.keys) TableUpdate(t)});
  }

  /// Runs [job] and returns what it deleted, for an Undo with [bringBackAll].
  Future<List<DeletedItem>> deletedBy(Future<void> Function() job) => transaction(() async {
    final before = (await customSelect(
      'SELECT coalesce(max(id), 0) AS n FROM deleted_items',
    ).getSingle()).read<int>('n');
    await job();
    return (select(deletedItems)..where((x) => x.id.isBiggerThanValue(before))).get();
  });

  Future<bool> _bringBack(DeletedItem d) async {
    if (!deletedLabels.containsKey(d.tbl)) return false;
    final still = await (select(deletedItems)..where((x) => x.id.equals(d.id))).getSingleOrNull();
    // Already back, as part of something else or through sync.
    if (still == null) return await _exists(d.tbl, 'gid', d.gid);
    final row = (jsonDecode(d.data) as Map).cast<String, Object?>()
      // Stamped again by the sync triggers: coming back is the newest change there is.
      ..remove('modified')
      ..remove('srv');
    final columns = {for (final c in await customSelect('PRAGMA table_info("${d.tbl}")').get()) c.read<String>('name')};
    row.removeWhere((k, _) => !columns.contains(k));

    for (final MapEntry(key: col, value: parent) in (syncForeignKeys[d.tbl] ?? const <String, String>{}).entries) {
      final id = row[col];
      if (id == null || await _exists(parent, 'id', id)) continue;
      row[col] = await _parentFor(d.tbl, parent, id as int);
      if (row[col] == null && syncRequiredKeys[d.tbl] == col) return false;
    }
    if (await _exists(d.tbl, 'id', row['id'])) row.remove('id');
    final keys = row.keys.toList();
    // Ignored when the same thing is here already under another id (a bank entry that was read again).
    final id = await customInsert(
      'INSERT OR IGNORE INTO "${d.tbl}" (${keys.map((k) => '"$k"').join(', ')}) '
      'VALUES (${List.filled(keys.length, '?').join(', ')})',
      variables: [for (final k in keys) _value(row[k])],
    );
    // Refused for another reason: it stays in the list rather than being lost.
    if (!await _exists(d.tbl, 'gid', d.gid) && !await _exists('entries', 'import_key', row['import_key'])) return false;
    if (d.gid != null) await customStatement('DELETE FROM sync_tombstones WHERE gid = ?', [d.gid]);
    await (delete(deletedItems)..where((x) => x.id.equals(d.id))).go();

    for (final MapEntry(key: child, value: link) in deletedParents.entries) {
      if (link.$2 != d.tbl) continue;
      for (final part in await _partsOf(d, child, link.$1)) {
        final data = (jsonDecode(part.data) as Map)..[link.$1] = row['id'] ?? id;
        await _bringBack(part.copyWith(data: jsonEncode(data)));
      }
    }
    return true;
  }

  /// The parts of [d] in the table [child] that were deleted together with it.
  Future<List<DeletedItem>> _partsOf(DeletedItem d, String child, String column) async => [
    for (final r in await customSelect(
      'SELECT * FROM deleted_items WHERE tbl = ? AND abs(at - ?) <= $_together '
      "AND json_extract(data, '\$.$column') = ?",
      variables: [Variable.withString(child), Variable.withInt(d.at), Variable.withInt(d.rowNumber)],
    ).get())
      deletedItems.map(r.data),
  ];

  /// What [id] in [parent] is now: brought back too when it was deleted as well, else a place that always exists.
  Future<int?> _parentFor(String table, String parent, int id) async {
    final gone =
        await (select(deletedItems)
              ..where((x) => x.tbl.equals(parent) & x.rowNumber.equals(id))
              ..orderBy([(x) => OrderingTerm.desc(x.at)])
              ..limit(1))
            .getSingleOrNull();
    if (gone != null && await _bringBack(gone)) {
      final r = await customSelect(
        'SELECT id FROM "$parent" WHERE gid = ?',
        variables: [_value(gone.gid)],
      ).getSingleOrNull();
      if (r != null) return r.read<int>('id');
    }
    return table == 'events' ? (await ownCalendar()).id : null;
  }

  Future<bool> _exists(String table, String column, Object? value) async =>
      value != null &&
      await customSelect('SELECT 1 FROM "$table" WHERE "$column" = ?', variables: [_value(value)]).getSingleOrNull() !=
          null;

  static Variable _value(Object? v) => switch (v) {
    null => const Variable(null),
    final int i => Variable.withInt(i),
    final double d => Variable.withReal(d),
    final bool b => Variable.withBool(b),
    _ => Variable.withString('$v'),
  };

  /// Forgets [d] and its parts now, so it can't be brought back.
  Future<void> forgetDeleted(DeletedItem d) => transaction(() async {
    for (final MapEntry(key: child, value: link) in deletedParents.entries) {
      if (link.$2 != d.tbl) continue;
      for (final part in await _partsOf(d, child, link.$1)) {
        await (delete(deletedItems)..where((x) => x.id.equals(part.id))).go();
      }
    }
    await (delete(deletedItems)..where((x) => x.id.equals(d.id))).go();
  });

  Future<void> forgetAllDeleted() => delete(deletedItems).go();

  /// Forgets what is older than [keepDeletedDays]. Runs after start-up.
  Future<int> forgetOldDeleted({DateTime? now}) =>
      (delete(deletedItems)..where(
            (x) => x.at.isSmallerThanValue(addDays(now ?? DateTime.now(), -keepDeletedDays).millisecondsSinceEpoch),
          ))
          .go();

  /// How many things here the [tombstones] of another device would delete. Clearing finished tasks or the basket is
  /// everyday tidying, so ticked ones don't count.
  Future<int> countDeletions(List<Object?> tombstones) async {
    var n = 0;
    for (final raw in tombstones) {
      final m = (raw as Map).cast<String, Object?>();
      final t = m['tbl'];
      if (deletedOnlyWithParent.contains(t) || !deletedLabels.containsKey(t)) continue;
      final hit = await customSelect(
        'SELECT 1 FROM "$t" WHERE gid = ? AND modified <= ?'
        '${t == 'todos' || t == 'shopping_items' ? ' AND done = 0' : ''}',
        variables: [Variable.withString('${m['gid']}'), Variable.withInt((m['at'] as num).toInt())],
      ).getSingleOrNull();
      if (hit != null) n++;
    }
    return n;
  }

  Future<void> noteBigDeletion(int count) => writeSetting(bigDeletionKey, jsonEncode({'count': count, 'at': _ms()}));
}

/// The last big deletion through sync that has not been looked at: how many, and when.
({int count, DateTime at})? readBigDeletion(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final m = jsonDecode(raw) as Map;
    final at = DateTime.fromMillisecondsSinceEpoch((m['at'] as num).toInt());
    // Past this, nothing is left to bring back.
    if (daysBetween(at, DateTime.now()) >= keepDeletedDays) return null;
    return (count: (m['count'] as num).toInt(), at: at);
  } catch (_) {
    return null;
  }
}

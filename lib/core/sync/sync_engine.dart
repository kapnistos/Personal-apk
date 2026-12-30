import 'dart:convert';

import 'package:drift/drift.dart';

import '../db/database.dart';
import 'sync_schema.dart';

/// Set once this device compared everything with the server (see [SyncEngine.recheckOnce]).
const syncRecheckedKey = 'device.sync.rechecked';

/// The name a computer gives its own database, and on a client, the computer its sync state belongs to
/// (see [SyncEngine.meet]).
const syncIdKey = 'device.sync.id';
const syncWithKey = 'device.sync.with';

/// Something that went away with the [parent] it belongs to, as it was.
typedef _Part = ({String table, String gid, String column, String parent, String parentGid, Map<String, Object?> row});

/// When a row was deleted here and when it was last edited, null for never. [row] is the whole row, if it was read.
typedef _Here = ({int? gone, int? modified, Map<String, Object?>? row});

/// Reads local changes and applies remote ones. Shared by the server and the client.
class SyncEngine {
  SyncEngine(this.db);
  final AppDatabase db;

  static int now() => DateTime.now().millisecondsSinceEpoch;

  /// Runs at every start, so it only writes when the role is another one.
  Future<void> setRole(String role) =>
      db.customStatement('UPDATE sync_state SET role = ? WHERE id = 1 AND role IS NOT ?', [role, role]);

  Future<Map<String, int>> state() async {
    final r = await db.customSelect('SELECT last_pull, last_push FROM sync_state WHERE id = 1').getSingle();
    return {'lastPull': r.read<int>('last_pull'), 'lastPush': r.read<int>('last_push')};
  }

  Future<void> saveState({int? lastPull, int? lastPush}) async {
    if (lastPull != null) await db.customStatement('UPDATE sync_state SET last_pull = ? WHERE id = 1', [lastPull]);
    if (lastPush != null) await db.customStatement('UPDATE sync_state SET last_push = ? WHERE id = 1', [lastPush]);
  }

  /// Makes the next sync compare everything once, instead of only what changed since the last one. Rows that two
  /// devices had each made before sync could join them stay apart otherwise, as both count as sent already.
  /// Returns whether it was still to do.
  Future<bool> recheckOnce() async {
    if ((await db.readSettings())[syncRecheckedKey] != null) return false;
    // Together, or a phone that closes the app in between would never do it.
    await db.transaction(() async {
      await db.writeSetting(syncRecheckedKey, '1');
      await saveState(lastPull: 0, lastPush: 0);
    });
    return true;
  }

  /// What this database is called when it is the server. Made once; a reinstalled computer gets another one.
  Future<String> serverId() => db.transaction(() async {
    final have = (await db.readSettings())[syncIdKey];
    if (have != null) return have;
    final id = (await db.customSelect('SELECT lower(hex(randomblob(16))) AS id').getSingle()).read<String>('id');
    await db.writeSetting(syncIdKey, id);
    return id;
  });

  /// Remembers which computer answered: its [id] (null from an older version) and a [mark] of the sync key. "Sent up
  /// to here" only means something with the same computer: another one, or the same after a reinstall, would never
  /// hear of anything older. So true when it is another one, and the next sync then sends and asks for everything,
  /// also what came from the old computer.
  Future<bool> meet({required String? id, required String mark}) => db.transaction(() async {
    final [knownId, knownMark] = ((await db.readSettings())[syncWithKey] ?? '|').split('|');
    // An answer without a name says nothing about which computer it is, so the name it had stays known.
    final now = '${id ?? (mark == knownMark ? knownId : '')}|$mark';
    if (now == '$knownId|$knownMark') return false;
    await db.writeSetting(syncWithKey, now);
    final other = id != null && knownId.isNotEmpty ? id != knownId : knownMark.isNotEmpty && mark != knownMark;
    if (other) await saveState(lastPull: 0, lastPush: _everything);
    return other;
  });

  /// Before every row, also the ones that came by sync on a client (they have `srv` 0).
  static const _everything = -1;

  /// The time to give a device with an answer: it asks for what changed after it the next time. Never earlier than the
  /// one before, and what is written here from now on comes after it (see [syncSrvNow]), whatever the clock does.
  /// A client uses it the same way for up to where it sends its own changes.
  Future<int> serve() => db.transaction(() async {
    final now = (await db.customSelect('SELECT $syncSrvNow AS n').getSingle()).read<int>('n');
    await db.customStatement('INSERT OR REPLACE INTO settings ("key", value) VALUES (?, ?)', [syncServedKey, '$now']);
    return now;
  });

  Future<List<String>> _columns(String table) async {
    final rows = await db.customSelect('PRAGMA table_info($table)').get();
    return rows.map((r) => r.read<String>('name')).toList();
  }

  /// Which rows of [t] go to other devices.
  static String _travels(String t) => [
    'gid IS NOT NULL',
    if (syncLocalOnly[t] != null) 'NOT (${syncLocalOnly[t]})',
    if (syncNotSent[t] != null) 'NOT (${syncNotSent[t]})',
  ].join(' AND ');

  /// Whether [collect] would find anything after [since]. With [sendable] only what an answer given now would cover:
  /// after the clock was set back, a row from before can lie ahead of it, and would count as news again after every
  /// sync until the clock gets there.
  Future<bool> hasNews(int since, {bool sendable = false}) async {
    final until = sendable
        ? (await db.customSelect('SELECT $syncSrvNow AS n').getSingle()).read<int>('n')
        : 0x7fffffffffffffff;
    final found = await db
        .customSelect(
          [
            'SELECT 1 WHERE EXISTS (SELECT 1 FROM sync_tombstones WHERE srv > ?1 AND srv <= ?2)',
            for (final t in syncedTables) 'EXISTS (SELECT 1 FROM $t WHERE srv > ?1 AND srv <= ?2 AND ${_travels(t)})',
          ].join(' OR '),
          variables: [Variable.withInt(since), Variable.withInt(until)],
        )
        .get();
    return found.isNotEmpty;
  }

  /// Everything this database changed after [since] (its own clock).
  Future<Map<String, dynamic>> collect(int since) async {
    // Many rows share a few parents (a calendar, a space).
    final gids = <(String, int), String?>{};
    final tables = <String, List<Map<String, Object?>>>{};
    // Most syncs carry one or two tables. One question finds which, instead of one per table.
    final news = {
      for (final r
          in await db
              .customSelect(
                [for (final t in syncedTables) "SELECT '$t' AS t WHERE EXISTS (SELECT 1 FROM $t WHERE srv > ?1)"]
                    .join(' UNION ALL '),
                variables: [Variable.withInt(since)],
              )
              .get())
        r.read<String>('t'),
    };
    for (final t in syncedTables) {
      if (!news.contains(t)) continue;
      final rows = await db
          .customSelect('SELECT * FROM $t WHERE srv > ? AND ${_travels(t)}', variables: [Variable.withInt(since)])
          .get();
      if (rows.isEmpty) continue;
      final fks = syncForeignKeys[t] ?? const {};
      final out = <Map<String, Object?>>[];
      for (final r in rows) {
        final m = Map<String, Object?>.of(r.data)
          ..remove('id')
          ..remove('srv');
        for (final MapEntry(key: col, value: parent) in fks.entries) {
          final localId = m.remove(col);
          m['${col}_gid'] = localId == null ? null : gids[(parent, localId as int)] ??= await _gidOf(parent, localId);
        }
        out.add(m);
      }
      tables[t] = out;
    }
    final tombs = await db
        .customSelect('SELECT gid, tbl, at FROM sync_tombstones WHERE srv > ?', variables: [Variable.withInt(since)])
        .get();
    return {
      'rows': tables,
      'tombstones': [
        for (final r in tombs) {'gid': r.read<String>('gid'), 'tbl': r.read<String>('tbl'), 'at': r.read<int>('at')},
      ],
    };
  }

  Future<String?> _gidOf(String table, int id) async {
    final r = await db
        .customSelect('SELECT gid FROM $table WHERE id = ?', variables: [Variable.withInt(id)])
        .getSingleOrNull();
    return r?.read<String?>('gid');
  }

  Future<int?> _idOf(String table, String gid) async {
    final r = await db
        .customSelect('SELECT id FROM $table WHERE gid = ?', variables: [Variable.withString(gid)])
        .getSingleOrNull();
    return r?.read<int>('id');
  }

  /// Only for tests: asks and writes row by row, as the ways round that below must come to the same.
  static bool oneByOne = false;

  /// Fills [_ahead] with what this database holds about the rows in [list] of table [t], many at a time: asking for
  /// each row by itself is most of the time a sync takes. [same] also reads the rows that have the same version here.
  Future<void> _lookAhead(String t, List list, {required bool same}) async {
    _ahead.clear();
    if (oneByOne) return;
    final incoming = <String, int>{
      for (final raw in list)
        if (raw case {'gid': final String gid}) gid: (raw['modified'] as num?)?.toInt() ?? 0,
    };
    final gids = incoming.keys.toList();
    for (var i = 0; i < gids.length; i += _chunk) {
      final some = gids.sublist(i, i + _chunk > gids.length ? gids.length : i + _chunk);
      final rows = await db
          .customSelect(
            'SELECT j.value AS gid, (SELECT at FROM sync_tombstones WHERE gid = j.value) AS gone, '
            '(SELECT modified FROM $t WHERE gid = j.value) AS modified FROM json_each(?) j',
            variables: [Variable.withString(jsonEncode(some))],
          )
          .get();
      final equal = [
        for (final r in rows)
          if (same && r.read<int?>('modified') == incoming[r.read<String>('gid')]) r.read<String>('gid'),
      ];
      final whole = {
        if (equal.isNotEmpty)
          for (final r
              in await db
                  .customSelect(
                    'SELECT * FROM $t WHERE gid IN (SELECT value FROM json_each(?))',
                    variables: [Variable.withString(jsonEncode(equal))],
                  )
                  .get())
            r.read<String>('gid'): r.data,
      };
      for (final r in rows) {
        final gid = r.read<String>('gid');
        _ahead[gid] = (gone: r.read<int?>('gone'), modified: r.read<int?>('modified'), row: whole[gid]);
      }
    }
  }

  static const _chunk = 500;

  /// What [_lookAhead] read. Only right while no other row than the one at hand was changed: whatever does that
  /// empties it, and the rest is then asked row by row.
  final _ahead = <String, _Here>{};

  /// What is here of [t]'s row [gid]. Good for one use.
  Future<_Here> _here(String t, String gid) async {
    final known = _ahead.remove(gid);
    if (known != null) return known;
    final r = await db
        .customSelect(
          'SELECT (SELECT at FROM sync_tombstones WHERE gid = ?1) AS gone, '
          '(SELECT modified FROM $t WHERE gid = ?1) AS modified',
          variables: [Variable.withString(gid)],
        )
        .getSingle();
    return (gone: r.read<int?>('gone'), modified: r.read<int?>('modified'), row: null);
  }

  /// Whether [t] has no rows here and none in Recently deleted, as on a new device: nothing to compare or join with.
  Future<bool> _isNew(String t) async =>
      !oneByOne &&
      (await db
              .customSelect(
                'SELECT NOT EXISTS (SELECT 1 FROM $t) AND NOT EXISTS (SELECT 1 FROM deleted_items WHERE tbl = ?) AS n',
                variables: [Variable.withString(t)],
              )
              .getSingle())
          .read<bool>('n');

  /// Which of the deleted rows in [tombs] are still here. Null when they have to be asked for one by one.
  Future<Set<(String, String)>?> _present(List<({String gid, String t, int at})> tombs) async {
    if (oneByOne) return null;
    final byTable = <String, List<String>>{};
    for (final (:gid, :t, at: _) in tombs) {
      (byTable[t] ??= []).add(gid);
    }
    return {
      for (final MapEntry(key: t, value: gids) in byTable.entries)
        for (final r
            in await db
                .customSelect(
                  'SELECT gid FROM $t WHERE gid IN (SELECT value FROM json_each(?))',
                  variables: [Variable.withString(jsonEncode(gids))],
                )
                .get())
          (t, r.read<String>('gid')),
    };
  }

  /// Applies changes from another device, last writer wins. Returns rows changed.
  Future<int> apply(Map<String, dynamic> payload) async {
    var changed = 0;
    final touched = <String>{};
    await db.transaction(() async {
      final client = await _isClient();
      final returning = <_Part>[];
      await db.customStatement('UPDATE sync_state SET applying = 1 WHERE id = 1');
      try {
        final rows = (payload['rows'] as Map?)?.cast<String, dynamic>() ?? const {};
        final deleted = {
          for (final raw in (payload['tombstones'] as List?) ?? const [])
            if (raw case {'gid': final String gid, 'at': final num at}) gid: at.toInt(),
        };
        for (final t in syncedTables) {
          final list = (rows[t] as List?) ?? const [];
          if (list.isEmpty) continue;
          final cols = (await _columns(t)).toSet()
            ..remove('id')
            ..remove('srv');
          final fks = syncForeignKeys[t] ?? const {};
          // The tables this one points to are done, so their ids stay as they are during this one.
          final parents = <(String, String), int?>{};
          await _lookAhead(t, list, same: client);
          // On a new device every row is simply written, many at a time.
          final isNew = await _isNew(t);
          final waiting = <(String, List<Object?>)>[];
          Future<void> write() async {
            if (waiting.isEmpty) return;
            await db.batch((b) {
              for (final (sql, values) in waiting) {
                b.customStatement(sql, values);
              }
            });
            waiting.clear();
          }

          final unique = syncUniqueKeys[t];
          final seen = <String>{};
          for (final raw in list) {
            final m = Map<String, Object?>.of((raw as Map).cast<String, Object?>());
            final gid = m['gid'] as String?;
            final modified = (m['modified'] as num?)?.toInt() ?? 0;
            if (gid == null) continue;
            final ahead = _ahead.containsKey(gid);
            // Asking the database has to see the rows before this one.
            if (!ahead) await write();
            final (gone: tomb, modified: local, :row) = await _here(t, gid);
            if (tomb != null && tomb >= modified) continue;
            final localAt = local ?? -1;
            if (localAt > modified || localAt == modified && !client) continue;
            for (final MapEntry(key: col, value: parent) in fks.entries) {
              // A device on an older version may not send this link at all; keep ours then.
              if (!m.containsKey('${col}_gid')) continue;
              final parentGid = m.remove('${col}_gid') as String?;
              if (parentGid != null && !parents.containsKey((parent, parentGid))) {
                parents[(parent, parentGid)] = await _idOf(parent, parentGid);
              }
              m[col] = parentGid == null ? null : parents[(parent, parentGid)];
              // Losing the link here is a change the sender has to hear about, or the two stay different.
              if (parentGid != null && m[col] == null && !client) m['modified'] = modified + 1;
            }
            // A child whose required parent is unknown here is skipped until the parent arrives.
            final required = syncRequiredKeys[t];
            if (required != null && m[required] == null) continue;
            // Two rows in what came can still be the same thing; those are joined below.
            final alone =
                unique == null ||
                unique.any((k) => m[k] == null) ||
                seen.add(jsonEncode([for (final k in unique) m[k]]));
            if (isNew && ahead && alone && tomb == null && local == null) {
              final keys = m.keys.where(cols.contains).toList();
              waiting.add((
                'INSERT OR IGNORE INTO $t (${keys.join(', ')}) VALUES (${keys.map((_) => '?').join(', ')})',
                [for (final k in keys) _variable(m[k]).value],
              ));
              if (waiting.length >= _chunk) await write();
              changed++;
              touched.add(t);
              continue;
            }
            await write();
            if (local == null && await _join(t, m, gid, modified, cols)) {
              if (tomb != null) await db.customStatement('DELETE FROM sync_tombstones WHERE gid = ?', [gid]);
              changed++;
              touched.add(t);
              continue;
            }
            // Before the row is written: that takes it off the list of deleted things.
            if (local == null) returning.addAll(await _wentAlong(t, gid));
            // Both edited the same version, on clocks that run behind it: the computer's edit is the one that stays.
            if (localAt == modified && await _same(t, gid, m, cols, row)) continue;
            // Another row here may still hold what makes this one unique.
            final kept = local == null ? null : await _makeRoom(t, m, gid, modified, list, deleted);
            if (kept != null) {
              m
                ..clear()
                ..addAll(kept);
            }
            final keys = m.keys.where(cols.contains).toList();
            final values = [for (final k in keys) _variable(m[k])];
            if (local != null) {
              // What was kept from this device is a change the computer has not heard of.
              final resend = kept != null && client;
              if (resend) await db.customStatement('UPDATE sync_state SET applying = 0 WHERE id = 1');
              await db.customUpdate(
                'UPDATE $t SET ${keys.map((k) => '$k = ?').join(', ')} WHERE gid = ?',
                variables: [...values, Variable.withString(gid)],
              );
              if (resend) await db.customStatement('UPDATE sync_state SET applying = 1 WHERE id = 1');
            } else {
              await db.customInsert(
                'INSERT OR IGNORE INTO $t (${keys.join(', ')}) VALUES (${keys.map((_) => '?').join(', ')})',
                variables: values,
              );
            }
            if (tomb != null) {
              await db.customStatement('DELETE FROM sync_tombstones WHERE gid = ?', [gid]);
            }
            changed++;
            touched.add(t);
          }
          await write();
        }
        _ahead.clear();
        final tombs = [
          for (final raw in (payload['tombstones'] as List?) ?? const [])
            if ((raw as Map).cast<String, Object?>() case final m when syncedTables.contains(m['tbl'] as String))
              (gid: m['gid'] as String, t: m['tbl'] as String, at: (m['at'] as num).toInt()),
        ];
        // Several devices can delete the same thing at different times. The latest stays: an older one in its place would
        // no longer cover an edit made between the two, and a device that has that edit would keep the row for ever.
        const bury =
            'INSERT INTO sync_tombstones (gid, tbl, at, srv) VALUES (?, ?, ?, '
            "CASE WHEN (SELECT role FROM sync_state WHERE id = 1) = 'client' THEN 0 ELSE $syncSrvNow END) "
            'ON CONFLICT (gid) DO UPDATE SET tbl = excluded.tbl, at = excluded.at, srv = excluded.srv '
            'WHERE excluded.at > sync_tombstones.at';
        // From here on rows only go, so what is not here now stays that way.
        final here = await _present(tombs);
        final waiting = <List<Object?>>[];
        Future<void> write() async {
          if (waiting.isEmpty) return;
          await db.batch((b) {
            for (final values in waiting) {
              b.customStatement(bury, values);
            }
          });
          waiting.clear();
        }

        for (final (:gid, :t, :at) in tombs) {
          if (here != null && !here.contains((t, gid))) {
            waiting.add([gid, t, at]);
            if (waiting.length >= _chunk) await write();
            continue;
          }
          await write();
          final local = (await _here(t, gid)).modified;
          if (local != null && local > at) {
            if (client) await _sendAgain(t, gid);
            continue;
          }
          if (local != null) {
            touched.addAll(await _leaveNothingBehind(t, gid));
            await db.customUpdate('DELETE FROM $t WHERE gid = ?', variables: [Variable.withString(gid)]);
            changed++;
            touched.add(t);
          }
          await db.customStatement(bury, [gid, t, at]);
        }
        await write();
        touched.addAll(await _bringAlong(returning, client: client));
        if (madeTables.any(rows.containsKey) || touched.contains('made_apps')) touched.addAll(await _leaveNoMadeData());
      } finally {
        _ahead.clear();
        await db.customStatement('UPDATE sync_state SET applying = 0 WHERE id = 1');
      }
    });
    if (touched.isNotEmpty) {
      db.notifyUpdates({for (final t in touched) TableUpdate(t)});
    }
    return changed;
  }

  /// The computer says [t]'s row [gid] was deleted before the version here was made, so it does not have that version
  /// although it was sent it: a computer up to 1.1.0 can forget its own later deletion. Sent once more, unchanged, both
  /// have it again; otherwise it would stay on this device only.
  Future<void> _sendAgain(String t, String gid) async {
    // The trigger gives the row a new `srv` only when this is not a client, and leaves `modified` as it is while
    // changes are applied. All inside one transaction.
    await db.customStatement("UPDATE sync_state SET role = 'none' WHERE id = 1");
    await db.customUpdate('UPDATE $t SET gid = gid WHERE gid = ?', variables: [Variable.withString(gid)]);
    await db.customStatement("UPDATE sync_state SET role = 'client' WHERE id = 1");
  }

  /// Before [t]'s row [gid] goes because another device deleted it: what was added to it here meanwhile would stay
  /// behind where no screen shows it. What can't be without it goes along, to Recently deleted, and comes back with
  /// it; the rest only loses the link. Returns the tables that changed.
  Future<Set<String>> _leaveNothingBehind(String t, String gid) async {
    final changed = <String>{};
    // Most tables have nothing that belongs to them, and some (budgets, made apps) have no id at all.
    if (!syncForeignKeys.values.any((links) => links.containsValue(t))) return changed;
    final id = await _idOf(t, gid);
    if (id == null) return changed;
    final client = await _isClient();
    for (final MapEntry(key: child, value: links) in syncForeignKeys.entries) {
      for (final MapEntry(key: column, value: parent) in links.entries) {
        if (parent != t) continue;
        final n = await db.customUpdate(
          syncRequiredKeys[child] == column
              ? 'DELETE FROM $child WHERE $column = ?'
              // On the computer a hair newer than before, so devices that still have the link drop it too: the parent
              // may live on there, when it was edited after it was deleted.
              : 'UPDATE $child SET $column = NULL${client ? '' : ', modified = modified + 1'} WHERE $column = ?',
          variables: [Variable.withInt(id)],
        );
        if (n > 0) changed.add(child);
      }
    }
    return changed;
  }

  /// One device deleted an app Ember made while another still saved something in it: that has no page to show it any
  /// more. Deleted as a change of this device, as the others may have it too. Returns the tables that changed.
  Future<Set<String>> _leaveNoMadeData() async {
    final changed = <String>{};
    final gone = await db
        .customSelect(
          "SELECT gid FROM sync_tombstones WHERE tbl = 'made_apps' AND gid NOT IN (SELECT uid FROM made_apps)",
        )
        .get();
    if (gone.isEmpty) return changed;
    await db.customStatement('UPDATE sync_state SET applying = 0 WHERE id = 1');
    for (final r in gone) {
      final uid = r.read<String>('gid');
      // By path, which has an index: "0" comes after "/".
      for (final (t, letter) in [('made_versions', 'v'), ('made_data', 'd')]) {
        final n = await db.customUpdate(
          'DELETE FROM $t WHERE path > ? AND path < ?',
          variables: [Variable.withString('$letter:$uid/'), Variable.withString('$letter:${uid}0')],
        );
        if (n > 0) changed.add(t);
      }
    }
    await db.customStatement('UPDATE sync_state SET applying = 1 WHERE id = 1');
    return changed;
  }

  /// [t]'s row [gid] was deleted here and now comes back, as it was changed elsewhere after that. These are the things
  /// that only went along with it ([_leaveNothingBehind]). What someone deleted has a tombstone and is not among them.
  Future<List<_Part>> _wentAlong(String t, String gid) async {
    final parts = <_Part>[];
    for (final MapEntry(key: child, value: column) in syncRequiredKeys.entries) {
      if (syncForeignKeys[child]![column] != t) continue;
      final rows = await db
          .customSelect(
            'SELECT c.gid, c.data FROM deleted_items p JOIN deleted_items c '
            "ON c.tbl = ? AND json_extract(c.data, '\$.$column') = p.row_number AND abs(c.at - p.at) <= 60000 "
            'WHERE p.tbl = ? AND p.gid = ? AND c.gid NOT IN (SELECT gid FROM sync_tombstones)',
            variables: [Variable.withString(child), Variable.withString(t), Variable.withString(gid)],
          )
          .get();
      for (final r in rows) {
        parts.add((
          table: child,
          gid: r.read<String>('gid'),
          column: column,
          parent: t,
          parentGid: gid,
          row: (jsonDecode(r.read<String>('data')) as Map).cast<String, Object?>(),
        ));
      }
    }
    return parts;
  }

  /// Puts [parts] back with the parent they belong to. Last, so a newer version that came along now is what stays.
  Future<Set<String>> _bringAlong(List<_Part> parts, {required bool client}) async {
    final changed = <String>{};
    for (final p in parts) {
      final parent = await _idOf(p.parent, p.parentGid);
      if (parent == null || await _idOf(p.table, p.gid) != null) continue;
      final cols = await _columns(p.table);
      final row = {
        for (final MapEntry(:key, :value) in p.row.entries)
          if (key != 'id' && key != 'srv' && cols.contains(key)) key: value,
        p.column: parent,
      };
      // The computer passes on whatever it writes. A client has to send it as its own change: the computer may never
      // have had it.
      if (client) await db.customStatement('UPDATE sync_state SET applying = 0 WHERE id = 1');
      await db.customInsert(
        'INSERT OR IGNORE INTO ${p.table} (${row.keys.join(', ')}) VALUES (${row.keys.map((_) => '?').join(', ')})',
        variables: [for (final v in row.values) _variable(v)],
      );
      if (client) await db.customStatement('UPDATE sync_state SET applying = 1 WHERE id = 1');
      changed.add(p.table);
    }
    return changed;
  }

  /// Joins an incoming row with the one this device made by itself for the same thing ([syncUniqueKeys]), when there
  /// is one. Every device keeps the lowest gid of the two, so they all end with the same one, and the newest edit.
  Future<bool> _join(String t, Map<String, Object?> m, String gid, int modified, Set<String> cols) async {
    final unique = syncUniqueKeys[t];
    if (unique == null || unique.any((k) => m[k] == null)) return false;
    final twin = await db
        .customSelect(
          'SELECT gid, modified FROM $t WHERE ${unique.map((k) => '$k = ?').join(' AND ')}',
          variables: [for (final k in unique) _variable(m[k])],
        )
        .getSingleOrNull();
    final ours = twin?.read<String?>('gid');
    if (twin == null || ours == null) return false;
    _ahead.clear();
    final stays = gid.compareTo(ours) < 0 ? gid : ours;
    final oursAt = twin.read<int>('modified');
    final theirsWins = modified > oursAt || (modified == oursAt && stays == gid);
    final next = theirsWins
        ? {
            for (final e in m.entries)
              if (cols.contains(e.key)) e.key: e.value,
          }
        : <String, Object?>{};
    next['gid'] = stays;
    // A newer edit on a client has not been sent yet, or was sent under a gid the server did not know. Writing it as
    // an edit made here sends it again. On the server every write goes out to the others anyway.
    // The same goes for an id that stays ours: the server has the pair under the other one and has to change too.
    final resend = (stays == ours || !theirsWins && modified != oursAt) && await _isClient();
    if (resend) await db.customStatement('UPDATE sync_state SET applying = 0 WHERE id = 1');
    await db.customUpdate(
      'UPDATE $t SET ${next.keys.map((k) => '$k = ?').join(', ')} WHERE gid = ?',
      variables: [for (final v in next.values) _variable(v), Variable.withString(ours)],
    );
    if (resend) await db.customStatement('UPDATE sync_state SET applying = 1 WHERE id = 1');
    if (stays != ours) {
      final at = modified > oursAt ? modified : oursAt;
      await db.customStatement(
        'INSERT OR REPLACE INTO sync_tombstones (gid, tbl, at, srv) VALUES (?, ?, ?, '
        "CASE WHEN (SELECT role FROM sync_state WHERE id = 1) = 'client' THEN 0 ELSE $syncSrvNow END)",
        [ours, t, at],
      );
    }
    return true;
  }

  /// Whether the row [gid] here says the same as [m].
  Future<bool> _same(String t, String gid, Map<String, Object?> m, Set<String> cols, Map<String, Object?>? row) async {
    final here =
        row ??
        (await db.customSelect('SELECT * FROM $t WHERE gid = ?', variables: [Variable.withString(gid)]).getSingle())
            .data;
    return m.entries.every((e) => !cols.contains(e.key) || here[e.key] == e.value);
  }

  /// Before the row [gid] here takes over the values of [m]: another row can already hold what has to be unique
  /// ([syncUniqueKeys]), as when a payment was deleted elsewhere and its bank reference went to the same payment typed
  /// in by hand. Writing [m] would then fail, and every sync after it.
  ///
  /// The other row goes when the sender deleted it. When the sender gave it another key, that version is on its way in
  /// [list]. Otherwise both are the same thing, and become one: returns the other row's values when it is the newer.
  Future<Map<String, Object?>?> _makeRoom(
    String t,
    Map<String, Object?> m,
    String gid,
    int modified,
    List list,
    Map<String, int> deleted,
  ) async {
    final unique = syncUniqueKeys[t];
    if (unique == null || unique.any((k) => m[k] == null)) return null;
    final other = await db
        .customSelect(
          'SELECT * FROM $t WHERE ${unique.map((k) => '$k = ?').join(' AND ')} AND gid <> ?',
          variables: [for (final k in unique) _variable(m[k]), Variable.withString(gid)],
        )
        .getSingleOrNull();
    if (other == null) return null;
    _ahead.clear();
    final otherGid = other.read<String>('gid');
    final otherAt = other.read<int>('modified');
    Future<void> remove() =>
        db.customUpdate('DELETE FROM $t WHERE gid = ?', variables: [Variable.withString(otherGid)]);

    // Its deletion is written down with the others, after the rows.
    if ((deleted[otherGid] ?? -1) >= otherAt) {
      await remove();
      return null;
    }
    final coming = list.any(
      (r) => r is Map && r['gid'] == otherGid && ((r['modified'] as num?)?.toInt() ?? 0) > otherAt,
    );
    if (coming) {
      if (t == 'entries') {
        await db.customUpdate(
          'UPDATE entries SET import_key = NULL WHERE gid = ?',
          variables: [Variable.withString(otherGid)],
        );
      } else {
        await remove();
      }
      return null;
    }
    await remove();
    // It lives on in this row, so it is not something to bring back.
    await db.customStatement('DELETE FROM deleted_items WHERE tbl = ? AND gid = ?', [t, otherGid]);
    if (!await _isClient()) {
      await db.customStatement(
        'INSERT OR REPLACE INTO sync_tombstones (gid, tbl, at, srv) VALUES (?, ?, ?, $syncSrvNow)',
        [otherGid, t, otherAt],
      );
    }
    if (otherAt <= modified) return null;
    return Map.of(other.data)
      ..remove('id')
      ..remove('srv')
      ..['gid'] = gid;
  }

  Future<bool> _isClient() async =>
      (await db.customSelect('SELECT role FROM sync_state WHERE id = 1').getSingle()).read<String>('role') == 'client';

  static Variable _variable(Object? v) => switch (v) {
    null => const Variable(null),
    final int i => Variable.withInt(i),
    final double d => Variable.withReal(d),
    final bool b => Variable.withBool(b),
    final String s => Variable.withString(s),
    _ => Variable(v.toString()),
  };
}

// How devices synced before December 2026, kept as it was: a new phone has to work with an old laptop and the reverse.
// Only for tests. Do not improve it.
// ignore_for_file: annotate_overrides, unused_element
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_addresses.dart' show helloProof;
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_schema.dart';

/// Something that went away with the [parent] it belongs to, as it was.
typedef _Part = ({String table, String gid, String column, String parent, String parentGid, Map<String, Object?> row});

/// How the computer answered /sync until December 2026: it did not say which computer it is, and knew nothing of rows
/// that came to it by sync when it was a client itself.
Future<void> oldHandle(HttpRequest req, SyncEngine engine, String token) async {
  final res = req.response..headers.contentType = ContentType.json;
  try {
    if (req.uri.path == '/hello') {
      // As 1.1.0 answers it: the key, but not the address.
      res.write(jsonEncode({'app': 'hub', 'proof': helloProof(token, req.uri.queryParameters['n'] ?? '')}));
    } else if (req.headers.value('authorization') != 'Bearer $token') {
      res.statusCode = HttpStatus.unauthorized;
    } else if (req.method == 'POST' && req.uri.path == '/sync') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
      await engine.apply((body['changes'] as Map).cast<String, dynamic>());
      final now = await engine.serve();
      final changes = await engine.collect((body['since'] as num?)?.toInt() ?? 0);
      res.write(jsonEncode({'now': now, 'changes': changes, 'addresses': <String>[], 'joins': true}));
    } else {
      res.statusCode = HttpStatus.notFound;
    }
  } finally {
    await res.close();
  }
}

/// One round trip of a phone until December 2026.
Future<void> oldRoundTrip(SyncEngine engine, String url, String token) async {
  final state = await engine.state();
  final pushStart = SyncEngine.now();
  final changes = await engine.collect(state['lastPush']!);
  final res = await http.post(
    Uri.parse('$url/sync'),
    headers: {'authorization': 'Bearer $token', 'content-type': 'application/json'},
    body: jsonEncode({'since': state['lastPull'], 'changes': changes}),
  );
  if (res.statusCode != 200) throw 'Server answered ${res.statusCode}.';
  final body = jsonDecode(res.body) as Map<String, dynamic>;
  await engine.apply((body['changes'] as Map).cast<String, dynamic>());
  await engine.saveState(lastPull: (body['now'] as num).toInt(), lastPush: pushStart);
  if (body['joins'] == true && await engine.recheckOnce()) await oldRoundTrip(engine, url, token);
}

/// Reads local changes and applies remote ones. Shared by the server and the client.
class OldSyncEngine extends SyncEngine {
  OldSyncEngine(super.db);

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
    await db.writeSetting(syncRecheckedKey, '1');
    await saveState(lastPull: 0, lastPush: 0);
    return true;
  }

  Future<List<String>> _columns(String table) async {
    final rows = await db.customSelect('PRAGMA table_info($table)').get();
    return rows.map((r) => r.read<String>('name')).toList();
  }

  /// Everything this database changed after [since] (its own clock).
  Future<Map<String, dynamic>> collect(int since) async {
    final tables = <String, List<Map<String, Object?>>>{};
    for (final t in syncedTables) {
      final where = [
        'srv > ?',
        'gid IS NOT NULL',
        if (syncLocalOnly[t] != null) 'NOT (${syncLocalOnly[t]})',
        if (syncNotSent[t] != null) 'NOT (${syncNotSent[t]})',
      ].join(' AND ');
      final rows = await db.customSelect('SELECT * FROM $t WHERE $where', variables: [Variable.withInt(since)]).get();
      if (rows.isEmpty) continue;
      final fks = syncForeignKeys[t] ?? const {};
      final out = <Map<String, Object?>>[];
      for (final r in rows) {
        final m = Map<String, Object?>.of(r.data)
          ..remove('id')
          ..remove('srv');
        for (final MapEntry(key: col, value: parent) in fks.entries) {
          final localId = m.remove(col);
          m['${col}_gid'] = localId == null ? null : await _gidOf(parent, localId as int);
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
        for (final t in syncedTables) {
          final list = (rows[t] as List?) ?? const [];
          if (list.isEmpty) continue;
          final cols = (await _columns(t)).toSet()
            ..remove('id')
            ..remove('srv');
          final fks = syncForeignKeys[t] ?? const {};
          for (final raw in list) {
            final m = Map<String, Object?>.of((raw as Map).cast<String, Object?>());
            final gid = m['gid'] as String?;
            final modified = (m['modified'] as num?)?.toInt() ?? 0;
            if (gid == null) continue;
            final tomb = await db
                .customSelect('SELECT at FROM sync_tombstones WHERE gid = ?', variables: [Variable.withString(gid)])
                .getSingleOrNull();
            if (tomb != null && tomb.read<int>('at') >= modified) continue;
            final local = await db
                .customSelect('SELECT modified FROM $t WHERE gid = ?', variables: [Variable.withString(gid)])
                .getSingleOrNull();
            if (local != null && local.read<int>('modified') >= modified) continue;
            for (final MapEntry(key: col, value: parent) in fks.entries) {
              // A device on an older version may not send this link at all; keep ours then.
              if (!m.containsKey('${col}_gid')) continue;
              final parentGid = m.remove('${col}_gid') as String?;
              m[col] = parentGid == null ? null : await _idOf(parent, parentGid);
              // Losing the link here is a change the sender has to hear about, or the two stay different.
              if (parentGid != null && m[col] == null && !client) m['modified'] = modified + 1;
            }
            // A child whose required parent is unknown here is skipped until the parent arrives.
            final required = syncRequiredKeys[t];
            if (required != null && m[required] == null) continue;
            if (local == null && await _join(t, m, gid, modified, cols)) {
              if (tomb != null) await db.customStatement('DELETE FROM sync_tombstones WHERE gid = ?', [gid]);
              changed++;
              touched.add(t);
              continue;
            }
            // Before the row is written: that takes it off the list of deleted things.
            if (local == null) returning.addAll(await _wentAlong(t, gid));
            final keys = m.keys.where(cols.contains).toList();
            final values = [for (final k in keys) _variable(m[k])];
            if (local != null) {
              await db.customUpdate(
                'UPDATE $t SET ${keys.map((k) => '$k = ?').join(', ')} WHERE gid = ?',
                variables: [...values, Variable.withString(gid)],
              );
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
        }
        for (final raw in (payload['tombstones'] as List?) ?? const []) {
          final m = (raw as Map).cast<String, Object?>();
          final gid = m['gid'] as String, t = m['tbl'] as String, at = (m['at'] as num).toInt();
          if (!syncedTables.contains(t)) continue;
          final local = await db
              .customSelect('SELECT modified FROM $t WHERE gid = ?', variables: [Variable.withString(gid)])
              .getSingleOrNull();
          if (local != null && local.read<int>('modified') > at) continue;
          if (local != null) {
            touched.addAll(await _leaveNothingBehind(t, gid));
            await db.customUpdate('DELETE FROM $t WHERE gid = ?', variables: [Variable.withString(gid)]);
            changed++;
            touched.add(t);
          }
          await db.customStatement(
            'INSERT OR REPLACE INTO sync_tombstones (gid, tbl, at, srv) VALUES (?, ?, ?, '
            "CASE WHEN (SELECT role FROM sync_state WHERE id = 1) = 'client' THEN 0 ELSE ? END)",
            [gid, t, at, SyncEngine.now()],
          );
        }
        touched.addAll(await _bringAlong(returning, client: client));
      } finally {
        await db.customStatement('UPDATE sync_state SET applying = 0 WHERE id = 1');
      }
    });
    if (touched.isNotEmpty) {
      db.notifyUpdates({for (final t in touched) TableUpdate(t)});
    }
    return changed;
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
    return true;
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

/// Gives [db] the triggers of that time.
Future<void> useOldTriggers(AppDatabase db) async {
  for (final t in syncedTables) {
    for (final name in syncTriggers(t).keys) {
      await db.customStatement('DROP TRIGGER $name');
    }
  }
  for (final sql in oldSyncStatements()) {
    if (sql.startsWith('CREATE TRIGGER')) await db.customStatement(sql);
  }
}

const _nowMs = "CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER)";
const _newGid = 'lower(hex(randomblob(16)))';

/// 1 while incoming changes are being applied.
const _applying = '(SELECT applying FROM sync_state WHERE id = 1)';

/// On a client, rows written by sync are not "changed here" and need not go back.
const _srvValue =
    "CASE WHEN $_applying = 1 AND (SELECT role FROM sync_state WHERE id = 1) = 'client' "
    'THEN 0 ELSE $_nowMs END';

/// Statements that add sync to [only] (default: every synced table).
List<String> oldSyncStatements({List<String>? only}) {
  final s = <String>[
    'CREATE TABLE IF NOT EXISTS sync_state ('
        'id INTEGER PRIMARY KEY CHECK (id = 1), '
        "role TEXT NOT NULL DEFAULT 'none', "
        'applying INTEGER NOT NULL DEFAULT 0, '
        'last_pull INTEGER NOT NULL DEFAULT 0, '
        'last_push INTEGER NOT NULL DEFAULT 0)',
    'INSERT OR IGNORE INTO sync_state (id) VALUES (1)',
    'CREATE TABLE IF NOT EXISTS sync_tombstones ('
        'gid TEXT PRIMARY KEY, tbl TEXT NOT NULL, at INTEGER NOT NULL, srv INTEGER NOT NULL)',
  ];
  for (final t in only ?? syncedTables) {
    final natural = syncNaturalKeys[t];
    final gidExpr = natural != null ? 'NEW.$natural' : 'coalesce(NEW.gid, $_newGid)';
    final localOnly = syncLocalOnly[t];
    final deleteWhen =
        'WHEN $_applying = 0 AND OLD.gid IS NOT NULL${localOnly == null ? '' : ' AND NOT (${localOnly.replaceAll('uid', 'OLD.uid')})'}';
    s.addAll([
      'ALTER TABLE $t ADD COLUMN gid TEXT',
      'ALTER TABLE $t ADD COLUMN modified INTEGER NOT NULL DEFAULT 0',
      'ALTER TABLE $t ADD COLUMN srv INTEGER NOT NULL DEFAULT 0',
      'UPDATE $t SET gid = ${natural ?? _newGid}, modified = $_nowMs, srv = $_nowMs',
      'CREATE UNIQUE INDEX IF NOT EXISTS ${t}_gid ON $t (gid)',
      'CREATE TRIGGER IF NOT EXISTS ${t}_sync_ins AFTER INSERT ON $t BEGIN '
          'UPDATE $t SET gid = $gidExpr, '
          'modified = CASE WHEN $_applying = 1 THEN NEW.modified ELSE $_nowMs END, '
          'srv = $_srvValue WHERE rowid = NEW.rowid; END',
      'CREATE TRIGGER IF NOT EXISTS ${t}_sync_upd AFTER UPDATE ON $t BEGIN '
          'UPDATE $t SET gid = $gidExpr, '
          'modified = CASE WHEN $_applying = 1 THEN NEW.modified ELSE $_nowMs END, '
          'srv = $_srvValue WHERE rowid = NEW.rowid; END',
      'CREATE TRIGGER IF NOT EXISTS ${t}_sync_del AFTER DELETE ON $t $deleteWhen BEGIN '
          "INSERT OR REPLACE INTO sync_tombstones (gid, tbl, at, srv) VALUES (OLD.gid, '$t', $_nowMs, $_nowMs); END",
    ]);
  }
  return s;
}

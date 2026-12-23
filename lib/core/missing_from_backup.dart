import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'db/database.dart';
import 'db/deleted_tables.dart';
import 'recently_deleted.dart';
import 'sync/sync_engine.dart';
import 'sync/sync_schema.dart';

/// Something a backup holds that is not in Ember any more.
@immutable
class MissingItem {
  const MissingItem({required this.table, required this.gid, required this.label, required this.row});
  final String table;
  final String gid;
  final String label;

  /// The row as the backup has it.
  final Map<String, Object?> row;

  DateTime? get due => switch (row['due'] ?? row['start'] ?? row['deadline']) {
    final int seconds => DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
    _ => null,
  };
}

String _text(Object? v) => '${v ?? ''}'.trim();

String _label(String table, Map<String, Object?> r) {
  final words = switch (table) {
    'notes' => [r['title'], r['body']],
    'space_items' => [r['title'], r['body'], r['url']],
    'entries' => [r['note'], r['counterparty'], r['category']],
    'applications' => [
      [_text(r['company']), _text(r['role'])].where((t) => t.isNotEmpty).join(', '),
    ],
    'todos' || 'events' => [r['title']],
    _ => [r['name']],
  };
  return words.map(_text).firstWhere((t) => t.isNotEmpty, orElse: () => '');
}

/// A backup next to what is in Ember now: what is missing here, and bringing back only the things that are picked.
/// Nothing else changes: what was edited or added since the backup stays as it is.
class BackupCompare {
  BackupCompare._(this._db, this._tables, this.missing);

  final AppDatabase _db;
  final Map<String, List<Map<String, Object?>>> _tables;

  /// What is only in the backup, in the backup's order. Parts of something that is missing too are not apart here:
  /// they come back with it.
  final List<MissingItem> missing;

  /// Reads an unlocked backup. Throws a [FormatException] for another kind of file.
  static Future<BackupCompare> read(AppDatabase db, String json) async {
    final data = jsonDecode(json);
    if (data is! Map || data['app'] != 'Hub' || data['tables'] is! Map) {
      throw const FormatException('Not an Ember backup');
    }
    final tables = {
      for (final MapEntry(:key, :value) in (data['tables'] as Map).entries)
        if (value is List) '$key': [for (final r in value) (r as Map).cast<String, Object?>()],
    };
    final here = {for (final t in deletedLabels.keys) t: await _column(db, t, 'gid')};
    final entryKeys = await _column(db, 'entries', 'import_key');
    final feeds = {
      for (final c in tables['calendars'] ?? const <Map<String, Object?>>[])
        if (c['ics_url'] != null || c['phone'] != null) c['id'],
    };
    final missing = <MissingItem>[];
    for (final t in deletedLabels.keys) {
      if (deletedOnlyWithParent.contains(t)) continue;
      final parent = deletedParents[t];
      for (final r in tables[t] ?? const <Map<String, Object?>>[]) {
        final gid = r['gid'];
        // Files from before sync have no ids to compare by.
        if (gid is! String || here[t]!.contains(gid)) continue;
        final label = _label(t, r);
        // Read again from their link or the phone, never empty, and not booked again under another id.
        if (t == 'calendars' && feeds.contains(r['id'])) continue;
        if (t == 'events' && (r['uid'] != null || feeds.contains(r['calendar_id']))) continue;
        if (t == 'notes' && label.isEmpty) continue;
        if (t == 'entries' && r['import_key'] != null && entryKeys.contains(r['import_key'])) continue;
        if (parent != null && !here[parent.$2]!.contains(_gidOf(tables, parent.$2, r[parent.$1]))) continue;
        missing.add(MissingItem(table: t, gid: gid, label: label, row: r));
      }
    }
    return BackupCompare._(db, tables, missing);
  }

  static Future<Set<String>> _column(AppDatabase db, String table, String column) async => {
    for (final r in await db.customSelect('SELECT $column AS v FROM "$table" WHERE $column IS NOT NULL').get())
      r.read<String>('v'),
  };

  static String? _gidOf(Map<String, List<Map<String, Object?>>> tables, String table, Object? id) {
    if (id == null) return null;
    for (final r in tables[table] ?? const <Map<String, Object?>>[]) {
      if (r['id'] == id) return r['gid'] as String?;
    }
    return null;
  }

  /// Brings back [items] with everything that belonged to them, and returns how many of them are here now. They count
  /// as changed now, so sync takes them to the other devices even when those know them as deleted.
  Future<int> bringBack(Iterable<MissingItem> items) async {
    final now = SyncEngine.now();
    final rows = <String, List<Map<String, Object?>>>{};
    final picked = items.toList();

    Map<String, Object?> travelling(String t, Map<String, Object?> r) {
      final links = syncForeignKeys[t] ?? const <String, String>{};
      return {
        for (final MapEntry(:key, :value) in r.entries)
          if (key != 'id' && key != 'srv' && !links.containsKey(key)) key: value,
        'modified': now,
        for (final MapEntry(key: column, value: parent) in links.entries)
          if (r.containsKey(column)) '${column}_gid': _gidOf(_tables, parent, r[column]),
      };
    }

    for (final m in picked) {
      (rows[m.table] ??= []).add(travelling(m.table, m.row));
      for (final MapEntry(key: child, value: link) in deletedParents.entries) {
        if (link.$2 != m.table) continue;
        final here = await _column(_db, child, 'gid');
        for (final r in _tables[child] ?? const <Map<String, Object?>>[]) {
          if (r[link.$1] != m.row['id'] || r['gid'] is! String || here.contains(r['gid'])) continue;
          (rows[child] ??= []).add(travelling(child, r));
        }
      }
    }

    final engine = SyncEngine(_db);
    final role = (await _db.customSelect('SELECT role FROM sync_state WHERE id = 1').getSingle()).read<String>('role');
    // As with an import: the rows count as changed on this device, so sync passes them on.
    await engine.setRole('import');
    try {
      await engine.apply({'rows': rows, 'tombstones': const <Object?>[]});
    } finally {
      await engine.setRole(role);
    }
    var back = 0;
    for (final t in {for (final m in picked) m.table}) {
      final here = await _column(_db, t, 'gid');
      back += picked.where((m) => m.table == t && here.contains(m.gid)).length;
    }
    return back;
  }
}

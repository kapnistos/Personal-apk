// Sync looks at many rows at once and, on a new device, writes many at once. Whatever the two devices hold, that has
// to come to exactly what asking and writing row by row comes to.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_engine.dart';
import 'package:hub/core/sync/sync_schema.dart';

/// How many random cases to play; more with SAME=2000.
final _cases = int.tryParse(Platform.environment['SAME'] ?? '') ?? 30;

const _day = 86400;
String _gid(String t, int n) => '$t-$n';

/// A made-up row [n] of [t]. Few enough numbers and keys that rows of two devices often are the same thing.
Map<String, Object?> _row(Random r, String t, int n) {
  String? parent(String p, {int gone = 8}) => r.nextInt(gone) == 0 ? _gid(p, 99) : _gid(p, r.nextInt(3));
  final what = 'Name ${r.nextInt(4)}';
  return {
    'gid': _gid(t, n),
    'modified': 1000 + r.nextInt(4),
    ...switch (t) {
      'calendars' => {'name': what, 'color': r.nextInt(3), 'visible': 1},
      'spaces' => {'name': what, 'color': 1, 'calendar_id_gid': parent('calendars', gone: 4)},
      'habits' => {'name': what, 'color': 1, 'created_at': _day},
      'savings_goals' => {'name': what, 'color': 1, 'target_cents': 5, 'created_at': _day},
      'todos' => {
        'title': what,
        'created_at': _day,
        'space_id_gid': r.nextBool() ? null : parent('spaces'),
        // Something only a newer version knows.
        if (r.nextInt(9) == 0) 'not_a_column': 1,
      },
      'events' => {'title': what, 'start': _day, 'end': 2 * _day, 'calendar_id_gid': parent('calendars')},
      'habit_checks' => {'habit_id_gid': parent('habits'), 'day': '2026-01-0${1 + r.nextInt(4)}'},
      'savings_moves' => {'goal_id_gid': parent('savings_goals'), 'amount_cents': r.nextInt(3), 'date': _day},
      'entries' => {
        'kind': 'expense',
        'category': what,
        'amount_cents': r.nextInt(5),
        'date': _day * r.nextInt(3),
        'import_key': r.nextInt(3) == 0 ? null : 'key ${r.nextInt(12)}',
      },
      'balance_snapshots' => {'account': 'A', 'day': '2026-01-0${1 + r.nextInt(6)}', 'cents': r.nextInt(3)},
      'budgets' => {'gid': 'Cat ${n % 4}', 'category': 'Cat ${n % 4}', 'limit_cents': r.nextInt(3)},
      _ => throw StateError(t),
    },
  };
}

const _tables = [
  'calendars',
  'spaces',
  'habits',
  'savings_goals',
  'todos',
  'events',
  'habit_checks',
  'savings_moves',
  'entries',
  'balance_snapshots',
  'budgets',
];

Map<String, dynamic> _payload(Random r, {required int most}) => {
  'rows': {
    for (final t in _tables)
      if (r.nextInt(4) > 0) t: [for (var i = r.nextInt(most + 1); i > 0; i--) _row(r, t, r.nextInt(most))],
  },
  'tombstones': [
    for (var i = r.nextInt(8); i > 0; i--)
      if (_tables[r.nextInt(_tables.length)] case final t)
        {'gid': _gid(t, r.nextInt(most)), 'tbl': t, 'at': 1000 + r.nextInt(4)},
  ],
};

/// Everything in [db], with the moment it runs taken out.
Future<Map<String, Object?>> _dump(AppDatabase db) async => {
  for (final t in [...syncedTables, 'sync_tombstones', 'deleted_items'])
    t: [
      for (final r in await db.customSelect('SELECT * FROM $t ORDER BY rowid').get())
        {
          for (final MapEntry(:key, :value) in r.data.entries)
            key: switch (value) {
              final int n when n > 1700000000 => 'now',
              final String s => s.replaceAll(RegExp(r'1[789]\d{8,11}'), 'now'),
              _ => value,
            },
        },
    ],
};

Future<Object> _play(int seed, {required bool oneByOne}) async {
  SyncEngine.oneByOne = oneByOne;
  final r = Random(seed);
  final db = AppDatabase(NativeDatabase.memory());
  try {
    final sync = SyncEngine(db);
    await sync.setRole(r.nextBool() ? 'client' : 'server');
    final most = seed % 10 == 0 ? 700 : 12;
    final counts = <int>[];
    // On a third of the devices the first thing that happens is the sync, on the others there is something already.
    if (r.nextInt(3) > 0) {
      counts.add(await sync.apply(jsonDecode(jsonEncode(_payload(r, most: 12))) as Map<String, dynamic>));
      for (var i = r.nextInt(6); i > 0; i--) {
        final t = _tables[r.nextInt(_tables.length)];
        await db.customStatement('DELETE FROM $t WHERE gid = ?', [_gid(t, r.nextInt(12))]);
      }
      // Deleted then, not now, so a later edit can bring some back.
      await db.customStatement('UPDATE sync_tombstones SET at = 1000 + length(gid) % 4');
    }
    for (var i = 0; i < 2; i++) {
      final next = jsonDecode(jsonEncode(_payload(r, most: most))) as Map<String, dynamic>;
      counts.add(await sync.apply(next));
      // The computer sends a device's own changes back.
      if (r.nextBool()) counts.add(await sync.apply(next));
    }
    return {'counts': counts, ...await _dump(db)};
  } finally {
    await db.close();
  }
}

void main() {
  tearDown(() => SyncEngine.oneByOne = false);

  test('many at once comes to the same as row by row', () async {
    for (var seed = 0; seed < _cases; seed++) {
      expect(await _play(seed, oneByOne: false), await _play(seed, oneByOne: true), reason: 'case $seed');
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

import 'package:drift/drift.dart';

/// Copies of rows that were deleted on this device, by hand or by sync, kept for a while so they can come back
/// (schema 16). Filled by triggers, so no delete anywhere in the app can forget it. Stays on this device: it is
/// not synced and not in backups. See lib/core/recently_deleted.dart.
class DeletedItems extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// The table the row was in.
  TextColumn get tbl => text()();

  /// Its sync id, and the number it had on this device.
  TextColumn get gid => text().nullable()();
  IntColumn get rowNumber => integer()();

  /// What it was called, for the list.
  TextColumn get label => text()();

  /// When it was deleted, in ms since 1970.
  IntColumn get at => integer()();

  /// The whole row as JSON.
  TextColumn get data => text()();
}

/// What is kept when it is deleted: table -> the words it is known by, in SQL.
const deletedLabels = {
  'todos': 'ROW.title',
  'notes': "CASE WHEN trim(ROW.title) <> '' THEN ROW.title ELSE substr(trim(ROW.body), 1, 120) END",
  'events': 'ROW.title',
  'calendars': 'ROW.name',
  'shopping_items': 'ROW.name',
  'spaces': 'ROW.name',
  'space_items':
      "CASE WHEN trim(ROW.title) <> '' THEN ROW.title WHEN trim(ROW.body) <> '' THEN substr(trim(ROW.body), 1, 120) "
      'ELSE ROW.url END',
  'habits': 'ROW.name',
  'habit_checks': 'ROW.day',
  'entries':
      "CASE WHEN trim(ROW.note) <> '' THEN ROW.note WHEN trim(ROW.counterparty) <> '' THEN ROW.counterparty "
      'ELSE ROW.category END',
  'subscriptions': 'ROW.name',
  'savings_goals': 'ROW.name',
  'savings_moves': 'ROW.note',
  'holdings': 'ROW.name',
  'applications': "ROW.company || CASE WHEN trim(ROW.role) <> '' THEN ', ' || ROW.role ELSE '' END",
  'accounts': 'ROW.name',
};

/// Rows not worth keeping: events and calendars that come from a link or the phone (they are read again from there),
/// and notes that were still empty.
const _notKept = {
  'events': 'OLD.uid IS NOT NULL',
  'calendars': 'OLD.ics_url IS NOT NULL OR OLD.phone IS NOT NULL',
  'notes': "trim(OLD.title) = '' AND trim(OLD.body) = ''",
};

/// The triggers that fill [DeletedItems]. They name every column, so they are made again after each upgrade;
/// [columns] holds the columns of each table as it is now.
List<String> deletedItemsTriggers(Map<String, List<String>> columns) => [
  'CREATE INDEX IF NOT EXISTS deleted_items_row ON deleted_items (tbl, row_number)',
  'CREATE INDEX IF NOT EXISTS deleted_items_gid ON deleted_items (gid)',
  for (final MapEntry(key: t, value: label) in deletedLabels.entries) ...[
    'DROP TRIGGER IF EXISTS ${t}_keep_del',
    'DROP TRIGGER IF EXISTS ${t}_keep_ins',
    'CREATE TRIGGER ${t}_keep_del AFTER DELETE ON $t '
        '${_notKept[t] == null ? '' : 'WHEN NOT (${_notKept[t]}) '}BEGIN '
        "DELETE FROM deleted_items WHERE gid = OLD.gid AND tbl = '$t'; "
        'INSERT INTO deleted_items (tbl, gid, row_number, label, at, data) VALUES '
        "('$t', OLD.gid, OLD.id, ${label.replaceAll('ROW.', 'OLD.')}, "
        "CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER), "
        "json_object(${[for (final c in columns[t]!) "'$c', OLD.\"$c\""].join(', ')})); END",
    // An Undo (the same number and name) or sync (the same sync id) put it back: it is not deleted any more.
    'CREATE TRIGGER ${t}_keep_ins AFTER INSERT ON $t BEGIN '
        "DELETE FROM deleted_items WHERE tbl = '$t' AND row_number = NEW.id "
        'AND label = ${label.replaceAll('ROW.', 'NEW.')}; '
        "DELETE FROM deleted_items WHERE gid = NEW.gid AND tbl = '$t'; END",
  ],
];

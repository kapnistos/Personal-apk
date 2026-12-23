import 'dart:async';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter/foundation.dart';

import '../db/database.dart';
import 'splits.dart';

/// Where the split book is saved. It lives in the small key-value table that already syncs
/// between devices (research_meta), so the phone and the laptop see the same balances
/// without a schema change. App settings stay on each device, so they are not used here.
const splitsKey = 'wallet.splits';

/// The split book for one database, kept in memory and refreshed whenever the saved
/// value changes (including when sync brings in a change from another device).
class SplitsStore {
  SplitsStore._(this.db) {
    _sub = (db.select(db.researchMeta)..where((m) => m.key.equals(splitsKey))).watchSingleOrNull().listen((row) {
      final raw = row?.value ?? '';
      if (raw == _lastRaw) return;
      _lastRaw = raw;
      book.value = SplitBook.decode(raw);
      _resolveEntries();
    });
  }

  static final _stores = Expando<SplitsStore>();

  static SplitsStore of(AppDatabase db) => _stores[db] ??= SplitsStore._(db);

  final AppDatabase db;
  final book = ValueNotifier<SplitBook>(SplitBook.empty);

  /// Splits by local entry id, for the entry list.
  final byEntryId = ValueNotifier<Map<int, SplitRecord>>(const {});

  StreamSubscription<Object?>? _sub;
  StreamSubscription<Object?>? _entriesSub;
  String? _lastRaw;

  void _resolveEntries() {
    _entriesSub?.cancel();
    _entriesSub = null;
    final linked = {
      for (final r in book.value.records)
        if (r.entryGid != null) r.entryGid!: r,
    };
    if (linked.isEmpty) {
      if (byEntryId.value.isNotEmpty) byEntryId.value = const {};
      return;
    }
    final keys = linked.keys.toList();
    _entriesSub = db
        .customSelect(
          'SELECT id, gid FROM entries WHERE gid IN (${List.filled(keys.length, '?').join(',')})',
          variables: [for (final k in keys) Variable<String>(k)],
          readsFrom: {db.entries},
        )
        .watch()
        .listen((rows) {
          byEntryId.value = {for (final row in rows) row.read<int>('id'): ?linked[row.read<String>('gid')]};
        });
  }

  /// The saved book, read now.
  Future<SplitBook> read() async => SplitBook.decode(
    (await (db.select(db.researchMeta)..where((m) => m.key.equals(splitsKey))).getSingleOrNull())?.value,
  );

  /// Changes the book and saves it. Reads the saved copy first so a change that just
  /// arrived from another device is not overwritten.
  Future<SplitBook> update(SplitBook Function(SplitBook book) change) async {
    final next = change(await read());
    final raw = next.encode();
    _lastRaw = raw;
    book.value = next;
    _resolveEntries();
    await db
        .into(db.researchMeta)
        .insertOnConflictUpdate(ResearchMetaCompanion.insert(key: splitsKey, value: Value(raw)));
    return next;
  }

  /// The sync id of a wallet entry, which stays the same on every device.
  Future<String?> entryGid(int entryId) async {
    final row = await db
        .customSelect('SELECT gid FROM entries WHERE id = ?', variables: [Variable<int>(entryId)])
        .getSingleOrNull();
    return row?.read<String?>('gid');
  }

  void dispose() {
    _sub?.cancel();
    _entriesSub?.cancel();
  }
}

/// What [entry] really cost me: my share when it is split with others, otherwise its amount.
/// Reads the in-memory book, which loads on first use, so a very early call can see the full amount.
int yourShareCents(AppDatabase db, Entry entry) =>
    SplitsStore.of(db).byEntryId.value[entry.id]?.shareOf(splitMe) ?? entry.amountCents;

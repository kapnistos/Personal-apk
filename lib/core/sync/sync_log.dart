import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';

import '../db/database.dart';
import 'sync_seal.dart';

/// Where this device keeps its last sync attempts (Settings → Sync → Sync details). A `device.` key: it stays on
/// this device, is never in an export and an import never brings one in (see `deviceSetting` in backup.dart).
const syncLogKey = 'device.sync.log';

/// One sync attempt, in plain words. Holds no keys and no data, only when, how it went and how much moved.
@immutable
class SyncAttempt {
  const SyncAttempt({
    required this.at,
    required this.ok,
    this.server = false,
    this.via,
    this.reason,
    this.sent,
    this.received,
  });

  final DateTime at;
  final bool ok;

  /// Recorded by the computer (a device synced with it), not by a phone reaching out.
  final bool server;

  /// The address that answered (phone), or the device that came by (computer).
  final String? via;

  /// Why it failed, in plain words.
  final String? reason;
  final int? sent;
  final int? received;

  Map<String, Object?> toJson() => {
    'at': at.millisecondsSinceEpoch,
    'ok': ok,
    if (server) 'server': true,
    'via': ?via,
    'reason': ?reason,
    'sent': ?sent,
    'received': ?received,
  };

  static SyncAttempt? fromJson(Object? j) {
    if (j is! Map || j['at'] is! num) return null;
    return SyncAttempt(
      at: DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt()),
      ok: j['ok'] == true,
      server: j['server'] == true,
      via: j['via'] as String?,
      reason: j['reason'] as String?,
      sent: (j['sent'] as num?)?.toInt(),
      received: (j['received'] as num?)?.toInt(),
    );
  }
}

/// The last few sync attempts, newest first. Only ever written beside sync, never read by it: a failure here can't
/// stop a sync.
class SyncLog {
  /// How many attempts are kept.
  static const keep = 20;

  /// The clock attempts are stamped with; tests swap it.
  static DateTime Function() clock = DateTime.now;

  /// What the last [load] or [record] saw, for the details page.
  final entries = ValueNotifier<List<SyncAttempt>>(const []);

  Future<void> _queue = Future.value();

  static List<SyncAttempt> decode(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      return [for (final j in list) ?SyncAttempt.fromJson(j)];
    } catch (_) {
      return const [];
    }
  }

  static Future<List<SyncAttempt>> read(AppDatabase db) async {
    final row = await db
        .customSelect('SELECT value FROM settings WHERE "key" = ?', variables: [Variable.withString(syncLogKey)])
        .getSingleOrNull();
    return decode(row?.read<String>('value'));
  }

  /// Reads the saved attempts into [entries].
  Future<void> load(AppDatabase db) async {
    try {
      entries.value = await read(db);
    } catch (_) {}
  }

  /// Adds one attempt and keeps the newest [keep]. Never throws.
  Future<void> record(AppDatabase db, SyncAttempt attempt) {
    final next = _queue.then((_) async {
      try {
        final list = [attempt, ...await read(db)].take(keep).toList();
        // Straight to the database: these are not app settings anyone redraws for.
        await db.writeSetting(syncLogKey, jsonEncode([for (final a in list) a.toJson()]));
        entries.value = list;
      } catch (_) {}
    });
    _queue = next;
    return next;
  }

  /// A failed attempt with [error] turned into plain words.
  Future<void> failed(AppDatabase db, Object error, {String? via}) =>
      record(db, SyncAttempt(at: clock(), ok: false, via: via, reason: syncFailureReason(error)));
}

/// What went wrong, as the owner would say it. Never repeats the error itself, which could hold an address or data.
String syncFailureReason(Object error) => switch (error) {
  SocketException() => 'Computer not reachable',
  TimeoutException() => 'Timed out',
  'The server refused the sync key.' || 'The computer at that address has another sync key.' => 'Wrong key',
  String s when s.startsWith('Server answered') => 'The computer answered with an error',
  NotSealedAnyMore() => 'The computer answered without encryption',
  SealBroken() => 'The encrypted answer could not be opened',
  FormatException() || TypeError() => 'The computer sent something unexpected',
  _ => 'Something went wrong',
};

/// How many rows and deletions a sync payload ([SyncEngine.collect]) holds.
int countChanges(Map<String, dynamic> payload) {
  var n = 0;
  final rows = payload['rows'];
  if (rows is Map) {
    for (final list in rows.values) {
      if (list is List) n += list.length;
    }
  }
  final tombs = payload['tombstones'];
  if (tombs is List) n += tombs.length;
  return n;
}

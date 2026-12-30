import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/db/database.dart';
import '../../core/fetch.dart';
import '../../core/load_banner.dart';
import '../../core/plain_http.dart';
import 'ics.dart';

/// Saved ETag / Last-Modified per subscribed calendar URL on this device only (never synced or backed up).
const calendarValidatorsKey = 'device.calendar.validators';

/// Why a subscribed calendar could not be updated. Reads as a whole sentence; [cause] holds the network error.
class FeedSyncError implements Exception, CausedError {
  FeedSyncError(this.message, {this.cause});
  final String message;
  @override
  final Object? cause;
  @override
  String toString() => message;
}

/// A subscribed calendar whose last update failed: its events from [syncedAt] stay on screen.
class FeedProblem {
  FeedProblem(this.calendarId, this.name, this.error, this.syncedAt);
  final int calendarId;
  final String name;
  final Object error;
  final DateTime? syncedAt;
}

/// The calendar in an answer. It is UTF-8, as the format asks, also when the server does not say so; only what is not
/// UTF-8 is read the way the server says.
String feedText(http.Response res) {
  try {
    return utf8.decode(res.bodyBytes);
  } on FormatException {
    final type = res.headers['content-type']?.toLowerCase() ?? '';
    // One broken letter must not cost the whole calendar.
    return type.contains('utf-8') ? utf8.decode(res.bodyBytes, allowMalformed: true) : res.body;
  }
}

/// Keeps subscribed calendars (Proton, Google, Outlook share links) up to date.
class FeedSync {
  FeedSync._();
  static final instance = FeedSync._();

  http.Client _client = http.Client();

  @visibleForTesting
  set client(http.Client c) => _client = c;

  /// The first subscribed calendar whose last update failed, or null when all are up to date. The calendar shows
  /// it as a banner above its (older) events.
  final problem = ValueNotifier<FeedProblem?>(null);
  final _problems = <int, FeedProblem>{};

  /// Active sync calls keyed by calendar id and normalized URL so concurrent refreshes share one request.
  final _syncing = <String, Future<int>>{};

  static Future<Map<String, HttpValidators>> _loadValidators(AppDatabase db) async {
    final row = await (db.select(db.settings)..where((s) => s.key.equals(calendarValidatorsKey))).getSingleOrNull();
    if (row == null) return {};
    try {
      final decoded = jsonDecode(row.value);
      if (decoded is! Map) return {};
      final out = <String, HttpValidators>{};
      for (final e in decoded.entries) {
        final v = HttpValidators.fromJson(e.value);
        if (e.key is String && v != null && !v.isEmpty) out[e.key as String] = v;
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  static Future<void> _saveValidators(AppDatabase db, Map<String, HttpValidators> map) =>
      db.writeSetting(calendarValidatorsKey, jsonEncode({for (final e in map.entries) e.key: e.value.toJson()}));

  static void _pruneValidators(Map<String, HttpValidators> map, List<Calendar> feeds) {
    final keep = {
      for (final c in feeds)
        if (c.icsUrl != null) normalize(c.icsUrl!).toString(),
    };
    map.removeWhere((url, _) => !keep.contains(url));
  }

  void _setProblem(int id, FeedProblem? p) {
    if (p == null) {
      _problems.remove(id);
    } else {
      _problems[id] = p;
    }
    problem.value = _problems.values.firstOrNull;
  }

  /// webcal:// links are plain https underneath.
  static Uri normalize(String url) {
    final u = url.trim().replaceFirst(RegExp(r'^webcals?://', caseSensitive: false), 'https://');
    return Uri.parse(preferHttps(u));
  }

  /// Downloads the feed and replaces the calendar's events. Throws a [FeedSyncError] that reads as a sentence, and
  /// remembers the failure in [problem] until the calendar updates again. Concurrent calls for the same calendar
  /// and URL share one request.
  Future<int> sync(AppDatabase db, Calendar cal) {
    final url = cal.icsUrl;
    final key = '${cal.id}:${url == null ? '' : normalize(url)}';
    final running = _syncing[key];
    if (running != null) return running;
    late final Future<int> task;
    task = _runSync(db, cal).whenComplete(() {
      if (identical(_syncing[key], task)) _syncing.remove(key);
    });
    return _syncing[key] = task;
  }

  Future<int> _runSync(AppDatabase db, Calendar cal) async {
    try {
      final n = await _sync(db, cal);
      _setProblem(cal.id, null);
      return n;
    } catch (e) {
      // Only a calendar that loaded before has events to keep showing; a first try reports its error where it
      // was made (the subscribe dialog).
      if (cal.syncedAt != null) _setProblem(cal.id, FeedProblem(cal.id, cal.name, e, cal.syncedAt));
      rethrow;
    }
  }

  Future<int> _sync(AppDatabase db, Calendar cal) async {
    final url = cal.icsUrl;
    if (url == null) return 0;
    final uri = normalize(url);
    final urlKey = uri.toString();
    final validators = await _loadValidators(db);
    final feedsBefore = await db.feedCalendars();
    _pruneValidators(validators, feedsBefore);
    final existingEvents = await db.eventsOf(cal.id);
    final hasContent = cal.syncedAt != null && existingEvents.isNotEmpty;
    final savedValidator = hasContent ? validators[urlKey] : null;
    final headers = savedValidator?.toHeaders();
    final http.Response res;
    try {
      res = await fetchGet(
        uri,
        client: _client,
        headers: headers != null && headers.isNotEmpty ? headers : null,
        timeout: const Duration(seconds: 20),
      );
    } catch (e) {
      if (PlainHttpRefused.isIt(e)) throw FeedSyncError('${cal.name}: ${PlainHttpRefused.text}', cause: e);
      throw FeedSyncError('Could not download ${cal.name}. Check your connection.', cause: e);
    }
    if (res.statusCode == 304 && hasContent) {
      await _touchSyncedAt(db, cal.id);
      final feedsAfter = await db.feedCalendars();
      final stillThere = feedsAfter.any(
        (c) => c.id == cal.id && c.icsUrl != null && normalize(c.icsUrl!).toString() == urlKey,
      );
      if (stillThere) {
        validators[urlKey] = savedValidator!.mergeFromHeaders(res.headers);
      } else {
        _pruneValidators(validators, feedsAfter);
      }
      await _saveValidators(db, validators);
      return existingEvents.length;
    }
    if (res.statusCode != 200) {
      throw FeedSyncError(
        '${cal.name}: the link did not return a calendar (status ${res.statusCode}).',
        cause: HttpStatusError(res.statusCode),
      );
    }
    final body = feedText(res);
    if (!body.contains('BEGIN:VCALENDAR')) {
      throw FeedSyncError(
        '${cal.name}: the link did not return a calendar.',
        cause: const FormatException('Not a calendar'),
      );
    }
    final now = DateTime.now();
    final events = parseIcs(body, from: now.subtract(const Duration(days: 92)), to: now.add(const Duration(days: 400)));
    await _store(db, cal.id, events);
    final feedsAfter = await db.feedCalendars();
    _pruneValidators(validators, feedsAfter);
    final stillThere = feedsAfter.any(
      (c) => c.id == cal.id && c.icsUrl != null && normalize(c.icsUrl!).toString() == urlKey,
    );
    if (stillThere) {
      final fresh = HttpValidators.fromHeaders(res.headers);
      if (fresh != null) {
        validators[urlKey] = fresh;
      } else {
        validators.remove(urlKey);
      }
    }
    await _saveValidators(db, validators);
    return events.length;
  }

  static Future<void> _touchSyncedAt(AppDatabase db, int calendarId) => db.transaction(() async {
    final cal = (await db.feedCalendars()).where((c) => c.id == calendarId).firstOrNull;
    if (cal == null) return;
    await db.updateCalendar(cal.copyWith(syncedAt: Value(DateTime.now())));
  });

  /// Writes only what differs from last time: most updates change nothing, and rewriting a full timetable every hour
  /// would redraw every page with events and plan every alert again.
  static Future<void> _store(AppDatabase db, int calendarId, List<IcsEvent> events) => db.transaction(() async {
    // Removed while it loaded: its events would belong to nothing.
    final cal = (await db.feedCalendars()).where((c) => c.id == calendarId).firstOrNull;
    if (cal == null) return;
    final stored = <Object, List<int>>{};
    for (final e in await db.eventsOf(calendarId)) {
      (stored[(e.uid, e.title, e.start, e.end, e.allDay, e.location, e.notes)] ??= []).add(e.id);
    }
    final added = <EventsCompanion>[];
    for (final e in events) {
      final same = stored[(e.uid, e.title, e.start, e.end, e.allDay, e.location, e.notes)];
      if (same != null && same.isNotEmpty) {
        same.removeLast();
        continue;
      }
      added.add(
        EventsCompanion.insert(
          calendarId: calendarId,
          title: e.title,
          start: e.start,
          end: e.end,
          allDay: Value(e.allDay),
          location: Value(e.location),
          notes: Value(e.notes),
          uid: Value(e.uid),
        ),
      );
    }
    final gone = [for (final ids in stored.values) ...ids];
    if (gone.isNotEmpty || added.isNotEmpty) {
      await db.batch((b) {
        for (final id in gone) {
          b.deleteWhere(db.events, (e) => e.id.equals(id));
        }
        b.insertAll(db.events, added);
      });
    }
    await db.updateCalendar(cal.copyWith(syncedAt: Value(DateTime.now())));
  });

  /// Syncs every subscribed calendar now, for pull to refresh. Returns the first problem, or null when all
  /// went well (or there is nothing to sync).
  Future<String?> syncAll(AppDatabase db) async {
    String? problem;
    final feeds = await _feeds(db);
    for (final c in feeds) {
      try {
        await sync(db, c);
      } catch (e) {
        problem ??= '$e';
      }
    }
    return problem;
  }

  /// Syncs feeds older than [maxAge]. Errors don't interrupt; they show as the calendar's banner via [problem].
  Future<void> syncStale(AppDatabase db, {Duration maxAge = const Duration(hours: 1)}) async {
    for (final c in await _feeds(db)) {
      if (c.syncedAt != null && DateTime.now().difference(c.syncedAt!) < maxAge) continue;
      try {
        await sync(db, c);
      } catch (_) {}
    }
  }

  /// The subscribed calendars, after forgetting the problems and validators of ones that were removed or unsubscribed since.
  Future<List<Calendar>> _feeds(AppDatabase db) async {
    final feeds = await db.feedCalendars();
    for (final id in _problems.keys.toList()) {
      if (!feeds.any((c) => c.id == id)) _setProblem(id, null);
    }
    final validators = await _loadValidators(db);
    if (validators.isNotEmpty) {
      final before = validators.length;
      _pruneValidators(validators, feeds);
      if (validators.length != before) await _saveValidators(db, validators);
    }
    return feeds;
  }
}

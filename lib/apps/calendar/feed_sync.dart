import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/db/database.dart';
import '../../core/load_banner.dart';
import '../../core/plain_http.dart';
import 'ics.dart';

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
  /// remembers the failure in [problem] until the calendar updates again.
  Future<int> sync(AppDatabase db, Calendar cal) async {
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
    final http.Response res;
    try {
      res = await _client.get(normalize(url)).timeout(const Duration(seconds: 20));
    } catch (e) {
      if (PlainHttpRefused.isIt(e)) throw FeedSyncError('${cal.name}: ${PlainHttpRefused.text}', cause: e);
      throw FeedSyncError('Could not download ${cal.name}. Check your connection.', cause: e);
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
    return events.length;
  }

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

  /// The subscribed calendars, after forgetting the problems of ones that were removed or unsubscribed since.
  Future<List<Calendar>> _feeds(AppDatabase db) async {
    final feeds = await db.feedCalendars();
    for (final id in _problems.keys.toList()) {
      if (!feeds.any((c) => c.id == id)) _setProblem(id, null);
    }
    return feeds;
  }
}

import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/db/database.dart';
import '../../core/fetch.dart';
import '../../core/load_banner.dart';
import '../../core/plain_http.dart';
import 'ics.dart';

/// Saved ETag / Last-Modified and parse fingerprint per subscribed calendar URL on this device only
/// (never synced or backed up).
const calendarValidatorsKey = 'device.calendar.validators';

/// Bump whenever `parseIcs` behaviour or its window changes, so older cached calendars do a full re-parse.
const calendarIcsParserVersion = 1;

/// Maximum age of a full parse before sending an unconditional GET, even if a validator is saved.
const calendarMaxConditionalAge = Duration(days: 7);

class _CalendarValidator {
  const _CalendarValidator({required this.http, this.parsedAt, this.zone, this.parserVersion, this.events});

  final HttpValidators http;
  final DateTime? parsedAt;
  final String? zone;
  final int? parserVersion;
  final String? events;

  bool canUseConditional({
    required DateTime? syncedAt,
    required String? currentEvents,
    required String currentZone,
    required DateTime now,
  }) {
    if (syncedAt == null || http.isEmpty) return false;
    if (currentEvents == null || events != currentEvents) return false;
    if (parserVersion != calendarIcsParserVersion) return false;
    if (zone != currentZone) return false;
    if (parsedAt == null) return false;
    final age = now.difference(parsedAt!);
    return !age.isNegative && age <= calendarMaxConditionalAge;
  }

  _CalendarValidator withRefreshedHeaders(Map<String, String> headers) => _CalendarValidator(
    http: http.mergeFromHeaders(headers),
    parsedAt: parsedAt,
    zone: zone,
    parserVersion: parserVersion,
    events: events,
  );

  Map<String, Object?> toJson() => {
    ...http.toJson(),
    if (parsedAt != null) 'parsedAt': parsedAt!.millisecondsSinceEpoch,
    if (zone != null) 'zone': zone,
    if (parserVersion != null) 'parserVersion': parserVersion,
    if (events != null) 'events': events,
  };

  static _CalendarValidator? fromJson(Object? raw) {
    final http = HttpValidators.fromJson(raw);
    if (http == null || http.isEmpty || raw is! Map) return null;
    final parsedMs = raw['parsedAt'];
    final zone = raw['zone'];
    final version = raw['parserVersion'];
    final events = raw['events'];
    return _CalendarValidator(
      http: http,
      parsedAt: parsedMs is int ? DateTime.fromMillisecondsSinceEpoch(parsedMs) : null,
      zone: zone is String ? zone : null,
      parserVersion: version is int ? version : null,
      events: events is String ? events : null,
    );
  }
}

/// What the events of a calendar hold, in short; null for none. A backup that was put back, or an event removed by hand,
/// gives another one, and then the calendar is read in full again.
String? _mark(List<Event> events) {
  if (events.isEmpty) return null;
  final all = [
    for (final e in events)
      jsonEncode([
        e.uid,
        e.title,
        e.start.millisecondsSinceEpoch,
        e.end.millisecondsSinceEpoch,
        e.allDay,
        e.location,
        e.notes,
      ]),
  ]..sort();
  return sha256.convert(utf8.encode(all.join('\n'))).toString();
}

/// The time zone, by how far it is from UTC in winter and in summer: times without a zone of their own were read in it.
String _zone(DateTime now) => [
  for (final month in const [1, 7]) DateTime(now.year, month).timeZoneOffset.inMinutes,
].join(' ');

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

  static Future<Map<String, _CalendarValidator>> _loadValidators(AppDatabase db) async {
    final row = await (db.select(db.settings)..where((s) => s.key.equals(calendarValidatorsKey))).getSingleOrNull();
    if (row == null) return {};
    try {
      final decoded = jsonDecode(row.value);
      if (decoded is! Map) return {};
      final out = <String, _CalendarValidator>{};
      for (final e in decoded.entries) {
        final v = _CalendarValidator.fromJson(e.value);
        if (e.key is String && v != null) out[e.key as String] = v;
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  static Future<void> _saveValidators(AppDatabase db, Map<String, _CalendarValidator> map) =>
      db.writeSetting(calendarValidatorsKey, _encoded(map));

  static String _encoded(Map<String, _CalendarValidator> map) =>
      jsonEncode({for (final e in map.entries) e.key: e.value.toJson()});

  static String? _tryNormalize(String? url) {
    if (url == null) return null;
    try {
      return normalize(url).toString();
    } catch (_) {
      return null;
    }
  }

  static void _pruneValidators(Map<String, _CalendarValidator> map, List<Calendar> feeds) {
    final keep = {for (final c in feeds) ?_tryNormalize(c.icsUrl)};
    map.removeWhere((url, _) => !keep.contains(url));
  }

  /// Reloads validators from [db] inside a transaction before saving so concurrent calendar syncs never overwrite each other.
  static Future<void> _updateValidator(
    AppDatabase db, {
    required int calendarId,
    required String urlKey,
    required _CalendarValidator? value,
  }) => db.transaction(() async {
    final feeds = await db.feedCalendars();
    final map = await _loadValidators(db);
    final before = _encoded(map);
    _pruneValidators(map, feeds);
    final stillThere = feeds.any((c) => c.id == calendarId && _tryNormalize(c.icsUrl) == urlKey);
    if (stillThere) {
      if (value != null) {
        map[urlKey] = value;
      } else {
        map.remove(urlKey);
      }
    }
    // Most updates change nothing here, and a write would wake whoever listens to the settings.
    if (_encoded(map) != before) await _saveValidators(db, map);
  });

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
    final key = '${cal.id}:${_tryNormalize(url) ?? url ?? ''}';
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
    final Uri uri;
    final String urlKey;
    final _CalendarValidator? savedValidator;
    final bool canUseConditional;
    final List<Event> existingEvents;
    final http.Response res;
    try {
      uri = normalize(url);
      urlKey = uri.toString();
      final validators = await _loadValidators(db);
      final feedsBefore = await db.feedCalendars();
      _pruneValidators(validators, feedsBefore);
      existingEvents = await db.eventsOf(cal.id);
      final now = DateTime.now();
      savedValidator = validators[urlKey];
      canUseConditional =
          savedValidator?.canUseConditional(
            syncedAt: cal.syncedAt,
            currentEvents: _mark(existingEvents),
            currentZone: _zone(now),
            now: now,
          ) ??
          false;
      final headers = canUseConditional ? savedValidator!.http.toHeaders() : null;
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
    if (res.statusCode == 304) {
      if (!canUseConditional || savedValidator == null) {
        throw FeedSyncError(
          '${cal.name}: the link did not return a calendar (status 304).',
          cause: const HttpStatusError(304),
        );
      }
      final feedsNow = await db.feedCalendars();
      final stillThere = feedsNow.any((c) => c.id == cal.id && _tryNormalize(c.icsUrl) == urlKey);
      if (!stillThere) {
        await _updateValidator(db, calendarId: cal.id, urlKey: urlKey, value: null);
        return 0;
      }
      await _touchSyncedAt(db, cal.id);
      await _updateValidator(
        db,
        calendarId: cal.id,
        urlKey: urlKey,
        value: savedValidator.withRefreshedHeaders(res.headers),
      );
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
    final freshHttp = HttpValidators.fromHeaders(res.headers);
    await _updateValidator(
      db,
      calendarId: cal.id,
      urlKey: urlKey,
      value: freshHttp == null
          ? null
          : _CalendarValidator(
              http: freshHttp,
              parsedAt: now,
              zone: _zone(now),
              parserVersion: calendarIcsParserVersion,
              events: _mark(await db.eventsOf(cal.id)),
            ),
    );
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
    await db.transaction(() async {
      final validators = await _loadValidators(db);
      if (validators.isEmpty) return;
      final before = validators.length;
      _pruneValidators(validators, feeds);
      if (validators.length != before) await _saveValidators(db, validators);
    });
    return feeds;
  }
}

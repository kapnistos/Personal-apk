import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/calendar/feed_sync.dart';
import 'package:hub/apps/news/news_service.dart';
import 'package:hub/core/backup.dart' show deviceMemoryPrefix, deviceSetting;
import 'package:hub/core/db/database.dart';
import 'package:hub/core/finance/fx.dart';
import 'package:hub/core/load_banner.dart' show HttpStatusError;
import 'package:hub/core/settings.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

String _rss(String title) =>
    '<?xml version="1.0" encoding="utf-8"?><rss><channel><item><title>$title</title>'
    '<link>https://example.com/${Uri.encodeComponent(title)}</link>'
    '<pubDate>Wed, 30 Dec 2026 10:00:00 GMT</pubDate></item></channel></rss>';

String _ics(String uid, DateTime day) {
  String two(int n) => '$n'.padLeft(2, '0');
  final stamp = '${day.year}${two(day.month)}${two(day.day)}';
  return 'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:$uid\r\nSUMMARY:$uid\r\n'
      'DTSTART:${stamp}T090000\r\nDURATION:PT1H\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
}

void main() {
  setUpAll(tzdata.initializeTimeZones);

  test('validator keys stay on this device only', () {
    expect(newsValidatorsKey.startsWith(deviceMemoryPrefix), isTrue);
    expect(calendarValidatorsKey.startsWith(deviceMemoryPrefix), isTrue);
    expect(deviceSetting(newsValidatorsKey), isTrue);
    expect(deviceSetting(calendarValidatorsKey), isTrue);
  });

  group('NewsService conditional requests, concurrency and incremental updates', () {
    late AppDatabase db;
    late AppSettings settings;
    final news = NewsService.instance;

    void resetNews() {
      news
        ..items = []
        ..fetchedAt = null
        ..lastError = null
        ..failed.clear();
    }

    setUp(() async {
      resetNews();
      db = AppDatabase(NativeDatabase.memory());
      settings = AppSettings(db);
      await settings.load();
    });
    tearDown(() async {
      resetNews();
      await db.close();
    });

    test('304 keeps stories and refreshes fetchedAt; missing content does not send validator', () async {
      const src = NewsSource('Alpha', 'https://alpha.example/feed', 'General');
      await news.saveSources(settings, [src, for (final d in defaultNewsSources) d.copyWith(on: false)]);

      final seenHeaders = <Map<String, String>>[];
      var mode = '200';
      Future<void> run() => http.runWithClient(
        () => news.refresh(settings),
        () => MockClient((req) async {
          seenHeaders.add(Map.of(req.headers));
          if (mode == '304') return http.Response('', 304, headers: {'etag': '"v2"'});
          return http.Response.bytes(
            utf8.encode(_rss('Story one')),
            200,
            headers: {'etag': '"v1"', 'last-modified': 'Wed, 30 Dec 2026 09:00:00 GMT'},
          );
        }),
      );

      await run();
      expect(news.items.map((i) => i.title), ['Story one']);
      expect(seenHeaders.last.containsKey('If-None-Match'), isFalse);

      final oldTime = DateTime.now().subtract(const Duration(hours: 2));
      news.fetchedAt = oldTime;
      mode = '304';
      await run();
      expect(seenHeaders.last['If-None-Match'], '"v1"');
      expect(seenHeaders.last['If-Modified-Since'], 'Wed, 30 Dec 2026 09:00:00 GMT');
      expect(news.items.map((i) => i.title), ['Story one']);
      expect(news.failed, isEmpty);
      expect(news.lastError, isNull);
      expect(news.fetchedAt!.isAfter(oldTime), isTrue);

      // Content gone from device: must not send saved validator.
      news.items = [];
      mode = '200';
      await run();
      expect(seenHeaders.last.containsKey('If-None-Match'), isFalse);
      expect(seenHeaders.last.containsKey('If-Modified-Since'), isFalse);
    });

    test('changed URL forgets old validators', () async {
      const oldSrc = NewsSource('Alpha', 'https://old.example/feed', 'General');
      const newSrc = NewsSource('Alpha', 'https://new.example/feed', 'General');
      final off = [for (final d in defaultNewsSources) d.copyWith(on: false)];

      await news.saveSources(settings, [oldSrc, ...off]);
      await http.runWithClient(
        () => news.refresh(settings),
        () => MockClient((_) async => http.Response.bytes(utf8.encode(_rss('Old')), 200, headers: {'etag': '"old"'})),
      );
      expect(settings.raw(newsValidatorsKey), contains('old.example'));

      await news.saveSources(settings, [newSrc, ...off]);
      expect(settings.raw(newsValidatorsKey), isNot(contains('old.example')));

      Map<String, String>? sent;
      await http.runWithClient(
        () => news.refresh(settings),
        () => MockClient((req) async {
          sent = Map.of(req.headers);
          return http.Response.bytes(utf8.encode(_rss('New')), 200);
        }),
      );
      expect(sent!.containsKey('If-None-Match'), isFalse);
    });

    test('loads at most 6 feeds at once and reports sources incrementally', () async {
      final srcs = [
        for (var i = 0; i < 10; i++) NewsSource('S$i', 'https://s$i.example/feed', 'General'),
        for (final d in defaultNewsSources) d.copyWith(on: false),
      ];
      await news.saveSources(settings, srcs);

      var active = 0;
      var peak = 0;
      final arrivedBeforeEnd = <int>[];
      var finished = false;
      final slowGate = Completer<void>();

      await http.runWithClient(
        () => news.refresh(
          settings,
          onUpdate: () {
            if (!finished) arrivedBeforeEnd.add(news.items.length);
            if (arrivedBeforeEnd.length == 1 && !slowGate.isCompleted) slowGate.complete();
          },
        ),
        () => MockClient((req) async {
          active++;
          if (active > peak) peak = active;
          try {
            if (req.url.host == 's0.example') await slowGate.future;
            return http.Response.bytes(utf8.encode(_rss('Story ${req.url.host}')), 200);
          } finally {
            active--;
          }
        }),
      );
      finished = true;

      expect(peak, lessThanOrEqualTo(NewsService.maxConcurrent));
      expect(peak, greaterThan(1));
      expect(arrivedBeforeEnd, isNotEmpty);
      expect(news.items, hasLength(10));
    });

    test('unexpected 304 without saved validator fails cleanly with HttpStatusError(304)', () async {
      const src = NewsSource('Alpha', 'https://alpha.example/feed', 'General');
      await news.saveSources(settings, [src, for (final d in defaultNewsSources) d.copyWith(on: false)]);

      await http.runWithClient(() => news.refresh(settings), () => MockClient((_) async => http.Response('', 304)));
      expect(news.failed, ['Alpha']);
      expect(news.lastError, isA<HttpStatusError>().having((e) => e.status, 'status', 304));
    });

    test('source topic/name change or truncated cache disables conditional headers', () async {
      const src = NewsSource('Alpha', 'https://alpha.example/feed', 'General');
      final off = [for (final d in defaultNewsSources) d.copyWith(on: false)];
      await news.saveSources(settings, [src, ...off]);

      final sentHeaders = <Map<String, String>>[];
      Future<void> run() => http.runWithClient(
        () => news.refresh(settings),
        () => MockClient((req) async {
          sentHeaders.add(Map.of(req.headers));
          return http.Response.bytes(
            utf8.encode(
              '<?xml version="1.0" encoding="utf-8"?><rss><channel>'
              '<item><title>One</title><link>https://example.com/1</link><pubDate>Wed, 30 Dec 2026 10:00:00 GMT</pubDate></item>'
              '<item><title>Two</title><link>https://example.com/2</link><pubDate>Wed, 30 Dec 2026 09:00:00 GMT</pubDate></item>'
              '</channel></rss>',
            ),
            200,
            headers: {'etag': '"v1"'},
          );
        }),
      );

      await run();
      expect(sentHeaders.last.containsKey('If-None-Match'), isFalse);

      // Topic changed for the same URL: must not send conditional headers.
      await news.saveSources(settings, [const NewsSource('Alpha', 'https://alpha.example/feed', 'Tech'), ...off]);
      await run();
      expect(sentHeaders.last.containsKey('If-None-Match'), isFalse);

      // Cache truncated (1 item left instead of 2): must not send conditional headers.
      news.items = news.items.take(1).toList();
      await run();
      expect(sentHeaders.last.containsKey('If-None-Match'), isFalse);
    });

    test('sources changed during a refresh: the next one reads all in full, and is heard', () async {
      final off = [for (final d in defaultNewsSources) d.copyWith(on: false)];
      const url = 'https://alpha.example/feed';
      await news.saveSources(settings, [const NewsSource('Alpha', url, 'General'), ...off]);
      final sent = <Map<String, String>>[];
      final gate = Completer<void>();
      var heard = 0;
      void onUpdate() => heard++;
      await http.runWithClient(
        () async {
          final first = news.refresh(settings, onUpdate: onUpdate);
          await news.saveSources(settings, [const NewsSource('Alpha', url, 'Tech'), ...off]);
          final second = news.refresh(settings, onUpdate: onUpdate);
          gate.complete();
          await first;
          final before = heard;
          await second;
          expect(heard, greaterThan(before));
        },
        () => MockClient((req) async {
          await gate.future;
          sent.add(Map.of(req.headers));
          return http.Response.bytes(utf8.encode(_rss('Story')), 200, headers: {'etag': '"v1"'});
        }),
      );
      expect(sent, hasLength(2));
      expect(sent.last.containsKey('If-None-Match'), isFalse);
      expect(news.items.single.topic, 'Tech');
    });

    test('a source that fails after its topic changed is read in full the next time', () async {
      final off = [for (final d in defaultNewsSources) d.copyWith(on: false)];
      const url = 'https://alpha.example/feed', other = NewsSource('Beta', 'https://beta.example/feed', 'General');
      final sent = <Map<String, String>>[];
      var broken = false;
      Future<void> run() => http.runWithClient(
        () => news.refresh(settings),
        () => MockClient((req) async {
          if (req.url.host == 'beta.example') return http.Response.bytes(utf8.encode(_rss('Other')), 200);
          if (broken) return http.Response('', 500);
          sent.add(Map.of(req.headers));
          if (req.headers.containsKey('If-None-Match')) return http.Response('', 304);
          return http.Response.bytes(utf8.encode(_rss('Story')), 200, headers: {'etag': '"v1"'});
        }),
      );
      await news.saveSources(settings, [const NewsSource('Alpha', url, 'General'), other, ...off]);
      await run();
      await news.saveSources(settings, [const NewsSource('Alpha', url, 'Tech'), other, ...off]);
      broken = true;
      await run();
      broken = false;
      await run();
      expect(sent.last.containsKey('If-None-Match'), isFalse);
      expect(news.items.firstWhere((i) => i.source == 'Alpha').topic, 'Tech');
    });

    test('caller joining an in-progress refresh also receives onUpdate callbacks', () async {
      const s1 = NewsSource('S1', 'https://s1.example/feed', 'General');
      const s2 = NewsSource('S2', 'https://s2.example/feed', 'General');
      await news.saveSources(settings, [s1, s2, for (final d in defaultNewsSources) d.copyWith(on: false)]);

      final gate = Completer<void>();
      var caller1Updates = 0;
      var caller2Updates = 0;

      await http.runWithClient(
        () async {
          final first = news.refresh(
            settings,
            onUpdate: () {
              caller1Updates++;
              if (!gate.isCompleted) gate.complete();
            },
          );
          final second = news.refresh(settings, onUpdate: () => caller2Updates++);
          await Future.wait([first, second]);
        },
        () => MockClient((req) async {
          if (req.url.host == 's2.example') await gate.future;
          return http.Response.bytes(utf8.encode(_rss('Story ${req.url.host}')), 200);
        }),
      );

      expect(caller1Updates, greaterThanOrEqualTo(1));
      expect(caller2Updates, greaterThanOrEqualTo(1));
    });
  });

  group('FeedSync conditional requests and shared refreshes', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() {
      FeedSync.instance.client = http.Client();
      return db.close();
    });

    Future<Calendar> subscribe(String url) async {
      final id = await db.saveCalendar(CalendarsCompanion.insert(name: 'Work', color: 0, icsUrl: Value(url)));
      return (await db.feedCalendars()).singleWhere((c) => c.id == id);
    }

    test('304 keeps events and updates syncedAt; missing content does not send validator', () async {
      final day = DateTime.now().add(const Duration(days: 2));
      final cal = await subscribe('https://cal.example/work.ics');
      final headersSeen = <Map<String, String>>[];
      var mode = '200';
      FeedSync.instance.client = MockClient((req) async {
        headersSeen.add(Map.of(req.headers));
        if (mode == '304') return http.Response('', 304, headers: {'etag': '"c2"'});
        return http.Response(
          _ics('standup', day),
          200,
          headers: {'etag': '"c1"', 'last-modified': 'Wed, 30 Dec 2026 08:00:00 GMT'},
        );
      });

      expect(await FeedSync.instance.sync(db, cal), 1);
      expect(headersSeen.last.containsKey('If-None-Match'), isFalse);

      final beforeEvents = await db.eventsOf(cal.id);
      final oldSynced = DateTime.now().subtract(const Duration(hours: 3));
      final loaded = (await db.feedCalendars()).single.copyWith(syncedAt: Value(oldSynced));
      await db.updateCalendar(loaded);

      mode = '304';
      expect(await FeedSync.instance.sync(db, loaded), 1);
      expect(headersSeen.last['If-None-Match'], '"c1"');
      expect(headersSeen.last['If-Modified-Since'], 'Wed, 30 Dec 2026 08:00:00 GMT');
      expect((await db.eventsOf(cal.id)).map((e) => e.id), beforeEvents.map((e) => e.id));
      expect((await db.feedCalendars()).single.syncedAt!.isAfter(oldSynced), isTrue);

      // Delete events: content is gone so validators must not be sent.
      await db.delete(db.events).go();
      mode = '200';
      await FeedSync.instance.sync(db, (await db.feedCalendars()).single);
      expect(headersSeen.last.containsKey('If-None-Match'), isFalse);
      expect(headersSeen.last.containsKey('If-Modified-Since'), isFalse);
    });

    test('changed calendar URL forgets old validator', () async {
      final day = DateTime.now().add(const Duration(days: 2));
      final cal = await subscribe('https://cal.example/old.ics');
      final headersSeen = <String, Map<String, String>>{};
      FeedSync.instance.client = MockClient((req) async {
        headersSeen[req.url.toString()] = Map.of(req.headers);
        return http.Response(_ics('ev', day), 200, headers: {'etag': '"old-cal"'});
      });

      await FeedSync.instance.sync(db, cal);
      final updated = (await db.feedCalendars()).single.copyWith(icsUrl: const Value('https://cal.example/new.ics'));
      await db.updateCalendar(updated);
      await FeedSync.instance.sync(db, updated);

      expect(headersSeen['https://cal.example/new.ics']!.containsKey('If-None-Match'), isFalse);
      final row = await (db.select(db.settings)..where((s) => s.key.equals(calendarValidatorsKey))).getSingle();
      expect(row.value, isNot(contains('old.ics')));
    });

    test('two simultaneous calendar syncs share one request', () async {
      final day = DateTime.now().add(const Duration(days: 2));
      final cal = await subscribe('https://cal.example/shared.ics');
      final gate = Completer<void>();
      var calls = 0;
      FeedSync.instance.client = MockClient((_) async {
        calls++;
        await gate.future;
        return http.Response(_ics('shared', day), 200);
      });

      final a = FeedSync.instance.sync(db, cal);
      final b = FeedSync.instance.sync(db, cal);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      gate.complete();
      await Future.wait([a, b]);
      expect(calls, 1);
    });

    test('unexpected 304 without saved validator throws FeedSyncError', () async {
      final cal = await subscribe('https://cal.example/unsolicited.ics');
      FeedSync.instance.client = MockClient((_) async => http.Response('', 304));
      await expectLater(
        FeedSync.instance.sync(db, cal),
        throwsA(isA<FeedSyncError>().having((e) => e.message, 'message', contains('status 304'))),
      );
    });

    test('malformed calendar URL throws FeedSyncError instead of FormatException', () async {
      final cal = await subscribe('http://[::1');
      FeedSync.instance.client = MockClient((_) async => http.Response('', 200));
      await expectLater(FeedSync.instance.sync(db, cal), throwsA(isA<FeedSyncError>()));
    });

    test('fingerprint mismatches or age > 7 days skip conditional headers and 304 keeps parsedAt', () async {
      final day = DateTime.now().add(const Duration(days: 2));
      final url = 'https://cal.example/fp.ics';
      final cal = await subscribe(url);
      final sent = <Map<String, String>>[];
      var mode = '200';
      FeedSync.instance.client = MockClient((req) async {
        sent.add(Map.of(req.headers));
        if (mode == '304') return http.Response('', 304, headers: {'etag': '"c2"'});
        return http.Response(_ics('ev1', day), 200, headers: {'etag': '"c1"'});
      });

      await FeedSync.instance.sync(db, cal);
      Future<Map<String, dynamic>> readEntry() async {
        final row = await (db.select(db.settings)..where((s) => s.key.equals(calendarValidatorsKey))).getSingle();
        return (jsonDecode(row.value) as Map)[url] as Map<String, dynamic>;
      }

      final parsedAtBefore = (await readEntry())['parsedAt'] as int;
      final loaded = (await db.feedCalendars()).single;
      mode = '304';
      await FeedSync.instance.sync(db, loaded);
      expect(sent.last['If-None-Match'], '"c1"');
      expect((await readEntry())['parsedAt'], parsedAtBefore, reason: '304 must not refresh parsedAt');

      Future<void> rewriteEntry(Map<String, dynamic> patch) async {
        final row = await (db.select(db.settings)..where((s) => s.key.equals(calendarValidatorsKey))).getSingle();
        final all = (jsonDecode(row.value) as Map).cast<String, dynamic>();
        all[url] = {...(all[url] as Map).cast<String, dynamic>(), ...patch};
        await db.writeSetting(calendarValidatorsKey, jsonEncode(all));
      }

      // Too old (> 7 days).
      mode = '200';
      await rewriteEntry({'parsedAt': DateTime.now().subtract(const Duration(days: 8)).millisecondsSinceEpoch});
      await FeedSync.instance.sync(db, loaded);
      expect(sent.last.containsKey('If-None-Match'), isFalse);

      // Another time zone.
      await rewriteEntry({'zone': '720 780'});
      await FeedSync.instance.sync(db, loaded);
      expect(sent.last.containsKey('If-None-Match'), isFalse);

      // Different parser version.
      await rewriteEntry({'parserVersion': calendarIcsParserVersion + 99});
      await FeedSync.instance.sync(db, loaded);
      expect(sent.last.containsKey('If-None-Match'), isFalse);

      // As many events, but another one: a backup was put back.
      await FeedSync.instance.sync(db, loaded);
      expect(sent.last['If-None-Match'], '"c1"');
      await (db.update(db.events)).write(const EventsCompanion(title: Value('From an older backup')));
      await FeedSync.instance.sync(db, loaded);
      expect(sent.last.containsKey('If-None-Match'), isFalse);
      expect((await db.eventsOf(cal.id)).single.title, isNot('From an older backup'));
    });

    test('concurrent syncs of two different calendars keep both validators', () async {
      final day = DateTime.now().add(const Duration(days: 2));
      final a = await subscribe('https://cal.example/a.ics');
      final b = await subscribe('https://cal.example/b.ics');
      FeedSync.instance.client = MockClient((req) async {
        final tag = req.url.path.contains('a.ics') ? '"ea"' : '"eb"';
        return http.Response(_ics(req.url.path, day), 200, headers: {'etag': tag});
      });

      await Future.wait([FeedSync.instance.sync(db, a), FeedSync.instance.sync(db, b)]);
      final row = await (db.select(db.settings)..where((s) => s.key.equals(calendarValidatorsKey))).getSingle();
      final map = jsonDecode(row.value) as Map;
      expect(map.keys, containsAll(['https://cal.example/a.ics', 'https://cal.example/b.ics']));
    });
  });

  group('EcbRates shared refresh', () {
    test('two simultaneous refreshes share one request', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final gate = Completer<void>();
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        await gate.future;
        return http.Response(
          '<gesmes:Envelope><Cube><Cube time="2026-12-30"><Cube currency="USD" rate="1.10"/></Cube></Cube></gesmes:Envelope>',
          200,
        );
      });

      final a = EcbRates(db, client: client).refresh(daily: true);
      final b = EcbRates(db, client: client).refresh(daily: true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      gate.complete();
      expect(await Future.wait([a, b]), [1, 1]);
      expect(calls, 1);
    });
  });
}

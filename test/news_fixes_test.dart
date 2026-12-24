// The news list: every alphabet, feeds that fail for a moment, and the list of sources.
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/news/news_page.dart';
import 'package:hub/apps/news/news_service.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';

import 'flows_test.dart' as flows;

const _rfcMonths = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _date(DateTime d) {
  final u = d.toUtc();
  String two(int n) => '$n'.padLeft(2, '0');
  return '${u.day} ${_rfcMonths[u.month - 1]} ${u.year} ${two(u.hour)}:${two(u.minute)}:00 GMT';
}

String _rss(List<String> titles, [DateTime? at]) =>
    '<?xml version="1.0" encoding="utf-8"?><rss><channel>${[for (final t in titles) '<item><title><![CDATA[$t]]></title><link>https://n.example/${Uri.encodeComponent(t)}</link><pubDate>${_date(at ?? DateTime.now())}</pubDate></item>'].join()}</channel></rss>';

void main() {
  final news = NewsService.instance;
  void reset() {
    news
      ..items = []
      ..fetchedAt = null
      ..lastError = null
      ..failed.clear();
  }

  setUp(reset);
  tearDown(reset);

  group('refresh', () {
    late AppDatabase db;
    late AppSettings settings;
    const one = NewsSource('One', 'https://one.example/feed', 'Greece');
    const two = NewsSource('Two', 'https://two.example/feed', 'Tech');
    var feeds = <String, String>{};

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      settings = AppSettings(db);
      await settings.load();
      await news.saveSources(settings, [one, two, for (final d in defaultNewsSources) d.copyWith(on: false)]);
    });
    tearDown(() => db.close());

    Future<void> refresh() => http.runWithClient(
      () => news.refresh(settings),
      () => MockClient((r) async {
        final body = feeds[r.url.host];
        return body == null ? http.Response('', 503) : http.Response.bytes(utf8.encode(body), 200);
      }),
    );
    List<String> titles() => [for (final i in news.items) i.title];

    test('Greek stories all show, and the same story twice shows once', () async {
      feeds = {
        'one.example': _rss(['Βροχές στην Αθήνα', 'Απεργία στα τρένα', 'New chip!']),
        'two.example': _rss(['New chip', 'βροχές στην Αθήνα']),
      };
      await refresh();
      expect(titles(), unorderedEquals(['Βροχές στην Αθήνα', 'Απεργία στα τρένα', 'New chip!']));
    });

    test('a feed that fails once keeps its stories, and is tried again soon', () async {
      feeds = {
        'one.example': _rss(['Old one']),
        'two.example': _rss(['Old two']),
      };
      await refresh();
      feeds = {
        'one.example': _rss(['New one']),
      };
      await refresh();
      expect(news.failed, ['Two']);
      expect(titles(), unorderedEquals(['New one', 'Old two']));
      expect((jsonDecode(settings.raw('news.cache')!) as Map)['items'], hasLength(2));
      expect(news.stale, isFalse);
      news.fetchedAt = DateTime.now().subtract(const Duration(minutes: 6));
      expect(news.stale, isTrue, reason: 'half an hour is long to miss a feed');

      // Back again: its old stories go.
      feeds['two.example'] = _rss(['New two']);
      await refresh();
      expect(titles(), unorderedEquals(['New one', 'New two']));
      news.fetchedAt = DateTime.now().subtract(const Duration(minutes: 6));
      expect(news.stale, isFalse);

      // Switched off is not the same as failed.
      await news.saveSources(settings, [
        one,
        two.copyWith(on: false),
        for (final d in defaultNewsSources) d.copyWith(on: false),
      ]);
      await refresh();
      expect(titles(), ['New one']);
    });

    test('a feed added while the news loads is loaded too', () async {
      feeds = {
        'one.example': _rss(['First']),
        'two.example': _rss(['Second']),
      };
      final off = [for (final d in defaultNewsSources) d.copyWith(on: false)];
      await news.saveSources(settings, [one, ...off]);
      final running = refresh();
      await news.saveSources(settings, [one, two, ...off]);
      await refresh();
      await running;
      expect(titles(), unorderedEquals(['First', 'Second']));
    });

    test('a story dated later than now counts as new, not as the future', () async {
      feeds = {
        'one.example': _rss(['Tomorrow'], DateTime.now().add(const Duration(hours: 9))),
        'two.example': _rss(['Now']),
      };
      await refresh();
      expect(news.items.every((i) => !i.published!.isAfter(DateTime.now())), isTrue);
    });

    test('a feed that is gone for good does not leave its last stories forever', () async {
      feeds = {
        'one.example': _rss(['Fresh']),
        'two.example': _rss(['Ancient'], DateTime.now().subtract(const Duration(days: 9))),
      };
      await refresh();
      expect(titles(), contains('Ancient'));
      feeds.remove('two.example');
      await refresh();
      expect(titles(), ['Fresh']);
    });
  });

  test('a feed in an older alphabet reads as it should', () {
    List<int> greek(String s) => [for (final c in s.runes) c < 128 ? c : c - 0x0370 + 0xA0];
    final body = greek(
      '<?xml version="1.0" encoding="ISO-8859-7"?><rss><channel><item><title>Αθήνα</title><link>/a</link></item></channel></rss>',
    );
    final text = decodeFeed(Uint8List.fromList(body));
    expect(parseFeed(text, const NewsSource('T', 'https://n.example/feed', 'Greece')).single.title, 'Αθήνα');
    expect(decodeFeed(Uint8List.fromList([0x63, 0x61, 0x66, 0xE9]), 'text/xml; charset=iso-8859-1'), 'café');
    // Says one thing and is another: what it is counts.
    expect(decodeFeed(utf8.encode('<?xml encoding="iso-8859-1"?>é')), endsWith('é'));
    expect(decodeFeed(Uint8List.fromList([0xFF, 0xFE, 0xB1, 0x03])), 'α');
  });

  test('links: relative ones work, a missing one is the name of the story, and only web pages count', () {
    final items = parseFeed(
      '<rss><channel><item><title>A</title><link>/news/a</link></item>'
      '<item><title>B</title><link/><guid>https://n.example/b</guid></item>'
      '<item><title>C</title><link>intent://x#Intent;end</link></item>'
      '<item><title>D</title><link>javascript:alert(1)</link></item></channel></rss>',
      const NewsSource('T', 'https://n.example/feed', 'Tech'),
    );
    expect(items.map((i) => i.link), ['https://n.example/news/a', 'https://n.example/b']);
  });

  test('dates as feeds write them', () {
    DateTime at(String s) => parseFeedDate(s)!.toUtc();
    expect(at('Fri, 30 Oct 26 10:00:00 +01:00'), DateTime.utc(2026, 10, 30, 9));
    expect(at('Fri, 30 Oct 2026 10:00:00 EET'), DateTime.utc(2026, 10, 30, 8));
    expect(at('30 Oct 2026 10:00 GMT'), DateTime.utc(2026, 10, 30, 10));
  });

  test('addresses of feeds as people type them', () {
    expect(feedAddress(' example.com/feed '), 'https://example.com/feed');
    for (final bad in ['', 'not a link', 'http://[bad', 'file:///x', 'feed']) {
      expect(feedAddress(bad), isNull, reason: bad);
    }
  });

  test('codes in titles and summaries read as characters', () {
    final items = parseFeed(
      '<rss><channel><item><title><![CDATA[It&#8230; &#x27;works&#x27; &eacute;&#8212;ok]]></title><link>x</link>'
      '<description><![CDATA[<p>More&nbsp;here [&hellip;]</p>]]></description></item></channel></rss>',
      const NewsSource('T', 'x', 'Tech'),
    );
    expect(items.single.title, "It… 'works' é—ok");
    expect(items.single.summary, 'More here […]');
  });

  testWidgets('Reset and Remove can be undone, so own feeds are not lost by a tap', (t) async {
    const own = NewsSource('Campus paper', 'https://campus.example/feed', 'General');
    final db = await flows.pumpPage(
      t,
      (const Size(412, 915), false, 1.0),
      () => const NewsSourcesPage(),
      demo: false,
      before: (s) => news.saveSources(s, [own, ...defaultNewsSources]),
    );
    final settings = t.element(find.byType(NewsSourcesPage)).settingsOnce;
    bool saved() => news.sources(settings).any((s) => s.url == own.url);
    for (final tap in [find.text('Reset'), find.byTooltip('Remove')]) {
      expect(find.text('Campus paper'), findsOneWidget);
      await t.tap(tap);
      await flows.settle(t);
      expect(find.text('Campus paper'), findsNothing);
      expect(saved(), isFalse);
      await t.tap(find.text('Undo'));
      await flows.settle(t);
      expect(find.text('Campus paper'), findsOneWidget);
      expect(saved(), isTrue);
    }
    await flows.done(t, db);
  });
}

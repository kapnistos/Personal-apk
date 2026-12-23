// The news list: every alphabet, feeds that fail for a moment, and the list of sources.
import 'dart:convert';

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

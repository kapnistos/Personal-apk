import 'dart:async';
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
import 'package:hub/core/theme.dart';

String _rss(List<String> titles, {DateTime? at}) {
  final d = (at ?? DateTime.now()).toUtc();
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final stamp =
      '${d.day} ${months[d.month - 1]} ${d.year} ${'${d.hour}'.padLeft(2, '0')}:${'${d.minute}'.padLeft(2, '0')}:00 GMT';
  return '<?xml version="1.0" encoding="utf-8"?><rss><channel>'
      '${[for (final t in titles) '<item><title>$t</title><link>https://n.example/${Uri.encodeComponent(t)}</link><pubDate>$stamp</pubDate></item>'].join()}'
      '</channel></rss>';
}

Future<void> _waitUntil(WidgetTester t, bool Function() check, {Duration timeout = const Duration(seconds: 5)}) async {
  final end = DateTime.now().add(timeout);
  while (!check() && DateTime.now().isBefore(end)) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await t.pump();
  }
}

void main() {
  final news = NewsService.instance;

  void resetNews() {
    news
      ..items = []
      ..fetchedAt = null
      ..lastError = null
      ..failed.clear();
  }

  setUp(resetNews);
  tearDown(resetNews);

  Future<(AppDatabase, AppSettings, ScrollController)> pumpNews(
    WidgetTester t, {
    List<NewsItem>? initialItems,
    DateTime? fetchedAt,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    final settings = AppSettings(db);
    await settings.load();
    final off = [for (final d in defaultNewsSources) d.copyWith(on: false)];
    await news.saveSources(settings, [
      const NewsSource('One', 'https://one.example/feed', 'General'),
      const NewsSource('Two', 'https://two.example/feed', 'Tech'),
      ...off,
    ]);
    if (initialItems != null) {
      news.items = initialItems;
      news.fetchedAt = fetchedAt;
    }
    final scroll = ScrollController();
    addTearDown(() async {
      scroll.dispose();
      await db.close();
    });
    await t.pumpWidget(
      Hub(
        db: db,
        settings: settings,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: PrimaryScrollController(controller: scroll, child: const NewsPage()),
        ),
      ),
    );
    return (db, settings, scroll);
  }

  testWidgets('cold start with empty list shows first source before second finishes', (t) async {
    final gateTwo = Completer<void>();
    await http.runWithClient(
      () async {
        await pumpNews(t);
        await _waitUntil(t, () => news.items.any((i) => i.title == 'First headline'));
        expect(find.text('First headline'), findsOneWidget);
        expect(find.text('Second headline'), findsNothing);
        gateTwo.complete();
        await _waitUntil(t, () => news.items.any((i) => i.title == 'Second headline'));
        expect(find.text('Second headline'), findsOneWidget);
      },
      () => MockClient((req) async {
        if (req.url.host == 'two.example') await gateTwo.future;
        final title = req.url.host == 'one.example' ? 'First headline' : 'Second headline';
        return http.Response.bytes(utf8.encode(_rss([title])), 200);
      }),
    );
  });

  testWidgets('scrolled down freezes list during progressive arrivals and updates back at top', (t) async {
    final now = DateTime.now();
    final cached = [
      for (var i = 0; i < 20; i++)
        NewsItem(
          title: 'Cached $i',
          link: 'https://c.example/$i',
          source: 'One',
          topic: 'General',
          published: now.subtract(Duration(minutes: i + 10)),
        ),
    ];
    final gateOne = Completer<void>();
    final gateTwo = Completer<void>();
    await http.runWithClient(
      () async {
        final (_, _, scroll) = await pumpNews(
          t,
          initialItems: cached,
          fetchedAt: now.subtract(const Duration(hours: 2)),
        );
        await t.pump();
        await t.tap(find.text('Latest'));
        await t.pump();
        scroll.jumpTo(300);
        await t.pump();
        final offsetBefore = scroll.offset;

        gateOne.complete();
        await _waitUntil(t, () => news.items.any((i) => i.title == 'Fresh one'));
        expect(scroll.offset, offsetBefore);
        expect(find.text('Fresh one'), findsNothing);

        gateTwo.complete();
        await _waitUntil(t, () => news.items.any((i) => i.title == 'Fresh two'));
        expect(scroll.offset, offsetBefore);
        expect(find.text('Fresh two'), findsNothing);

        scroll.jumpTo(0);
        await t.pump();
        expect(find.text('Fresh one'), findsOneWidget);
        expect(find.text('Fresh two'), findsOneWidget);
      },
      () => MockClient((req) async {
        if (req.url.host == 'one.example') {
          await gateOne.future;
          return http.Response.bytes(utf8.encode(_rss(['Fresh one'])), 200);
        }
        await gateTwo.future;
        return http.Response.bytes(utf8.encode(_rss(['Fresh two'])), 200);
      }),
    );
  });

  testWidgets('held still while reading, the new stories come when a wider window shows the top again', (t) async {
    final now = DateTime.now();
    final cached = [
      for (var i = 0; i < 9; i++)
        NewsItem(
          title: 'Cached $i',
          link: 'https://c.example/$i',
          source: 'One',
          topic: 'General',
          published: now.subtract(Duration(minutes: i + 10)),
        ),
    ];
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 600);
    addTearDown(t.view.reset);
    final gate = Completer<void>();
    await http.runWithClient(
      () async {
        final (_, _, scroll) = await pumpNews(
          t,
          initialItems: cached,
          fetchedAt: now.subtract(const Duration(hours: 2)),
        );
        await t.pump();
        await t.tap(find.text('Latest'));
        await t.pump();
        scroll.jumpTo(scroll.position.maxScrollExtent);
        expect(scroll.offset, greaterThan(48));
        await t.pump();
        gate.complete();
        await _waitUntil(t, () => news.items.any((i) => i.title == 'Fresh two') && !news.stale);
        await t.pump();
        expect(find.text('Fresh two', skipOffstage: false), findsNothing);
        t.view.physicalSize = const Size(1200, 2400);
        for (var i = 0; i < 4; i++) {
          await t.pump(const Duration(milliseconds: 50));
        }
        expect(t.takeException(), isNull);
        expect(find.text('Fresh two', skipOffstage: false), findsOneWidget);
        t.view.reset();
        await t.pumpWidget(const SizedBox());
      },
      () => MockClient((req) async {
        await gate.future;
        return http.Response.bytes(utf8.encode(_rss([req.url.host == 'one.example' ? 'Fresh one' : 'Fresh two'])), 200);
      }),
    );
  });

  testWidgets('tab tap scrolls NewsPage to top via PrimaryScrollController', (t) async {
    final now = DateTime.now();
    final cached = [
      for (var i = 0; i < 20; i++)
        NewsItem(
          title: 'Story $i',
          link: 'https://c.example/$i',
          source: 'One',
          topic: 'General',
          published: now.subtract(Duration(minutes: i + 1)),
        ),
    ];
    final (_, _, scroll) = await pumpNews(t, initialItems: cached, fetchedAt: now);
    await t.pump();
    await t.tap(find.text('Latest'));
    await t.pump();
    scroll.jumpTo(350);
    await t.pump();
    expect(scroll.offset, 350);
    unawaited(scroll.animateTo(0, duration: const Duration(milliseconds: 100), curve: Curves.easeOut));
    await t.pumpAndSettle();
    expect(scroll.offset, 0);
  });

  testWidgets('editing sources while scrolled down unfreezes and shows updated list', (t) async {
    final now = DateTime.now();
    final cached = [
      for (var i = 0; i < 20; i++)
        NewsItem(
          title: 'Old $i',
          link: 'https://c.example/$i',
          source: 'One',
          topic: 'General',
          published: now.subtract(Duration(minutes: i + 10)),
        ),
    ];
    final gate = Completer<void>();
    await http.runWithClient(
      () async {
        final (_, _, scroll) = await pumpNews(
          t,
          initialItems: cached,
          fetchedAt: now.subtract(const Duration(hours: 2)),
        );
        await t.pump();
        await t.tap(find.text('Latest'));
        await t.pump();
        scroll.jumpTo(300);
        await t.pump();
        gate.complete();
        await _waitUntil(t, () => news.items.any((i) => i.title == 'Updated source story'));

        await t.tap(find.byTooltip('Sources'));
        await t.pumpAndSettle();
        await t.tap(find.byIcon(Icons.arrow_back).first);
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
        await _waitUntil(t, () => find.text('Updated source story').evaluate().isNotEmpty);
        expect(find.text('Updated source story'), findsOneWidget);
        expect(find.text('Old 10'), findsNothing);
      },
      () => MockClient((req) async {
        await gate.future;
        return http.Response.bytes(utf8.encode(_rss(['Updated source story'])), 200);
      }),
    );
  });

  testWidgets('leaving NewsPage during a refresh does not throw', (t) async {
    final gate = Completer<void>();
    await http.runWithClient(
      () async {
        await pumpNews(t);
        await t.pump();
        await t.pumpWidget(const MaterialApp(home: SizedBox()));
        gate.complete();
        await _waitUntil(t, () => news.items.any((i) => i.title == 'Late story'));
        expect(t.takeException(), isNull);
      },
      () => MockClient((_) async {
        await gate.future;
        return http.Response.bytes(utf8.encode(_rss(['Late story'])), 200);
      }),
    );
  });
}

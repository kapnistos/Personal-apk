import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart' show MailCodec;
import 'package:xml/xml.dart';

import '../../core/fetch.dart';
import '../../core/first_start.dart' show startCountryKey;
import '../../core/html_entities.dart';
import '../../core/load_banner.dart' show HttpStatusError;
import '../../core/plain_http.dart';
import '../../core/settings.dart';

/// Saved ETag / Last-Modified per feed URL on this device only (never synced or backed up).
const newsValidatorsKey = 'device.news.validators';

/// A news feed (RSS or Atom) and the topic it belongs to.
class NewsSource {
  const NewsSource(this.name, this.url, this.topic, {this.on = true});
  final String name;
  final String url;
  final String topic;
  final bool on;

  NewsSource copyWith({bool? on}) => NewsSource(name, url, topic, on: on ?? this.on);

  Map<String, dynamic> toJson() => {'name': name, 'url': url, 'topic': topic, 'on': on};

  static NewsSource fromJson(Map<String, dynamic> j) =>
      NewsSource(j['name'] as String, j['url'] as String, j['topic'] as String, on: j['on'] as bool? ?? true);
}

const newsTopics = [
  'General',
  'Netherlands',
  'Greece',
  'Politics',
  'AI',
  'Tech',
  'Investing',
  'Economy',
  'Sports',
  'Science',
];

/// Free, public feeds from established newsrooms. Edit them in News → Sources.
const defaultNewsSources = [
  NewsSource('BBC World', 'https://feeds.bbci.co.uk/news/world/rss.xml', 'General'),
  NewsSource('The Guardian', 'https://www.theguardian.com/world/rss', 'General'),
  NewsSource('NOS', 'https://feeds.nos.nl/nosnieuwsalgemeen', 'Netherlands'),
  NewsSource('NL Times', 'https://nltimes.nl/rss', 'Netherlands'),
  NewsSource('Greek Reporter', 'https://greekreporter.com/feed/', 'Greece'),
  NewsSource('ERT News', 'https://www.ertnews.gr/feed/', 'Greece'),
  NewsSource('Politico Europe', 'https://www.politico.eu/feed/', 'Politics'),
  NewsSource('BBC Politics', 'https://feeds.bbci.co.uk/news/politics/rss.xml', 'Politics'),
  NewsSource('Guardian Politics', 'https://www.theguardian.com/politics/rss', 'Politics'),
  NewsSource('The Verge AI', 'https://www.theverge.com/rss/ai-artificial-intelligence/index.xml', 'AI'),
  NewsSource('Ars Technica AI', 'https://arstechnica.com/ai/feed/', 'AI'),
  NewsSource('MIT Technology Review AI', 'https://www.technologyreview.com/topic/artificial-intelligence/feed', 'AI'),
  NewsSource('Ars Technica', 'https://feeds.arstechnica.com/arstechnica/index', 'Tech'),
  NewsSource('Hacker News', 'https://hnrss.org/frontpage?points=200', 'Tech'),
  NewsSource('CNBC Investing', 'https://www.cnbc.com/id/15839069/device/rss/rss.html', 'Investing'),
  NewsSource('MarketWatch', 'https://feeds.marketwatch.com/marketwatch/topstories/', 'Investing'),
  NewsSource('CNBC Markets', 'https://www.cnbc.com/id/100003114/device/rss/rss.html', 'Investing'),
  NewsSource('CNBC Economy', 'https://www.cnbc.com/id/20910258/device/rss/rss.html', 'Economy'),
  NewsSource('Guardian Economics', 'https://www.theguardian.com/business/economics/rss', 'Economy'),
  NewsSource('BBC Business', 'https://feeds.bbci.co.uk/news/business/rss.xml', 'Economy'),
  NewsSource('BBC Sport', 'https://feeds.bbci.co.uk/sport/rss.xml', 'Sports'),
  NewsSource('BBC Athletics', 'https://feeds.bbci.co.uk/sport/athletics/rss.xml', 'Sports'),
  NewsSource('BBC Science', 'https://feeds.bbci.co.uk/news/science_and_environment/rss.xml', 'Science'),
];

/// Topics about one country, for the people who live there.
const _countryTopics = {'NL': 'Netherlands', 'GR': 'Greece'};

/// The feeds [s] starts with. A new install only gets the news of its own country; one from before keeps them all.
List<NewsSource> standardSources(AppSettings s) {
  final country = s.raw(startCountryKey);
  if (country == null) return defaultNewsSources;
  return [
    for (final d in defaultNewsSources)
      if (!_countryTopics.containsValue(d.topic) || d.topic == _countryTopics[country]) d,
  ];
}

/// The topics to offer: every one, but another country's only once there is a feed for it.
List<String> topicsFor(AppSettings s, List<NewsSource> sources) => [
  for (final t in newsTopics)
    if (s.raw(startCountryKey) == null || !_countryTopics.containsValue(t) || sources.any((x) => x.topic == t)) t,
];

/// Older topic names, so feeds saved before the topics changed still land somewhere.
const _renamedTopics = {'World': 'General', 'Tech & AI': 'Tech', 'Markets': 'Investing'};

class NewsItem {
  NewsItem({
    required this.title,
    required this.link,
    required this.source,
    required this.topic,
    this.summary = '',
    this.published,
    this.image,
  });

  final String title;
  final String link;
  final String source;
  final String topic;
  final String summary;
  final DateTime? published;
  final String? image;

  Map<String, dynamic> toJson() => {
    'title': title,
    'link': link,
    'source': source,
    'topic': topic,
    'summary': summary,
    'published': published?.millisecondsSinceEpoch,
    'image': image,
  };

  static NewsItem fromJson(Map<String, dynamic> j) => NewsItem(
    title: j['title'] as String,
    link: j['link'] as String,
    source: j['source'] as String,
    topic: j['topic'] as String,
    summary: j['summary'] as String? ?? '',
    published: j['published'] == null ? null : DateTime.fromMillisecondsSinceEpoch(j['published'] as int),
    image: j['image'] as String?,
  );
}

const _months = {
  'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6, //
  'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
};

/// Reads RSS dates ("Fri, 30 Oct 2026 07:12:00 +0100" or "GMT") and ISO dates.
DateTime? parseFeedDate(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final s = raw.trim();
  final iso = DateTime.tryParse(s);
  if (iso != null) return iso.toLocal();
  final m = RegExp(
    r'(\d{1,2})\s+([A-Za-z]{3})[a-z]*\s+(\d{4}|\d{2})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([+-]\d{2}:?\d{2}|[A-Z]{1,4})?',
  ).firstMatch(s);
  if (m == null) return null;
  final month = _months[m[2]!.toLowerCase()];
  if (month == null) return null;
  var d = DateTime.utc(
    m[3]!.length == 2 ? 2000 + int.parse(m[3]!) : int.parse(m[3]!),
    month,
    int.parse(m[1]!),
    int.parse(m[4]!),
    int.parse(m[5]!),
    int.parse(m[6] ?? '0'),
  );
  final zone = m[7]?.replaceAll(':', '');
  if (zone != null && (zone.startsWith('+') || zone.startsWith('-'))) {
    final sign = zone.startsWith('-') ? -1 : 1;
    final mins = int.parse(zone.substring(1, 3)) * 60 + int.parse(zone.substring(3, 5));
    d = d.subtract(Duration(minutes: sign * mins));
  } else if (zone != null) {
    const zones = {
      'EST': -5,
      'EDT': -4,
      'CST': -6,
      'CDT': -5,
      'PST': -8,
      'PDT': -7,
      'BST': 1,
      'CET': 1,
      'CEST': 2,
      'EET': 2,
      'EEST': 3,
    };
    d = d.subtract(Duration(hours: zones[zone] ?? 0));
  }
  return d.toLocal();
}

String _plain(String html) =>
    decodeEntities(html.replaceAll(RegExp(r'<[^>]+>'), ' ')).replaceAll(RegExp(r'\s+'), ' ').trim();

/// The text of a feed. UTF-8 when it is that, whatever it claims; otherwise the alphabet it names, as some older
/// Greek and Dutch sites still use their own.
String decodeFeed(Uint8List bytes, [String? contentType]) {
  if (bytes.length >= 2 && (bytes[0] == 0xFF && bytes[1] == 0xFE || bytes[0] == 0xFE && bytes[1] == 0xFF)) {
    final low = bytes[0] == 0xFF ? 0 : 1;
    return String.fromCharCodes([
      for (var i = 2; i + 1 < bytes.length; i += 2) bytes[i + low] | bytes[i + 1 - low] << 8,
    ]);
  }
  try {
    return utf8.decode(bytes);
  } on FormatException {
    final start = latin1.decode(bytes.sublist(0, bytes.length < 200 ? bytes.length : 200));
    var named =
        (RegExp(r'''encoding\s*=\s*["']([^"']+)''').firstMatch(start) ??
                RegExp(r'charset\s*=\s*"?([^";\s]+)', caseSensitive: false).firstMatch(contentType ?? ''))
            ?.group(1)
            ?.toLowerCase();
    // Browsers read it this way too: what calls itself Latin 1 is nearly always the Windows version of it.
    if (named == 'iso-8859-1' || named == 'latin1') named = 'windows-1252';
    return MailCodec.decodeAsText(bytes, '8bit', named ?? 'utf-8');
  }
}

/// Where [raw] in a feed from [source] leads, or null when that is no page on the web.
String? _webLink(String? raw, NewsSource source) {
  final link = raw?.trim() ?? '';
  if (link.isEmpty) return null;
  try {
    final u = Uri.parse(source.url).resolve(link);
    return !u.hasScheme || u.isScheme('http') || u.isScheme('https') ? '$u' : null;
  } on FormatException {
    return null;
  }
}

/// Items from an RSS 2.0 or Atom document.
List<NewsItem> parseFeed(String body, NewsSource source) {
  final doc = XmlDocument.parse(body);
  String? text(XmlElement e, String name) => e.findElements(name).firstOrNull?.innerText.trim();
  final out = <NewsItem>[];
  for (final item in doc.findAllElements('item')) {
    final title = text(item, 'title');
    final guid = item.findElements('guid').firstOrNull;
    // Some feeds leave the link out, because the story's name is its address.
    final link =
        _webLink(text(item, 'link'), source) ??
        (guid?.getAttribute('isPermaLink') != 'false' && (guid?.innerText.trim().startsWith('http') ?? false)
            ? _webLink(guid!.innerText, source)
            : null);
    if (title == null || link == null || title.isEmpty) continue;
    final image =
        item.findElements('media:thumbnail').firstOrNull?.getAttribute('url') ??
        item.findElements('media:content').firstOrNull?.getAttribute('url') ??
        item
            .findElements('enclosure')
            .where((e) => (e.getAttribute('type') ?? '').startsWith('image'))
            .firstOrNull
            ?.getAttribute('url');
    out.add(
      NewsItem(
        title: _plain(title),
        link: link,
        source: source.name,
        topic: source.topic,
        summary: _plain(text(item, 'description') ?? ''),
        published: parseFeedDate(text(item, 'pubDate') ?? text(item, 'dc:date')),
        image: _webLink(image, source),
      ),
    );
  }
  for (final entry in doc.findAllElements('entry')) {
    final title = text(entry, 'title');
    final links = entry.findElements('link').toList();
    final href =
        (links.where((l) => (l.getAttribute('rel') ?? 'alternate') == 'alternate').firstOrNull ?? links.firstOrNull)
            ?.getAttribute('href');
    final link = _webLink(href, source);
    if (title == null || link == null) continue;
    out.add(
      NewsItem(
        title: _plain(title),
        link: link,
        source: source.name,
        topic: source.topic,
        summary: _plain(text(entry, 'summary') ?? text(entry, 'content') ?? ''),
        published: parseFeedDate(text(entry, 'published') ?? text(entry, 'updated')),
      ),
    );
  }
  return out;
}

/// Parses one fetched feed on a background isolate. Null when the feed could not be read.
Future<List<NewsItem>?> _parseFeedInBackground(NewsSource src, Uint8List bytes, String? type) => Isolate.run(() {
  try {
    return parseFeed(decodeFeed(bytes, type), src).take(25).toList();
  } catch (_) {
    return null;
  }
});

/// Loads every enabled feed, newest first, and keeps a copy for offline reading.
class NewsService {
  NewsService._();
  static final instance = NewsService._();

  List<NewsItem> items = [];
  DateTime? fetchedAt;
  final failed = <String>[];

  /// Why the last refresh got nothing at all (every feed failed), or null when at least one feed loaded.
  Object? lastError;

  List<NewsSource> sources(AppSettings s) {
    final raw = s.raw('news.sources');
    final standard = standardSources(s);
    if (raw == null) return standard;
    try {
      final saved = [
        for (final j in jsonDecode(raw) as List)
          () {
            final x = NewsSource.fromJson((j as Map).cast<String, dynamic>());
            final topic = _renamedTopics[x.topic];
            return topic == null ? x : NewsSource(x.name, x.url, topic, on: x.on);
          }(),
      ];
      // Feeds added to the defaults later appear for everyone, switched on.
      final known = {for (final x in saved) x.url};
      return [...saved, ...standard.where((d) => !known.contains(d.url))];
    } catch (_) {
      return standard;
    }
  }

  /// Maximum number of feeds downloaded at the same time.
  static const maxConcurrent = 6;

  /// Maximum number of stories persisted in `news.cache`.
  static const _cacheLimit = 250;

  static _NewsValidatorStore _loadValidatorStore(AppSettings s) {
    final raw = s.raw(newsValidatorsKey);
    if (raw == null) return _NewsValidatorStore.empty();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return _NewsValidatorStore.empty();
      final sig = decoded['sig'] is String ? decoded['sig'] as String : null;
      final rawValidators = decoded['validators'] is Map ? decoded['validators'] as Map : decoded;
      final validators = <String, HttpValidators>{};
      for (final e in rawValidators.entries) {
        if (e.key == 'sig' || e.key == 'validators' || e.key == 'counts') continue;
        final v = HttpValidators.fromJson(e.value);
        if (e.key is String && v != null && !v.isEmpty) validators[e.key as String] = v;
      }
      final counts = <String, int>{};
      final rawCounts = decoded['counts'];
      if (rawCounts is Map) {
        for (final e in rawCounts.entries) {
          if (e.key is String && e.value is int) counts[e.key as String] = e.value as int;
        }
      }
      return _NewsValidatorStore(sig: sig, validators: validators, counts: counts);
    } catch (_) {
      return _NewsValidatorStore.empty();
    }
  }

  static Future<void> _saveValidatorStore(AppSettings s, _NewsValidatorStore store) => s.setRaw(
    newsValidatorsKey,
    jsonEncode({
      if (store.sig != null) 'sig': store.sig,
      'validators': {for (final e in store.validators.entries) e.key: e.value.toJson()},
      'counts': store.counts,
    }),
    quiet: true,
  );

  static void _pruneValidators(Map<String, HttpValidators> map, List<NewsSource> sources) {
    final keep = {for (final x in sources) preferHttps(x.url)};
    map.removeWhere((url, _) => !keep.contains(url));
  }

  Future<void> saveSources(AppSettings s, List<NewsSource> list) async {
    await s.setRaw('news.sources', jsonEncode([for (final x in list) x.toJson()]));
    final store = _loadValidatorStore(s);
    final sig = _about(list);
    if (store.validators.isNotEmpty || store.counts.isNotEmpty) {
      final before = store.validators.length;
      _pruneValidators(store.validators, list);
      if (store.validators.length != before || store.sig != sig) {
        await _saveValidatorStore(
          s,
          _NewsValidatorStore(sig: store.sig == sig ? sig : null, validators: store.validators, counts: store.counts),
        );
      }
    }
  }

  void loadCache(AppSettings s) {
    if (items.isNotEmpty) return;
    final raw = s.raw('news.cache');
    if (raw == null) return;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      fetchedAt = DateTime.fromMillisecondsSinceEpoch(j['at'] as int);
      items = [for (final i in j['items'] as List) NewsItem.fromJson((i as Map).cast<String, dynamic>())];
    } catch (_) {}
  }

  /// Half an hour, or five minutes when a feed failed, so the missing one is tried again soon.
  bool get stale =>
      fetchedAt == null || DateTime.now().difference(fetchedAt!) > Duration(minutes: failed.isEmpty ? 30 : 5);

  Future<void>? _refreshing;
  final _updateListeners = <Object, void Function()>{};

  void _notifyListeners() {
    for (final cb in _updateListeners.values.toList()) {
      cb();
    }
  }

  /// The feeds the running refresh is about.
  String? _asked;
  static String _about(List<NewsSource> all) => [
    for (final x in all)
      if (x.on) '${x.url} ${x.topic} ${x.name}',
  ].join('\n');

  /// Fetches every enabled feed. Calls made while one is running share it, unless the feeds changed since it began:
  /// then a new one follows, or a feed just added would stay out for half an hour.
  ///
  /// When [onUpdate] is provided, it is called as each source finishes with new stories — including for callers
  /// that join a refresh already in progress.
  Future<void> refresh(AppSettings s, {void Function()? onUpdate}) async {
    // One for each call: the same page can wait twice, for this refresh and for the one after its sources changed.
    final call = Object();
    if (onUpdate != null) _updateListeners[call] = onUpdate;
    try {
      while (_refreshing != null) {
        final running = _refreshing!, same = _asked == _about(sources(s));
        await running;
        if (same) return;
      }
      _asked = _about(sources(s));
      await (_refreshing = _refresh(s).whenComplete(() => _refreshing = null));
    } finally {
      _updateListeners.remove(call);
    }
  }

  Future<void> _refresh(AppSettings s) async {
    final allSources = sources(s);
    final enabled = allSources.where((x) => x.on).toList();
    final currentSig = _about(allSources);
    final previous = List<NewsItem>.of(items);
    final store = _loadValidatorStore(s);
    final validators = store.validators;
    final counts = store.counts;
    final sigMatches = store.sig == currentSig;
    _pruneValidators(validators, allSources);

    final parsedBySource = <String, List<NewsItem>>{};
    final unchangedSources = <String>{};
    final failedNow = <String>[];
    final finishedSources = <String>{};
    Object? firstError;

    List<NewsItem> buildList({required bool finalPass}) {
      final all = <NewsItem>[for (final src in enabled) ...?parsedBySource[src.name]];
      // A feed that returned 304 is still up to date: keep all of its stories.
      all.addAll(previous.where((i) => unchangedSources.contains(i.source)));
      // A feed that failed this time keeps the stories it had, for up to a week.
      final weekAgo = DateTime.now().subtract(const Duration(days: 7));
      all.addAll(previous.where((i) => failedNow.contains(i.source) && (i.published?.isAfter(weekAgo) ?? true)));
      if (!finalPass) {
        final pending = {
          for (final src in enabled)
            if (!finishedSources.contains(src.name)) src.name,
        };
        all.addAll(previous.where((i) => pending.contains(i.source)));
      }
      // A clock or time zone that is off would keep a story on top, "in the future", for hours.
      final now = DateTime.now();
      for (final (i, x) in all.indexed) {
        if (x.published?.isAfter(now) ?? false) {
          all[i] = NewsItem.fromJson({...x.toJson(), 'published': now.millisecondsSinceEpoch});
        }
      }
      // The same story from two feeds shows once. Letters of every alphabet count, so Greek titles stay apart.
      final seen = <String>{};
      all.removeWhere((i) {
        final key = i.title.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');
        return key.isNotEmpty && !seen.add(key);
      });
      all.sort((a, b) => (b.published ?? DateTime(2000)).compareTo(a.published ?? DateTime(2000)));
      return all;
    }

    // The sources changed and this one could not be read: what is kept of it may be under its old topic or name. So the
    // next time it has to come in full.
    void forgetWhenChanged(String url) {
      if (!sigMatches) validators.remove(url);
    }

    await runLimited(enabled, maxConcurrent, (src) async {
      final urlKey = preferHttps(src.url);
      final prevCount = previous.where((i) => i.source == src.name).length;
      final savedCount = counts[src.name];
      // If news.cache truncated this source (fewer stories on device than last full load), do a full fetch.
      final hasFullContent = prevCount > 0 && (savedCount == null || prevCount >= savedCount);
      final savedValidator = (sigMatches && hasFullContent) ? validators[urlKey] : null;
      final headers = <String, String>{
        'User-Agent': 'Mozilla/5.0 (Ember news reader)',
        if (savedValidator != null) ...savedValidator.toHeaders(),
      };
      try {
        final res = await fetchGet(Uri.parse(urlKey), headers: headers, timeout: const Duration(seconds: 12));
        if (res.statusCode == 304) {
          if (savedValidator == null) throw const HttpStatusError(304);
          validators[urlKey] = savedValidator.mergeFromHeaders(res.headers);
          unchangedSources.add(src.name);
          finishedSources.add(src.name);
          return;
        }
        if (res.statusCode != 200) throw HttpStatusError(res.statusCode);
        // XML parsing of feeds can stutter scrolling, so it runs on its own isolate.
        final parsed = await _parseFeedInBackground(src, res.bodyBytes, res.headers['content-type']);
        if (parsed == null) {
          forgetWhenChanged(urlKey);
          failedNow.add(src.name);
          finishedSources.add(src.name);
          return;
        }
        final fresh = HttpValidators.fromHeaders(res.headers);
        if (fresh != null) {
          validators[urlKey] = fresh;
        } else {
          validators.remove(urlKey);
        }
        parsedBySource[src.name] = parsed;
        finishedSources.add(src.name);
        if (_updateListeners.isNotEmpty) {
          items = buildList(finalPass: false);
          _notifyListeners();
        }
      } catch (e) {
        firstError ??= e;
        forgetWhenChanged(urlKey);
        failedNow.add(src.name);
        finishedSources.add(src.name);
      }
    });

    failed
      ..clear()
      ..addAll(failedNow);
    // Nothing came in although feeds are switched on: offline, most likely. The screen says so above the old list.
    lastError = enabled.isNotEmpty && failedNow.length == enabled.length
        ? firstError ?? const FormatException('No feed could be read')
        : null;
    // Offline: keep what we had, and its time, so the next visit tries again.
    if (parsedBySource.isEmpty && unchangedSources.isEmpty && (previous.isNotEmpty || lastError != null)) {
      items = previous;
      return;
    }
    final all = buildList(finalPass: true);
    items = all;
    fetchedAt = DateTime.now();
    // A cache, not a preference: saved quietly so screens reading settings don't redraw.
    await s.setRaw(
      'news.cache',
      jsonEncode({
        'at': fetchedAt!.millisecondsSinceEpoch,
        'items': [for (final i in all.take(_cacheLimit)) i.toJson()],
      }),
      quiet: true,
    );
    final updatedSources = sources(s);
    _pruneValidators(validators, updatedSources);
    final newCounts = <String, int>{for (final src in enabled) src.name: all.where((i) => i.source == src.name).length};
    await _saveValidatorStore(
      s,
      // For the sources this was about: when they were changed meanwhile, the next one reads everything again.
      _NewsValidatorStore(sig: currentSig, validators: validators, counts: newCounts),
    );
  }

  /// The few stories to know right now: the newest from each topic, then the rest by time.
  List<NewsItem> briefing({int perTopic = 2, int max = 8, List<NewsItem>? from}) {
    final cutoff = DateTime.now().subtract(const Duration(hours: 36));
    final fresh = (from ?? items).where((i) => i.published == null || i.published!.isAfter(cutoff)).toList();
    final out = <NewsItem>[];
    for (final t in newsTopics) {
      out.addAll(fresh.where((i) => i.topic == t).take(perTopic));
    }
    out.sort((a, b) => (b.published ?? DateTime(2000)).compareTo(a.published ?? DateTime(2000)));
    return out.take(max).toList();
  }
}

class _NewsValidatorStore {
  const _NewsValidatorStore({this.sig, required this.validators, required this.counts});

  factory _NewsValidatorStore.empty() => _NewsValidatorStore(validators: {}, counts: {});

  final String? sig;
  final Map<String, HttpValidators> validators;
  final Map<String, int> counts;
}

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;

import '../../shell/shell.dart' show aboveBar;

import 'package:url_launcher/url_launcher.dart';

import '../../core/first_start.dart' show startCountryKey;
import '../../core/format.dart';
import '../../core/load_banner.dart';
import '../../core/plain_http.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/snack.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../claude/claude_bridge.dart';
import 'news_service.dart';

const newsColor = Color(0xFF8A5A44);

/// Opens a story. A feed is anyone's to write, so only pages on the web open, never a file or another app.
Future<bool> openArticle(String link) async {
  final u = Uri.tryParse(link);
  if (u == null || !(u.isScheme('http') || u.isScheme('https'))) return false;
  try {
    return await launchUrl(u, mode: LaunchMode.inAppBrowserView);
  } catch (_) {
    return false;
  }
}

/// The address of a feed as typed, with https in front when that was left out. Null when it is none.
String? feedAddress(String typed) {
  var t = typed.trim();
  if (t.isEmpty || t.contains(RegExp(r'\s'))) return null;
  if (!t.contains('://')) t = 'https://$t';
  final u = Uri.tryParse(t);
  if (u == null || !(u.isScheme('http') || u.isScheme('https')) || !u.host.contains('.')) return null;
  return '$u';
}

class NewsPage extends StatefulWidget {
  const NewsPage({super.key});

  @override
  State<NewsPage> createState() => _NewsPageState();
}

class _NewsPageState extends State<NewsPage> {
  final _news = NewsService.instance;
  String _topic = 'Briefing';
  bool _loading = false;
  double _scrollOffset = 0;
  List<NewsItem>? _frozen;
  List<NewsItem> _shown = const [];
  bool _pendingUpdate = false;

  bool get _scrolledDown {
    final primary = PrimaryScrollController.maybeOf(context);
    if (primary != null && primary.hasClients && primary.positions.length == 1) {
      return primary.offset > 48;
    }
    return _scrollOffset > 48;
  }

  /// Scrolling, and also a list that became shorter or a window that became wider, which can end at the top by itself.
  bool _onScrollNotification(Notification n) {
    final at = switch (n) {
      ScrollNotification(depth: 0, :final metrics) => metrics,
      ScrollMetricsNotification(depth: 0, :final metrics) => metrics,
      _ => null,
    };
    if (at == null) return false;
    _scrollOffset = at.pixels;
    if (_pendingUpdate && _scrollOffset <= 48) {
      if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
        // Told while the page is being laid out: it can only be built again after that.
        SchedulerBinding.instance.addPostFrameCallback((_) => _catchUp());
      } else {
        _catchUp();
      }
    }
    return false;
  }

  /// Shows what came in while the reader was further down.
  void _catchUp() {
    if (!mounted || !_pendingUpdate) return;
    setState(() {
      _frozen = null;
      _pendingUpdate = false;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _news.loadCache(context.settings);
    if (_frozen == null) _shown = List<NewsItem>.of(_news.items);
    if (_news.stale && !_loading) {
      _loading = true;
      _load();
    }
  }

  Future<void> _refresh({bool forceShow = false}) async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      if (forceShow) {
        _frozen = null;
        _pendingUpdate = false;
      }
    });
    await _load(forceShow: forceShow);
  }

  Future<void> _openSources() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NewsSourcesPage()));
    if (!mounted) return;
    setState(() {
      _frozen = null;
      _pendingUpdate = false;
    });
    await _refresh(forceShow: true);
  }

  void _onFeedArrived() {
    if (!mounted) return;
    if (_scrolledDown) {
      _frozen ??= List<NewsItem>.of(_shown);
      _pendingUpdate = true;
      return;
    }
    setState(() {
      _frozen = null;
      _pendingUpdate = false;
    });
  }

  Future<void> _load({bool forceShow = false}) async {
    try {
      await _news.refresh(context.settings, onUpdate: _onFeedArrived);
    } catch (_) {
      // Feeds report their own failures; anything else just leaves the old list.
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (!forceShow && _scrolledDown && _pendingUpdate) {
        _frozen ??= List<NewsItem>.of(_shown);
      } else {
        _frozen = null;
        _pendingUpdate = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final sourceItems = _frozen ?? _news.items;
    _shown = List<NewsItem>.of(sourceItems);
    final items = switch (_topic) {
      'Briefing' => _news.briefing(from: sourceItems),
      'Latest' => sourceItems.take(80).toList(),
      _ => sourceItems.where((i) => i.topic == _topic).take(60).toList(),
    };
    return Scaffold(
      appBar: HubBar(
        title: const Text('News'),
        actions: [
          IconButton(
            tooltip: 'Summarise with Claude',
            icon: const Icon(Icons.chat_bubble_outline_rounded),
            onPressed: _news.items.isEmpty
                ? null
                : () => ClaudeBridge.ask(
                    context,
                    'Give me a short briefing of what matters today, from these headlines. '
                    'Group by topic and say why each matters'
                    '${context.settingsOnce.raw(startCountryKey) == null ? ' to someone living in the Netherlands with ties to Greece' : ''}.\n\n'
                    '${_news.briefing(perTopic: 4, max: 24).map((i) => '- [${i.topic}] ${i.title} (${i.source})').join('\n')}',
                  ),
          ),
          IconButton(tooltip: 'Sources', icon: const Icon(Icons.tune_rounded), onPressed: _openSources),
          const SizedBox(width: 4),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= 760;
            final hasLead = items.isNotEmpty && items.first.image != null;
            final rest = hasLead ? items.sublist(1) : items;
            final header = <Widget>[
              ContentWidth(
                maxWidth: 1040,
                child: PillTabs<String>(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  options: [
                    for (final t in [
                      'Briefing',
                      'Latest',
                      ...topicsFor(context.settings, _news.sources(context.settings)),
                    ])
                      (t, t),
                  ],
                  value: _topic,
                  onChanged: (t) => setState(() {
                    _topic = t;
                    // Another list: nothing to hold still.
                    _frozen = null;
                    _pendingUpdate = false;
                  }),
                ),
              ),
              if (_loading) const LinearProgressIndicator(minHeight: 2, color: newsColor),
              // Every feed failed: say so once, above the stories from last time.
              if (_news.lastError != null && _news.items.isNotEmpty && !_loading)
                ContentWidth(
                  maxWidth: 1040,
                  child: StaleBanner(
                    what: 'the news',
                    error: _news.lastError!,
                    loadedAt: _news.fetchedAt,
                    onRetry: _refresh,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  ),
                ),
              ContentWidth(
                maxWidth: 1040,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                  child: Text(
                    [
                      if (_news.fetchedAt != null) 'Updated ${relativeTime(_news.fetchedAt!)}',
                      // Only some feeds failed (all failing shows the banner instead).
                      if (_news.failed.isNotEmpty && _news.lastError == null)
                        'could not load ${_news.failed.join(', ')}',
                      if (_topic == 'Briefing') 'the newest stories from each topic',
                    ].join(' · '),
                    style: TextStyle(color: p.muted, fontSize: 13),
                  ),
                ),
              ),
              if (items.isEmpty && _loading)
                const ContentWidth(
                  maxWidth: 1040,
                  child: Skeleton(lines: 6, padding: EdgeInsets.fromLTRB(16, 8, 16, 8)),
                )
              else if (items.isEmpty && !_loading && _news.items.isNotEmpty)
                // Other topics have stories; this one just has none (or its feeds are switched off).
                EmptyState(
                  icon: Icons.newspaper_rounded,
                  title: 'Nothing in $_topic right now',
                  message: 'There may be more later, or you can add a feed for it.',
                  action: OutlinedButton(onPressed: _openSources, child: const Text('Sources')),
                )
              else if (items.isEmpty && !_loading && _news.lastError != null)
                LoadFailedState(what: 'the news', error: _news.lastError!, onRetry: _refresh)
              else if (items.isEmpty && !_loading)
                EmptyState(
                  icon: Icons.newspaper_rounded,
                  title: 'No news yet',
                  message: 'The latest headlines show here.',
                  action: OutlinedButton(onPressed: _refresh, child: const Text('Load the news')),
                ),
            ];
            final storyRows = wide ? (hasLead ? 1 : 0) + (rest.length + 1) ~/ 2 : items.length;
            // Built lazily: the full list can hold a hundred stories with pictures.
            return NotificationListener<Notification>(
              onNotification: _onScrollNotification,
              child: ListView.builder(
                primary: true,
                padding: const EdgeInsets.fromLTRB(0, 0, 0, 32),
                itemCount: header.length + storyRows,
                itemBuilder: (context, index) {
                  if (index < header.length) return header[index];
                  final row = index - header.length;
                  if (!wide) {
                    return ContentWidth(
                      maxWidth: 1040,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
                        child: row == 0 && hasLead ? _LeadStory(item: items[row]) : NewsTile(item: items[row]),
                      ),
                    );
                  }
                  if (hasLead && row == 0) {
                    return ContentWidth(
                      maxWidth: 1040,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                        child: _LeadStory(item: items[0], wide: true),
                      ),
                    );
                  }
                  final pairIndex = (hasLead ? row - 1 : row) * 2;
                  final left = rest[pairIndex];
                  final right = pairIndex + 1 < rest.length ? rest[pairIndex + 1] : null;
                  Widget card(NewsItem item) => Card(
                    clipBehavior: Clip.antiAlias,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: NewsTile(item: item),
                    ),
                  );
                  return ContentWidth(
                    maxWidth: 1040,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: card(left)),
                          const SizedBox(width: 12),
                          Expanded(child: right != null ? card(right) : const SizedBox.shrink()),
                        ],
                      ),
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

class _LeadStory extends StatelessWidget {
  const _LeadStory({required this.item, this.wide = false});
  final NewsItem item;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final image = AspectRatio(
      aspectRatio: wide ? 16 / 10 : 16 / 9,
      child: LayoutBuilder(
        builder: (context, box) => Image.network(
          preferHttps(item.image!),
          fit: BoxFit.cover,
          cacheWidth: box.maxWidth.isFinite
              ? (box.maxWidth * MediaQuery.devicePixelRatioOf(context)).round().clamp(1, 1600)
              : null,
          errorBuilder: (_, _, _) => Container(color: p.raised),
        ),
      ),
    );
    final text = Padding(
      padding: wide ? const EdgeInsets.all(20) : const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Byline(item: item),
          const SizedBox(height: 6),
          Text(
            item.title,
            style: TextStyle(fontFamily: display, fontSize: wide ? 22 : 19, fontWeight: FontWeight.w500, height: 1.25),
          ),
          if (item.summary.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              item.summary,
              maxLines: wide ? 4 : 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.muted, height: 1.4),
            ),
          ],
        ],
      ),
    );
    return Press(
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => openArticle(item.link),
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(flex: 5, child: image),
                    Expanded(flex: 6, child: text),
                  ],
                )
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [image, text]),
        ),
      ),
    );
  }
}

class _Byline extends StatelessWidget {
  const _Byline({required this.item});
  final NewsItem item;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Text(
      [item.source, item.topic, if (item.published != null) relativeTime(item.published!)].join('  ·  '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 12, letterSpacing: 0.4, color: p.muted, fontWeight: FontWeight.w600),
    );
  }
}

class NewsTile extends StatelessWidget {
  const NewsTile({super.key, required this.item, this.compact = false});
  final NewsItem item;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Press(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => openArticle(item.link),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: compact ? 6 : 8, horizontal: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _Byline(item: item),
                    const SizedBox(height: 3),
                    Text(
                      item.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: compact ? 14.5 : 15.5, fontWeight: FontWeight.w600, height: 1.3),
                    ),
                    if (!compact && item.summary.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        item.summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.muted, fontSize: 14),
                      ),
                    ],
                  ],
                ),
              ),
              if (item.image != null && !compact) ...[
                const SizedBox(width: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.network(
                    preferHttps(item.image!),
                    width: 84,
                    height: 64,
                    fit: BoxFit.cover,
                    cacheWidth: (84 * MediaQuery.devicePixelRatioOf(context)).round(),
                    errorBuilder: (_, _, _) => const SizedBox(width: 84),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class NewsSourcesPage extends StatefulWidget {
  const NewsSourcesPage({super.key});

  @override
  State<NewsSourcesPage> createState() => _NewsSourcesPageState();
}

class _NewsSourcesPageState extends State<NewsSourcesPage> {
  late List<NewsSource> _list = NewsService.instance.sources(context.settings);

  Future<void> _save() => NewsService.instance.saveSources(context.settings, _list);

  /// Changes the list in a way that can lose feeds the person added, so it says what happened and can be undone,
  /// also after the page is closed.
  Future<void> _change(List<NewsSource> next, String said) async {
    final before = _list;
    final settings = context.settingsOnce;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _list = next);
    await NewsService.instance.saveSources(settings, next);
    messenger.showOnly(
      SnackBar(
        persist: false,
        content: Text(said),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () {
            if (mounted) setState(() => _list = before);
            NewsService.instance.saveSources(settings, before);
          },
        ),
      ),
    );
  }

  Future<void> _add() async {
    final added = await showDialog<NewsSource>(
      context: context,
      builder: (_) => _AddFeed(taken: {for (final s in _list) s.url}),
    );
    if (added == null || !mounted) return;
    setState(() => _list = [..._list, added]);
    await _save();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Scaffold(
      appBar: HubBar(
        title: const Text('News sources'),
        actions: [
          TextButton(
            onPressed: () => _change(standardSources(context.settingsOnce), 'Back to the standard feeds'),
            child: const Text('Reset'),
          ),
        ],
      ),
      floatingActionButton: aboveBar(FloatingActionButton(onPressed: _add, child: const Icon(Icons.add_rounded))),
      body: ListView(
        primary: true,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
        children: [
          for (final t in newsTopics)
            if (_list.any((s) => s.topic == t))
              ContentWidth(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: GroupSection(
                    title: t,
                    child: Column(
                      children: [
                        for (final s in _list.where((s) => s.topic == t))
                          SwitchListTile(
                            title: Text(s.name),
                            subtitle: Text(Uri.tryParse(s.url)?.host ?? s.url, style: TextStyle(color: p.muted)),
                            value: s.on,
                            onChanged: (v) async {
                              setState(() => _list = [for (final x in _list) identical(x, s) ? x.copyWith(on: v) : x]);
                              await _save();
                            },
                            secondary: defaultNewsSources.any((d) => d.url == s.url)
                                ? null
                                : IconButton(
                                    tooltip: 'Remove',
                                    icon: const Icon(Icons.close_rounded),
                                    onPressed: () =>
                                        _change(_list.where((x) => !identical(x, s)).toList(), '${s.name} removed'),
                                  ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          Text(
            'Any site with an RSS or Atom feed works. Ember reads them directly; nothing goes through a server.',
            style: TextStyle(color: p.muted, fontSize: 13.5),
          ),
        ],
      ),
    );
  }
}

class _AddFeed extends StatefulWidget {
  const _AddFeed({required this.taken});
  final Set<String> taken;

  @override
  State<_AddFeed> createState() => _AddFeedState();
}

class _AddFeedState extends State<_AddFeed> {
  final _name = TextEditingController(), _url = TextEditingController();
  String _topic = newsTopics.first;
  String? _wrong;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  void _go() {
    final url = feedAddress(_url.text);
    if (url == null) return setState(() => _wrong = 'Enter a web address, like example.com/feed');
    if (widget.taken.contains(url)) return setState(() => _wrong = 'This feed is already in your list');
    final name = _name.text.trim();
    Navigator.pop(context, NewsSource(name.isEmpty ? Uri.parse(url).host : name, url, _topic));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Add a feed'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _name,
          decoration: const InputDecoration(labelText: 'Name'),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _url,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: InputDecoration(labelText: 'RSS or Atom link', errorText: _wrong, errorMaxLines: 3),
          onChanged: (_) => _wrong == null ? null : setState(() => _wrong = null),
          onSubmitted: (_) => _go(),
        ),
        const SizedBox(height: 10),
        DropdownButtonFormField<String>(
          initialValue: _topic,
          decoration: const InputDecoration(labelText: 'Topic'),
          items: [for (final t in newsTopics) DropdownMenuItem(value: t, child: Text(t))],
          onChanged: (v) => _topic = v ?? _topic,
        ),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _go, child: const Text('Add')),
    ],
  );
}

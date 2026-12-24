import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' hide Column;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../apps/calendar/calendar_model.dart';
import '../apps/calendar/calendar_page.dart';
import '../apps/calendar/event_editor.dart';
import '../apps/habits/habits_page.dart';
import '../apps/made/made_model.dart' show MadeDb;
import '../apps/made/made_page.dart' show madeMiniApps;
import '../apps/notes/notes_page.dart';
import '../apps/lists/lists_page.dart';
import '../apps/spaces/space_page.dart';
import '../apps/todo/todo_page.dart';
import '../apps/wallet/subscriptions_page.dart';
import '../apps/wallet/wallet_model.dart';
import '../apps/wallet/wallet_page.dart';
import '../apps/ai/ai_chat_page.dart';
import '../apps/registry.dart';
import '../core/db/database.dart';
import '../core/diagnostics.dart';
import '../core/fold.dart';
import '../core/mini_app.dart';
import '../core/repeat.dart';
import '../core/reminders.dart';
import '../core/format.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
import 'automations_page.dart';
import 'customize.dart';
import 'menu_editor_page.dart';
import 'settings_page.dart';
import 'privacy_page.dart';
import 'quick_calc.dart';
import 'recently_deleted_page.dart';

import 'package:hub/core/snack.dart';

/// A place Search can jump to: a mini-app or a settings page.
class GoTo {
  const GoTo(this.id, this.title, this.subtitle, this.icon, this.words, this.open, {this.color});

  /// The usage key ("app:weather", "page:automations").
  final String id;
  final String title;
  final String subtitle;
  final IconData icon;
  final Color? color;

  /// Extra words that find it ("dark mode" finds Appearance).
  final String words;
  final void Function(BuildContext context) open;

  /// Whether every word of [q] starts a word of the title, subtitle or [words]: "wea" finds Weather and
  /// "dark mode" finds Appearance.
  bool matches(String q) {
    final hay = foldWords('$title $subtitle $words');
    final wanted = foldWords(q);
    return wanted.isNotEmpty && wanted.every((w) => hay.any((h) => h.startsWith(w)));
  }
}

void _pushPage(BuildContext context, Widget page) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));

/// Every place Search can jump to, the ones you open most first.
List<GoTo> goToPlaces({Diagnostics? usage, List<MiniApp> made = const []}) {
  final d = usage ?? Diagnostics.instance;
  final apps = [
    for (final a in [...miniApps, ...made])
      GoTo('app:${a.id}', a.title, a.subtitle, a.icon, '', a.open, color: a.color),
  ];
  Widget pageFor(String key) => switch (key) {
    'automations' => const NotificationsPage(),
    'backup' => const BackupPage(),
    'deleted' => const RecentlyDeletedPage(),
    'appearance' => const AppearancePage(),
    'privacy' => const PrivacyPage(),
    'sync' => const SyncPage(),
    'tabs' => const MenuEditorPage(initial: MenuPlace.bar),
    'usage' => const DiagnosticsPage(),
    _ => const SettingsPage(),
  };
  final pages = [
    for (final e in goToPages.entries)
      GoTo(
        'page:${e.key}',
        e.value.$1,
        'Settings',
        switch (e.key) {
          'appearance' => Icons.palette_outlined,
          'automations' => Icons.auto_mode_rounded,
          'privacy' => Icons.lock_outline_rounded,
          'tabs' => Icons.space_dashboard_outlined,
          'backup' => Icons.import_export_rounded,
          'deleted' => Icons.restore_from_trash_outlined,
          'sync' => Icons.sync_rounded,
          _ => Icons.insights_outlined,
        },
        '${e.value.$2} settings preferences',
        (context) {
          d.opened('page:${e.key}');
          if (e.key == 'tabs') {
            showTabsSheet(context);
          } else {
            _pushPage(context, pageFor(e.key));
          }
        },
      ),
  ];
  final all = [...apps, ...pages];
  // Stable: places used equally keep their usual order.
  final order = {for (var i = 0; i < all.length; i++) all[i].id: i};
  all.sort((a, b) {
    final c = d.score(b.id).compareTo(d.score(a.id));
    return c != 0 ? c : order[a.id]!.compareTo(order[b.id]!);
  });
  return all;
}

/// What the results can be narrowed to.
enum SearchFilter {
  all('All'),
  tasks('Tasks'),
  notes('Notes'),
  events('Events'),
  money('Money'),
  spaces('Spaces'),
  shopping('Shopping'),
  habits('Habits');

  const SearchFilter(this.label);
  final String label;
}

/// Recent searches, newest first, kept in a raw setting.
class RecentSearches {
  static const key = 'search.recent';
  static const limit = 8;

  static List<String> read(AppSettings s) {
    try {
      final j = jsonDecode(s.raw(key) ?? '[]');
      return j is List ? [for (final x in j) ?(x is String && x.trim().isNotEmpty ? x : null)] : [];
    } catch (_) {
      return [];
    }
  }

  /// Puts [q] first, drops a repeat of it (any case) and keeps [limit].
  static List<String> add(List<String> list, String q) {
    final t = q.trim();
    if (t.length < 2) return list;
    return [t, ...list.where((x) => x.toLowerCase() != t.toLowerCase())].take(limit).toList();
  }

  static Future<void> remember(AppSettings s, String q) => s.setRaw(key, jsonEncode(add(read(s), q)), quiet: true);
  static Future<void> clear(AppSettings s) => s.setRaw(key, '[]');
}

/// One search box for notes, tasks, events, wallet, spaces, shopping and habits.
class SearchPage extends StatefulWidget {
  const SearchPage({super.key, this.initialQuery});

  /// Starts with this already typed.
  final String? initialQuery;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchResults {
  QuickAnswer? quick;
  List<GoTo> places = [];
  List<Note> notes = [];
  List<Todo> todos = [];
  List<Event> events = [];
  List<Entry> entries = [];
  List<Subscription> recurring = [];
  List<SpaceItem> saved = [];
  List<ShoppingItem> shopping = [];
  List<Habit> habits = [];
  int count(SearchFilter f) => switch (f) {
    SearchFilter.all => 0,
    SearchFilter.tasks => todos.length,
    SearchFilter.notes => notes.length,
    SearchFilter.events => events.length,
    SearchFilter.money => entries.length + recurring.length,
    SearchFilter.spaces => saved.length,
    SearchFilter.shopping => shopping.length,
    SearchFilter.habits => habits.length,
  };

  bool get isEmpty =>
      quick == null &&
      places.isEmpty &&
      notes.isEmpty &&
      todos.isEmpty &&
      events.isEmpty &&
      entries.isEmpty &&
      recurring.isEmpty &&
      saved.isEmpty &&
      shopping.isEmpty &&
      habits.isEmpty;
}

class _SearchPageState extends State<SearchPage> {
  final _controller = TextEditingController();
  Timer? _debounce;
  _SearchResults? _results;
  Map<int, Calendar> _cals = {};
  Map<int, Space> _spaces = {};
  StreamSubscription<Set<TableUpdate>>? _updates;
  SearchFilter _filter = SearchFilter.all;

  /// Hits per kind from the last unfiltered search, so the chips stay put while one is picked.
  Map<SearchFilter, int> _counts = {};

  @override
  void initState() {
    super.initState();
    final q = widget.initialQuery;
    if (q != null && q.isNotEmpty) {
      _controller.text = q;
      WidgetsBinding.instance.addPostFrameCallback((_) => _run(q));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Results follow the data: a task ticked off here, a note deleted after opening it, or an event moved show
    // as they are now rather than as they were when the search ran.
    _updates ??= context.db.tableUpdates().listen((updates) {
      for (final u in updates) {
        _index.remove(u.table);
      }
      // A write to a table Search does not show (a setting, say) changes nothing here.
      if (_results == null || !updates.any((u) => _shown.contains(u.table))) return;
      // Under the page it opened, it waits until it is seen again.
      _seen.value.enabled ? _changed(_controller.text) : _stale = true;
    });
    final seen = TickerMode.getValuesNotifier(context);
    if (seen != _seen) {
      _seen.removeListener(_catchUp);
      _seen = seen..addListener(_catchUp);
    }
  }

  /// The tables the results come from.
  late final _shown = {
    for (final t in <TableInfo>[
      context.db.notes,
      context.db.todos,
      context.db.events,
      context.db.entries,
      context.db.subscriptions,
      context.db.spaceItems,
      context.db.shoppingItems,
      context.db.habits,
      context.db.calendars,
      context.db.spaces,
      context.db.madeApps,
    ])
      t.actualTableName,
  };

  ValueListenable<TickerModeData> _seen = ValueNotifier(TickerModeData.fallback);
  bool _stale = false;

  void _catchUp() {
    if (!_stale || !_seen.value.enabled) return;
    _stale = false;
    if (_results != null) _changed(_controller.text);
  }

  @override
  void dispose() {
    _seen.removeListener(_catchUp);
    _updates?.cancel();
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  /// The words of every row by table, folded and in the order Search shows them. SQLite only knows upper and lower
  /// case for a to z, so Greek and accents are compared here. Read once, until something changes.
  final _index = <String, Future<List<(int, String)>>>{};

  static Future<List<(int, String)>> _read(
    AppDatabase db,
    String table,
    List<GeneratedColumn<String>> columns,
    String order,
  ) async => [
    for (final r
        in await db
            .customSelect('SELECT id, ${columns.map((c) => '"${c.name}"').join(', ')} FROM $table ORDER BY $order')
            .get())
      (r.read<int>('id'), foldText([for (final c in columns) '${r.data[c.name] ?? ''}'].join('\n'))),
  ];

  void _changed(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () => _run(q));
  }

  Future<void> _run(String q) async {
    final text = q.trim();
    if (!mounted) return;
    if (text.length < 2) {
      setState(() {
        _results = null;
        _filter = SearchFilter.all;
        _counts = {};
      });
      return;
    }
    final db = context.db;
    final want = foldText(text);
    // Narrowed to one kind, that kind shows many more.
    final f = _filter;
    int n(SearchFilter kind) => f == SearchFilter.all ? 8 : (f == kind ? 40 : 0);
    // Reads the rows of [table] that hold the words, in the order [index] has them.
    Future<List<D>> hits<T extends Table, D>(
      SearchFilter kind,
      TableInfo<T, D> table,
      Expression<int> Function(T) id,
      int Function(D) idOf,
      List<GeneratedColumn<String>> columns,
      String order,
    ) async {
      if (n(kind) == 0) return [];
      final index = await (_index[table.actualTableName] ??= _read(db, table.actualTableName, columns, order));
      final ids = [
        for (final (id, words) in index)
          if (words.contains(want)) id,
      ].take(n(kind)).toList();
      if (ids.isEmpty) return [];
      final rows = {for (final r in await (db.select(table)..where((t) => id(t).isIn(ids))).get()) idOf(r): r};
      return [for (final id in ids) ?rows[id]];
    }

    // All at once: each is small, and together they answer faster than one after another.
    // Archived notes are found too, after the others.
    final notes = hits(SearchFilter.notes, db.notes, (t) => t.id, (r) => r.id, [
      db.notes.title,
      db.notes.body,
    ], 'archived, updated_at DESC');
    final todos = hits(SearchFilter.tasks, db.todos, (t) => t.id, (r) => r.id, [
      db.todos.title,
      db.todos.details,
    ], 'done');
    final events = hits(SearchFilter.events, db.events, (t) => t.id, (r) => r.id, [
      db.events.title,
      db.events.location,
      db.events.notes,
    ], 'start DESC');
    final entries = hits(SearchFilter.money, db.entries, (t) => t.id, (r) => r.id, [
      db.entries.note,
      db.entries.category,
      db.entries.account,
    ], 'date DESC');
    final recurring = hits(SearchFilter.money, db.subscriptions, (t) => t.id, (r) => r.id, [
      db.subscriptions.name,
      db.subscriptions.category,
      db.subscriptions.account,
    ], 'active DESC, next_date');
    final saved = hits(SearchFilter.spaces, db.spaceItems, (t) => t.id, (r) => r.id, [
      db.spaceItems.title,
      db.spaceItems.body,
      db.spaceItems.url,
    ], 'updated_at DESC');
    final shopping = hits(SearchFilter.shopping, db.shoppingItems, (t) => t.id, (r) => r.id, [
      db.shoppingItems.name,
      db.shoppingItems.store,
      db.shoppingItems.category,
    ], 'done');
    final habits = hits(SearchFilter.habits, db.habits, (t) => t.id, (r) => r.id, [
      db.habits.name,
    ], 'archived, position');
    final calsF = db.watchCalendars().first;
    final spacesF = db.watchSpaces().first;
    final made = madeMiniApps(await db.watchMadeApps().first);
    final r = _SearchResults()
      ..quick = f == SearchFilter.all ? tryQuickAnswer(text) : null
      ..places = f == SearchFilter.all ? goToPlaces(made: made).where((g) => g.matches(text)).take(4).toList() : []
      ..notes = await notes
      ..todos = await todos
      ..events = await events
      ..entries = await entries
      ..recurring = await recurring
      ..saved = await saved
      ..shopping = await shopping
      ..habits = await habits;
    final cals = await calsF;
    final spaces = await spacesF;
    if (!mounted || _controller.text.trim() != text) return;
    setState(() {
      _results = r;
      if (f == SearchFilter.all) _counts = {for (final k in SearchFilter.values.skip(1)) k: r.count(k)};
      _cals = {for (final c in cals) c.id: c};
      _spaces = {for (final x in spaces) x.id: x};
    });
  }

  /// Remembers the search, then opens what was tapped.
  void _open(VoidCallback go) {
    RecentSearches.remember(context.settings, _controller.text);
    go();
  }

  void _push(Widget page) => _open(() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page)));

  /// Opens the Calendar on the event's day with its details on top, so closing them leaves you where it is. A
  /// repeating event goes to its next time from today, or its first if it has ended.
  void _openEvent(Event e) {
    final today = dateOnly(DateTime.now());
    final start = e.repeat == 'none' ? e.start : occurrences(e, today, addDays(today, 400)).firstOrNull ?? e.start;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => CalendarPage(initialDay: start)));
    showEventDetails(
      context,
      Occurrence(
        e,
        start,
        occurrenceEnd(e, start),
        _cals[e.calendarId] != null ? Color(_cals[e.calendarId]!.color) : Palette.of(context).muted,
      ),
    );
  }

  /// Opens the space's task list with the task's details on top, so closing them leaves you among its tasks.
  void _openSpaceTask(Todo t) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => TodoPage(spaceId: t.spaceId)));
    editTodo(context, t);
  }

  Widget _recent(Palette p) {
    final recent = RecentSearches.read(context.settings);
    // The places you open most, so the usual jump is one tap without typing.
    final usual = goToPlaces().where((g) => Diagnostics.instance.score(g.id) > 0).take(6).toList();
    if (recent.isEmpty && usual.isEmpty) return const SizedBox.shrink();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      children: [
        if (usual.isNotEmpty)
          ContentWidth(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: GroupSection(
                title: 'Jump back in',
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final g in usual)
                        ActionChip(
                          avatar: Icon(g.icon, size: 18, color: g.color ?? p.ink),
                          label: Text(g.title),
                          onPressed: () => g.open(context),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (recent.isNotEmpty)
          ContentWidth(
            child: GroupSection(
              title: 'Recent',
              trailing: TextButton(onPressed: () => RecentSearches.clear(context.settings), child: const Text('Clear')),
              child: Column(
                children: [
                  for (final q in recent)
                    Press(
                      child: ListTile(
                        leading: const RowIcon(Icons.history_rounded),
                        title: Text(q),
                        trailing: Icon(Icons.north_west_rounded, size: 18, color: p.muted),
                        onTap: () {
                          _controller.text = q;
                          _controller.selection = TextSelection.collapsed(offset: q.length);
                          _run(q);
                        },
                      ),
                    ),
                  const SizedBox(height: 6),
                ],
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final r = _results;
    final currency = context.settings.currency;
    return Scaffold(
      appBar: HubBar(
        centerTitle: false,
        titleSpacing: 8,
        title: TextField(
          controller: _controller,
          autofocus: true,
          onChanged: _changed,
          onSubmitted: (q) => RecentSearches.remember(context.settings, q),
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'Search everything',
            prefixIcon: const Icon(Icons.search_rounded),
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
          ),
        ),
      ),
      body: r == null
          ? _recent(p)
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
              children: [
                if (r.quick case final answer?) _quickAnswerCard(p, answer),
                _chips(p),
                if (r.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 8, 4, 16),
                    child: ContentWidth(
                      child: Text(
                        _filter == SearchFilter.all
                            ? 'Nothing matches "${_controller.text.trim()}".'
                            : 'No ${_filter.label.toLowerCase()} match. Try All.',
                        style: TextStyle(color: p.muted),
                      ),
                    ),
                  ),
                if (r.places.isNotEmpty)
                  _group('Go to', [
                    for (final g in r.places)
                      Press(
                        child: ListTile(
                          leading: RowIcon(g.icon, color: g.color),
                          title: Text(g.title),
                          subtitle: Text(g.subtitle, style: TextStyle(color: p.muted)),
                          trailing: Icon(Icons.chevron_right_rounded, color: p.muted),
                          onTap: () => _open(() => g.open(context)),
                        ),
                      ),
                  ]),
                if (r.notes.isNotEmpty)
                  _group('Notes', [
                    for (final n in r.notes)
                      Press(
                        child: ListTile(
                          leading: const RowIcon(Icons.sticky_note_2_outlined, color: TileColors.notes),
                          title: Text(n.title.isEmpty ? 'Untitled' : n.title),
                          subtitle: Text(
                            '${n.archived ? 'Archived · ' : ''}${n.body.replaceAll('\n', ' ')}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => _open(() => openNote(context, note: n)),
                        ),
                      ),
                  ]),
                if (r.todos.isNotEmpty)
                  _group('Tasks', [
                    for (final t in r.todos)
                      TodoTile(
                        todo: t,
                        dense: true,
                        space: _spaces[t.spaceId],
                        // A space's task opens on that space's task list; other tasks open as before.
                        onOpen: _spaces.containsKey(t.spaceId) ? () => _open(() => _openSpaceTask(t)) : null,
                      ),
                  ]),
                if (r.events.isNotEmpty)
                  _group('Events', [
                    for (final e in r.events)
                      Press(
                        child: ListTile(
                          leading: Icon(
                            Icons.circle,
                            size: 14,
                            color: _cals[e.calendarId] != null ? Color(_cals[e.calendarId]!.color) : p.muted,
                          ),
                          title: Text(e.title),
                          subtitle: Text(
                            '${DateFormat('EEE d MMM y').format(e.start)}${e.allDay ? '' : ', ${DateFormat.Hm().format(e.start)}'}'
                            '${e.repeat != 'none' ? ' · ${describeRepeat(e.repeat, e.rule)}' : ''}',
                            style: TextStyle(color: p.muted),
                          ),
                          onTap: () => _open(() => _openEvent(e)),
                        ),
                      ),
                  ]),
                if (r.entries.isNotEmpty)
                  _group('Wallet', [
                    for (final e in r.entries)
                      Press(
                        child: ListTile(
                          leading: RowIcon(categoryInfo(e.category).icon, color: categoryInfo(e.category).color),
                          title: Text(e.note.isEmpty ? e.category : e.note),
                          subtitle: Text('${friendlyDay(e.date)} · ${e.category}', style: TextStyle(color: p.muted)),
                          trailing: Text(money(e.kind.sign * e.amountCents, currency, signed: e.kind.sign != 0)),
                          onTap: () => _open(() => editEntry(context, entry: e)),
                        ),
                      ),
                  ]),
                if (r.recurring.isNotEmpty)
                  _group('Recurring', [
                    for (final x in r.recurring)
                      Press(
                        child: ListTile(
                          leading: RowIcon(categoryInfo(x.category).icon, color: categoryInfo(x.category).color),
                          title: Text(x.name),
                          subtitle: Text(
                            x.active ? 'Next ${friendlyDay(x.nextDate).toLowerCase()} · ${x.category}' : 'Paused',
                            style: TextStyle(color: p.muted),
                          ),
                          trailing: Text(money(x.kind.sign * x.amountCents, currency, signed: x.kind.sign != 0)),
                          onTap: () => _push(const SubscriptionsPage()),
                        ),
                      ),
                  ]),
                if (r.saved.isNotEmpty)
                  _group('Saved in spaces', [
                    for (final i in r.saved)
                      Press(
                        child: ListTile(
                          leading: RowIcon(switch (i.kind) {
                            'link' => Icons.link_rounded,
                            'file' => Icons.insert_drive_file_outlined,
                            _ => Icons.notes_rounded,
                          }, color: _spaces[i.spaceId] != null ? Color(_spaces[i.spaceId]!.color) : p.muted),
                          title: Text(i.title.isEmpty ? (i.url.isEmpty ? 'Untitled' : i.url) : i.title),
                          subtitle: Text(
                            _spaces[i.spaceId]?.name ?? 'Space',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: p.muted),
                          ),
                          onTap: () => _push(SpacePage(spaceId: i.spaceId, showItemId: i.id)),
                        ),
                      ),
                  ]),
                if (r.shopping.isNotEmpty)
                  _group('Shopping', [
                    for (final i in r.shopping)
                      Press(
                        child: ListTile(
                          leading: RowIcon(i.done ? Icons.check_rounded : Icons.shopping_basket_outlined),
                          title: Text(
                            i.quantity.isEmpty ? i.name : '${i.name} (${i.quantity})',
                            style: i.done ? TextStyle(color: p.muted, decoration: TextDecoration.lineThrough) : null,
                          ),
                          subtitle: i.store.isEmpty ? null : Text(i.store, style: TextStyle(color: p.muted)),
                          onTap: () => _push(const ListsPage(initial: ListsView.shopping)),
                        ),
                      ),
                  ]),
                if (r.habits.isNotEmpty)
                  _group('Habits', [
                    for (final h in r.habits)
                      Press(
                        child: ListTile(
                          leading: RowIcon(habitIcons[h.icon] ?? Icons.check_rounded, color: Color(h.color)),
                          title: Text(h.name),
                          subtitle: h.archived ? Text('Archived', style: TextStyle(color: p.muted)) : null,
                          onTap: () => _open(() => showHabitHistory(context, h)),
                        ),
                      ),
                  ]),
                if (_filter == SearchFilter.all) _actions(p),
              ],
            ),
    );
  }

  /// Chips that narrow the results to one kind, with how many each has.
  Widget _chips(Palette p) {
    final kinds = [
      for (final k in SearchFilter.values.skip(1))
        if ((_counts[k] ?? 0) > 0) k,
    ];
    if (kinds.length < 2 && _filter == SearchFilter.all) return const SizedBox(height: 4);
    return ContentWidth(
      child: SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.only(bottom: 10),
          children: [
            for (final k in [SearchFilter.all, ...kinds])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(k == SearchFilter.all ? k.label : '${k.label} ${_counts[k]}'),
                  selected: _filter == k,
                  showCheckmark: false,
                  onSelected: (_) {
                    setState(() => _filter = k);
                    _run(_controller.text);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// What to do with the words themselves: make them a task, or ask the AI.
  Widget _actions(Palette p) {
    final text = _controller.text.trim();
    if (text.length < 2) return const SizedBox.shrink();
    final q = parseQuickTask(text);
    final chips = quickTaskChips(q).map((c) => c.$2).join(' · ');
    return _group('Do', [
      Press(
        child: ListTile(
          leading: const RowIcon(Icons.add_task_rounded),
          title: Text('Add task "${q.title}"'),
          subtitle: chips.isEmpty ? null : Text(chips, style: TextStyle(color: p.muted)),
          onTap: () async {
            final db = context.db;
            final messenger = ScaffoldMessenger.of(context);
            final id = await db.addTodo(
              q.title,
              due: q.due,
              remindAt: q.remindAt,
              repeat: q.repeat,
              important: q.important,
            );
            if (q.remindAt != null) await Reminders.instance.ensurePermission();
            _controller.clear();
            _run('');
            messenger.showOnly(
              SnackBar(
                persist: false,
                content: Text('Added "${q.title}"'),
                action: SnackBarAction(label: 'Undo', onPressed: () => db.deleteTodo(id)),
              ),
            );
          },
        ),
      ),
      if (context.settings.aiEnabled)
        Press(
          child: ListTile(
            leading: const RowIcon(Icons.chat_bubble_outline_rounded),
            title: Text('Ask "$text"'),
            subtitle: Text('The assistant reads your data to answer', style: TextStyle(color: p.muted)),
            onTap: () => _push(AiChatPage(agent: true, initialText: text)),
          ),
        ),
    ]);
  }

  Widget _quickAnswerCard(Palette p, QuickAnswer answer) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: ContentWidth(
      child: Container(
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: p.line),
        ),
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    answer.title,
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: p.ink, height: 1.2),
                  ),
                  if (answer.subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(answer.subtitle, style: TextStyle(fontSize: 13, color: p.muted)),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: 'Copy answer',
              icon: Icon(Icons.copy_rounded, size: 20, color: p.muted),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                await Clipboard.setData(ClipboardData(text: answer.copyValue));
                messenger.showOnly(SnackBar(persist: false, content: Text('Copied ${answer.copyValue}')));
              },
            ),
          ],
        ),
      ),
    ),
  );

  Widget _group(String title, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: ContentWidth(
      child: GroupSection(title: title, children: children),
    ),
  );
}

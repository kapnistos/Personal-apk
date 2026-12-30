import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart' hide Column;
import 'package:flutter/foundation.dart' show ValueListenable, defaultTargetPlatform;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../apps/calendar/calendar_model.dart';
import '../apps/calendar/calendar_page.dart';
import '../apps/calendar/event_editor.dart';
import '../apps/habits/habits_page.dart';
import '../apps/internships/internships_page.dart' show editApplication, internshipColor;
import '../apps/made/made_model.dart' show MadeDb;
import '../apps/made/made_page.dart' show madeMiniApps;
import '../apps/notes/notes_page.dart';
import '../apps/lists/lists_page.dart';
import '../apps/research/research_page.dart' show openResearchEditor;
import '../apps/research/research_schema.dart' show researchSections;
import '../apps/spaces/my_spaces.dart' show customSpaceApps;
import '../apps/spaces/space_page.dart';
import '../apps/todo/todo_page.dart';
import '../apps/wallet/subscriptions_page.dart';
import '../apps/wallet/wallet_model.dart';
import '../apps/wallet/wallet_page.dart';
import '../apps/ai/ai_access_page.dart' show AiAccessPage;
import '../apps/ai/ai_chat_page.dart';
import '../apps/ai/ai_settings_sheet.dart' show showAiSettings;
import '../apps/registry.dart';
import '../core/db/database.dart';
import '../core/diagnostics.dart';
import '../core/finance/own_transfers.dart' show ownTransferIds;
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
import 'connectors_page.dart';
import 'customize.dart';
import 'help_page.dart';
import 'menu_editor_page.dart';
import 'settings_page.dart';
import 'privacy_page.dart';
import 'quick_calc.dart';
import 'quick_money.dart';
import 'recently_deleted_page.dart';
import 'search_index.dart';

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
    'home' => const HomeSettingsPage(),
    'aiAccess' => const AiAccessPage(),
    'connections' => const ConnectorsPage(),
    'units' => const UnitsPage(),
    'help' => const HelpPage(),
    'about' => const AboutPage(),
    _ => const SettingsPage(),
  };
  final pages = [
    for (final e in goToPages.entries)
      if (aiFeaturesOn || !const {'ai', 'aiAccess'}.contains(e.key))
        GoTo(
          'page:${e.key}',
          e.value.$1,
          e.key == 'settings' ? 'Everything you can set' : 'Settings',
          switch (e.key) {
            'appearance' => Icons.palette_outlined,
            'automations' => Icons.notifications_none_rounded,
            'settings' => Icons.settings_outlined,
            'home' => Icons.home_outlined,
            'ai' => Icons.forum_outlined,
            'aiAccess' => Icons.shield_outlined,
            'connections' => Icons.power_outlined,
            'units' => Icons.straighten_rounded,
            'help' => Icons.help_outline_rounded,
            'about' => Icons.info_outline_rounded,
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
            } else if (e.key == 'ai') {
              showAiSettings(context);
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
  habits('Habits'),
  research('Research'),
  internships('Internships');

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
  List<ResearchItem> research = [];
  List<Application> internships = [];

  /// What the payments found cost over the last twelve months.
  ({int cents, int payments})? spent;

  /// Everything found, also what is not listed, by table.
  final found = <String, int>{};
  int of(TableInfo t) => found[t.actualTableName] ?? 0;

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
      habits.isEmpty &&
      research.isEmpty &&
      internships.isEmpty;
}

class _SearchPageState extends State<SearchPage> {
  final _controller = TextEditingController();
  Timer? _debounce;
  _SearchResults? _results;
  Map<int, Calendar> _cals = {};
  Map<int, Space> _spaces = {};
  StreamSubscription<Set<TableUpdate>>? _updates;
  SearchFilter _filter = SearchFilter.all;

  /// How many of the picked kind are listed.
  int _most = _page;
  static const _page = 40;

  /// Counts the searches, so a slow one never replaces the results of the one after it.
  int _asked = 0;

  /// Opens the first result, for Enter on a computer.
  VoidCallback? _first;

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
    final db = context.db;
    // Names and colours beside the results come from these.
    final shown = {db.calendars.actualTableName, db.spaces.actualTableName, db.madeApps.actualTableName};
    _updates ??= db.tableUpdates().listen((updates) {
      var ours = false;
      for (final u in updates) {
        // Only what changed is read again; a setting saved or a bank balance updated is not Search's business.
        if (u.table == db.entries.actualTableName) _year = null;
        if (_index.remove(u.table) != null || shown.contains(u.table)) ours = true;
      }
      if (!ours || _results == null) return;
      // Under the page it opened, it waits until it is seen again.
      _seen.value.enabled ? _changed(_controller.text) : _stale = true;
    });
    final seen = TickerMode.getValuesNotifier(context);
    if (seen != _seen) {
      _seen.removeListener(_catchUp);
      _seen = seen..addListener(_catchUp);
    }
  }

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
  final _index = <String, Future<List<IndexedRow>>>{};

  /// What was spent in the last twelve months, by payment. Kept like [_index]: a common word is in thousands of them,
  /// and reading those again with every letter is what made typing slow.
  Future<Map<int, Entry>>? _year;

  /// [columns] start with the one that names the row. [later] is SQL for a row that goes after the others.
  static Future<List<IndexedRow>> _read(
    AppDatabase db,
    TableInfo table,
    List<GeneratedColumn<String>> columns,
    String later,
    String order,
  ) async {
    final names = [for (final c in columns) c.name];
    final rows = await db
        .customSelect(
          'SELECT id, ($later) AS later_, ${names.map((c) => '"$c"').join(', ')} '
          'FROM ${table.actualTableName} ORDER BY $order',
        )
        .get();
    String text(String column, Object? v) =>
        table.actualTableName == 'research_items' && column == 'data' ? _jsonWords('$v') : '${v ?? ''}';
    final out = <IndexedRow>[];
    for (final r in rows) {
      out.add(
        IndexedRow(
          r.read<int>('id'),
          text(names.first, r.data[names.first]),
          [for (final c in names.skip(1)) text(c, r.data[c])].join('\n'),
          later: r.data['later_'] == 1,
        ),
      );
      // Years of payments take a while to fold: let the keyboard and the page go on in between.
      if (out.length % 1000 == 0) await Future<void>.delayed(Duration.zero);
    }
    return out;
  }

  /// What a research row says, without the names of its fields.
  static String _jsonWords(String json) {
    try {
      final j = jsonDecode(json);
      return j is Map ? j.values.join('\n') : '';
    } catch (_) {
      return '';
    }
  }

  void _changed(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () => _run(q));
  }

  Future<void> _run(String q) async {
    final text = q.trim();
    if (!mounted) return;
    final mine = ++_asked;
    if (text.length < 2) {
      setState(() {
        _results = null;
        _filter = SearchFilter.all;
        _most = _page;
        _counts = {};
      });
      return;
    }
    final db = context.db;
    final own = context.settings.currency;
    final want = searchWords(text);
    final now = DateTime.now();
    final r = _SearchResults();
    var payments = const <int>[];
    // Narrowed to one kind, that kind shows many more.
    final f = _filter;
    int n(SearchFilter kind) => f == SearchFilter.all ? 8 : (f == kind ? _most : 0);
    // Reads the rows of [table] that hold the words, best first, else in the order [index] has them.
    Future<List<D>> hits<T extends Table, D>(
      SearchFilter kind,
      TableInfo<T, D> table,
      Expression<int> Function(T) id,
      int Function(D) idOf,
      List<GeneratedColumn<String>> columns,
      String order, {
      String later = '0',
    }) async {
      if (n(kind) == 0) return [];
      final name = table.actualTableName;
      final index = await (_index[name] ??= _read(db, table, columns, later, order));
      final all = findRows(index, want, ranked: name != 'entries');
      r.found[name] = all.length;
      if (name == 'entries') payments = all;
      final ids = all.take(n(kind)).toList();
      if (ids.isEmpty) return [];
      final rows = {for (final r in await (db.select(table)..where((t) => id(t).isIn(ids))).get()) idOf(r): r};
      return [for (final id in ids) ?rows[id]];
    }

    // All at once: each is small, and together they answer faster than one after another.
    // Archived notes are found too, after the others.
    final notes = hits(
      SearchFilter.notes,
      db.notes,
      (t) => t.id,
      (r) => r.id,
      [db.notes.title, db.notes.body],
      'updated_at DESC',
      later: 'archived',
    );
    final todos = hits(
      SearchFilter.tasks,
      db.todos,
      (t) => t.id,
      (r) => r.id,
      [db.todos.title, db.todos.details],
      'due IS NULL, due, created_at DESC',
      later: 'done',
    );
    final seconds = now.millisecondsSinceEpoch ~/ 1000;
    final events = hits(
      SearchFilter.events,
      db.events,
      (t) => t.id,
      (r) => r.id,
      [
        db.events.title,
        db.events.location,
        db.events.notes,
        // What is next first, then what was last. Dates are kept as seconds.
      ],
      'later_, CASE WHEN later_ THEN -start ELSE max(start, $seconds) END',
      later: 'repeat = \'none\' AND "end" < $seconds',
    );
    final entries = hits(SearchFilter.money, db.entries, (t) => t.id, (r) => r.id, [
      db.entries.note,
      db.entries.counterparty,
      db.entries.category,
      db.entries.account,
    ], 'date DESC');
    final recurring = hits(
      SearchFilter.money,
      db.subscriptions,
      (t) => t.id,
      (r) => r.id,
      [db.subscriptions.name, db.subscriptions.category, db.subscriptions.account],
      'next_date',
      later: 'NOT active',
    );
    final saved = hits(SearchFilter.spaces, db.spaceItems, (t) => t.id, (r) => r.id, [
      db.spaceItems.title,
      db.spaceItems.body,
      db.spaceItems.url,
    ], 'updated_at DESC');
    final shopping = hits(
      SearchFilter.shopping,
      db.shoppingItems,
      (t) => t.id,
      (r) => r.id,
      [db.shoppingItems.name, db.shoppingItems.store, db.shoppingItems.category],
      'id',
      later: 'done',
    );
    final habits = hits(
      SearchFilter.habits,
      db.habits,
      (t) => t.id,
      (r) => r.id,
      [db.habits.name],
      'position',
      later: 'archived',
    );
    final research = hits(SearchFilter.research, db.researchItems, (t) => t.id, (r) => r.id, [
      db.researchItems.title,
      db.researchItems.data,
    ], 'updated_at DESC');
    final internships = hits(
      SearchFilter.internships,
      db.applications,
      (t) => t.id,
      (r) => r.id,
      [db.applications.company, db.applications.role, db.applications.location, db.applications.notes],
      'deadline IS NULL, deadline',
      later: "status = 'rejected'",
    );
    final calsF = db.watchCalendars().first;
    final spacesF = db.watchSpaces().first;
    final made = madeMiniApps(await db.watchMadeApps().first);
    if (f == SearchFilter.all) {
      final places = goToPlaces(made: [...customSpaceApps(await spacesF), ...made]).where((g) => g.matches(text));
      // Named so comes before only about it: "sync" is the sync page first.
      bool named(GoTo g) => foldText(g.title).startsWith(want.first);
      r
        ..quick = tryQuickAnswer(text) ?? await tryQuickMoney(db, text, own: own)
        ..places = [...places.where(named), ...places.where((g) => !named(g))].take(4).toList();
    }
    r
      ..notes = await notes
      ..todos = await todos
      ..events = await events
      ..entries = await entries
      ..recurring = await recurring
      ..saved = await saved
      ..shopping = await shopping
      ..habits = await habits
      ..research = await research
      ..internships = await internships;
    if (payments.isNotEmpty) r.spent = _spent(await (_year ??= _readYear(db, now)), payments);
    final cals = await calsF;
    final spaces = await spacesF;
    if (!mounted || mine != _asked || _controller.text.trim() != text) return;
    setState(() {
      _results = r;
      if (f == SearchFilter.all) {
        _counts = {
          SearchFilter.tasks: r.of(db.todos),
          SearchFilter.notes: r.of(db.notes),
          SearchFilter.events: r.of(db.events),
          SearchFilter.money: r.of(db.entries) + r.of(db.subscriptions),
          SearchFilter.spaces: r.of(db.spaceItems),
          SearchFilter.shopping: r.of(db.shoppingItems),
          SearchFilter.habits: r.of(db.habits),
          SearchFilter.research: r.of(db.researchItems),
          SearchFilter.internships: r.of(db.applications),
        };
      }
      _cals = {for (final c in cals) c.id: c};
      _spaces = {for (final x in spaces) x.id: x};
    });
  }

  /// The payments of the last twelve months that count as spending. Own transfers are left out, as Wallet does; both
  /// halves of one are seen here, also when only one of them holds the words.
  static Future<Map<int, Entry>> _readYear(AppDatabase db, DateTime now) async {
    final from = DateTime(now.year - 1, now.month, now.day);
    final rows = await (db.select(
      db.entries,
    )..where((e) => e.date.isBiggerOrEqualValue(from) & e.date.isSmallerOrEqualValue(now))).get();
    final own = ownTransferIds(rows);
    return {
      for (final e in rows)
        if (e.kind.sign < 0 && !own.contains(e.id)) e.id: e,
    };
  }

  /// What the payments among [ids] cost. A shared bill counts for the owner's part.
  static ({int cents, int payments})? _spent(Map<int, Entry> year, List<int> ids) {
    final out = [for (final id in ids) ?year[id]];
    return out.isEmpty ? null : (cents: MonthSummary(out).out, payments: out.length);
  }

  /// Lists [kind] alone, or more of it when it already is.
  void _more(SearchFilter kind) {
    setState(() {
      _most = _filter == kind ? _most + _page : _page;
      _filter = kind;
    });
    _run(_controller.text);
  }

  static bool get _computer => switch (defaultTargetPlatform) {
    TargetPlatform.windows || TargetPlatform.macOS || TargetPlatform.linux => true,
    _ => false,
  };

  /// Enter. On a computer it also opens the first result: Ctrl+K, "wea", Enter is Weather. On a phone the same key only
  /// puts the keyboard away.
  Future<void> _submitted(String q) async {
    RecentSearches.remember(context.settingsOnce, q);
    if (!_computer) return;
    // Typed and entered faster than the search waits.
    _debounce?.cancel();
    await _run(q);
    // The results have to be on the page: that is where the first one is found.
    await WidgetsBinding.instance.endOfFrame;
    if (mounted && ModalRoute.isCurrentOf(context) != false && _controller.text == q) _first?.call();
  }

  Future<void> _copy(QuickAnswer answer) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: answer.copyValue));
    messenger.showOnly(SnackBar(persist: false, content: Text('Copied ${answer.copyValue}')));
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
    final start = e.repeat == 'none'
        ? atHome(e).start
        : occurrences(e, today, addDays(today, 400)).firstOrNull ?? atHome(e).start;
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
    if (recent.isEmpty && usual.isEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        children: [
          ContentWidth(
            child: Text(
              'Find notes, tasks, events and payments, open an app or a setting, or type a sum such as 12% of 80.',
              style: TextStyle(fontSize: 15, height: 1.45, color: p.muted),
            ),
          ),
        ],
      );
    }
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
    _first = null;
    // What a tap does; the first on the page is also what Enter does.
    VoidCallback tap(VoidCallback go) {
      _first ??= go;
      return go;
    }

    if (r?.quick case final answer?) tap(() => _copy(answer));
    return Scaffold(
      appBar: HubBar(
        centerTitle: false,
        titleSpacing: 8,
        title: CallbackShortcuts(
          // From the words to the results, without the mouse.
          bindings: {const SingleActivator(LogicalKeyboardKey.arrowDown): () => FocusScope.of(context).nextFocus()},
          child: TextField(
            controller: _controller,
            autofocus: true,
            onChanged: _changed,
            onSubmitted: _submitted,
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
                          onTap: tap(() => _open(() => g.open(context))),
                        ),
                      ),
                  ]),
                if (r.notes.isNotEmpty)
                  _group(
                    'Notes',
                    [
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
                            onTap: tap(() => _open(() => openNote(context, note: n))),
                          ),
                        ),
                    ],
                    kind: SearchFilter.notes,
                    total: r.of(context.db.notes),
                  ),
                if (r.todos.isNotEmpty)
                  _group(
                    'Tasks',
                    [
                      for (final t in r.todos)
                        TodoTile(
                          todo: t,
                          dense: true,
                          space: _spaces[t.spaceId],
                          // A space's task opens on that space's task list; other tasks open as before.
                          onOpen: tap(
                            () =>
                                _open(() => _spaces.containsKey(t.spaceId) ? _openSpaceTask(t) : editTodo(context, t)),
                          ),
                        ),
                    ],
                    kind: SearchFilter.tasks,
                    total: r.of(context.db.todos),
                  ),
                if (r.events.isNotEmpty)
                  _group(
                    'Events',
                    [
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
                              '${DateFormat('EEE d MMM y').format(atHome(e).start)}${e.allDay ? '' : ', ${DateFormat.Hm().format(e.start)}'}'
                              '${e.repeat != 'none' ? ' · ${describeRepeat(e.repeat, e.rule)}' : ''}',
                              style: TextStyle(color: p.muted),
                            ),
                            onTap: tap(() => _open(() => _openEvent(e))),
                          ),
                        ),
                    ],
                    kind: SearchFilter.events,
                    total: r.of(context.db.events),
                  ),
                if (r.entries.isNotEmpty)
                  _group(
                    'Wallet',
                    [
                      for (final e in r.entries)
                        Press(
                          child: ListTile(
                            leading: RowIcon(categoryInfo(e.category).icon, color: categoryInfo(e.category).color),
                            title: Text(_payment(e)),
                            subtitle: Text(
                              [
                                friendlyDay(e.date),
                                // Who was paid, when the bank's own words are the title.
                                if (e.counterparty.trim().isNotEmpty && !_payment(e).contains(e.counterparty.trim()))
                                  e.counterparty.trim(),
                                e.category,
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: p.muted),
                            ),
                            trailing: Text(money(e.kind.sign * e.amountCents, currency, signed: e.kind.sign != 0)),
                            onTap: tap(() => _open(() => editEntry(context, entry: e))),
                          ),
                        ),
                    ],
                    kind: SearchFilter.money,
                    total: r.of(context.db.entries),
                    note: switch (r.spent) {
                      final x? =>
                        '${money(x.cents, currency)} spent in the last 12 months, in ${x.payments} '
                            '${x.payments == 1 ? 'payment' : 'payments'}',
                      null => null,
                    },
                  ),
                if (r.recurring.isNotEmpty)
                  _group(
                    'Recurring',
                    [
                      for (final x in r.recurring)
                        Press(
                          child: ListTile(
                            leading: RowIcon(categoryInfo(x.category).icon, color: categoryInfo(x.category).color),
                            title: Text(x.name),
                            subtitle: Text(
                              x.active ? 'Next ${dayInSentence(x.nextDate)} · ${x.category}' : 'Paused',
                              style: TextStyle(color: p.muted),
                            ),
                            trailing: Text(money(x.kind.sign * x.amountCents, currency, signed: x.kind.sign != 0)),
                            onTap: tap(() => _push(const SubscriptionsPage())),
                          ),
                        ),
                    ],
                    kind: SearchFilter.money,
                    total: r.of(context.db.subscriptions),
                  ),
                if (r.saved.isNotEmpty)
                  _group(
                    'Saved in spaces',
                    [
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
                            onTap: tap(() => _push(SpacePage(spaceId: i.spaceId, showItemId: i.id))),
                          ),
                        ),
                    ],
                    kind: SearchFilter.spaces,
                    total: r.of(context.db.spaceItems),
                  ),
                if (r.shopping.isNotEmpty)
                  _group(
                    'Shopping',
                    [
                      for (final i in r.shopping)
                        Press(
                          child: ListTile(
                            leading: RowIcon(i.done ? Icons.check_rounded : Icons.shopping_basket_outlined),
                            title: Text(
                              i.quantity.isEmpty ? i.name : '${i.name} (${i.quantity})',
                              style: i.done ? TextStyle(color: p.muted, decoration: TextDecoration.lineThrough) : null,
                            ),
                            subtitle: i.store.isEmpty ? null : Text(i.store, style: TextStyle(color: p.muted)),
                            onTap: tap(() => _push(const ListsPage(initial: ListsView.shopping))),
                          ),
                        ),
                    ],
                    kind: SearchFilter.shopping,
                    total: r.of(context.db.shoppingItems),
                  ),
                if (r.habits.isNotEmpty)
                  _group(
                    'Habits',
                    [
                      for (final h in r.habits)
                        Press(
                          child: ListTile(
                            leading: RowIcon(habitIcons[h.icon] ?? Icons.check_rounded, color: Color(h.color)),
                            title: Text(h.name),
                            subtitle: h.archived ? Text('Archived', style: TextStyle(color: p.muted)) : null,
                            onTap: tap(() => _open(() => showHabitHistory(context, h))),
                          ),
                        ),
                    ],
                    kind: SearchFilter.habits,
                    total: r.of(context.db.habits),
                  ),
                if (r.research.isNotEmpty)
                  _group(
                    'Research',
                    [
                      for (final i in r.research)
                        if (researchSections.where((x) => x.id == i.section).firstOrNull case final section?)
                          Press(
                            child: ListTile(
                              leading: const RowIcon(Icons.biotech_rounded, color: Color(0xFF8B6A2E)),
                              title: Text(i.title.isEmpty ? 'Untitled' : i.title),
                              subtitle: Text(section.title, style: TextStyle(color: p.muted)),
                              onTap: tap(() => _open(() => openResearchEditor(context, section, row: i))),
                            ),
                          ),
                    ],
                    kind: SearchFilter.research,
                    total: r.of(context.db.researchItems),
                  ),
                if (r.internships.isNotEmpty)
                  _group(
                    'Internships',
                    [
                      for (final a in r.internships)
                        Press(
                          child: ListTile(
                            leading: const RowIcon(Icons.badge_outlined, color: internshipColor),
                            title: Text(a.company),
                            subtitle: Text(
                              [
                                if (a.role.isNotEmpty) a.role,
                                if (a.deadline != null) 'Deadline ${dayInSentence(a.deadline!)}',
                                if (a.role.isEmpty && a.deadline == null) 'Internship',
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: p.muted),
                            ),
                            onTap: tap(() => _open(() => editApplication(context, application: a))),
                          ),
                        ),
                    ],
                    kind: SearchFilter.internships,
                    total: r.of(context.db.applications),
                  ),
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
                    setState(() {
                      _filter = k;
                      _most = _page;
                    });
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
            subtitle: Text('Ember answers in the chat', style: TextStyle(color: p.muted)),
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
              onPressed: () => _copy(answer),
            ),
          ],
        ),
      ),
    ),
  );

  static String _payment(Entry e) => e.note.isNotEmpty
      ? e.note
      : e.counterparty.trim().isNotEmpty
      ? e.counterparty.trim()
      : e.category;

  /// [total] is how many there are of [kind], also what is not listed.
  Widget _group(String title, List<Widget> children, {SearchFilter? kind, int total = 0, String? note}) {
    final rest = total - children.length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: ContentWidth(
        child: GroupSection(
          title: title,
          note: note,
          children: [
            ...children,
            if (kind != null && rest > 0)
              Press(
                child: ListTile(
                  title: Text(_filter == kind ? 'Show ${math.min(rest, _page)} more' : 'Show all $total'),
                  trailing: Icon(Icons.expand_more_rounded, color: Palette.of(context).muted),
                  onTap: () => _more(kind),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

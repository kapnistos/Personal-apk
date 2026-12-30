import 'dart:async';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';

import '../../shell/search_page.dart' show SearchPage;
import '../../shell/shell.dart' show aboveBar;

import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/load_banner.dart';
import '../../core/motion.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'calendar_model.dart';
import '../todo/todo_page.dart' show editTodo, toggleTodoDone;
import 'calendar_sheets.dart';
import 'event_editor.dart';
import 'feed_sync.dart';
import 'time_grid.dart';
import 'year_view.dart';

export 'time_grid.dart' show minutesOnDay;

import 'package:hub/core/snack.dart';

enum CalView { year, month, week, threeDay, day, agenda }

extension on CalView {
  String get label => switch (this) {
    CalView.year => 'Year',
    CalView.month => 'Month',
    CalView.week => 'Week',
    CalView.threeDay => '3 days',
    CalView.day => 'Day',
    CalView.agenda => 'Agenda',
  };
}

class CalendarPage extends StatefulWidget {
  const CalendarPage({super.key, this.initialDay});

  /// Opens on this day instead of today, as Search does for an event.
  final DateTime? initialDay;

  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage> with SingleTickerProviderStateMixin {
  CalView? _view;

  final _times = _Times();

  /// How far the month is pulled open: from sharing the page with the chosen day (0) to filling it with the names of its
  /// events (1).
  late final _open = AnimationController(vsync: this);

  GridPlace? _place;

  /// Views lie in each other: going from a year to a day zooms in, going back zooms out.
  bool _deeper = true;
  Alignment _zoomAt = Alignment.center;
  DateTime _anchor = dateOnly(DateTime.now());
  DateTime _selected = dateOnly(DateTime.now());

  @override
  void initState() {
    super.initState();
    final day = widget.initialDay;
    // Every view's range is worked out from the anchor, so the day itself works as one for each of them.
    if (day != null) _selected = _anchor = _base = dateOnly(day);
  }

  bool _wide(BuildContext context) => MediaQuery.sizeOf(context).width >= 900;

  CalView _effectiveView(BuildContext context) => _view ?? (_wide(context) ? CalView.week : CalView.month);

  (DateTime, DateTime) _range(CalView v) => rangeFor(v, _anchor, context.settings.firstWeekday);

  static (DateTime, DateTime) rangeFor(CalView v, DateTime anchor, int firstDay) => switch (v) {
    CalView.year => (DateTime(anchor.year), DateTime(anchor.year + 1)),
    CalView.month => (
      monthGridStart(anchor, firstDay: firstDay),
      addDays(monthGridStart(anchor, firstDay: firstDay), 7 * weeksIn(anchor, firstDay: firstDay)),
    ),
    CalView.week => (weekStart(anchor, firstDay: firstDay), addDays(weekStart(anchor, firstDay: firstDay), 7)),
    CalView.threeDay => (anchor, addDays(anchor, 3)),
    CalView.day => (anchor, addDays(anchor, 1)),
    CalView.agenda => (addDays(anchor, -1), addDays(anchor, 60)),
  };

  /// Pages scroll sideways without end; page [_origin] shows [_base].
  static const _origin = 100000;
  DateTime _base = dateOnly(DateTime.now());
  PageController _pages = PageController(initialPage: _origin);
  int _page = _origin;

  /// Counts jumps, so each one builds a new pager (see [_goTo]).
  int _jumps = 0;

  static DateTime shift(CalView v, DateTime base, int n) => switch (v) {
    CalView.year => DateTime(base.year + n),
    CalView.month => DateTime(base.year, base.month + n, 1),
    CalView.week => addDays(base, 7 * n),
    CalView.threeDay => addDays(base, 3 * n),
    CalView.day || CalView.agenda => addDays(base, n),
  };

  @override
  void dispose() {
    _open.dispose();
    _place?.dispose();
    super.dispose();
  }

  /// The day a slide is on its way to.
  DateTime? _aim;

  void _onPage(int page) {
    final v = _effectiveView(context);
    setState(() {
      _page = page;
      _anchor = shift(v, _base, page - _origin);
      if (v == CalView.month) {
        // Keep the same day number when moving between months, if it exists.
        final last = DateTime(_anchor.year, _anchor.month + 1, 0).day;
        final today = dateOnly(DateTime.now());
        final aim = _aim;
        _selected = aim != null && _anchor.year == aim.year && _anchor.month == aim.month
            ? aim
            : _anchor.year == today.year && _anchor.month == today.month
            ? today
            : DateTime(_anchor.year, _anchor.month, _selected.day > last ? last : _selected.day);
      }
      if (v == CalView.day) _selected = _anchor;
    });
  }

  void _step(int dir) {
    if (_effectiveView(context) == CalView.agenda) {
      _goTo(addDays(_anchor, 30 * dir));
      return;
    }
    _pages.animateToPage(_page + dir, duration: Motion.move, curve: Motion.out);
  }

  void _today() => _goTo(DateTime.now());

  /// How many pages [d] is away from the one that is shown, or null when no page starts there.
  int? _pagesTo(CalView v, DateTime d) {
    final first = context.settings.firstWeekday;
    final days = daysBetween(_anchor, d);
    return switch (v) {
      CalView.year => d.year - _anchor.year,
      CalView.month => (d.year - _anchor.year) * 12 + d.month - _anchor.month,
      CalView.week => daysBetween(weekStart(_anchor, firstDay: first), weekStart(d, firstDay: first)) ~/ 7,
      CalView.threeDay => days % 3 == 0 ? days ~/ 3 : null,
      CalView.day => days,
      CalView.agenda => null,
    };
  }

  /// Slides to [d]. From far away it starts one page before it, so it never rushes past months of pages.
  Future<void> _slide(int n, DateTime d) async {
    _aim = d;
    setState(() => _selected = d);
    if (n != 0) {
      final to = _page + n;
      if (n.abs() > 1) _pages.jumpToPage(to - n.sign);
      await _pages.animateToPage(to, duration: Motion.page, curve: Motion.out);
    }
    if (_aim == d) _aim = null;
  }

  void _goTo(DateTime day, {CalView? view}) {
    final before = _effectiveView(context);
    if ((view == null || view == before) && _pages.hasClients && !Motion.reduced(context)) {
      final n = _pagesTo(before, dateOnly(day));
      if (n != null) {
        unawaited(_slide(n, dateOnly(day)));
        return;
      }
    }
    _jump(day, view, before);
  }

  void _jump(DateTime day, CalView? view, CalView before) => setState(() {
    if (view != null) _view = view;
    final v = _effectiveView(context);
    if (v != before) _deeper = v.index > before.index;
    _aim = null;
    final d = dateOnly(day);
    _selected = d;
    _base = switch (v) {
      CalView.year => DateTime(d.year),
      CalView.month => DateTime(d.year, d.month),
      _ => d,
    };
    _anchor = _base;
    _page = _origin;
    // A fresh pager each time: when the day it starts from is the same as before (Today after a swipe), the old
    // one would keep its scrolled place, so the title said today while the page still showed the other day.
    _jumps++;
    // The old one goes when its pages have faded out ([_Pager]).
    _pages = PageController(initialPage: _origin);
  });

  void _setView(CalView v) {
    _zoomAt = Alignment.center;
    _goTo(_selected, view: v);
  }

  String _title(CalView v) {
    // The year only when it is not this one, so the title fits next to the buttons on a phone.
    String month(DateTime d, {bool short = false}) =>
        DateFormat('${short ? 'MMM' : 'MMMM'}${d.year == DateTime.now().year ? '' : ' y'}').format(d);
    switch (v) {
      case CalView.year:
        return '${_anchor.year}';
      case CalView.month:
        return month(_anchor);
      case CalView.day:
        return DateFormat('EEE d MMMM').format(_anchor);
      case CalView.week:
      case CalView.threeDay:
      case CalView.agenda:
        final (a, b) = _range(v);
        final last = addDays(b, -1);
        if (v == CalView.agenda) return 'From ${DateFormat('d MMM').format(a)}';
        return a.month == last.month ? month(a) : '${DateFormat('MMM').format(a)} – ${month(last, short: true)}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final wide = _wide(context);
    final view = _effectiveView(context);
    final p = Palette.of(context);
    // At large text the five views do not fit beside the rest; they then come from a menu, as on a phone.
    final roomy = MediaQuery.sizeOf(context).width >= MediaQuery.textScalerOf(context).scale(620);

    return WatchBuilder<List<Calendar>>(
      watch: () => db.watchCalendars(),
      builder: (context, calSnap) {
        final cals = _times.calendars(calSnap.data ?? const []);
        return Scaffold(
          appBar: HubBar(
            titleSpacing: wide ? 20 : null,
            title: Text(_title(view)),
            // Phones move Today and the arrows to a second row, so the month name keeps its room.
            bottom: wide
                ? null
                : PreferredSize(
                    preferredSize: const Size.fromHeight(56),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 12, 12),
                      child: Row(
                        children: [
                          Press(
                            child: TextButton(
                              style: TextButton.styleFrom(
                                backgroundColor: p.raised,
                                foregroundColor: p.ink,
                                minimumSize: const Size(0, 44),
                                padding: const EdgeInsets.symmetric(horizontal: 18),
                                shape: const StadiumBorder(),
                              ),
                              onPressed: _today,
                              child: const Text('Today'),
                            ),
                          ),
                          const Spacer(),
                          RoundButton(
                            tooltip: 'Previous',
                            onPressed: () => _step(-1),
                            icon: Icons.chevron_left_rounded,
                          ),
                          const SizedBox(width: 8),
                          RoundButton(tooltip: 'Next', onPressed: () => _step(1), icon: Icons.chevron_right_rounded),
                        ],
                      ),
                    ),
                  ),
            actions: [
              IconButton(
                tooltip: 'Search',
                icon: const Icon(Icons.search_rounded),
                onPressed: () =>
                    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SearchPage())),
              ),
              if (wide) ...[
                TextButton(onPressed: _today, child: const Text('Today')),
                IconButton(
                  tooltip: 'Previous',
                  onPressed: () => _step(-1),
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                IconButton(tooltip: 'Next', onPressed: () => _step(1), icon: const Icon(Icons.chevron_right_rounded)),
              ],
              if (wide && roomy)
                Padding(
                  padding: const EdgeInsets.only(left: 8, right: 16),
                  child: PillToggle<CalView>(
                    dense: true,
                    options: [
                      for (final v in [CalView.day, CalView.week, CalView.month, CalView.year, CalView.agenda])
                        (v, v.label),
                    ],
                    value: view,
                    onChanged: _setView,
                  ),
                )
              else ...[
                if (!wide)
                  IconButton(
                    tooltip: 'Calendars',
                    icon: const Icon(Icons.layers_outlined),
                    onPressed: () => showCalendarsSheet(context),
                  ),
                PopupMenuButton<CalView>(
                  tooltip: 'View',
                  icon: const Icon(Icons.view_agenda_outlined),
                  onSelected: _setView,
                  itemBuilder: (_) => [
                    for (final v in [
                      CalView.day,
                      CalView.threeDay,
                      CalView.week,
                      CalView.month,
                      CalView.year,
                      CalView.agenda,
                    ])
                      CheckedPopupMenuItem(value: v, checked: v == view, child: Text(v.label)),
                  ],
                ),
              ],
            ],
          ),
          floatingActionButton: wide
              ? null
              : aboveBar(
                  FloatingActionButton(
                    tooltip: 'New event',
                    onPressed: () => openEventEditor(context, start: _defaultStart()),
                    child: const Icon(Icons.add_rounded),
                  ),
                ),
          body: Builder(
            builder: (context) {
              Widget period(DateTime anchor) {
                final prefs = context.settings;
                final place = _place ??= GridPlace(
                  (double.tryParse(prefs.raw(hourHeightKey) ?? '') ?? 52).clamp(minHourHeight, maxHourHeight),
                );
                final firstDay = prefs.firstWeekday;
                final (from, to) = rangeFor(view, anchor, firstDay);
                final tasksOn = prefs.tasksInCalendar && view != CalView.year;
                Widget shown(List<Occurrence> occ, List<Todo> tasks) => switch (view) {
                  CalView.year => YearView(
                    year: anchor.year,
                    occ: occ,
                    firstDay: firstDay,
                    onMonth: (m, at) {
                      _zoomAt = at;
                      final now = DateTime.now();
                      _goTo(m.year == now.year && m.month == now.month ? now : m, view: CalView.month);
                    },
                  ),
                  CalView.month => _MonthView(
                    anchor: anchor,
                    firstDay: firstDay,
                    weekNumbers: prefs.weekNumbers,
                    tasks: tasks,
                    open: _open,
                    selected: _selected,
                    occ: occ,
                    compact: !wide,
                    onSelect: (d) => setState(() => _selected = d),
                    onOpenDay: (d) {
                      _zoomAt = Alignment.center;
                      _goTo(d, view: CalView.day);
                    },
                    onNewOn: (d) => openEventEditor(context, start: defaultEventStart(d, DateTime.now())),
                  ),
                  CalView.week => TimeGrid(days: _days(from, 7), occ: occ, tasks: tasks, place: place),
                  CalView.threeDay => TimeGrid(days: _days(from, 3), occ: occ, tasks: tasks, place: place),
                  CalView.day => TimeGrid(days: [anchor], occ: occ, tasks: tasks, place: place),
                  CalView.agenda => const SizedBox.shrink(),
                };
                return WatchBuilder<List<Event>>(
                  watch: () => db.watchEventsBetween(from, to),
                  args: (from, to),
                  builder: (context, snap) {
                    final occ = _times.of(snap.data ?? const [], cals, from, to);
                    if (!tasksOn) return shown(occ, const []);
                    return WatchBuilder<List<Todo>>(
                      watch: () => db.watchTodosDue(from, to),
                      args: (from, to),
                      builder: (context, due) => shown(occ, due.data ?? const []),
                    );
                  },
                );
              }

              // Pages that are fading out keep the day they were made for.
              final base = _base;
              final now = ValueKey((view, _jumps));
              final main = _Zoom(
                deeper: _deeper,
                at: _zoomAt,
                child: view == CalView.agenda
                    ? _Agenda(key: now, start: base, calendars: cals)
                    : _Pager(
                        key: now,
                        controller: _pages,
                        onPage: _onPage,
                        builder: (i) => period(shift(view, base, i - _origin)),
                      ),
              );
              // A subscribed calendar that failed to update: its older events stay, with a line saying so on top.
              final withBanner = ValueListenableBuilder<FeedProblem?>(
                valueListenable: FeedSync.instance.problem,
                builder: (context, problem, _) => Column(
                  children: [
                    if (problem != null)
                      StaleBanner(
                        what: problem.name,
                        error: problem.error,
                        loadedAt: problem.syncedAt,
                        onRetry: () => _refreshFeeds(context),
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      ),
                    Expanded(child: main),
                  ],
                ),
              );
              if (!wide) return withBanner;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 264,
                    child: _Sidebar(
                      calendars: cals.values.toList(),
                      anchor: _anchor,
                      selected: _selected,
                      onPick: (d) => _goTo(d, view: view == CalView.month ? CalView.month : null),
                      onNew: () => openEventEditor(context, start: _defaultStart()),
                    ),
                  ),
                  VerticalDivider(width: 1, color: p.line),
                  Expanded(child: withBanner),
                ],
              );
            },
          ),
        );
      },
    );
  }

  List<DateTime> _days(DateTime from, int n) => [
    for (var i = 0; i < n; i++) DateTime(from.year, from.month, from.day + i),
  ];

  DateTime _defaultStart() => defaultEventStart(_selected, DateTime.now());
}

/// What happens when on the pages that are there, kept while nothing about it changes. Picking a day or coming to the next
/// page builds all of them again, and working out a year of repeating events each time is what made that slow.
class _Times {
  List<Calendar>? _list;
  Map<int, Calendar> _byId = const {};
  final _kept = <(DateTime, DateTime), (List<Event>, Map<int, Calendar>, String, List<Occurrence>)>{};

  Map<int, Calendar> calendars(List<Calendar> list) {
    if (!identical(list, _list)) {
      _list = list;
      _byId = {for (final c in list) c.id: c};
    }
    return _byId;
  }

  /// [expand], or the answer it gave before to the same question. The lists from the database are new ones when anything
  /// in them changed.
  List<Occurrence> of(List<Event> events, Map<int, Calendar> calendars, DateTime from, DateTime to) {
    // On a trip the same moment is another time of day.
    final now = DateTime.now(), clock = '${now.timeZoneOffset} ${now.timeZoneName}';
    if (_kept.remove((from, to)) case final k?
        when identical(k.$1, events) && identical(k.$2, calendars) && k.$3 == clock) {
      _kept[(from, to)] = k;
      return k.$4;
    }
    final occ = expand(events, calendars, from, to);
    _kept[(from, to)] = (events, calendars, clock, occ);
    // The page that shows, those beside it, and the ones of the view that is fading out.
    if (_kept.length > 6) _kept.remove(_kept.keys.first);
    return occ;
  }
}

/// The pages of one view. It owns [controller], which has to last until the pages are gone from the screen.
class _Pager extends StatefulWidget {
  const _Pager({super.key, required this.controller, required this.onPage, required this.builder});
  final PageController controller;
  final ValueChanged<int> onPage;
  final Widget Function(int) builder;

  @override
  State<_Pager> createState() => _PagerState();
}

class _PagerState extends State<_Pager> {
  /// The pages on both sides are made ready before a swipe shows them, but only once this one has come in: three pages
  /// at once would hold up its first frame.
  bool _near = false;
  late final Timer _later;

  @override
  void initState() {
    super.initState();
    _later = Timer(Motion.page, () => setState(() => _near = true));
  }

  @override
  void dispose() {
    _later.cancel();
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageView.builder(
    controller: widget.controller,
    onPageChanged: widget.onPage,
    allowImplicitScrolling: _near,
    itemBuilder: (context, i) => RepaintBoundary(child: widget.builder(i)),
  );
}

/// One view gives way to another: the old one fades while both grow (deeper) or shrink a little around [at].
class _Zoom extends StatelessWidget {
  const _Zoom({required this.deeper, required this.at, required this.child});
  final bool deeper;
  final Alignment at;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final still = Motion.reduced(context);
    return AnimatedSwitcher(
      duration: Motion.move,
      reverseDuration: Motion.press,
      switchInCurve: Motion.out,
      switchOutCurve: Motion.out.flipped,
      layoutBuilder: (now, before) => Stack(fit: StackFit.expand, children: [...before, ?now]),
      transitionBuilder: (view, a) {
        final fade = FadeTransition(opacity: a, child: view);
        if (still) return fade;
        final from = (view.key == child.key) == deeper ? 0.94 : 1.06;
        return ScaleTransition(
          key: view.key,
          scale: Tween(begin: from, end: 1.0).animate(a),
          alignment: at,
          child: fade,
        );
      },
      child: child,
    );
  }
}

// Sidebar (wide screens): new event, mini month, calendar list.

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.calendars,
    required this.anchor,
    required this.selected,
    required this.onPick,
    required this.onNew,
  });
  final List<Calendar> calendars;
  final DateTime anchor;
  final DateTime selected;
  final ValueChanged<DateTime> onPick;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final db = context.db;
    return Container(
      color: p.surface,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        children: [
          FilledButton.icon(onPressed: onNew, icon: const Icon(Icons.add_rounded), label: const Text('New event')),
          const SizedBox(height: 16),
          MiniMonth(initial: anchor, selected: selected, onPick: onPick),
          const SizedBox(height: 18),
          Row(
            children: [
              const Expanded(child: SectionLabel('My calendars')),
              PopupMenuButton<String>(
                tooltip: 'Add calendar',
                icon: const Icon(Icons.add_rounded, size: 20),
                onSelected: (v) => switch (v) {
                  'new' => editCalendar(context, null),
                  'link' => subscribeCalendar(context),
                  _ => showCalendarOptions(context),
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'new', child: Text('New calendar')),
                  PopupMenuItem(value: 'link', child: Text('Subscribe by link')),
                  PopupMenuItem(value: 'settings', child: Text('Calendar settings')),
                ],
              ),
            ],
          ),
          for (final c in calendars)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => db.saveCalendar(c.toCompanion(false).copyWith(visible: Value(!c.visible))),
              onLongPress: () => editCalendar(context, c),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
                child: Row(
                  children: [
                    Container(
                      width: 16,
                      height: 16,
                      decoration: BoxDecoration(
                        color: c.visible ? Color(c.color) : Colors.transparent,
                        border: Border.all(color: Color(c.color), width: 2),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: c.visible ? Icon(Icons.check_rounded, size: 11, color: textOn(Color(c.color))) : null,
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: Text(c.name)),
                    if (c.icsUrl != null) Icon(Icons.link_rounded, size: 16, color: p.muted),
                    IconButton(
                      tooltip: 'Edit',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.more_horiz_rounded, size: 18, color: p.muted),
                      onPressed: () => editCalendar(context, c),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class MiniMonth extends StatefulWidget {
  const MiniMonth({super.key, required this.initial, required this.selected, required this.onPick});
  final DateTime initial;
  final DateTime selected;
  final ValueChanged<DateTime> onPick;

  @override
  State<MiniMonth> createState() => _MiniMonthState();
}

class _MiniMonthState extends State<MiniMonth> {
  late DateTime _month = DateTime(widget.initial.year, widget.initial.month);

  @override
  void didUpdateWidget(MiniMonth old) {
    super.didUpdateWidget(old);
    if (old.initial != widget.initial) _month = DateTime(widget.initial.year, widget.initial.month);
  }

  // Built again when the minute (and so the day) turns, so "today" never stays on yesterday.
  @override
  Widget build(BuildContext context) => ClockBuilder(
    builder: (context, _) => GridText(child: Builder(builder: _buildNow)),
  );

  Widget _buildNow(BuildContext context) {
    final p = Palette.of(context);
    final firstDay = context.settings.firstWeekday;
    final start = monthGridStart(_month, firstDay: firstDay);
    final today = dateOnly(DateTime.now());
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(DateFormat('MMMM y').format(_month), style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            IconButton(
              tooltip: 'Previous month',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.chevron_left_rounded, size: 20),
              onPressed: () => setState(() => _month = DateTime(_month.year, _month.month - 1)),
            ),
            IconButton(
              tooltip: 'Next month',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.chevron_right_rounded, size: 20),
              onPressed: () => setState(() => _month = DateTime(_month.year, _month.month + 1)),
            ),
          ],
        ),
        Row(
          children: [
            for (final d in [for (var i = 0; i < 7; i++) 'MTWTFSS'[(firstDay - 1 + i) % 7]])
              Expanded(
                child: Center(
                  child: Text(
                    d,
                    style: TextStyle(fontSize: 12, color: p.muted, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        for (var w = 0; w < 6; w++)
          Row(
            children: [
              for (var i = 0; i < 7; i++)
                Expanded(
                  child: Builder(
                    builder: (context) {
                      final day = DateTime(start.year, start.month, start.day + w * 7 + i);
                      final isSel = day == widget.selected;
                      final isToday = day == today;
                      final inMonth = day.month == _month.month;
                      return AspectRatio(
                        aspectRatio: 1,
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => widget.onPick(day),
                          child: Container(
                            margin: const EdgeInsets.all(2),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: isSel ? p.accent : (isToday ? p.raised : null),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              '${day.day}',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: isToday || isSel ? FontWeight.w700 : FontWeight.w400,
                                color: isSel ? p.onAccent : (inMonth ? p.ink : p.muted.withValues(alpha: 0.6)),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

// Month view

class _MonthView extends StatelessWidget {
  const _MonthView({
    required this.anchor,
    required this.firstDay,
    required this.weekNumbers,
    required this.tasks,
    required this.open,
    required this.selected,
    required this.occ,
    required this.compact,
    required this.onSelect,
    required this.onOpenDay,
    required this.onNewOn,
  });
  final int firstDay;
  final bool weekNumbers;
  final List<Todo> tasks;

  /// How far it is pulled open on a phone.
  final AnimationController open;
  final DateTime anchor;
  final DateTime selected;
  final List<Occurrence> occ;
  final bool compact;
  final ValueChanged<DateTime> onSelect;
  final ValueChanged<DateTime> onOpenDay;
  final ValueChanged<DateTime> onNewOn;

  // Built again when the minute (and so the day) turns, so "today" never stays on yesterday.
  @override
  Widget build(BuildContext context) => ClockBuilder(
    builder: (context, _) => GridText(child: Builder(builder: _buildNow)),
  );

  Widget _buildNow(BuildContext context) {
    final p = Palette.of(context);
    final start = monthGridStart(anchor, firstDay: firstDay);
    final weeks = weeksIn(anchor, firstDay: firstDay);
    final today = dateOnly(DateTime.now());
    final names = SizedBox(
      height: _weekdays,
      child: Row(
        children: [
          if (weekNumbers) const SizedBox(width: _weekColumn),
          for (var i = 0; i < 7; i++)
            Expanded(
              child: Center(
                child: Text(
                  DateFormat.E().format(addDays(start, i)),
                  style: TextStyle(fontSize: 12.5, color: p.muted, fontWeight: FontWeight.w600),
                ),
              ),
            ),
        ],
      ),
    );
    Widget week(int w) => Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (weekNumbers)
          SizedBox(
            width: _weekColumn,
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                // A week that starts on Sunday is numbered by the days it shares with the ISO week.
                '${weekNumber(addDays(start, w * 7 + 3))}',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: p.muted.withValues(alpha: 0.8)),
              ),
            ),
          ),
        for (var i = 0; i < 7; i++)
          Expanded(
            child: Builder(
              builder: (context) {
                final day = DateTime(start.year, start.month, start.day + w * 7 + i);
                return _MonthCell(
                  day: day,
                  inMonth: day.month == anchor.month,
                  isToday: day == today,
                  isSelected: day == selected,
                  occ: onDay(occ, day),
                  tasks: tasks.where((t) => _sameDay(t.due!, day)).toList(),
                  open: compact ? open : null,
                  // With the day list out of sight, a tap opens the day itself.
                  onTap: () => compact && open.value > 0.5 ? onOpenDay(day) : onSelect(day),
                  // On a phone a double tap would hold every tap back while it waits for the second one.
                  onDoubleTap: compact ? null : () => onOpenDay(day),
                  onLongPress: () => onNewOn(day),
                );
              },
            ),
          ),
      ],
    );
    if (!compact) {
      return Column(
        children: [
          names,
          for (var w = 0; w < weeks; w++) Expanded(child: week(w)),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        // Closed it is about as tall as it is wide, like a month on paper; pulled down it takes the page. Everything is
        // laid out once, for the open month, and only moved and cut off on the way: that keeps up with the finger.
        final full = box.maxHeight - _handle - MediaQuery.paddingOf(context).bottom;
        final half = math.min(box.maxHeight * 0.58, _weekdays + weeks * 52.0);
        final tall = (full - _weekdays) / weeks, short = (half - _weekdays) / weeks;
        return ClipRect(
          child: Stack(
            children: [
              Positioned(
                left: 0,
                right: 0,
                top: half + _handle,
                bottom: 0,
                child: _Slid(
                  by: open,
                  distance: full - half,
                  // It leaves before it would show through the bar below.
                  child: FadeTransition(
                    opacity: open.drive(_MonthCell._gone),
                    child: RepaintBoundary(
                      child: DayAgenda(
                        day: selected,
                        occ: onDay(occ, selected),
                        tasks: tasks.where((t) => _sameDay(t.due!, selected)).toList(),
                        onNew: () => onNewOn(selected),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: full + _handle,
                child: _Pulled(
                  open: open,
                  distance: full - half,
                  child: Stack(
                    children: [
                      Positioned(left: 0, right: 0, top: 0, child: names),
                      for (var w = 0; w < weeks; w++)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: _weekdays + w * short,
                          height: tall,
                          child: _Slid(
                            by: open,
                            distance: w * (tall - short),
                            child: ClipRect(
                              clipper: _Cut(open, short, tall),
                              child: RepaintBoundary(child: week(w)),
                            ),
                          ),
                        ),
                      Positioned(
                        left: 0,
                        right: 0,
                        top: half,
                        child: _Slid(
                          by: open,
                          distance: full - half,
                          child: _Handle(open: open),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

bool _sameDay(DateTime a, DateTime b) => a.day == b.day && a.month == b.month && a.year == b.year;

/// Moves its child down as [by] goes from 0 to 1.
class _Slid extends StatelessWidget {
  const _Slid({required this.by, required this.distance, required this.child});
  final Animation<double> by;
  final double distance;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: by,
    child: child,
    builder: (context, child) => Transform.translate(offset: Offset(0, distance * by.value), child: child),
  );
}

/// Shows as much of a week as there is room for.
class _Cut extends CustomClipper<Rect> {
  const _Cut(this.open, this.short, this.tall) : super(reclip: open);
  final Animation<double> open;
  final double short, tall;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width, short + (tall - short) * open.value);

  @override
  bool shouldReclip(_Cut old) => old.short != short || old.tall != tall || old.open != open;
}

/// Lets a finger pull the month open and closed. It goes on with the speed it was let go with.
class _Pulled extends StatelessWidget {
  const _Pulled({required this.open, required this.distance, required this.child});
  final AnimationController open;
  final double distance;
  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
    // Only where the month is: the list under it scrolls for itself.
    behavior: HitTestBehavior.deferToChild,
    onVerticalDragStart: (_) => open.stop(),
    onVerticalDragUpdate: (d) => open.value += d.primaryDelta! / distance,
    onVerticalDragEnd: (d) {
      final v = d.primaryVelocity ?? 0;
      final opens = v.abs() > 200 ? v > 0 : open.value > 0.5;
      open.fling(velocity: (opens ? 1 : -1) * math.max(0.5, v.abs() / distance));
    },
    child: child,
  );
}

const _weekdays = 32.0;
const _handle = 26.0;
const _weekColumn = 24.0;

/// The handle under the month, to pull or tap.
class _Handle extends StatelessWidget {
  const _Handle({required this.open});
  final AnimationController open;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: open,
    builder: (context, child) =>
        Semantics(button: true, label: open.value > 0.5 ? 'Show the chosen day' : 'Show the whole month', child: child),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => open.fling(velocity: open.value > 0.5 ? -1 : 1),
      child: SizedBox(
        height: _handle,
        width: double.infinity,
        child: Center(
          child: Container(
            width: 36,
            height: 5,
            decoration: BoxDecoration(
              color: Palette.of(context).muted.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The selected day under the month grid on a phone: its events with their times, or a way to add one.
class DayAgenda extends StatelessWidget {
  const DayAgenda({super.key, required this.day, required this.occ, this.tasks = const [], required this.onNew});
  final List<Todo> tasks;
  final DateTime day;
  final List<Occurrence> occ;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final friendly = friendlyDay(day);
    final title = friendly == DateFormat.EEEE().format(day) || !['Today', 'Tomorrow', 'Yesterday'].contains(friendly)
        ? DateFormat('EEEE d MMMM').format(day)
        : '$friendly, ${DateFormat('d MMMM').format(day)}';
    return RefreshIndicator(
      onRefresh: () => _refreshFeeds(context),
      child: ListView(
        primary: true,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16, 8, 16, 88 + MediaQuery.paddingOf(context).bottom),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              if (occ.isNotEmpty)
                Text('${occ.length} ${occ.length == 1 ? 'event' : 'events'}', style: TextStyle(color: p.muted)),
            ],
          ),
          const SizedBox(height: 10),
          if (occ.isEmpty && tasks.isEmpty)
            Press(
              child: Material(
                color: p.surface,
                borderRadius: BorderRadius.circular(14),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onNew,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text('Nothing planned', style: TextStyle(color: p.muted)),
                        ),
                        Icon(Icons.add_rounded, size: 20, color: p.accent),
                        const SizedBox(width: 6),
                        // Wraps with large text on a small phone.
                        Flexible(
                          child: Text(
                            'Add event',
                            style: TextStyle(color: p.accent, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else if (occ.isNotEmpty)
            GroupCard(
              indent: 16,
              children: [for (final o in occ) _TimedRow(o: o, day: day)],
            ),
          if (tasks.isNotEmpty) ...[
            if (occ.isNotEmpty) const SizedBox(height: 10),
            GroupCard(indent: 52, children: [for (final t in tasks) TaskRow(t)]),
          ],
        ],
      ),
    );
  }
}

/// A task due that day, to tick off or open.
class TaskRow extends StatelessWidget {
  const TaskRow(this.task, {super.key});
  final Todo task;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final at = task.remindAt;
    return Press(
      child: InkWell(
        onTap: () => editTodo(context, task),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 50),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Done',
                onPressed: () => toggleTodoDone(context, task),
                icon: Icon(Icons.circle_outlined, size: 21, color: p.muted),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(task.title, style: const TextStyle(fontWeight: FontWeight.w500)),
              ),
              if (at != null && dateOnly(at) == dateOnly(task.due!))
                Padding(
                  padding: const EdgeInsets.only(left: 8, right: 16),
                  child: Text(
                    DateFormat.Hm().format(at),
                    style: TextStyle(color: p.muted, fontSize: 13.5, fontFeatures: _tabular),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A row with the time in its own column and the calendar colour as a bar, like a paper diary.
class _TimedRow extends StatelessWidget {
  const _TimedRow({required this.o, required this.day});
  final Occurrence o;
  final DateTime day;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final when = timeOnDay(o, day);
    final timed = !o.allDay && when.contains(' – ');
    // Left column: the start (and end) time, or "All day" for anything that fills the day.
    final lead = timed || !when.contains(' ')
        ? DateFormat.Hm().format(o.start)
        : when.startsWith('From ')
        ? when.substring(5)
        : when.startsWith('Until ')
        ? '00:00'
        : 'All day';
    final sub = [
      if (!timed && when != 'All day' && when.contains(' ')) when,
      if (o.event.location.isNotEmpty) o.event.location,
    ].join(' · ');
    final past = o.end.isBefore(DateTime.now());
    return Press(
      child: InkWell(
        onTap: () => showEventDetails(context, o),
        child: Opacity(
          opacity: past ? 0.55 : 1,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 58,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: timed
                          ? [
                              Text(
                                DateFormat.Hm().format(o.start),
                                style: const TextStyle(fontWeight: FontWeight.w600, fontFeatures: _tabular),
                              ),
                              Text(
                                DateFormat.Hm().format(o.end),
                                style: TextStyle(color: p.muted, fontSize: 13.5, fontFeatures: _tabular),
                              ),
                            ]
                          : [
                              Text(
                                lead,
                                style: lead == 'All day'
                                    ? TextStyle(color: p.muted, fontSize: 13.5, fontWeight: FontWeight.w500)
                                    : const TextStyle(fontWeight: FontWeight.w600, fontFeatures: _tabular),
                              ),
                            ],
                    ),
                  ),
                  Container(
                    width: 3,
                    margin: const EdgeInsets.only(right: 12),
                    decoration: BoxDecoration(color: o.color, borderRadius: BorderRadius.circular(2)),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(o.event.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                        if (sub.isNotEmpty)
                          Text(
                            sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: p.muted, fontSize: 13.5),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const _tabular = [FontFeature.tabularFigures()];

class _MonthCell extends StatelessWidget {
  /// The dots are gone before the names come, so they never show through each other.
  static final _early = Tween(begin: 1.0, end: 0.0).chain(CurveTween(curve: const Interval(0, 0.3)));
  static final _gone = Tween(begin: 1.0, end: 0.0).chain(CurveTween(curve: const Interval(0.3, 0.9)));
  static final _late = CurveTween(curve: const Interval(0.25, 0.85));

  const _MonthCell({
    required this.day,
    required this.inMonth,
    required this.isToday,
    required this.isSelected,
    required this.occ,
    required this.tasks,
    required this.open,
    required this.onTap,
    required this.onDoubleTap,
    required this.onLongPress,
  });
  final DateTime day;
  final bool inMonth, isToday, isSelected;

  /// On a phone: from dots (0) to the names of what is planned (1). Null on a wide screen, which always has the names.
  final Animation<double>? open;
  final List<Todo> tasks;
  final List<Occurrence> occ;
  final VoidCallback onTap, onLongPress;
  final VoidCallback? onDoubleTap;

  @override
  Widget build(BuildContext context) {
    final compact = open != null;
    // On a phone the day is one thing to tap; the dots say nothing to a screen reader.
    if (compact) {
      return Semantics(
        button: true,
        selected: isSelected,
        label: [
          DateFormat('EEEE d MMMM').format(day),
          if (isToday) 'today',
          if (occ.isNotEmpty) '${occ.length} ${occ.length == 1 ? 'event' : 'events'}',
          if (tasks.isNotEmpty) '${tasks.length} ${tasks.length == 1 ? 'task' : 'tasks'}',
        ].join(', '),
        excludeSemantics: true,
        onTap: onTap,
        onLongPress: onLongPress,
        child: _cell(context),
      );
    }
    return _cell(context);
  }

  Widget _cell(BuildContext context) {
    final p = Palette.of(context);
    final open = this.open;
    final compact = open != null;
    return InkWell(
      onTap: onTap,
      onDoubleTap: onDoubleTap,
      onLongPress: onLongPress,
      child: Container(
        decoration: BoxDecoration(
          // Only the weeks are lined off; a grid of boxes makes an empty month look full.
          border: Border(top: BorderSide(color: p.line, width: 0.6)),
        ),
        padding: compact ? const EdgeInsets.fromLTRB(1, 3, 1, 1) : const EdgeInsets.all(3),
        child: LayoutBuilder(
          builder: (context, c) {
            // On a phone the picked day is a filled circle and today is in the accent colour,
            // so both stay visible when they differ. Wide screens mark only today.
            final filled = compact ? isSelected : isToday;
            final tinted = compact && isToday && !isSelected;
            final size = compact ? 28.0 : 24.0;
            final header = Align(
              alignment: compact ? Alignment.topCenter : Alignment.topLeft,
              child: AnimatedContainer(
                duration: Motion.press,
                curve: Motion.out,
                width: size,
                height: size,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: filled
                      ? (isToday || !compact ? p.accent : p.ink)
                      : (tinted ? p.accent.withValues(alpha: 0.12) : null),
                ),
                child: Text(
                  '${day.day}',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: isToday || filled ? FontWeight.w700 : FontWeight.w500,
                    color: filled
                        ? (isToday || !compact ? p.onAccent : p.surface)
                        : tinted
                        ? p.accent
                        : (inMonth ? p.ink : p.muted.withValues(alpha: 0.55)),
                  ),
                ),
              ),
            );
            final lines = [
              for (final o in occ) _MonthChip(o: o, day: day, small: compact),
              for (final t in tasks) _TaskChip(task: t, small: compact),
            ];
            final fit = ((c.maxHeight - size - 4) / (compact ? 17 : 20)).floor().clamp(0, 10);
            final shown = lines.length > fit ? (fit - 1).clamp(0, 10) : lines.length;
            final names = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: size + 2),
                ...lines.take(shown),
                if (lines.length > shown && fit > 0)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, top: 1),
                    child: Text(
                      compact ? '+${lines.length - shown}' : '${lines.length - shown} more',
                      style: TextStyle(fontSize: compact ? 10.5 : 12, color: p.muted, fontWeight: FontWeight.w600),
                    ),
                  ),
              ],
            );
            return Stack(
              children: [
                header,
                if (open == null)
                  names
                else ...[
                  Positioned.fill(
                    // The day takes the taps, also while the names are there unseen.
                    child: IgnorePointer(
                      child: FadeTransition(opacity: open.drive(_late), child: names),
                    ),
                  ),
                  Positioned(
                    top: size + 3,
                    left: 0,
                    right: 0,
                    child: FadeTransition(
                      opacity: open.drive(_early),
                      child: _Dots(colors: [for (final o in occ) o.color, for (final _ in tasks) p.muted]),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Up to three dots in the calendars' colours (one per calendar first), then a small "+".
class _Dots extends StatelessWidget {
  const _Dots({required this.colors});
  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    if (colors.isEmpty) return const SizedBox.shrink();
    final p = Palette.of(context);
    // Repeat colours when one calendar holds several events, so the count still reads.
    final shown = [...colors.toSet(), ...colors].take(math.min(3, colors.length)).toList();
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (final c in shown)
          Container(
            width: 5,
            height: 5,
            margin: const EdgeInsets.symmetric(horizontal: 1.5),
            decoration: BoxDecoration(color: c, shape: BoxShape.circle),
          ),
        if (colors.length > 3)
          Padding(
            padding: const EdgeInsets.only(left: 1),
            child: Text(
              '+',
              style: TextStyle(fontSize: 10, height: 0.6, fontWeight: FontWeight.w700, color: p.muted),
            ),
          ),
      ],
    );
  }
}

class _MonthChip extends StatelessWidget {
  const _MonthChip({required this.o, required this.day, required this.small});
  final Occurrence o;
  final DateTime day;

  /// For a phone: no time, smaller letters.
  final bool small;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final filled = o.allDay || o.end.difference(o.start).inHours >= 24;
    return GestureDetector(
      onTap: small ? null : () => showEventDetails(context, o),
      child: Container(
        height: small ? 15 : 18,
        margin: const EdgeInsets.only(bottom: 2),
        padding: EdgeInsets.symmetric(horizontal: small ? 3 : 5),
        decoration: BoxDecoration(
          color: filled
              ? o.color
              : small
              ? Color.alphaBlend(o.color.withValues(alpha: 0.2), p.background)
              : null,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          children: [
            if (!filled && !small) ...[
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(color: o.color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 4),
              Text(DateFormat.Hm().format(o.start), style: TextStyle(fontSize: 12, color: p.muted)),
              const SizedBox(width: 4),
            ],
            Expanded(
              child: Text(
                o.event.title,
                maxLines: 1,
                overflow: TextOverflow.clip,
                softWrap: false,
                style: TextStyle(
                  fontSize: small ? 10.5 : 12.5,
                  height: 1.2,
                  fontWeight: FontWeight.w600,
                  color: filled ? textOn(o.color) : p.ink,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TaskChip extends StatelessWidget {
  const _TaskChip({required this.task, required this.small});
  final Todo task;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return GestureDetector(
      onTap: small ? null : () => editTodo(context, task),
      child: Container(
        height: small ? 15 : 18,
        margin: const EdgeInsets.only(bottom: 2),
        padding: EdgeInsets.symmetric(horizontal: small ? 2 : 5),
        child: Row(
          children: [
            Icon(Icons.circle_outlined, size: small ? 8 : 11, color: p.muted),
            SizedBox(width: small ? 2 : 4),
            Expanded(
              child: Text(
                task.title,
                maxLines: 1,
                overflow: TextOverflow.clip,
                softWrap: false,
                style: TextStyle(fontSize: small ? 10.5 : 12.5, height: 1.2, color: p.ink),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Agenda

class _Agenda extends StatefulWidget {
  const _Agenda({super.key, required this.start, required this.calendars});
  final DateTime start;
  final Map<int, Calendar> calendars;

  @override
  State<_Agenda> createState() => _AgendaState();
}

/// One long list that keeps loading further ahead as you scroll, with month headings.
class _AgendaState extends State<_Agenda> {
  late DateTime _from = dateOnly(widget.start);
  int _days = 120;

  // Built again when the minute (and so the day) turns, so "today" never stays on yesterday.
  @override
  Widget build(BuildContext context) => ClockBuilder(builder: (context, _) => _buildNow(context));

  Widget _buildNow(BuildContext context) {
    final p = Palette.of(context);
    final to = addDays(_from, _days);
    return WatchBuilder<List<Event>>(
      watch: () => context.db.watchEventsBetween(_from, to),
      args: (_from, to),
      builder: (context, snap) {
        final occ = expand(snap.data ?? const [], widget.calendars, _from, to);
        final byDay = <DateTime, List<Occurrence>>{};
        final dayOf = daysOf();
        for (final o in occ) {
          final d = dayOf(o.start.isBefore(_from) ? _from : o.start);
          (byDay[d] ??= []).add(o);
        }
        final today = dateOnly(DateTime.now());
        if (!today.isBefore(_from) && today.isBefore(to)) {
          // What began earlier and still goes on belongs to today as well.
          byDay[today] = onDay(occ, today);
        }
        final days = byDay.keys.toList()..sort();
        // Rows: month headings and days.
        final rows = <(bool, DateTime)>[];
        DateTime? month;
        for (final d in days) {
          if (month == null || d.month != month.month || d.year != month.year) {
            month = DateTime(d.year, d.month);
            rows.add((true, month));
          }
          rows.add((false, d));
        }
        return ContentWidth(
          child: RefreshIndicator(
            onRefresh: () => _refreshFeeds(context),
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (n.metrics.extentAfter < 600 && _days < 3650) setState(() => _days += 120);
                return false;
              },
              child: ListView.builder(
                primary: true,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(16, 0, 16, 88 + MediaQuery.paddingOf(context).bottom),
                itemCount: rows.length + 2,
                itemBuilder: (context, i) {
                  if (i == 0) {
                    return Align(
                      child: TextButton.icon(
                        onPressed: () => setState(() {
                          _from = addDays(_from, -30);
                          _days += 30;
                        }),
                        icon: const Icon(Icons.expand_less_rounded),
                        label: const Text('Show earlier'),
                      ),
                    );
                  }
                  if (i == rows.length + 1) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Text(
                          _days >= 3650 ? 'That is ten years ahead.' : 'Loading further ahead as you scroll…',
                          style: TextStyle(color: p.muted, fontSize: 13.5),
                        ),
                      ),
                    );
                  }
                  final (isMonth, d) = rows[i - 1];
                  if (isMonth) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(4, 18, 4, 10),
                      child: Text(
                        DateFormat('MMMM y').format(d),
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    );
                  }
                  final list = byDay[d] ?? const <Occurrence>[];
                  final isToday = d == today;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 56,
                          child: Column(
                            children: [
                              Text(
                                DateFormat.E().format(d),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: isToday ? p.accent : p.muted,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Container(
                                width: 36,
                                height: 36,
                                alignment: Alignment.center,
                                decoration: isToday ? BoxDecoration(color: p.accent, shape: BoxShape.circle) : null,
                                child: Text(
                                  '${d.day}',
                                  style: TextStyle(
                                    fontFamily: display,
                                    fontSize: 21,
                                    fontWeight: FontWeight.w500,
                                    letterSpacing: -0.3,
                                    color: isToday ? p.onAccent : p.ink,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: list.isEmpty
                              ? Padding(
                                  padding: const EdgeInsets.only(top: 18),
                                  child: Text('Nothing planned today', style: TextStyle(color: p.muted)),
                                )
                              : GroupCard(
                                  indent: 38,
                                  children: [for (final o in list) EventRow(o: o, day: d)],
                                ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

class EventRow extends StatelessWidget {
  const EventRow({super.key, required this.o, this.day});
  final Occurrence o;

  /// The day it is listed under, to say which part of a longer event that is.
  final DateTime? day;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Press(
      child: InkWell(
        onTap: () => showEventDetails(context, o),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(
              children: [
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(color: o.color, shape: BoxShape.circle),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(o.event.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(
                        [
                          day != null
                              ? timeOnDay(o, day!)
                              : o.allDay
                              ? 'All day'
                              : '${DateFormat.Hm().format(o.start)} – ${DateFormat.Hm().format(o.end)}',
                          if (o.event.location.isNotEmpty) o.event.location,
                        ].join(' · '),
                        style: TextStyle(color: p.muted, fontSize: 13.5),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Pull to refresh on the calendar: fetches subscribed calendars again. A failure shows as the banner above the
/// calendar (see [FeedSync.problem]); a calendar that never loaded still gets a short message.
Future<void> _refreshFeeds(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  final problem = await FeedSync.instance.syncAll(context.db);
  if (problem != null && FeedSync.instance.problem.value == null) {
    messenger.showOnly(SnackBar(persist: false, content: Text(problem)));
  }
}

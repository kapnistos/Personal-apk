import 'package:drift/drift.dart' show Value, Variable;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../shell/shell.dart' show aboveBar;

import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/kept_files.dart';
import '../../core/db/database.dart';
import '../../core/drafts.dart';
import '../../core/format.dart';
import '../../core/live_column.dart';
import '../../core/motion.dart';
import '../../core/press.dart';
import '../../core/reminders.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import '../calendar/calendar_model.dart';
import '../calendar/calendar_page.dart' show EventRow;
import '../calendar/event_editor.dart';
import '../calendar/feed_sync.dart';
import '../todo/todo_page.dart';
import '../research/research_page.dart';
import 'my_spaces.dart' show editSpace;
import 'pins.dart';
import 'space_model.dart';
import 'work_log.dart';

import 'package:hub/core/snack.dart';

/// Opens a space by its fixed id (seed-job, seed-lab, seed-uni) or by name.
class SpaceLauncher extends StatefulWidget {
  const SpaceLauncher({super.key, required this.gid, required this.fallbackName});
  final String gid;
  final String fallbackName;

  @override
  State<SpaceLauncher> createState() => _SpaceLauncherState();
}

class _SpaceLauncherState extends State<SpaceLauncher> {
  // Looked up once, so a rebuild (theme, text size) does not query again and flash the loading bar.
  late Future<Space?> _space = _find();

  Future<Space?> _find() async {
    final db = context.db;
    final gid = widget.gid, fallbackName = widget.fallbackName;

    final row = await db
        .customSelect('SELECT id FROM spaces WHERE gid = ?', variables: [Variable.withString(gid)])
        .getSingleOrNull();
    final spaces = await db.watchSpaces().first;
    final id = row?.read<int>('id');
    return spaces.where((s) => s.id == id).firstOrNull ?? spaces.where((s) => s.name == fallbackName).firstOrNull;
  }

  /// Job and University can be set up here at any time, also when they were not picked at the first start.
  bool get _ready => const {'seed-job', 'seed-uni'}.contains(widget.gid);

  Future<void> _setUp() async {
    await context.db.addReadySpaces(job: widget.gid == 'seed-job', university: widget.gid == 'seed-uni');
    if (!mounted) return;
    setState(() {
      _space = _find();
    });
  }

  @override
  Widget build(BuildContext context) {
    final fallbackName = widget.fallbackName;
    return FutureBuilder<Space?>(
      future: _space,
      builder: (context, snap) {
        // Keep a back button while the space loads, so the page is never a dead end.
        if (snap.connectionState != ConnectionState.done) return Scaffold(appBar: HubBar(title: Text(fallbackName)));
        final space = snap.data;
        if (space == null) {
          return Scaffold(
            appBar: HubBar(title: Text(fallbackName)),
            body: !_ready
                ? const EmptyState(
                    icon: Icons.folder_off_outlined,
                    title: 'Not found',
                    message: 'This space was removed',
                  )
                : EmptyState(
                    icon: widget.gid == 'seed-job' ? Icons.work_outline_rounded : Icons.school_outlined,
                    title: '$fallbackName is not set up',
                    message: widget.gid == 'seed-job'
                        ? 'A place for your shifts, hours and days off.'
                        : 'A place for your lectures, exams and study tasks.',
                    action: FilledButton(onPressed: _setUp, child: Text('Set up $fallbackName')),
                  ),
          );
        }
        return SpacePage(spaceId: space.id);
      },
    );
  }
}

class SpacePage extends StatelessWidget {
  const SpacePage({super.key, required this.spaceId, this.showItemId});
  final int spaceId;

  /// A saved item to scroll to and mark, as Search does when you tap one.
  final int? showItemId;

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    return WatchBuilder<List<Space>>(
      watch: db.watchSpaces,
      builder: (context, snap) {
        final space = (snap.data ?? const <Space>[]).where((s) => s.id == spaceId).firstOrNull;
        if (space == null) return Scaffold(appBar: HubBar()); // Deleted elsewhere: still a way back.
        final color = Color(space.color);
        final words = SpaceWords.of(space.icon);
        return Scaffold(
          appBar: HubBar(
            title: Row(
              children: [
                Icon(spaceIcon(space.icon), color: color),
                const SizedBox(width: 10),
                Flexible(child: Text(space.name, overflow: TextOverflow.ellipsis)),
              ],
            ),
            actions: [_menu(context, space)],
          ),
          floatingActionButton: aboveBar(
            FloatingActionButton(
              tooltip: 'Add',
              backgroundColor: color,
              foregroundColor: textOn(color),
              onPressed: () => _addMenu(context, space, words),
              child: const Icon(Icons.add_rounded),
            ),
          ),
          body: RefreshIndicator(
            onRefresh: () => _refresh(context, space),
            child: ListView(
              primary: true,
              physics: const AlwaysScrollableScrollPhysics(),
              // Saved sits last; built ahead of time so it can be scrolled to.
              scrollCacheExtent: showItemId == null ? null : const ScrollCacheExtent.pixels(100000),
              // Room for the floating button (56 + its 16 margin) and the gesture bar, so the last rows, such
              // as the Worked / Off / Holiday / Sick counts, can scroll clear of it.
              padding: EdgeInsets.fromLTRB(16, 8, 16, 120 + MediaQuery.paddingOf(context).bottom),
              children: [
                // The work log is what a job page is mostly for, so it comes first there.
                if (space.icon == 'work') ...[
                  ContentWidth(child: WorkLogCard(color: color)),
                  const SizedBox(height: 12),
                ],
                if (space.icon == 'science') ...[
                  ContentWidth(
                    child: Card(
                      child: Press(
                        child: ListTile(
                          leading: Icon(Icons.biotech_rounded, color: color),
                          title: const Text('Research', style: TextStyle(fontFamily: display, fontSize: 17)),
                          subtitle: const Text('Plan, testing plan, results, annealing, papers, notes, next steps'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () =>
                              Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ResearchPage())),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                ContentWidth(
                  child: _UpcomingDates(space: space, title: words.dates),
                ),
                const SizedBox(height: 12),
                ContentWidth(
                  child: _Meetings(space: space, title: words.meetings),
                ),
                const SizedBox(height: 12),
                ContentWidth(
                  child: _Plan(space: space, words: words),
                ),
                const SizedBox(height: 12),
                ContentWidth(
                  child: _Saved(space: space, showItemId: showItemId),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Pull to refresh: a space whose calendar is a subscribed feed (a timetable link, say) fetches it again.
  /// Everything else here is on the phone and already up to date.
  static Future<void> _refresh(BuildContext context, Space space) async {
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    final cal = (await db.watchCalendars().first).where((c) => c.id == space.calendarId).firstOrNull;
    if (cal?.icsUrl == null) return;
    try {
      await FeedSync.instance.sync(db, cal!);
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('$e')));
    }
  }

  static Widget _menu(BuildContext context, Space space) => PopupMenuButton<VoidCallback>(
    tooltip: 'More',
    icon: const Icon(Icons.more_horiz_rounded),
    onSelected: (go) => go(),
    itemBuilder: (_) {
      final settings = context.settingsOnce, id = 'space:${space.id}';
      final pinned = pinnedSpaces(settings).contains(id);
      return [
        for (final (icon, text, go) in [
          (
            pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
            pinned ? 'Unpin' : 'Pin to the top',
            () => togglePin(settings, id),
          ),
          (Icons.edit_rounded, 'Edit this space', () => editSpace(context, space: space)),
        ])
          PopupMenuItem<VoidCallback>(
            value: go,
            child: Row(
              children: [
                Icon(icon, size: 20),
                const SizedBox(width: 12),
                Flexible(child: Text(text)),
              ],
            ),
          ),
      ];
    },
  );

  static void _addMenu(BuildContext context, Space space, SpaceWords words) {
    showSheet(
      context: context,
      showDragHandle: true,
      // Six rows with large text are taller than a sheet on a small phone, so they scroll.
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Press(
                child: ListTile(
                  leading: const Icon(Icons.flag_outlined),
                  title: Text('Add to ${words.dates.toLowerCase()}'),
                  subtitle: const Text('Exam, deadline, holiday: a whole-day date with a reminder'),
                  onTap: () {
                    Navigator.pop(sheet);
                    addImportantDate(context, space);
                  },
                ),
              ),
              Press(
                child: ListTile(
                  leading: const Icon(Icons.groups_outlined),
                  title: Text('Add to ${words.meetings.toLowerCase()}'),
                  subtitle: const Text('A meeting, lecture or shift with a time'),
                  onTap: () {
                    Navigator.pop(sheet);
                    addMeeting(context, space);
                  },
                ),
              ),
              Press(
                child: ListTile(
                  leading: const Icon(Icons.check_circle_outline_rounded),
                  title: Text('Add to ${words.plan.toLowerCase()}'),
                  onTap: () {
                    Navigator.pop(sheet);
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => TodoPage(spaceId: space.id)));
                  },
                ),
              ),
              Press(
                child: ListTile(
                  leading: const Icon(Icons.notes_rounded),
                  title: const Text('Save a note'),
                  onTap: () {
                    Navigator.pop(sheet);
                    editSpaceItem(context, space, kind: 'note');
                  },
                ),
              ),
              Press(
                child: ListTile(
                  leading: const Icon(Icons.link_rounded),
                  title: const Text('Save a link'),
                  onTap: () {
                    Navigator.pop(sheet);
                    editSpaceItem(context, space, kind: 'link');
                  },
                ),
              ),
              Press(
                child: ListTile(
                  leading: const Icon(Icons.attach_file_rounded),
                  title: const Text('Save a file'),
                  onTap: () {
                    Navigator.pop(sheet);
                    pickSpaceFile(context, space);
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

void addImportantDate(BuildContext context, Space space) {
  final today = dateOnly(DateTime.now());
  openEventEditor(context, start: addDays(today, 1), calendarId: space.calendarId, allDay: true, remindMinutes: 900);
}

void addMeeting(BuildContext context, Space space) {
  final now = DateTime.now();
  final start = DateTime(now.year, now.month, now.day, now.hour + 1);
  openEventEditor(context, start: start, calendarId: space.calendarId);
}

/// Shared look for a section with a title, an add button and rows.
class _Block extends StatelessWidget {
  const _Block({required this.title, required this.children, this.onAdd, this.empty, this.action});
  final String title;
  final List<Widget> children;
  final VoidCallback? onAdd;
  final String? empty;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return GroupSection(
      title: title,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?action,
          if (onAdd != null)
            IconButton(
              tooltip: 'Add',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.add_rounded, size: 20),
              onPressed: onAdd,
            ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (children.isEmpty && empty != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
                child: Text(empty!, style: TextStyle(color: p.muted)),
              ),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _UpcomingDates extends StatelessWidget {
  const _UpcomingDates({required this.space, required this.title});
  final Space space;
  final String title;

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final p = Palette.of(context);
    final today = dateOnly(DateTime.now());
    final to = addDays(today, 366);
    return WatchBuilder<List<Calendar>>(
      watch: db.watchCalendars,
      builder: (context, cSnap) {
        final cals = {for (final c in cSnap.data ?? const <Calendar>[]) c.id: c};
        return WatchBuilder<List<Event>>(
          watch: () => db.watchEventsBetween(today, to),
          args: (today, to),
          builder: (context, snap) {
            final occ = expand(
              (snap.data ?? const []).where((e) => e.calendarId == space.calendarId).toList(),
              cals,
              today,
              to,
            ).where((o) => o.allDay).take(8).toList();
            return _Block(
              title: title,
              onAdd: () => addImportantDate(context, space),
              empty: 'Nothing coming up. Add exams, deadlines or holidays here and get reminded the day before.',
              children: [
                for (final o in occ)
                  Press(
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                      onTap: () => showEventDetails(context, o),
                      leading: _Countdown(days: daysBetween(today, o.start), color: Color(space.color)),
                      title: Text(o.event.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(
                        [
                          DateFormat('EEE d MMM').format(o.start),
                          if (o.event.location.isNotEmpty) o.event.location,
                        ].join(' · '),
                        style: TextStyle(color: p.muted),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

class _Countdown extends StatelessWidget {
  const _Countdown({required this.days, required this.color});
  final int days;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final urgent = days <= 7;
    return Container(
      // One fixed size with or without the "days" line, so the badges line up; large text shrinks to fit.
      width: 52,
      height: 52,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(color: urgent ? color : p.raised, shape: BoxShape.circle),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              // Something that began earlier and still goes on.
              days < 0 ? 'Now' : (days == 0 ? 'Today' : '$days'),
              style: TextStyle(
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
                fontSize: days <= 0 ? 13 : 17,
                color: urgent ? textOn(color) : p.ink,
              ),
            ),
            if (days > 0)
              Text(
                days == 1 ? 'day' : 'days',
                style: TextStyle(fontSize: 11.5, color: urgent ? textOn(color) : p.muted),
              ),
          ],
        ),
      ),
    );
  }
}

class _Meetings extends StatefulWidget {
  const _Meetings({required this.space, required this.title});
  final Space space;
  final String title;

  @override
  State<_Meetings> createState() => _MeetingsState();
}

class _MeetingsState extends State<_Meetings> {
  bool _all = false;

  Space get space => widget.space;
  String get title => widget.title;

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final p = Palette.of(context);
    final now = DateTime.now();
    final today = dateOnly(now);
    final to = addDays(today, 14);
    return WatchBuilder<List<Calendar>>(
      watch: db.watchCalendars,
      builder: (context, cSnap) {
        final cals = {for (final c in cSnap.data ?? const <Calendar>[]) c.id: c};
        return WatchBuilder<List<Event>>(
          watch: () => db.watchEventsBetween(today, to),
          args: (today, to),
          builder: (context, snap) {
            final occ = expand(
              (snap.data ?? const []).where((e) => e.calendarId == space.calendarId).toList(),
              cals,
              today,
              to,
            ).where((o) => !o.allDay && o.end.isAfter(now)).toList();
            const limit = 5;
            final byDay = <DateTime, List<Occurrence>>{};
            for (final o in _all ? occ : occ.take(limit)) {
              (byDay[dateOnly(o.start)] ??= []).add(o);
            }
            final hours = occ.fold<double>(0, (a, o) => a + o.end.difference(o.start).inMinutes / 60);
            return _Block(
              title: '$title · next 2 weeks',
              onAdd: () => addMeeting(context, space),
              empty: 'No meetings planned. They show up here and in your Calendar.',
              children: [
                for (final MapEntry(key: d, value: list) in byDay.entries) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                    child: Text(
                      friendlyDay(d),
                      style: TextStyle(color: p.muted, fontWeight: FontWeight.w600),
                    ),
                  ),
                  for (final o in list)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: EventRow(o: o),
                    ),
                ],
                if (occ.length > limit)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => setState(() => _all = !_all),
                      child: Text(_all ? 'Show less' : 'Show all ${occ.length}'),
                    ),
                  ),
                if (occ.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                    child: Text(
                      '${occ.length} ${occ.length == 1 ? 'session' : 'sessions'}, '
                      '${hours.toStringAsFixed(hours == hours.roundToDouble() ? 0 : 1)} hours in total',
                      style: TextStyle(color: p.muted, fontSize: 13.5),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

class _Plan extends StatefulWidget {
  const _Plan({required this.space, required this.words});
  final Space space;
  final SpaceWords words;

  @override
  State<_Plan> createState() => _PlanState();
}

class _PlanState extends State<_Plan> {
  final _add = TextEditingController();

  @override
  void dispose() {
    _add.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final text = _add.text.trim();
    if (text.isEmpty) return;
    final q = parseQuickTask(text);
    // Emptied first: a second tap on the arrow would add it twice, and the next task may already be typed when this
    // one is stored.
    _add.clear();
    await context.db.addTodo(
      q.title,
      due: q.due,
      remindAt: q.remindAt,
      repeat: q.repeat,
      important: q.important,
      spaceId: widget.space.id,
    );
    if (q.remindAt != null) await Reminders.instance.ensurePermission();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final color = Color(widget.space.color);
    return WatchBuilder<List<Todo>>(
      watch: () => context.db.watchSpaceTodos(widget.space.id),
      args: widget.space.id,
      builder: (context, snap) {
        final all = snap.data ?? const <Todo>[];
        final open = all.where((t) => !t.done).toList();
        final done = all.length - open.length;
        return _Block(
          title: widget.words.plan,
          action: all.isEmpty
              ? null
              : TextButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute(builder: (_) => TodoPage(spaceId: widget.space.id))),
                  child: const Text('All'),
                ),
          children: [
            if (all.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: all.isEmpty ? 0 : done / all.length,
                          minHeight: 6,
                          color: color,
                          backgroundColor: p.raised,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text('$done of ${all.length} done', style: TextStyle(color: p.muted, fontSize: 13.5)),
                  ],
                ),
              ),
            LiveColumn(
              key: ValueKey(snap.hasData),
              children: [for (final t in open.take(8)) TodoTile(key: ValueKey(t.id), todo: t, dense: true)],
            ),
            if (open.length > 8)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text('${open.length - 8} more', style: TextStyle(color: p.muted)),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
              child: TextField(
                controller: _add,
                textCapitalization: TextCapitalization.sentences,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  hintText: widget.words.planHint,
                  prefixIcon: const Icon(Icons.add_rounded),
                  suffixIcon: IconButton(
                    tooltip: 'Add',
                    onPressed: _submit,
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Saved extends StatefulWidget {
  const _Saved({required this.space, this.showItemId});
  final Space space;
  final int? showItemId;

  @override
  State<_Saved> createState() => _SavedState();
}

class _SavedState extends State<_Saved> {
  final _shown = GlobalKey();
  bool _scrolled = false;

  /// A space can hold hundreds of links and files. The first ones are shown, and past [_few] there is a search field.
  static const _few = 8, _first = 25;
  final _find = TextEditingController();
  bool _all = false;

  @override
  void dispose() {
    _find.dispose();
    super.dispose();
  }

  /// Every word has to be somewhere in the item, in any order.
  static bool _matches(SpaceItem i, List<String> words) {
    final text = '${i.title}\n${i.body}\n${i.kind == 'link' ? i.url : ''}'.toLowerCase();
    return words.every(text.contains);
  }

  Space get space => widget.space;

  /// Brings the item Search opened into view, once, after the list has laid it out.
  void _scrollToShown() {
    if (_scrolled) return;
    _scrolled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _shown.currentContext;
      if (c != null && c.mounted) {
        Scrollable.ensureVisible(c, alignment: 0.3, duration: Motion.move, curve: Motion.out);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final db = context.db;
    return WatchBuilder<List<SpaceItem>>(
      watch: () => db.watchSpaceItems(space.id),
      args: space.id,
      builder: (context, snap) {
        final items = snap.data ?? const <SpaceItem>[];
        final target = items.indexWhere((i) => i.id == widget.showItemId);
        if (target >= 0) _scrollToShown();
        final words = [
          if (items.length > _few)
            for (final w in _find.text.toLowerCase().split(RegExp(r'\s+')))
              if (w.isNotEmpty) w,
        ];
        final found = words.isEmpty
            ? items
            : [
                for (final i in items)
                  if (_matches(i, words)) i,
              ];
        // The item Search opened is always among the ones shown.
        final shown = _all || (words.isEmpty && target >= _first) ? found : found.take(_first).toList();
        return _Block(
          title: 'Saved',
          onAdd: () => SpacePage._addMenu(context, space, SpaceWords.of(space.icon)),
          empty: 'Keep important notes, links (course pages, portals, papers) and files here.',
          children: [
            if (items.length > _few)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: TextField(
                  controller: _find,
                  onChanged: (_) => setState(() {}),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Find in ${items.length} saved',
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _find.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () => setState(_find.clear),
                          ),
                  ),
                ),
              ),
            if (items.isNotEmpty && found.isEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text('Nothing saved here matches.', style: TextStyle(color: p.muted)),
              ),
            if (items.isNotEmpty)
              LiveColumn(
                children: [
                  for (final i in shown)
                    Dismissible(
                      key: ValueKey(i.id),
                      direction: DismissDirection.endToStart,
                      background: Container(
                        alignment: Alignment.centerRight,
                        padding: const EdgeInsets.only(right: 20),
                        color: p.danger,
                        child: Icon(Icons.delete_outline_rounded, color: textOn(p.danger)),
                      ),
                      onDismissed: (_) {
                        db.deleteSpaceItem(i.id);
                        showUndo(context, 'Removed', () => db.restoreSpaceItem(i));
                      },
                      child: Press(
                        child: ListTile(
                          key: i.id == widget.showItemId ? _shown : null,
                          // The item Search opened stands out in the space's colour.
                          tileColor: i.id == widget.showItemId ? Color(space.color).withValues(alpha: 0.12) : null,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                          leading: Icon(switch (i.kind) {
                            'link' => Icons.link_rounded,
                            'file' => Icons.insert_drive_file_outlined,
                            _ => Icons.notes_rounded,
                          }, color: Color(space.color)),
                          title: Text(
                            i.title.isEmpty ? (i.kind == 'link' ? i.url : 'Note') : i.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            i.kind == 'note'
                                ? i.body.replaceAll('\n', ' ')
                                : (i.kind == 'link' ? Uri.tryParse(i.url)?.host ?? i.url : i.url),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: p.muted),
                          ),
                          trailing: IconButton(
                            tooltip: i.pinned ? 'Unpin' : 'Pin',
                            icon: Icon(
                              i.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                              size: 18,
                              color: i.pinned ? Color(space.color) : p.muted,
                            ),
                            onPressed: () => db.saveSpaceItem(i.toCompanion(false).copyWith(pinned: Value(!i.pinned))),
                          ),
                          onTap: () => _open(context, i),
                          onLongPress: () => editSpaceItem(context, space, item: i, kind: i.kind),
                        ),
                      ),
                    ),
                ],
              ),
            if (shown.length < found.length)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() => _all = true),
                  child: Text('Show all ${found.length}'),
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _open(BuildContext context, SpaceItem i) async {
    final messenger = ScaffoldMessenger.of(context);
    if (i.kind == 'note') {
      editSpaceItem(context, space, item: i, kind: 'note');
      return;
    }
    if (i.kind == 'file') {
      if (await KeptFiles.open(i.url)) return;
      final here = await KeptFiles.isHere(i.url);
      messenger.showOnly(
        SnackBar(
          persist: false,
          content: Text(here ? 'No app here can open this file.' : 'That file is not on this device.'),
        ),
      );
      return;
    }
    final uri = Uri.tryParse(i.url.contains('://') ? i.url : 'https://${i.url}');
    var opened = false;
    try {
      // Throws, rather than say no, for a link no app knows.
      opened = uri != null && await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!opened) {
      messenger.showOnly(const SnackBar(persist: false, content: Text('Could not open the link.')));
    }
  }
}

/// On a computer that syncs: whether a picked file also goes to the other devices. Null when closed.
Future<bool?> askKeepCopy(BuildContext context, String name) => showDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('Open it on your phone too?'),
    content: Text(
      'Ember can keep a copy of $name and sync it to your other devices. Later changes to your own file don\'t go into '
      'that copy.\n\nOr it only points to the file on this computer, and always opens the latest version here.',
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Only here')),
      FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Sync a copy')),
    ],
  ),
);

Future<void> pickSpaceFile(BuildContext context, Space space) async {
  final db = context.db;
  final syncs = context.settingsOnce.syncMode != 'off';
  final messenger = ScaffoldMessenger.maybeOf(context);
  final List<PlatformFile> res;
  try {
    res = await FilePicker.pickFiles();
  } catch (_) {
    messenger?.showOnly(const SnackBar(persist: false, content: Text('Could not open the file picker')));
    return;
  }
  final f = res.firstOrNull;
  if (f == null || f.path == null) return;
  final bool copy;
  if (KeptFiles.picksAreTemporary) {
    copy = true;
  } else if (syncs && context.mounted) {
    final answer = await askKeepCopy(context, f.name);
    if (answer == null) return;
    copy = answer;
  } else {
    copy = false;
  }
  final String path;
  try {
    path = copy ? await KeptFiles.keep(f.path!, f.name) : f.path!;
  } catch (_) {
    messenger?.showOnly(const SnackBar(persist: false, content: Text('Could not save that file')));
    return;
  }
  await db.saveSpaceItem(
    SpaceItemsCompanion.insert(spaceId: space.id, kind: 'file', title: Value(f.name), url: Value(path)),
  );
}

Future<void> editSpaceItem(BuildContext context, Space space, {SpaceItem? item, required String kind}) {
  final hub = Hub.of(context);
  return showSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => Hub(
      db: hub.db,
      settings: hub.settings,
      child: _SpaceItemSheet(space: space, item: item, kind: kind),
    ),
  );
}

/// A saved note or link. An existing one saves when the sheet is swiped away or the app goes to the
/// background; a new one is kept as a draft instead, and offered back the next time one is started.
class _SpaceItemSheet extends StatefulWidget {
  const _SpaceItemSheet({required this.space, required this.item, required this.kind});
  final Space space;
  final SpaceItem? item;
  final String kind;

  @override
  State<_SpaceItemSheet> createState() => _SpaceItemSheetState();
}

class _SpaceItemSheetState extends State<_SpaceItemSheet> with WidgetsBindingObserver {
  /// Holds one unsaved note and one unsaved link for every space, so starting one never throws another away.
  static const _draft = Draft('draft.spaceItem');
  String get _slot => '${widget.space.id}.$kind';

  Map<String, dynamic> _drafts() {
    final d = _draft.read(_settings) ?? {};
    // Before, there was room for one, with its space and kind inside it.
    return d['kind'] is String ? {'${d['space']}.${d['kind']}': d} : d;
  }

  void _setDraft(Map<String, dynamic>? value) {
    final all = _drafts()..remove(_slot);
    if (value != null) all[_slot] = value;
    all.isEmpty ? _draft.clear(_settings) : _draft.write(_settings, all);
  }

  /// Set while a draft written by this sheet is stored, so emptying the sheet again takes it away.
  bool _kept = false;

  late final _title = TextEditingController(text: widget.item?.title ?? '');
  late final _body = TextEditingController(text: widget.item?.body ?? '');
  late final _url = TextEditingController(text: widget.item?.url ?? '');
  late AppDatabase _db;
  late AppSettings _settings;

  /// Set once Save has dealt with the item, so closing the sheet does nothing more.
  bool _done = false;

  bool _closing = false;

  /// What an existing item holds in the database now: as opened, or as last kept when the app went away.
  late String _stored;

  String get kind => widget.kind;

  String _words() => [_title.text.trim(), _body.text.trim(), _url.text.trim()].join('|');

  bool get _hasText => _title.text.trim().isNotEmpty || _body.text.trim().isNotEmpty || _url.text.trim().isNotEmpty;

  /// A link needs its address and a note needs some words; anything less is not worth saving.
  bool get _valid => switch (kind) {
    'link' => _url.text.trim().isNotEmpty,
    'note' => _title.text.trim().isNotEmpty || _body.text.trim().isNotEmpty,
    _ => true,
  };

  @override
  void initState() {
    super.initState();
    _stored = _words();
    WidgetsBinding.instance.addObserver(this);
    if (widget.item == null) WidgetsBinding.instance.addPostFrameCallback((_) => _offerDraft());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _db = context.db;
    _settings = context.settings;
  }

  /// The phone may close the app while it is in the background, so what was typed is kept as it leaves.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) _keep();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Swiped down or tapped outside: keep what was typed rather than losing it.
    _keep();
    _title.dispose();
    _body.dispose();
    _url.dispose();
    super.dispose();
  }

  void _keep() {
    if (_done) return;
    if (widget.item != null) {
      if (!_valid || _words() == _stored) return;
      _stored = _words();
      _write();
    } else if (_hasText) {
      _kept = true;
      _setDraft({'title': _title.text, 'body': _body.text, 'url': _url.text});
    } else if (_kept) {
      _kept = false;
      _setDraft(null);
    }
  }

  /// Offers back a note or link started earlier in this space and never saved.
  Future<void> _offerDraft() async {
    final d = _drafts()[_slot];
    if (d is! Map || !mounted) return;
    final restore = await askRestoreDraft(context, kind == 'link' ? 'link' : 'note');
    if (restore == null) return;
    // Either way it is answered: a restored draft lives in the sheet now and is kept again if it is left.
    _setDraft(null);
    if (!restore || !mounted) return;
    _title.text = d['title'] as String? ?? '';
    _body.text = d['body'] as String? ?? '';
    _url.text = d['url'] as String? ?? '';
  }

  Future<int> _write() {
    final item = widget.item;
    return _db.saveSpaceItem(
      SpaceItemsCompanion(
        id: item == null ? const Value.absent() : Value(item.id),
        spaceId: Value(widget.space.id),
        kind: Value(kind),
        title: Value(_title.text.trim()),
        body: Value(_body.text.trim()),
        url: Value(kind == 'file' ? (item?.url ?? '') : _url.text.trim()),
        pinned: Value(item?.pinned ?? false),
        createdAt: item == null ? const Value.absent() : Value(item.createdAt),
      ),
    );
  }

  void _save() {
    // A second tap would close the page underneath as well.
    if (_closing) return;
    _closing = true;
    if (_valid) {
      _done = true;
      _write();
      if (widget.item == null) _setDraft(null);
    }
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            item == null ? (kind == 'link' ? 'Save a link' : 'Save a note') : 'Edit',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
          if (kind == 'link') ...[
            TextField(
              controller: _url,
              autofocus: item == null,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: 'Link', hintText: 'https://'),
            ),
            const SizedBox(height: 10),
          ],
          TextField(
            controller: _title,
            autofocus: item == null && kind != 'link',
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: kind == 'link' ? 'Name (optional)' : 'Title'),
          ),
          if (kind != 'link') ...[
            const SizedBox(height: 10),
            TextField(
              controller: _body,
              minLines: 4,
              maxLines: 12,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: kind == 'file' ? 'Note about this file' : 'Note'),
            ),
          ],
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(onPressed: _save, child: const Text('Save')),
          ),
        ],
      ),
    );
  }
}

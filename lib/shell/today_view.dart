import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../apps/calendar/calendar_model.dart';
import '../apps/ai/ai_chat_page.dart' show showQuickAdd;
import '../apps/calendar/event_editor.dart' show showEventDetails;
import '../apps/habits/habits_page.dart' show habitDueOn, habitIcons;
import '../apps/todo/todo_page.dart' show editTodo, moveTodoTo, toggleTodoDone;
import '../apps/wallet/pace.dart';
import '../apps/wallet/insights.dart' show spendTargetKey;
import '../core/db/database.dart';
import '../core/ember_mascot.dart';
import '../core/first_start.dart' show startedNew;
import '../core/format.dart';
import '../core/motion.dart';
import '../core/settings.dart';
import '../core/snack.dart';
import '../core/theme.dart';
import '../core/watch_builder.dart';
import '../core/widgets.dart';
import 'attention_dot.dart';
import 'ember_sheet.dart';
import 'today_model.dart';

/// The day on one line: what is over, where you are now, and what is still to come. Below it the tasks without a time
/// and what is safe to spend.
class TodayView extends StatefulWidget {
  const TodayView({
    super.key,
    required this.now,
    required this.name,
    this.greet = true,
    this.mascot = true,
    required this.onTasks,
    required this.onWallet,
  });

  final DateTime now;
  final String name;

  /// False when the greeting is switched off under Settings, Home.
  final bool greet;

  /// Whether Ember marks the present on the line. A plain dot does once a chat is open and Ember sits at the top.
  final bool mascot;
  final VoidCallback onTasks;
  final VoidCallback onWallet;

  @override
  State<TodayView> createState() => _TodayViewState();
}

class _TodayViewState extends State<TodayView> {
  bool _showPast = false;
  bool _showLate = false;

  /// Tasks without a time shown before the rest is left to Lists.
  static const _mostTasks = 3;

  @override
  void didUpdateWidget(TodayView old) {
    super.didUpdateWidget(old);
    // A new day starts folded.
    if (dateOnly(old.now) != dateOnly(widget.now)) _showPast = _showLate = false;
  }

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final today = dateOnly(widget.now), week = addDays(today, 8);
    return WatchBuilder<List<Calendar>>(
      watch: () => db.watchCalendars(),
      builder: (context, cals) => WatchBuilder<List<Event>>(
        watch: () => db.watchEventsBetween(today, week),
        args: today,
        builder: (context, events) => WatchBuilder<List<Todo>>(
          watch: () => watchOpenTodos(db),
          builder: (context, todos) {
            // Until everything is read the day is not called free.
            final ready = cals.hasData && events.hasData && todos.hasData;
            final plan = DayPlan.of(
              now: widget.now,
              occurrences: ready ? expand(events.data!, {for (final c in cals.data!) c.id: c}, today, week) : const [],
              todos: ready ? todos.data! : const [],
            );
            final empty = ready && todos.data!.isEmpty && events.data!.isEmpty;
            return _page(context, plan, ready, empty: empty);
          },
        ),
      ),
    );
  }

  Widget _page(BuildContext context, DayPlan plan, bool ready, {required bool empty}) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.greet)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    widget.name.isEmpty ? greeting(widget.now) : '${greeting(widget.now)}, ${widget.name}',
                    style: text.headlineLarge,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  ready ? plan.summary : '',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge?.copyWith(color: p.muted),
                ),
              ],
            ),
          ),
        _timeline(context, plan, ready),
        if (plan.ideas.isNotEmpty) _ideas(context, plan),
        const SizedBox(height: 12),
        _card(context, plan, invite: empty && startedNew(context.settingsOnce)),
        _HabitsStrip(today: dateOnly(widget.now)),
        const SizedBox(height: 16),
      ],
    );
  }

  Widget _timeline(BuildContext context, DayPlan plan, bool ready) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final muted = text.bodyMedium!.copyWith(color: p.muted);
    final foldPast = plan.past.length > 1;

    Widget item(DayItem i, {bool past = false}) => _ItemRow(item: i, past: past, now: widget.now);
    Widget soon(DayRow r) => r.item == null
        ? _LineRow(height: 46, child: Text(r.free!, style: muted.copyWith(fontSize: 14)))
        : item(r.item!);

    // The next thing gets a card of its own: what is on now, or else the first event to come.
    final rows = plan.soon;
    final next = plan.ongoing.firstOrNull ?? (rows.firstOrNull?.item?.event == null ? null : rows.first.item);

    final day = plan.nextDay;
    final lines = <Widget>[
      if (foldPast)
        _FoldRow(
          open: _showPast,
          label: _showPast ? 'Hide ${plan.past.length} done' : '${plan.past.length} done',
          onTap: () => setState(() => _showPast = !_showPast),
        ),
      MakeRoom(
        child: Column(
          children: [
            if (!foldPast || _showPast)
              for (final i in plan.past) item(i, past: true),
          ],
        ),
      ),
      _nowRow(context),
      for (final i in plan.ongoing) i == next ? _NextRow(item: i, now: widget.now) : item(i),
      for (final r in rows) r.item != null && r.item == next ? _NextRow(item: r.item!, now: widget.now) : soon(r),
      if (plan.foldedCount > 0) ...[
        _FoldRow(
          open: _showLate,
          label: _showLate ? 'Show less' : plan.foldedLabel,
          onTap: () => setState(() => _showLate = !_showLate),
        ),
        MakeRoom(
          child: Column(
            children: [
              if (_showLate)
                for (final r in plan.folded) soon(r),
            ],
          ),
        ),
      ],
      if (ready && plan.ongoing.isEmpty && plan.ahead.isEmpty)
        _LineRow(
          height: plan.nothingTimed && plan.allDay.isEmpty ? 84 : 60,
          child: Text(
            !plan.nothingTimed
                ? 'Free for the rest of the day'
                : plan.allDay.isEmpty && plan.anytime.isEmpty
                ? 'Free all day'
                : 'No set times today',
            style: text.headlineSmall,
          ),
        ),
      if (day != null)
        _LineRow(
          height: 50,
          time: DateFormat.E().format(day.start),
          mark: _Dot(color: day.color),
          onTap: () => showEventDetails(context, day),
          child: Text(
            '${day.event.title.trim().isEmpty ? 'Event' : day.event.title.trim()} at ${DateFormat.Hm().format(day.start)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.bodyLarge,
          ),
        ),
    ];
    return Stack(
      children: [
        Positioned(
          left: _LineRow.timeWidth(context) + _LineRow.markWidth / 2 - 1,
          top: 24,
          bottom: 25,
          width: 2,
          child: ColoredBox(color: p.line),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: lines),
      ],
    );
  }

  Widget _nowRow(BuildContext context) {
    final p = Palette.of(context);
    final style = Theme.of(context).textTheme.bodyMedium!
        .copyWith(color: _accentText(context), fontWeight: FontWeight.w600);
    return _LineRow(
      height: 54,
      time: DateFormat.Hm().format(widget.now),
      timeStyle: style,
      mark: !widget.mascot
          ? _Dot(color: p.accent)
          : Semantics(
              button: true,
              label: 'Settings',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => showEmberSheet(context),
                child: Pressable(
                  child: ColoredBox(
                    color: p.background,
                    child: const Stack(
                      clipBehavior: Clip.none,
                      children: [
                        CircleAvatar(radius: 22, backgroundColor: Colors.transparent, child: EmberMascot(size: 44)),
                        Positioned(right: -2, top: -2, child: AttentionDot()),
                      ],
                    ),
                  ),
                ),
              ),
            ),
      child: Text('Now', style: style),
    );
  }

  /// Two tasks a free day has room for.
  Widget _ideas(BuildContext context, DayPlan plan) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Could do today',
            style: text.labelMedium?.copyWith(color: p.muted, fontWeight: FontWeight.w600),
          ),
          for (final t in plan.ideas)
            Container(
              constraints: const BoxConstraints(minHeight: 64),
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: p.line)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => editTodo(context, t),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyLarge),
                          Text(
                            t.due == null ? 'No date' : 'Planned for ${friendlyDay(t.due!, now: widget.now)}',
                            style: text.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton(onPressed: () => _doToday(t), child: const Text('Do today')),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _doToday(Todo t) async {
    final db = context.db;
    final messenger = ScaffoldMessenger.maybeOf(context);
    HapticFeedback.selectionClick();
    await db.updateTodo(moveTodoTo(t, dateOnly(widget.now)));
    messenger?.showOnly(
      SnackBar(
        persist: false,
        content: Text('Today: ${t.title}'),
        action: SnackBarAction(label: 'Undo', onPressed: () => db.updateTodo(t)),
      ),
    );
  }

  /// All-day events, tasks without a time, and the money line. [invite] puts a way to begin on top, for someone new
  /// with nothing in their week.
  Widget _card(BuildContext context, DayPlan plan, {bool invite = false}) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final today = dateOnly(widget.now);
    final shown = plan.anytime.length <= _mostTasks + 1 ? plan.anytime : plan.anytime.take(_mostTasks).toList();
    String when(Todo t) {
      final due = t.due;
      if (due != null && due.isBefore(today)) return friendlyDay(due, now: widget.now);
      final r = t.remindAt;
      return r != null && !r.isBefore(today) && r.isBefore(widget.now)
          ? 'Since ${DateFormat.Hm().format(r)}'
          : 'Any time';
    }

    final rows = <Widget>[
      if (invite)
        _CardRow(
          leading: Icon(Icons.add_rounded, size: 24, color: p.ink),
          title: 'Add your first event or task',
          trailing: _chevron(p),
          onTap: () => showQuickAdd(context),
        ),
      for (final o in plan.allDay)
        _CardRow(
          leading: _Dot(color: o.color),
          title: o.event.title.trim().isEmpty ? 'Event' : o.event.title.trim(),
          trailing: Text('All day', style: text.bodySmall),
          onTap: () => showEventDetails(context, o),
        ),
      for (final t in shown)
        _CardRow(
          leading: _Tick(todo: t),
          title: t.title,
          trailing: Text(when(t), style: text.bodySmall),
          onTap: () => editTodo(context, t),
        ),
      if (plan.anytime.length > shown.length)
        _CardRow(
          leading: Icon(Icons.more_horiz_rounded, size: 24, color: p.muted),
          title: '${plan.anytime.length - shown.length} more tasks',
          trailing: _chevron(p),
          onTap: widget.onTasks,
        ),
      _money(context),
    ];
    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: p.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (final (i, r) in rows.indexed) ...[if (i > 0) Divider(height: 1, color: p.line), r],
        ],
      ),
    );
  }

  /// What can still go today, worked out as Wallet does. Without a budget, what went out this month.
  Widget _money(BuildContext context) {
    final db = context.db;
    final month = DateTime(widget.now.year, widget.now.month);
    final end = DateTime(widget.now.year, widget.now.month + 1);
    return SettingSelector<(String, String?, bool)>(
      select: (s) => (s.currency, s.raw(spendTargetKey), s.hideAmounts),
      builder: (context, v) => WatchBuilder<List<Entry>>(
        watch: () => db.watchEntries(month, end),
        args: month,
        builder: (context, entries) => WatchBuilder<List<Subscription>>(
          watch: () => db.watchSubscriptions(),
          builder: (context, subs) => _CardRow(
            leading: Icon(Icons.account_balance_wallet_outlined, size: 24, color: Palette.of(context).ink),
            title: !entries.hasData || !subs.hasData
                ? 'Wallet'
                : moneyLine(entries.data!, subs.data!, int.tryParse(v.$2 ?? ''), v.$1, widget.now),
            trailing: _chevron(Palette.of(context)),
            onTap: widget.onWallet,
          ),
        ),
      ),
    );
  }
}

/// "€20.66 safe to spend today", or what there is to say without a budget or past it.
String moneyLine(List<Entry> entries, List<Subscription> subs, int? target, String currency, DateTime now) {
  if (target == null || target <= 0) return '${money(spentSoFar(entries, now), currency)} spent this month';
  final plan = monthSpendPlan(target: target, monthEntries: entries, subs: subs, now: now);
  if (plan.over) return '${money(plan.left.abs(), currency)} over this month’s budget';
  final days = MonthDays.of(entries, now, now);
  final safe = safeToSpend(plan, days.everyday[now.day - 1]).today;
  return safe > 0 ? '${money(safe, currency)} safe to spend today' : 'Today’s share is spent';
}

Icon _chevron(Palette p) => Icon(Icons.chevron_right_rounded, size: 20, color: p.muted);

/// The accent as text: on a dark page it is lightened until it reads well.
Color _accentText(BuildContext context) {
  final p = Palette.of(context);
  return Theme.of(context).brightness == Brightness.dark ? Color.lerp(p.accent, p.ink, 0.45)! : p.accent;
}

/// One row of the day: the time, its mark on the line, and what it is.
class _LineRow extends StatelessWidget {
  const _LineRow({required this.height, this.time, this.timeStyle, this.mark, this.onTap, required this.child});
  final double height;
  final String? time;
  final TextStyle? timeStyle;
  final Widget? mark;
  final VoidCallback? onTap;
  final Widget child;

  static const markWidth = 44.0;

  /// Room for "20:00" at the owner's text size.
  static double timeWidth(BuildContext context) => 4 + MediaQuery.textScalerOf(context).scale(46).clamp(46, 84);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final row = ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: Row(
        children: [
          SizedBox(
            width: timeWidth(context),
            child: Padding(
              padding: const EdgeInsets.only(left: 4),
              child: time == null
                  ? null
                  : Text(
                      time!,
                      maxLines: 1,
                      softWrap: false,
                      style:
                          timeStyle ?? Theme.of(context).textTheme.bodyMedium!.copyWith(fontSize: 14, color: p.muted),
                    ),
            ),
          ),
          SizedBox(
            width: markWidth,
            child: mark == null ? null : Center(child: mark),
          ),
          const SizedBox(width: 8),
          Expanded(child: child),
        ],
      ),
    );
    if (onTap == null) return row;
    return InkWell(onTap: onTap, borderRadius: BorderRadius.circular(14), child: row);
  }
}

class _ItemRow extends StatelessWidget {
  const _ItemRow({required this.item, required this.past, required this.now});
  final DayItem item;
  final bool past;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final o = item.event, t = item.task;
    return _LineRow(
      height: past ? 44 : 50,
      time: DateFormat.Hm().format(item.at),
      mark: o == null ? _Tick(todo: t!) : _Dot(color: past ? Color.lerp(p.line, p.muted, 0.35)! : o.color),
      onTap: () => o == null ? editTodo(context, t!) : showEventDetails(context, o),
      child: Text(
        item.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: past
            ? Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.muted)
            : Theme.of(context).textTheme.bodyLarge,
      ),
    );
  }
}

/// The event that is on, or the next one, on a card of its own.
class _NextRow extends StatelessWidget {
  const _NextRow({required this.item, required this.now});
  final DayItem item;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final o = item.event!;
    final sub = [
      if (o.end.isAfter(o.start))
        timeOnDay(o, now).startsWith('From') ? 'Past midnight' : 'Until ${DateFormat.Hm().format(o.end)}',
      if (o.event.location.trim().isNotEmpty) o.event.location.trim(),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: _LineRow(
        height: 60,
        time: DateFormat.Hm().format(item.at),
        timeStyle: text.bodyMedium!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
        mark: _Dot(color: o.color),
        child: Material(
          color: p.raised,
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => showEventDetails(context, o),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 60),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 9, 12, 9),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.titleMedium),
                          if (sub.isNotEmpty)
                            Text(
                              sub,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodySmall?.copyWith(fontSize: 14),
                            ),
                        ],
                      ),
                    ),
                    _chevron(p),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// "3 done" or "2 more tonight": opens and closes what it stands for.
class _FoldRow extends StatelessWidget {
  const _FoldRow({required this.open, required this.label, required this.onTap});
  final bool open;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      button: true,
      expanded: open,
      child: _LineRow(
        height: 48,
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        mark: Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: Theme.of(context).navigationBarTheme.indicatorColor ?? p.raised,
            shape: BoxShape.circle,
          ),
          child: AnimatedRotation(
            turns: open ? 0.5 : 0,
            duration: Motion.reduced(context) ? Duration.zero : Motion.move,
            curve: Motion.out,
            child: Icon(Icons.expand_more_rounded, size: 18, color: p.ink),
          ),
        ),
        child: Text(label, style: Theme.of(context).textTheme.bodyMedium!.copyWith(fontWeight: FontWeight.w500)),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 24,
    child: Center(
      child: Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
    ),
  );
}

/// The round box that ticks a task off, 44 wide to the finger.
class _Tick extends StatelessWidget {
  const _Tick({required this.todo});
  final Todo todo;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      checked: todo.done,
      label: 'Mark ${todo.title} done',
      child: InkResponse(
        radius: 22,
        onTap: () => toggleTodoDone(context, todo),
        child: SizedBox.square(
          dimension: 44,
          child: Center(
            child: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: p.background,
                shape: BoxShape.circle,
                border: Border.all(color: p.muted, width: 2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CardRow extends StatelessWidget {
  const _CardRow({required this.leading, required this.title, required this.trailing, required this.onTap});
  final Widget leading;
  final String title;
  final Widget trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 58),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 16, 6),
        child: Row(
          children: [
            SizedBox(width: 44, child: Center(child: leading)),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ),
            const SizedBox(width: 10),
            trailing,
          ],
        ),
      ),
    ),
  );
}

/// One-tap strip of today's active habits. Hidden when there are none so empty days stay uncluttered.
class _HabitsStrip extends StatelessWidget {
  const _HabitsStrip({required this.today});
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final dayKey = AppDatabase.dayKey(today);
    return WatchBuilder<List<Habit>>(
      watch: db.watchHabits,
      builder: (context, hSnap) {
        final due = [
          for (final h in hSnap.data ?? const <Habit>[])
            if (habitDueOn(h, today)) h,
        ];
        if (due.isEmpty) return const SizedBox.shrink();
        return WatchBuilder<List<HabitCheck>>(
          watch: () => db.watchHabitChecks(today),
          args: today,
          builder: (context, cSnap) {
            final doneIds = {
              for (final c in cSnap.data ?? const <HabitCheck>[])
                if (c.day == dayKey) c.habitId,
            };
            final doneCount = due.where((h) => doneIds.contains(h.id)).length;
            final p = Palette.of(context);
            final text = Theme.of(context).textTheme;
            return Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Material(
                color: p.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(22),
                  side: BorderSide(color: p.line),
                ),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Habits · $doneCount of ${due.length}',
                        style: text.labelMedium?.copyWith(color: p.muted, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final h in due)
                            _HabitChip(
                              habit: h,
                              done: doneIds.contains(h.id),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                db.setHabitDone(h.id, today, !doneIds.contains(h.id));
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _HabitChip extends StatelessWidget {
  const _HabitChip({required this.habit, required this.done, required this.onTap});
  final Habit habit;
  final bool done;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final accent = _accentText(context);
    final bg = done ? Color.lerp(p.surface, p.accent, 0.12)! : p.surface;
    final border = done ? Color.lerp(p.line, p.accent, 0.55)! : p.line;
    final textStyle = Theme.of(context).textTheme.bodyMedium
        ?.copyWith(color: done ? accent : p.ink, fontWeight: done ? FontWeight.w600 : FontWeight.w500);
    return Semantics(
      button: true,
      checked: done,
      label: done ? '${habit.name}: done today' : 'Mark ${habit.name} done today',
      child: Material(
        color: bg,
        shape: StadiumBorder(side: BorderSide(color: border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 38),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    done ? Icons.check_rounded : (habitIcons[habit.icon] ?? Icons.check_rounded),
                    size: 16,
                    color: done ? accent : p.muted,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(habit.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: textStyle),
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

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/motion.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'calendar_model.dart';
import 'calendar_sheets.dart';
import '../todo/plan_task.dart';
import '../todo/todo_page.dart' show editTodo, showTodoActions;
import 'event_editor.dart';

const _gutter = 52.0;
const hourHeightKey = 'calendar.hourHeight';
const minHourHeight = 36.0, maxHourHeight = 140.0;

/// Where an event sits on [day], as wall-clock minutes from midnight. Uses the
/// clock time rather than elapsed time so blocks line up with the hour labels on
/// the days summer time starts or ends.
(int, int) minutesOnDay(DateTime start, DateTime end, DateTime day) {
  final from = start.isBefore(day) ? 0 : start.hour * 60 + start.minute;
  final to = !end.isBefore(addDays(day, 1)) ? 24 * 60 : end.hour * 60 + end.minute;
  return (from, to < from ? from : to);
}

/// How far the hours are scrolled and how tall they are. The days next to each other share it, so a swipe to the next day
/// stays at the same time.
class GridPlace extends ChangeNotifier {
  GridPlace(this.hour);
  double hour;
  double? offset;

  void set({double? hour, double? offset}) {
    if (hour != null) this.hour = hour;
    if (offset != null) this.offset = offset;
    notifyListeners();
  }
}

/// A task with a time, as it stands between the events: half an hour, though it has no length of its own.
class TaskOccurrence extends Occurrence {
  TaskOccurrence(this.task, DateTime at, Color color)
    : super(
        Event(
          id: -task.id,
          calendarId: 0,
          title: task.title,
          location: '',
          notes: '',
          start: at,
          end: at.add(const Duration(minutes: 30)),
          allDay: false,
          repeat: 'none',
        ),
        at,
        at.add(const Duration(minutes: 30)),
        color,
      );
  final Todo task;
}

enum _Grab { move, stretch, draw }

/// What is under the finger: an event being moved or made longer, or a new one being drawn.
class _Held {
  _Held(this.grab, this.o, this.start, this.end, this.offset, this.day);
  final _Grab grab;
  final Occurrence? o;
  DateTime start;
  DateTime end;

  /// For a move: how far below the event's start it was picked up, in minutes. For a new one: where it began.
  final int offset;

  /// A task that is over the strip of all-day things, where it has no time. One picked up there starts so.
  bool out = false;

  /// Whether it has been well inside the hours. Before that the upper edge does not scroll.
  bool entered = true;

  /// The day it was picked up on: for an event that goes on past midnight that can be the one after it starts.
  final DateTime day;
}

/// The hours of one or more days. Hold an event to move it, its lower edge to make it longer, or an empty place to draw
/// a new one; a mouse does the same without holding. Two fingers make the hours taller.
class TimeGrid extends StatefulWidget {
  const TimeGrid({super.key, required this.days, required this.occ, this.tasks = const [], required this.place});
  final GridPlace place;
  final List<DateTime> days;
  final List<Occurrence> occ;

  /// Open tasks due on these days.
  final List<Todo> tasks;

  @override
  State<TimeGrid> createState() => _TimeGridState();
}

class _TimeGridState extends State<TimeGrid> {
  late double _hour = widget.place.hour;
  late final _scroll = ScrollController(
    initialScrollOffset: widget.place.offset ??= (DateTime.now().hour - 1.5).clamp(0, 16) * _hour,
  );

  final _area = GlobalKey();
  final _hours = GlobalKey();
  _Held? _held;

  /// The finger, for scrolling on while it waits at an edge.
  Offset _finger = Offset.zero;
  Timer? _edge;

  /// Kept in place after the finger lets go until the calendar shows the change itself.
  Timer? _settle;

  @override
  void initState() {
    super.initState();
    widget.place.addListener(_join);
  }

  /// Another day was scrolled or zoomed while this one waits next to it.
  void _join() {
    final p = widget.place;
    if (p.hour != _hour) setState(() => _hour = p.hour);
    if (_scroll.hasClients && _scroll.offset != p.offset) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(p.offset!.clamp(0.0, _scroll.position.maxScrollExtent));
      });
    }
  }

  @override
  void didUpdateWidget(TimeGrid old) {
    super.didUpdateWidget(old);
    if (_settle != null) {
      _settle!.cancel();
      _settle = null;
      _held = null;
    }
  }

  @override
  void dispose() {
    widget.place.removeListener(_join);
    _edge?.cancel();
    _settle?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  // Dragging

  /// The day and the minute of that day under [global].
  (int, double) _at(Offset global) {
    final box = _area.currentContext!.findRenderObject()! as RenderBox;
    final p = box.globalToLocal(global);
    final w = box.size.width / widget.days.length;
    return ((p.dx / w).floor().clamp(0, widget.days.length - 1), p.dy / _hour * 60);
  }

  static int _snap(double minutes) => (minutes / 15).round() * 15;

  DateTime _time(DateTime day, int minutes) => DateTime(day.year, day.month, day.day, 0, minutes);

  void _pick(Occurrence o, Offset global, {required bool stretch}) {
    if (o.event.fixed) return;
    final (column, minute) = _at(global);
    final day = widget.days[column];
    HapticFeedback.mediumImpact();
    setState(() {
      _finger = global;
      _held = _Held(
        stretch ? _Grab.stretch : _Grab.move,
        o,
        o.start,
        o.end,
        (minute + daysBetween(o.start, day) * 24 * 60 - (o.start.hour * 60 + o.start.minute)).round(),
        day,
      );
    });
  }

  /// A task from the strip above the hours. Its time is where the finger is, so it hangs from there.
  void _pickTask(Todo task, Offset global) {
    HapticFeedback.mediumImpact();
    final at = dateOnly(task.due!);
    setState(() {
      _finger = global;
      _held = _Held(_Grab.move, TaskOccurrence(task, at, Palette.of(context).muted), at, at, 0, at)
        ..out = true
        ..entered = false;
    });
  }

  /// How far [global] is below the first line of hours that shows.
  double _below(Offset global) => (_hours.currentContext!.findRenderObject()! as RenderBox).globalToLocal(global).dy;

  void _draw(int day, Offset global) {
    final (_, minute) = _at(global);
    final from = ((minute / 15).floor() * 15).clamp(0, 24 * 60 - 15);
    HapticFeedback.mediumImpact();
    setState(() {
      _finger = global;
      final start = _time(widget.days[day], from);
      _held = _Held(_Grab.draw, null, start, start.add(const Duration(hours: 1)), from, widget.days[day]);
    });
  }

  void _drag(Offset global) {
    if (_held == null) return;
    _finger = global;
    _follow();
    _watchEdge();
  }

  void _follow() {
    final h = _held;
    if (h == null) return;
    if (h.o is TaskOccurrence) {
      final below = _below(_finger), out = below < 0;
      if (below > 80) h.entered = true;
      if (out != h.out) setState(() => h.out = out);
      if (out) return;
    }
    final (day, minute) = _at(_finger);
    final DateTime start, end;
    switch (h.grab) {
      case _Grab.move:
        // Held by its part after midnight, it may start the day before.
        final lowest = -daysBetween(h.o!.start, h.day) * 24 * 60;
        start = _time(widget.days[day], _snap(minute - h.offset).clamp(lowest, 24 * 60 - 15));
        end = start.add(h.o!.end.difference(h.o!.start));
      case _Grab.stretch:
        start = h.start;
        final from = start.hour * 60 + start.minute - daysBetween(start, h.day) * 24 * 60;
        end = _time(h.day, _snap(minute).clamp(math.max(0, math.min(from + 15, 24 * 60)), 24 * 60));
      case _Grab.draw:
        final to = _snap(minute).clamp(0, 24 * 60);
        final first = dateOnly(h.start);
        // Up or down from where it began, at least a quarter of an hour.
        start = _time(first, math.min(h.offset, to));
        end = _time(first, math.max(h.offset + 15, to));
    }
    if (start == h.start && end == h.end) return;
    HapticFeedback.selectionClick();
    setState(() {
      h.start = start;
      h.end = end;
    });
  }

  void _watchEdge() {
    final box = context.findRenderObject()! as RenderBox;
    final y = box.globalToLocal(_finger).dy;
    final bottom = box.size.height - MediaQuery.paddingOf(context).bottom;
    final near = y > bottom - 56
        ? (y - bottom + 56) / 56
        : y < 150 && !_held!.out && _held!.entered
        ? (y - 150) / 56
        : 0.0;
    if (near == 0) {
      _edge?.cancel();
      _edge = null;
      return;
    }
    _edge ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!_scroll.hasClients) return;
      final to = (_scroll.offset + near.sign * 7).clamp(0.0, _scroll.position.maxScrollExtent);
      if (to == _scroll.offset) return;
      _scroll.jumpTo(to);
      _follow();
    });
  }

  void _cancel() {
    _edge?.cancel();
    _edge = null;
    if (_held != null) setState(() => _held = null);
  }

  Future<void> _drop() async {
    _edge?.cancel();
    _edge = null;
    final h = _held;
    if (h == null) return;
    final o = h.o;
    if (o == null) {
      setState(() => _held = null);
      await openEventEditor(context, start: h.start, end: h.end);
      return;
    }
    if (o is TaskOccurrence) {
      final had = timeOfTask(o.task);
      if (h.out ? had == null : h.start == had) return setState(() => _held = null);
      await planTask(context.db, ScaffoldMessenger.maybeOf(context), o.task, h.out ? null : h.start);
      if (mounted) _letGo();
      return;
    }
    if (h.start == o.start && h.end == o.end) {
      setState(() => _held = null);
      return;
    }
    final moved = await moveEvent(context, o, h.start, h.end);
    if (!mounted) return;
    if (!moved) return setState(() => _held = null);
    _letGo();
  }

  void _letGo() {
    _settle = Timer(const Duration(milliseconds: 500), () {
      _settle = null;
      if (mounted) setState(() => _held = null);
    });
  }

  // Two fingers

  final _fingers = <int, Offset>{};
  (double, double, double)? _pinch;

  void _down(PointerDownEvent e) {
    _fingers[e.pointer] = e.localPosition;
    if (_fingers.length != 2 || _held != null) return;
    final ys = [for (final f in _fingers.values) f.dy];
    final apart = (ys[0] - ys[1]).abs();
    if (apart < 40) return;
    // What is between the fingers stays there.
    setState(() => _pinch = (apart, _hour, (_scroll.offset + (ys[0] + ys[1]) / 2) / _hour));
  }

  void _moved(PointerMoveEvent e) {
    if (!_fingers.containsKey(e.pointer)) return;
    _fingers[e.pointer] = e.localPosition;
    final p = _pinch;
    if (p == null || _fingers.length != 2) return;
    final ys = [for (final f in _fingers.values) f.dy];
    final hour = (p.$2 * (ys[0] - ys[1]).abs() / p.$1).clamp(minHourHeight, maxHourHeight);
    setState(() => _hour = hour);
    final to = p.$3 * hour - (ys[0] + ys[1]) / 2;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(to.clamp(0.0, _scroll.position.maxScrollExtent));
    });
  }

  void _up(PointerEvent e) {
    _fingers.remove(e.pointer);
    if (_pinch == null || _fingers.length >= 2) return;
    context.settings.setRaw(hourHeightKey, _hour.toStringAsFixed(1), quiet: true);
    widget.place.set(hour: _hour, offset: _scroll.offset);
    setState(() => _pinch = null);
  }

  // Built again when the minute (and so the day) turns, so "today" never stays on yesterday.
  @override
  Widget build(BuildContext context) => ClockBuilder(
    builder: (context, _) => GridText(child: Builder(builder: _buildNow)),
  );

  Widget _buildNow(BuildContext context) {
    final p = Palette.of(context);
    final today = dateOnly(DateTime.now());
    bool long(Occurrence o) => o.allDay || o.end.difference(o.start).inHours >= 24;
    final allDay = widget.occ.where(long).toList();
    final timed = [
      ...widget.occ.where((o) => !long(o)),
      for (final t in widget.tasks)
        if (timeOfTask(t) case final at?) TaskOccurrence(t, at, p.muted),
    ];
    final untimed = widget.tasks.where((t) => timeOfTask(t) == null).toList();
    final n = widget.days.length;
    // Over the strip it has no place among the hours.
    final held = _held?.out ?? false ? null : _held;

    return Container(
      color: p.background,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: _gutter, top: 6, bottom: 6),
            child: Row(
              children: [
                for (final d in widget.days)
                  Expanded(
                    child: Column(
                      children: [
                        Text(
                          DateFormat.E().format(d),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: d == today ? p.accent : p.muted,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Container(
                          width: 32,
                          height: 32,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(shape: BoxShape.circle, color: d == today ? p.accent : null),
                          child: Text(
                            '${d.day}',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              color: d == today ? p.onAccent : p.ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (allDay.isNotEmpty || untimed.isNotEmpty)
            _AllDay(grid: this, days: widget.days, occ: allDay, tasks: untimed),
          Divider(height: 1, color: p.line),
          Expanded(
            key: _hours,
            child: Listener(
              onPointerDown: _down,
              onPointerMove: _moved,
              onPointerUp: _up,
              onPointerCancel: _up,
              child: NotificationListener<ScrollEndNotification>(
                onNotification: (_) {
                  if (_pinch == null && widget.place.offset != _scroll.offset) widget.place.set(offset: _scroll.offset);
                  return false;
                },
                child: SingleChildScrollView(
                  controller: _scroll,
                  physics: _pinch == null ? null : const NeverScrollableScrollPhysics(),
                  // The last hours clear the bottom bar, which the page runs on under.
                  padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
                  // Painted once and then only moved: without its own layer every event is painted again on each frame
                  // of a scroll.
                  child: RepaintBoundary(
                    child: SizedBox(
                      height: 24 * _hour,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: _gutter,
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                for (var h = 1; h < 24; h++)
                                  if (!_covered(h))
                                    Positioned(
                                      top: h * _hour - 8,
                                      right: 8,
                                      child: Text(
                                        '${h.toString().padLeft(2, '0')}:00',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: p.muted,
                                          fontFeatures: const [FontFeature.tabularFigures()],
                                        ),
                                      ),
                                    ),
                                if (held != null)
                                  for (final t in [held.start, held.end])
                                    Positioned(
                                      top: _top(t, after: held.start) - 9,
                                      right: 6,
                                      child: Text(
                                        DateFormat.Hm().format(t),
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: p.accent,
                                          fontFeatures: const [FontFeature.tabularFigures()],
                                        ),
                                      ),
                                    ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: LayoutBuilder(
                              builder: (context, c) {
                                final w = c.maxWidth / n;
                                // The first of these days it is on; it may have started the evening before.
                                final at = held == null
                                    ? -1
                                    : widget.days.indexWhere(
                                        (d) => held.start.isBefore(addDays(d, 1)) && held.end.isAfter(d),
                                      );
                                final (from, to) = at < 0
                                    ? (0, 0)
                                    : minutesOnDay(held!.start, held.end, widget.days[at]);
                                return Stack(
                                  key: _area,
                                  clipBehavior: Clip.none,
                                  children: [
                                    for (var h = 1; h < 24; h++)
                                      Positioned(
                                        top: h * _hour,
                                        left: 0,
                                        right: 0,
                                        child: Container(height: 0.6, color: p.line),
                                      ),
                                    for (final (i, d) in widget.days.indexed)
                                      Positioned(
                                        left: i * w,
                                        width: w,
                                        top: 0,
                                        bottom: 0,
                                        child: _DayColumn(
                                          grid: this,
                                          index: i,
                                          day: d,
                                          occ: onDay(timed, d),
                                          isToday: d == today,
                                          divider: n > 1 && i > 0,
                                        ),
                                      ),
                                    if (held != null && at >= 0)
                                      // It glides from one quarter to the next instead of jumping.
                                      AnimatedPositioned(
                                        key: ValueKey(held),
                                        duration: Motion.reduced(context)
                                            ? Duration.zero
                                            : const Duration(milliseconds: 110),
                                        curve: Motion.out,
                                        left: at * w + 2,
                                        width: w - 4,
                                        top: from / 60 * _hour + 1,
                                        height: math.max((to - from) / 60 * _hour - 2, _hour / 4 - 2),
                                        child: IgnorePointer(child: _Ghost(held: held)),
                                      ),
                                  ],
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Whether the time of what is being moved stands where the label of hour [h] would be.
  bool _covered(int h) {
    final held = _held;
    if (held == null) return false;
    return [_top(held.start), _top(held.end, after: held.start)].any((y) => (y - h * _hour).abs() < 15);
  }

  double _top(DateTime t, {DateTime? after}) {
    final minutes = t.hour * 60 + t.minute;
    // The end of a late event is past midnight, below the last line.
    return (after != null && dateOnly(t) != dateOnly(after) ? 24 * 60 : minutes) / 60 * _hour;
  }
}

/// The event in the hand. The times it would get stand next to the hours.
class _Ghost extends StatelessWidget {
  const _Ghost({required this.held});
  final _Held held;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final color = held.o?.color ?? p.accent;
    // Lifts off the page as it is picked up.
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 1, end: Motion.reduced(context) ? 1 : 1.03),
      duration: Motion.press,
      curve: Motion.out,
      builder: (_, scale, child) => Transform.scale(scale: scale, child: child),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Color.alphaBlend(color.withValues(alpha: 0.28), p.raised),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color, width: 1.5),
        ),
        child: ClipRect(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 4, 0),
            child: Text(
              held.o?.event.title ?? 'New event',
              overflow: TextOverflow.fade,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.25,
                fontWeight: FontWeight.w600,
                color: p.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const _mouse = {PointerDeviceKind.mouse};
const _hands = {PointerDeviceKind.touch, PointerDeviceKind.stylus, PointerDeviceKind.unknown};

class _DayColumn extends StatelessWidget {
  const _DayColumn({
    required this.grid,
    required this.index,
    required this.day,
    required this.occ,
    required this.isToday,
    required this.divider,
  });
  final _TimeGridState grid;
  final int index;
  final DateTime day;
  final List<Occurrence> occ;
  final bool isToday, divider;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final hour = grid._hour;
    final placed = layoutDay(occ);
    final now = DateTime.now();
    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth;
        return Stack(
          children: [
            // Empty hours: a tap for an event of an hour, a hold or a mouse drag to draw one.
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                supportedDevices: _mouse,
                onPanStart: (d) => grid._draw(index, d.globalPosition),
                onPanUpdate: (d) => grid._drag(d.globalPosition),
                onPanEnd: (_) => grid._drop(),
                onPanCancel: grid._cancel,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) {
                    final minutes = (d.localPosition.dy / hour * 60 / 30).floor() * 30;
                    openEventEditor(context, start: DateTime(day.year, day.month, day.day, 0, minutes));
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    supportedDevices: _hands,
                    onLongPressStart: (d) => grid._draw(index, d.globalPosition),
                    onLongPressMoveUpdate: (d) => grid._drag(d.globalPosition),
                    onLongPressEnd: (_) => grid._drop(),
                  ),
                ),
              ),
            ),
            if (divider) Positioned(top: 0, bottom: 0, left: 0, child: Container(width: 0.6, color: p.line)),
            for (final (o, col, n) in placed)
              Builder(
                builder: (context) {
                  final (from, to) = minutesOnDay(o.start, o.end, day);
                  final top = from / 60 * hour;
                  final height = ((to - from) / 60 * hour).clamp(20.0, 24 * hour);
                  final colW = (w - 4) / n;
                  return Positioned(
                    top: top + 1,
                    left: 2 + col * colW,
                    width: colW - 2,
                    height: height - 2,
                    child: _EventBlock(
                      grid: grid,
                      o: o,
                      past: o is! TaskOccurrence && o.end.isBefore(now),
                      height: height - 2,
                      width: colW,
                    ),
                  );
                },
              ),
            if (isToday)
              Positioned(
                top: (now.hour * 60 + now.minute) / 60 * hour - 4,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Row(
                    children: [
                      Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(color: p.danger, shape: BoxShape.circle),
                      ),
                      Expanded(child: Container(height: 1.5, color: p.danger)),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _EventBlock extends StatelessWidget {
  const _EventBlock({
    required this.grid,
    required this.o,
    required this.past,
    required this.height,
    required this.width,
  });
  final _TimeGridState grid;
  final Occurrence o;
  final bool past;
  final double height, width;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final minutes = o.end.difference(o.start).inMinutes;
    // A week on a phone.
    final narrow = width < 96;
    final held = grid._held?.o;
    final lifted = held != null && held.event.id == o.event.id && held.start == o.start;
    // The lower edge makes it longer, when there is room for both.
    final task = o is TaskOccurrence ? (o as TaskOccurrence).task : null;
    final edge = height < 34 || task != null ? 0.0 : math.min(16.0, height / 3);
    bool onEdge(Offset local) => local.dy > height - edge;
    final fixed = o.event.fixed;
    final block = AnimatedOpacity(
      duration: Motion.press,
      opacity: lifted
          ? 0.35
          : past
          ? 0.6
          : 1,
      child: GestureDetector(
        supportedDevices: _mouse,
        onPanStart: fixed ? null : (d) => grid._pick(o, d.globalPosition, stretch: onEdge(d.localPosition)),
        onPanUpdate: fixed ? null : (d) => grid._drag(d.globalPosition),
        onPanEnd: fixed ? null : (_) => grid._drop(),
        onPanCancel: fixed ? null : grid._cancel,
        child: GestureDetector(
          supportedDevices: _hands,
          onLongPressStart: fixed ? null : (d) => grid._pick(o, d.globalPosition, stretch: onEdge(d.localPosition)),
          onLongPressMoveUpdate: fixed ? null : (d) => grid._drag(d.globalPosition),
          onLongPressEnd: fixed ? null : (_) => grid._drop(),
          child: Material(
            // A tint of its colour, so a full day still reads at a glance.
            color: Color.alphaBlend(o.color.withValues(alpha: 0.16), p.background),
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => task != null ? editTodo(context, task) : showEventDetails(context, o),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Container(
                    decoration: BoxDecoration(
                      border: Border(left: BorderSide(color: o.color, width: 3)),
                    ),
                    padding: narrow ? const EdgeInsets.fromLTRB(4, 3, 1, 2) : const EdgeInsets.fromLTRB(6, 3, 4, 2),
                    // Short events cut their text off rather than spill out of the block.
                    child: SingleChildScrollView(
                      physics: const NeverScrollableScrollPhysics(),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            // The open circle a task has everywhere else.
                            '${task == null ? '' : '○ '}${o.event.title}',
                            semanticsLabel: task == null
                                ? null
                                : 'Task, ${o.event.title}, ${DateFormat.Hm().format(o.start)}',
                            maxLines: minutes >= 60 ? 2 : 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: narrow ? 11.5 : 13,
                              fontWeight: FontWeight.w600,
                              color: p.ink,
                              height: 1.2,
                            ),
                          ),
                          if (minutes >= 45)
                            Text(
                              '${DateFormat.Hm().format(o.start)}${narrow ? '' : ' – ${DateFormat.Hm().format(o.end)}'}'
                              '${o.event.location.isNotEmpty ? ' · ${o.event.location}' : ''}',
                              maxLines: 1,
                              softWrap: false,
                              overflow: narrow ? TextOverflow.clip : TextOverflow.ellipsis,
                              style: TextStyle(fontSize: narrow ? 11 : 12, color: p.muted),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (!fixed && edge > 0)
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: MouseRegion(
                        cursor: SystemMouseCursors.resizeUpDown,
                        child: SizedBox(height: edge, width: double.infinity),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return task == null ? block : _TaskMenu(task: task, child: block);
  }
}

/// Events of whole days as bars across the days they last, then the tasks due.
class _AllDay extends StatelessWidget {
  const _AllDay({required this.grid, required this.days, required this.occ, required this.tasks});
  final _TimeGridState grid;
  final List<DateTime> days;
  final List<Occurrence> occ;
  final List<Todo> tasks;

  static const _row = 23.0;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // Each bar takes the first line that is still free on all of its days.
    final lines = <List<bool>>[];
    int place(int from, int to) {
      var line = lines.indexWhere((l) => !l.sublist(from, to + 1).contains(true));
      if (line < 0) {
        lines.add(List.filled(days.length, false));
        line = lines.length - 1;
      }
      for (var i = from; i <= to; i++) {
        lines[line][i] = true;
      }
      return line;
    }

    final bars = <(int, int, int, Widget)>[];
    final places = placesIn(days, occ);
    for (final (i, o) in occ.indexed) {
      final (from, to) = places[i];
      if (from < 0) continue;
      bars.add((place(from, to), from, to, _bar(context, o)));
    }
    for (final t in tasks) {
      final i = days.indexOf(dateOnly(t.due!));
      if (i >= 0) bars.add((place(i, i), i, i, _task(context, t)));
    }
    return Container(
      constraints: const BoxConstraints(maxHeight: 5 * _row + 8),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: SingleChildScrollView(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: _gutter,
              child: Padding(
                padding: const EdgeInsets.only(top: 3, right: 8),
                child: Text(
                  'All day',
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 11.5, color: p.muted),
                ),
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, c) {
                  final w = c.maxWidth / days.length;
                  return SizedBox(
                    height: lines.length * _row,
                    child: Stack(
                      children: [
                        for (final (line, from, to, child) in bars)
                          Positioned(
                            left: from * w + 1,
                            width: (to - from + 1) * w - 2,
                            top: line * _row,
                            height: _row - 2,
                            child: child,
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bar(BuildContext context, Occurrence o) => Material(
    color: o.color,
    borderRadius: BorderRadius.circular(6),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: () => showEventDetails(context, o),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            o.event.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: textOn(o.color), fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
        ),
      ),
    ),
  );

  Widget _task(BuildContext context, Todo t) {
    final p = Palette.of(context);
    final held = grid._held?.o;
    return _TaskHands(
      task: t,
      lifted: held is TaskOccurrence && held.task.id == t.id,
      onPick: (at) => grid._pickTask(t, at),
      grid: grid,
      child: Material(
        color: p.raised,
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => editTodo(context, t),
          child: Padding(
            padding: const EdgeInsets.only(left: 5, right: 4),
            child: Row(
              children: [
                Icon(Icons.circle_outlined, size: 13, color: p.muted),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.ink, fontSize: 12.5, fontWeight: FontWeight.w500),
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

/// Lets a task be picked up from the strip, and opens its menu with a right click, the menu key, Shift+F10 or a screen
/// reader's own actions, for who does not drag.
class _TaskHands extends StatelessWidget {
  const _TaskHands({
    required this.task,
    required this.lifted,
    required this.onPick,
    required this.grid,
    required this.child,
  });
  final Todo task;
  final bool lifted;
  final ValueChanged<Offset> onPick;
  final _TimeGridState grid;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    duration: Motion.press,
    opacity: lifted ? 0.35 : 1,
    child: GestureDetector(
      supportedDevices: _mouse,
      onPanStart: (d) => onPick(d.globalPosition),
      onPanUpdate: (d) => grid._drag(d.globalPosition),
      onPanEnd: (_) => grid._drop(),
      onPanCancel: grid._cancel,
      child: GestureDetector(
        supportedDevices: _hands,
        onLongPressStart: (d) => onPick(d.globalPosition),
        onLongPressMoveUpdate: (d) => grid._drag(d.globalPosition),
        onLongPressEnd: (_) => grid._drop(),
        child: _TaskMenu(task: task, child: child),
      ),
    ),
  );
}

class _TaskMenu extends StatelessWidget {
  const _TaskMenu({required this.task, required this.child});
  final Todo task;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    void menu() => showTodoActions(context, task);
    return MergeSemantics(
      child: Semantics(
        customSemanticsActions: {
          const CustomSemanticsAction(label: 'Set a time'): () => pickTaskTime(context, context.db, task),
          const CustomSemanticsAction(label: 'More for this task'): menu,
        },
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.contextMenu): menu,
            const SingleActivator(LogicalKeyboardKey.f10, shift: true): menu,
          },
          child: GestureDetector(onSecondaryTap: menu, child: child),
        ),
      ),
    );
  }
}

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/motion.dart';
import '../../core/repeat.dart' show occurrenceEnd, occurrences;
import '../../core/settings.dart';
import '../../core/snack.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import '../calendar/calendar_model.dart' show Occurrence;
import '../calendar/event_editor.dart' show showEventDetails;
import '../made/made_model.dart';
import '../made/made_page.dart' show openMadeApp;
import '../notes/notes_page.dart' show openNote;
import '../todo/todo_page.dart' show editTodo, toggleTodoDone;
import 'ai_blocks.dart';
import 'ai_widgets.dart';

const _pad = 16.0;
const _tabular = [FontFeature.tabularFigures()];

/// Colours for several series or the parts of a ring, always in this order. Picked to stay apart for colour-blind
/// readers on the card of each mode. A single series takes the owner's accent instead.
const _seriesLight = [0xFF1A63FF, 0xFFF47230, 0xFF00B894, 0xFFF2A600, 0xFFEE7FAC, 0xFF008A17];
const _seriesDark = [0xFF4586F5, 0xFFE76624, 0xFF00A888, 0xFFD28E05, 0xFFE24D8B, 0xFF0AAC23];

List<Color> _colors(BuildContext context, int n) => n == 1
    ? [Palette.of(context).accent]
    : [for (final c in Theme.of(context).brightness == Brightness.dark ? _seriesDark : _seriesLight) Color(c)];

/// The quiet fill of a track or a button. The raised grey hardly shows on a card in the dark.
Color _fill(BuildContext context) {
  final p = Palette.of(context);
  return Theme.of(context).brightness == Brightness.dark ? p.line : p.raised;
}

TextStyle _muted(BuildContext context, [double size = 13]) =>
    TextStyle(color: Palette.of(context).muted, fontSize: size, height: 1.35, fontFeatures: _tabular);

/// How much bigger than standard text is drawn here.
double _scale(BuildContext context) => MediaQuery.textScalerOf(context).scale(14) / 14;

/// Opens the owner's own thing an item stands for, or says it is gone. [day] picks the date of a repeating event.
Future<void> openBlockRef(BuildContext context, BlockRef ref, {DateTime? day}) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.maybeOf(context);
  switch (ref.kind) {
    case 'task':
      final t = await db.todoById(ref.number!);
      if (!context.mounted) return;
      if (t != null) return editTodo(context, t);
    case 'note':
      final n = await (db.select(db.notes)..where((n) => n.id.equals(ref.number!))).getSingleOrNull();
      if (!context.mounted) return;
      if (n != null) return openNote(context, note: n);
    case 'event':
      final e = await (db.select(db.events)..where((e) => e.id.equals(ref.number!))).getSingleOrNull();
      final cal = e == null
          ? null
          : await (db.select(db.calendars)..where((c) => c.id.equals(e.calendarId))).getSingleOrNull();
      if (!context.mounted) return;
      if (e != null) {
        final from = dateOnly(day ?? DateTime.now());
        final start = occurrences(e, from, addDays(from, 400)).firstOrNull ?? e.start;
        return showEventDetails(
          context,
          Occurrence(e, start, occurrenceEnd(e, start), Color(cal?.color ?? 0xFF888888)),
        );
      }
    case 'app':
      final apps = await db.watchMadeApps().first;
      if (!context.mounted) return;
      final want = ref.id.toLowerCase();
      final a = apps.where((a) => a.uid == ref.id || a.name.toLowerCase() == want).firstOrNull;
      if (a != null) return openMadeApp(context, a.uid);
  }
  messenger?.showOnly(const SnackBar(persist: false, content: Text('That is not there any more')));
}

/// All the drawn parts of one answer, in the order the model gave them.
class AgentBlocks extends StatefulWidget {
  const AgentBlocks({
    super.key,
    required this.blocks,
    this.pending = false,
    this.arriving = false,
    this.onShown,
    this.answer,
    this.onAnswer,
  });
  final List<AgentBlock> blocks;

  /// One more part is still being received: a calm empty card stands in for it.
  final bool pending;

  /// The answer just came in, so its parts rise into place, once. [onShown] tells that they did.
  final bool arriving;
  final VoidCallback? onShown;

  /// What the owner said next, when they already did: choices and forms are then closed.
  final String? answer;

  /// Sends a tapped choice or a filled form as the owner's next message.
  final ValueChanged<String>? onAnswer;

  @override
  State<AgentBlocks> createState() => _AgentBlocksState();
}

class _AgentBlocksState extends State<AgentBlocks> with SingleTickerProviderStateMixin {
  // Kept at its own speed with less motion on: then it only fades, but it does fade.
  late final _c = AnimationController(
    vsync: this,
    duration: Motion.page,
    animationBehavior: AnimationBehavior.preserve,
    value: widget.arriving ? 0 : 1,
  );

  @override
  void initState() {
    super.initState();
    if (!widget.arriving) return;
    _c.forward();
    widget.onShown?.call();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = Motion.reduced(context);
    final n = widget.blocks.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, b) in widget.blocks.indexed)
          AnimatedBuilder(
            animation: _c,
            builder: (context, child) {
              // Each a moment after the one above it.
              final from = n < 2 ? 0.0 : 0.3 * i / (n - 1);
              final t = Motion.out.transform(((_c.value - from) / 0.7).clamp(0.0, 1.0));
              return Opacity(
                opacity: t,
                child: Transform.translate(offset: Offset(0, still ? 0 : 10 * (1 - t)), child: child),
              );
            },
            child: _Card(title: b.title, list: const {'rows', 'checklist', 'table'}.contains(b.kind), child: _body(b)),
          ),
        if (widget.pending) const _PendingCard(),
      ],
    );
  }

  Widget _body(AgentBlock b) => switch (b.kind) {
    'figures' => _Figures(rows: b.rows),
    'chart' when b.chart!.type == 'donut' => _Donut(chart: b.chart!, unit: b.unit, title: b.title),
    'chart' => _Chart(chart: b.chart!, unit: b.unit, title: b.title),
    'progress' => _Progress(rows: b.rows, unit: b.unit, limit: b.limit),
    'table' => _Table(columns: b.columns, cells: b.cells),
    'agenda' => _Agenda(days: b.days),
    'rows' => _Rows(rows: b.rows),
    'checklist' => _Checklist(items: b.items),
    'steps' => _Steps(items: b.items),
    'compare' => _Compare(options: b.options),
    'choices' => _Choices(options: b.options, answer: widget.answer, onAnswer: widget.onAnswer),
    _ => _Form(fields: b.fields, answer: widget.answer, onAnswer: widget.onAnswer),
  };
}

/// The surface every part sits on. What is inside pads itself, so a wide table can scroll to the edge.
class _Card extends StatelessWidget {
  const _Card({required this.title, required this.child, this.list = false});
  final String title;

  /// Rows bring their own air above and below.
  final bool list;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Material(
        color: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: p.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: EdgeInsets.only(top: list && title.isEmpty ? 5 : 14, bottom: list ? 5 : 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (title.isNotEmpty)
                Padding(
                  padding: EdgeInsets.fromLTRB(_pad, 0, _pad, list ? 2 : 10),
                  child: Semantics(
                    header: true,
                    child: Text(shownText(title), style: Theme.of(context).textTheme.titleSmall),
                  ),
                ),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class _PendingCard extends StatelessWidget {
  const _PendingCard();

  @override
  Widget build(BuildContext context) {
    Widget bar(double part, double height) => FractionallySizedBox(
      widthFactor: part,
      alignment: Alignment.centerLeft,
      child: Container(
        height: height,
        decoration: BoxDecoration(color: _fill(context), borderRadius: BorderRadius.circular(6)),
      ),
    );
    return Semantics(
      label: 'Drawing',
      child: _Card(
        title: '',
        child: Breathe(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: _pad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                bar(0.4, 12),
                const SizedBox(height: 14),
                bar(1, 56),
                const SizedBox(height: 10),
                bar(0.7, 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A row that opens what it stands for; plain when it stands for nothing.
class _Open extends StatelessWidget {
  const _Open({
    required this.item,
    required this.child,
    this.day,
    this.padding = const EdgeInsets.symmetric(vertical: 9),
  });
  final BlockRef? item;
  final DateTime? day;
  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final inner = Padding(
      padding: padding + const EdgeInsets.symmetric(horizontal: _pad),
      child: child,
    );
    if (item == null) return inner;
    return Semantics(
      button: true,
      child: InkWell(
        onTap: () => openBlockRef(context, item!, day: day),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              Expanded(child: inner),
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: Palette.of(context).muted.withValues(alpha: 0.6),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Widget _line(BuildContext context, {double indent = _pad}) =>
    Divider(height: 1, thickness: 0.6, indent: indent, color: Palette.of(context).line);

// Numbers

class _Figures extends StatelessWidget {
  const _Figures({required this.rows});
  final List<AgentRow> rows;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget figure(AgentRow r) {
      final down = r.change.startsWith(RegExp('[-−–]'));
      final tint = switch (r.good) {
        true => p.positive,
        false => p.danger,
        null => p.muted,
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(shownText(r.label), style: _muted(context)),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              shownText(r.value),
              maxLines: 1,
              style: TextStyle(
                fontSize: rows.length == 3 ? 22 : 27,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.6,
                height: 1.2,
                color: p.ink,
                fontFeatures: _tabular,
              ),
            ),
          ),
          if (r.change.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(
                children: [
                  Icon(down ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded, size: 14, color: tint),
                  const SizedBox(width: 2),
                  Flexible(
                    child: Text(
                      shownText(r.change.replaceFirst(RegExp(r'^[-−–+]\s*'), '')),
                      semanticsLabel: '${down ? 'down' : 'up'} ${shownText(r.change)}',
                      style: TextStyle(color: tint, fontSize: 13, fontWeight: FontWeight.w600, fontFeatures: _tabular),
                    ),
                  ),
                ],
              ),
            ),
          if (r.hint.isNotEmpty) Text(shownText(r.hint), style: _muted(context, 12.5)),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _pad),
      child: LayoutBuilder(
        builder: (context, box) {
          final fit = math.max(1, (box.maxWidth + 16) ~/ (96 * _scale(context) + 16));
          // Four go two by two rather than three and one.
          final across = rows.length == 4 && fit < 4 ? math.min(2, fit) : math.min(rows.length, fit);
          return Column(
            children: [
              for (var i = 0; i < rows.length; i += across)
                Padding(
                  padding: EdgeInsets.only(top: i == 0 ? 0 : 16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var k = i; k < i + across; k++) ...[
                        if (k > i) const SizedBox(width: 16),
                        Expanded(child: k < rows.length ? MergeSemantics(child: figure(rows[k])) : const SizedBox()),
                      ],
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// A name and a number above a bar.
class _Meter extends StatelessWidget {
  const _Meter({
    required this.label,
    required this.value,
    required this.part,
    required this.color,
    this.note,
    this.track = true,
  });
  final String label;
  final String value;
  final double part;
  final Color color;
  final String? note;

  /// Shows the whole the bar is a part of.
  final bool track;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Pair(
            left: Text(shownText(label), style: const TextStyle(fontSize: 14.5, height: 1.3)),
            right: Text(
              value,
              textAlign: TextAlign.end,
              style: const TextStyle(fontSize: 14.5, height: 1.3, fontWeight: FontWeight.w600, fontFeatures: _tabular),
            ),
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: Container(
              height: 8,
              color: track ? _fill(context) : null,
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: part.clamp(0.0, 1.0),
                heightFactor: 1,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4)),
                ),
              ),
            ),
          ),
          if (note != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(note!, style: _muted(context, 12.5)),
            ),
        ],
      ),
    );
  }
}

/// Words on the left and a value on the right; a long value takes at most half.
class _Pair extends StatelessWidget {
  const _Pair({required this.left, required this.right});
  final Widget left;
  final Widget right;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => Row(
      children: [
        Expanded(child: left),
        const SizedBox(width: 12),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: box.maxWidth * 0.55),
          child: right,
        ),
      ],
    ),
  );
}

class _Progress extends StatelessWidget {
  const _Progress({required this.rows, required this.unit, required this.limit});
  final List<AgentRow> rows;
  final String unit;
  final bool limit;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget one(AgentRow r) {
      final value = r.amount!, target = r.target!;
      final over = limit && value > target;
      final done = !limit && value >= target;
      return _Meter(
        label: r.label,
        value: '${unitText(value, unit)} of ${unitText(target, unit)}',
        part: value / target,
        color: over
            ? p.danger
            : done
            ? p.positive
            : p.accent,
        note: over
            ? '${unitText(value - target, unit)} over'
            : r.hint.isEmpty
            ? null
            : shownText(r.hint),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _pad),
      child: Column(
        children: [
          for (final (i, r) in rows.indexed) ...[if (i > 0) const SizedBox(height: 14), one(r)],
        ],
      ),
    );
  }
}

// Charts

/// Bars or lines. The line above them reads one point: the last, or the one tapped, dragged to or pointed at.
class _Chart extends StatefulWidget {
  const _Chart({required this.chart, required this.unit, required this.title});
  final AgentChart chart;
  final String unit;
  final String title;

  @override
  State<_Chart> createState() => _ChartState();
}

class _ChartState extends State<_Chart> {
  int? _picked;

  AgentChart get _c => widget.chart;

  /// The last point that has a number.
  int get _last => _c.series.map((s) => s.values.lastIndexWhere((v) => v != null)).reduce(math.max);

  void _pick(double x, double width) {
    final n = _c.labels.length;
    final i = (_c.type == 'line' && n > 1 ? (x / width * (n - 1)).round() : (x / width * n).floor()).clamp(0, n - 1);
    if (i == _picked) return;
    HapticFeedback.selectionClick();
    setState(() => _picked = i);
  }

  /// One sentence for a screen reader, which cannot see the shape.
  String get _summary {
    final out = StringBuffer(_c.type == 'line' ? 'Line chart' : 'Bar chart');
    if (widget.title.isNotEmpty) out.write(', ${shownText(widget.title)}');
    for (final s in _c.series) {
      var lo = -1, hi = -1;
      for (final (i, v) in s.values.indexed) {
        if (v == null) continue;
        if (lo < 0 || v < s.values[lo]!) lo = i;
        if (hi < 0 || v > s.values[hi]!) hi = i;
      }
      String at(int i) => '${_c.labels[i]} ${unitText(s.values[i]!, widget.unit)}';
      out.write('. ${s.name.isEmpty ? '' : '${shownText(s.name)}: '}lowest ${at(lo)}, highest ${at(hi)}');
    }
    return '$out.';
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final n = _c.labels.length;
    final colors = _colors(context, _c.series.length);
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.4);
    final label = TextStyle(fontFamily: 'Inter', fontSize: 11.5, color: p.muted, fontFeatures: _tabular);
    TextPainter text(String s, [double max = double.infinity]) => TextPainter(
      text: TextSpan(text: s, style: label),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: max);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _pad),
      child: Semantics(
        label: _summary,
        excludeSemantics: true,
        child: LayoutBuilder(
          builder: (context, box) {
            final names = [for (final l in _c.labels) text(l)];
            final widest = names.fold(0.0, (w, t) => math.max(w, t.width));
            final single = _c.series.length == 1 ? _c.series.single : null;
            // Names rather than dates, or too long to fit under columns: lay the bars down, each with its number.
            final named = _c.labels.any((l) => l.length > 7 && !l.contains(RegExp(r'\d')));
            if (_c.type == 'bar' &&
                single != null &&
                n <= 12 &&
                (named || widest + 6 > (box.maxWidth - 40) / n) &&
                single.values.every((v) => v == null || v >= 0)) {
              final top = single.values.fold(0.0, (m, v) => math.max(m, v ?? 0));
              return Column(
                children: [
                  for (var i = 0; i < n; i++)
                    if (single.values[i] case final v?)
                      Padding(
                        padding: EdgeInsets.only(top: i == 0 ? 0 : 12),
                        child: _Meter(
                          label: _c.labels[i],
                          value: unitText(v, widget.unit),
                          part: top == 0 ? 0 : v / top,
                          color: colors.first,
                          track: false,
                        ),
                      ),
                ],
              );
            }

            final all = [for (final s in _c.series) ...s.values.nonNulls];
            final ticks = _ticks(all.reduce(math.min), all.reduce(math.max), zero: _c.type == 'bar');
            final ys = [for (final t in ticks) text(unitText(t, widget.unit, compact: true))];
            final gutter = ys.fold(0.0, (w, t) => math.max(w, t.width)) + 8;
            final plot = box.maxWidth - gutter;
            final shown = _picked ?? _last;
            final height = 150.0 + names.first.height + 6;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Reading(chart: _c, unit: widget.unit, index: shown, colors: colors),
                const SizedBox(height: 12),
                MouseRegion(
                  onHover: (e) => _pick(e.localPosition.dx, plot),
                  onExit: (_) => setState(() => _picked = null),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (e) => _pick(e.localPosition.dx, plot),
                    onHorizontalDragStart: (e) => _pick(e.localPosition.dx, plot),
                    onHorizontalDragUpdate: (e) => _pick(e.localPosition.dx, plot),
                    child: Semantics(
                      label: chartDescription(_c, widget.unit, title: widget.title),
                      child: ExcludeSemantics(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            size: Size(box.maxWidth, height),
                            painter: _ChartPainter(
                              chart: _c,
                              picked: _picked,
                              ticks: ticks,
                              tickLabels: ys,
                              names: names,
                              plot: plot,
                              colors: colors,
                              grid: p.line,
                              guide: p.muted,
                              surface: p.surface,
                              hidden: hideMoneyAmounts,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Three to five round numbers around the data.
List<double> _ticks(double lo, double hi, {required bool zero}) {
  // Bars grow from nothing, and a line that starts near it might as well show it.
  if (lo > 0 && (zero || lo < hi * 0.5)) lo = 0;
  if (hi < 0 && zero) hi = 0;
  if (hi == lo) hi = lo + (lo == 0 ? 1 : lo.abs() * 0.1);
  final raw = (hi - lo) / 3;
  final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  final step = [1, 2, 2.5, 5, 10].map((s) => s * mag).firstWhere((s) => s >= raw * 0.999, orElse: () => 10 * mag);
  final first = (lo / step).floor();
  final last = (hi / step - 1e-9).ceil();
  return [for (var i = first; i <= last; i++) i * step];
}

/// What the chart says at one point; with several series also its legend.
class _Reading extends StatelessWidget {
  const _Reading({required this.chart, required this.unit, required this.index, required this.colors});
  final AgentChart chart;
  final String unit;
  final int index;
  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    String value(AgentSeries s) => switch (s.values[index]) {
      final v? => unitText(v, unit),
      null => '–',
    };
    final label = Text(shownText(chart.labels[index]), style: _muted(context));
    if (chart.series.length == 1) {
      return Wrap(
        crossAxisAlignment: WrapCrossAlignment.end,
        spacing: 8,
        children: [
          Text(
            value(chart.series.single),
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.4,
              height: 1.2,
              color: p.ink,
              fontFeatures: _tabular,
            ),
          ),
          Padding(padding: const EdgeInsets.only(bottom: 2), child: label),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        label,
        const SizedBox(height: 2),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            for (final (i, s) in chart.series.indexed)
              Text.rich(
                TextSpan(
                  children: [
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Padding(padding: const EdgeInsets.only(right: 6), child: _Dot(colors[i])),
                    ),
                    if (s.name.isNotEmpty)
                      TextSpan(
                        text: '${shownText(s.name)} ',
                        style: TextStyle(color: p.muted),
                      ),
                    TextSpan(
                      text: value(s),
                      style: TextStyle(color: p.ink, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                style: const TextStyle(fontSize: 14, fontFeatures: _tabular),
              ),
          ],
        ),
      ],
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot(this.color);
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({
    required this.chart,
    required this.picked,
    required this.ticks,
    required this.tickLabels,
    required this.names,
    required this.plot,
    required this.colors,
    required this.grid,
    required this.guide,
    required this.surface,
    required this.hidden,
  });
  final AgentChart chart;
  final int? picked;
  final List<double> ticks;
  final List<TextPainter> tickLabels;
  final List<TextPainter> names;

  /// Width left of the numbers on the side.
  final double plot;
  final List<Color> colors;
  final Color grid;
  final Color guide;
  final Color surface;
  final bool hidden;

  @override
  void paint(Canvas canvas, Size size) {
    final n = chart.labels.length;
    final line = chart.type == 'line';
    final top = tickLabels.first.height / 2;
    final bottom = size.height - names.first.height - 6;
    final lo = ticks.first, hi = ticks.last;
    double y(double v) => bottom - (bottom - top) * (v - lo) / (hi - lo);
    // A line runs edge to edge (with room for its end dots); bars sit in the middle of their own band.
    double x(int i) => line ? (n == 1 ? plot / 2 : 5 + (plot - 10) * i / (n - 1)) : plot * (i + 0.5) / n;

    final hair = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final (i, t) in ticks.indexed) {
      canvas.drawLine(Offset(0, y(t)), Offset(plot, y(t)), hair);
      tickLabels[i].paint(canvas, Offset(size.width - tickLabels[i].width, y(t) - tickLabels[i].height / 2));
    }

    // Names under the plot: as many as fit, evenly.
    final widest = names.fold(0.0, (w, t) => math.max(w, t.width)) + 8;
    final every = math.max(1, (widest * n / plot).ceil());
    for (var i = 0; i < n; i += every) {
      final t = names[i];
      final at = (x(i) - t.width / 2).clamp(0.0, math.max(0.0, plot - t.width)).toDouble();
      t.paint(canvas, Offset(at, bottom + 6));
    }

    if (line) {
      if (picked case final i?) {
        canvas.drawLine(Offset(x(i), top), Offset(x(i), bottom), Paint()..color = guide.withValues(alpha: 0.5));
      }
      for (final (k, s) in chart.series.indexed) {
        final path = Path();
        var down = false;
        var start = 0.0, end = 0.0;
        void wash() {
          if (chart.series.length > 1 || !down) return;
          canvas.drawPath(
            Path.from(path)
              ..lineTo(end, bottom)
              ..lineTo(start, bottom)
              ..close(),
            Paint()..color = colors[k].withValues(alpha: 0.1),
          );
        }

        final stroke = Paint()
          ..color = colors[k]
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round;
        // A missing value breaks the line instead of drawing one that is not there.
        for (var i = 0; i <= n; i++) {
          final v = i < n ? s.values[i] : null;
          if (v == null) {
            wash();
            canvas.drawPath(path, stroke);
            path.reset();
            down = false;
          } else if (down) {
            path.lineTo(end = x(i), y(v));
          } else {
            path.moveTo(start = end = x(i), y(v));
            down = true;
          }
        }
        final at = picked ?? s.values.lastIndexWhere((v) => v != null);
        if (s.values[at] case final v?) {
          canvas.drawCircle(Offset(x(at), y(v)), 6, Paint()..color = surface);
          canvas.drawCircle(Offset(x(at), y(v)), 4, Paint()..color = colors[k]);
        }
      }
      return;
    }

    final m = chart.series.length;
    final band = plot / n;
    final width = math.max(2.0, math.min(m == 1 ? 24.0 : 16.0, (band * 0.68 - 2 * (m - 1)) / m));
    final group = width * m + 2 * (m - 1);
    for (var i = 0; i < n; i++) {
      for (final (k, s) in chart.series.indexed) {
        final v = s.values[i];
        if (v == null || v == 0) continue;
        final left = x(i) - group / 2 + k * (width + 2);
        final a = y(0), b = y(v);
        final round = Radius.circular(math.min(4, width / 2));
        canvas.drawRRect(
          RRect.fromRectAndCorners(
            Rect.fromLTRB(left, math.min(a, b), left + width, math.max(a, b)),
            topLeft: v > 0 ? round : Radius.zero,
            topRight: v > 0 ? round : Radius.zero,
            bottomLeft: v < 0 ? round : Radius.zero,
            bottomRight: v < 0 ? round : Radius.zero,
          ),
          Paint()..color = picked == null || picked == i ? colors[k] : colors[k].withValues(alpha: 0.35),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.chart != chart ||
      old.picked != picked ||
      old.plot != plot ||
      old.grid != grid ||
      old.colors.first != colors.first ||
      old.hidden != hidden ||
      old.names.first.height != names.first.height;
}

/// Parts of a whole, with every part named beside it. Tapping one reads it in the middle.
class _Donut extends StatefulWidget {
  const _Donut({required this.chart, required this.unit, required this.title});
  final AgentChart chart;
  final String unit;
  final String title;

  @override
  State<_Donut> createState() => _DonutState();
}

class _DonutState extends State<_Donut> {
  static const _size = 132.0;
  int? _picked;

  void _tap(int? i) {
    HapticFeedback.selectionClick();
    setState(() => _picked = i == _picked ? null : i);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final labels = widget.chart.labels;
    final values = [for (final v in widget.chart.series.single.values) v!];
    final total = values.fold(0.0, (a, v) => a + v);
    final colors = [
      for (final (i, c) in _colors(context, 2).indexed)
        i == 5 && labels.length == 6 && labels[5] == 'Other' ? p.muted : c,
    ];
    String share(double v) => '${(v / total * 100).round()}%';
    final i = _picked;
    final ring = GestureDetector(
      onTapUp: (e) {
        final at = e.localPosition - const Offset(_size / 2, _size / 2);
        if (at.distance < _size / 2 - 30) return _tap(null);
        final turn = (math.atan2(at.dy, at.dx) / (2 * math.pi) + 1.25) % 1;
        var sum = 0.0;
        _tap(values.indexWhere((v) => (sum += v / total) >= turn).clamp(0, values.length - 1));
      },
      child: Semantics(
        label: 'Ring chart of the shares. The values are listed beside it.',
        image: true,
        child: CustomPaint(
          size: const Size.square(_size),
          painter: _RingPainter(values: values, colors: colors, picked: i),
          child: SizedBox.square(
            dimension: _size,
            child: Padding(
              padding: const EdgeInsets.all(26),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  children: [
                    Text(
                      unitText(i == null ? total : values[i], widget.unit),
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, fontFeatures: _tabular),
                    ),
                    Text(i == null ? 'Total' : share(values[i]), style: _muted(context, 12)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final legend = Column(
      children: [
        for (final (k, l) in labels.indexed)
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => _tap(k),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: AnimatedOpacity(
                duration: Motion.press,
                opacity: i == null || i == k ? 1 : 0.45,
                child: Row(
                  children: [
                    _Dot(colors[k]),
                    const SizedBox(width: 8),
                    Expanded(child: Text(shownText(l), style: const TextStyle(fontSize: 14, height: 1.3))),
                    const SizedBox(width: 8),
                    Text(
                      unitText(values[k], widget.unit),
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, fontFeatures: _tabular),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
    final said = [for (final (k, l) in labels.indexed) '$l ${unitText(values[k], widget.unit)}, ${share(values[k])}'];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _pad),
      child: Semantics(
        label: 'Ring chart${widget.title.isEmpty ? '' : ', ${shownText(widget.title)}'}. ${said.join('. ')}.',
        excludeSemantics: true,
        child: LayoutBuilder(
          builder: (context, box) => box.maxWidth > _size + 24 + 150 * _scale(context)
              ? Row(
                  children: [
                    ring,
                    const SizedBox(width: 24),
                    Expanded(child: legend),
                  ],
                )
              : Column(children: [ring, const SizedBox(height: 10), legend]),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({required this.values, required this.colors, required this.picked});
  final List<double> values;
  final List<Color> colors;
  final int? picked;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 17.0;
    final total = values.fold(0.0, (a, v) => a + v);
    final rect = (Offset.zero & size).deflate(stroke / 2);
    // Two points of air between neighbours.
    final gap = values.length == 1 ? 0.0 : 2 / (rect.width / 2);
    var start = -math.pi / 2;
    for (final (i, v) in values.indexed) {
      final sweep = 2 * math.pi * v / total;
      canvas.drawArc(
        rect,
        start + gap / 2,
        math.max(0.01, sweep - gap),
        false,
        Paint()
          ..color = picked == null || picked == i ? colors[i] : colors[i].withValues(alpha: 0.35)
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke,
      );
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.values.length != values.length || old.picked != picked || old.colors.first != colors.first;
}

// Lists

class _Table extends StatelessWidget {
  const _Table({required this.columns, required this.cells});
  final List<String> columns;
  final List<List<String>> cells;

  static final _numeric = RegExp(r'^[^\p{L}]*\d[^\p{L}]*(\p{L}{1,4})?$', unicode: true);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final n = columns.length;
    final wide = math.min(_scale(context), 1.4);
    // Numbers line up on the right, and a money column is hidden as a whole even when its cells carry no sign.
    final right = [for (var c = 0; c < n; c++) c > 0 && cells.every((r) => r[c].isEmpty || _numeric.hasMatch(r[c]))];
    final money = [for (final c in columns) hideMoneyAmounts && shownText('$c 1') != '$c 1'];
    Widget cell(int c, String s, {bool head = false}) => Padding(
      padding: EdgeInsets.fromLTRB(c == 0 ? _pad : 8, head ? 6 : 9, c == n - 1 ? _pad : 8, head ? 8 : 9),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 170 * wide),
        child: Text(
          !head && money[c] && s.contains(RegExp(r'\d')) ? '••••' : shownText(s),
          textAlign: right[c] ? TextAlign.end : TextAlign.start,
          style: head
              ? _muted(context, 12.5)
              : TextStyle(
                  fontSize: 14.5,
                  height: 1.3,
                  color: p.ink,
                  fontWeight: c == 0 ? FontWeight.w500 : FontWeight.w400,
                  fontFeatures: _tabular,
                ),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: box.maxWidth),
          child: Table(
            defaultColumnWidth: const IntrinsicColumnWidth(flex: 1),
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            children: [
              TableRow(children: [for (var c = 0; c < n; c++) cell(c, columns[c], head: true)]),
              for (final r in cells)
                TableRow(
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: p.line, width: 0.6)),
                  ),
                  children: [for (var c = 0; c < n; c++) cell(c, r[c])],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Agenda extends StatelessWidget {
  const _Agenda({required this.days});
  final List<AgentDay> days;

  static String _name(AgentDay d) => switch (d.day) {
    final day? => switch (daysBetween(dateOnly(DateTime.now()), day)) {
      0 => 'Today',
      1 => 'Tomorrow',
      _ => DateFormat('EEE d MMM').format(day),
    },
    null => shownText(d.date),
  };

  @override
  Widget build(BuildContext context) {
    final scale = _scale(context);
    final p = Palette.of(context);
    // With large text the time goes above the title, so both keep their width.
    final stacked = scale > 1.3;
    Widget row(AgentDay d, AgentItem i) {
      final what = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (stacked && i.time.isNotEmpty) Text(i.time, style: _muted(context)),
          Text(shownText(i.title), style: const TextStyle(fontSize: 15, height: 1.3)),
          if (i.place.isNotEmpty || i.detail.isNotEmpty)
            Text(shownText([i.place, i.detail].where((s) => s.isNotEmpty).join(' · ')), style: _muted(context)),
        ],
      );
      return _Open(
        item: i.ref,
        day: d.day,
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: stacked
            ? what
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 64 * scale,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 2, right: 8),
                      child: Text(
                        // "09:00-10:30" as a start with its end under it.
                        i.time.isEmpty ? 'All day' : i.time.replaceFirst(RegExp(r'\s*[-–—]\s*'), '\n'),
                        semanticsLabel: i.time.isEmpty ? null : i.time,
                        style: _muted(context),
                      ),
                    ),
                  ),
                  Expanded(child: what),
                ],
              ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (k, d) in days.indexed) ...[
          if (k > 0) Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: _line(context)),
          Padding(
            padding: const EdgeInsets.fromLTRB(_pad, 0, _pad, 2),
            child: Text(
              _name(d),
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.ink, fontFeatures: _tabular),
            ),
          ),
          for (final i in d.items) row(d, i),
        ],
      ],
    );
  }
}

class _Rows extends StatelessWidget {
  const _Rows({required this.rows});
  final List<AgentRow> rows;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (i, r) in rows.indexed) ...[
        if (i > 0) _line(context),
        _Open(
          item: r.ref,
          child: _Pair(
            left: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(shownText(r.label), style: const TextStyle(fontSize: 15, height: 1.3)),
                if (r.hint.isNotEmpty) Text(shownText(r.hint), style: _muted(context)),
              ],
            ),
            right: Text(
              shownText(r.value),
              textAlign: TextAlign.end,
              style: const TextStyle(fontSize: 15, height: 1.3, fontWeight: FontWeight.w600, fontFeatures: _tabular),
            ),
          ),
        ),
      ],
    ],
  );
}

/// Things to do. The owner's own tasks show how they are now, whatever the answer said then, and their circle
/// ticks them off for real.
class _Checklist extends StatelessWidget {
  const _Checklist({required this.items});
  final List<AgentItem> items;

  @override
  Widget build(BuildContext context) {
    final ids = [
      for (final i in items)
        if (i.ref?.kind == 'task') i.ref!.number!,
    ];
    if (ids.isEmpty) return _list(context, null);
    final db = context.db;
    return WatchBuilder<List<Todo>>(
      args: ids.join(','),
      watch: () => (db.select(db.todos)..where((t) => t.id.isIn(ids))).watch(),
      builder: (context, tasks) => _list(context, tasks.data == null ? null : {for (final t in tasks.data!) t.id: t}),
    );
  }

  Widget _list(BuildContext context, Map<int, Todo>? tasks) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (i, item) in items.indexed) ...[if (i > 0) _line(context, indent: 52), _row(context, item, tasks)],
    ],
  );

  Widget _row(BuildContext context, AgentItem item, Map<int, Todo>? tasks) {
    final p = Palette.of(context);
    final mine = item.ref?.kind == 'task';
    final task = mine ? (tasks?[item.ref!.number!]) : null;
    final gone = mine && tasks != null && task == null;
    final done = task?.done ?? item.done ?? false;
    final detail = gone ? 'Not in your tasks any more' : item.detail;
    // The task's own name, so a tick is always for what it says.
    final title = task?.title ?? item.title;
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          shownText(title),
          style: TextStyle(
            fontSize: 15,
            height: 1.3,
            color: done || gone ? p.muted : p.ink,
            decoration: done ? TextDecoration.lineThrough : null,
            decorationColor: p.muted,
          ),
        ),
        if (detail.isNotEmpty) Text(shownText(detail), style: _muted(context)),
      ],
    );
    return Row(
      children: [
        const SizedBox(width: 3),
        if (mine && !gone)
          Semantics(
            label: 'Done: $title',
            child: Checkbox(
              value: done,
              shape: const CircleBorder(),
              activeColor: TileColors.todo,
              onChanged: task == null ? null : (_) => toggleTodoDone(context, task),
            ),
          )
        else
          SizedBox(
            width: 48,
            height: 40,
            child: Icon(
              done ? Icons.check_rounded : Icons.circle,
              size: done ? 18 : 6,
              color: p.muted,
              semanticLabel: done ? 'Done' : null,
            ),
          ),
        Expanded(
          child: gone || item.ref == null
              ? Padding(padding: const EdgeInsets.fromLTRB(0, 9, _pad, 9), child: words)
              : InkWell(
                  onTap: () => openBlockRef(context, item.ref!),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      heightFactor: 1,
                      child: Padding(padding: const EdgeInsets.fromLTRB(0, 9, _pad, 9), child: words),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

/// A route, a recipe or a plan: one thing after another along a line.
class _Steps extends StatelessWidget {
  const _Steps({required this.items});
  final List<AgentItem> items;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final size = 24.0 * math.min<double>(_scale(context), 1.5);
    final timed = items.any((i) => i.time.isNotEmpty);
    Widget mark(int n, AgentItem i) => Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: i.done == true ? p.accent : _fill(context), shape: BoxShape.circle),
      child: i.done == true
          ? Icon(Icons.check_rounded, size: size * 0.62, color: p.onAccent)
          : timed
          ? _Dot(p.accent)
          : Text(
              '${n + 1}',
              textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.5),
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.ink, fontFeatures: _tabular),
            ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (n, i) in items.indexed)
          _Open(
            item: i.ref,
            padding: EdgeInsets.zero,
            child: Stack(
              children: [
                // The line runs on to the next mark.
                if (n < items.length - 1)
                  Positioned(
                    left: size / 2 - 0.75,
                    top: size + 4,
                    bottom: 4,
                    width: 1.5,
                    child: ColoredBox(color: p.line),
                  ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    mark(n, i),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(top: 2, bottom: n < items.length - 1 ? 14 : 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (i.time.isNotEmpty) Text(i.time, style: _muted(context)),
                            Text(
                              shownText(i.title),
                              style: const TextStyle(fontSize: 15, height: 1.3, fontWeight: FontWeight.w500),
                            ),
                            if (i.place.isNotEmpty || i.detail.isNotEmpty)
                              Text(
                                shownText([i.place, i.detail].where((s) => s.isNotEmpty).join(' · ')),
                                style: _muted(context, 13.5),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _Compare extends StatelessWidget {
  const _Compare({required this.options});
  final List<AgentOption> options;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget point(String s) {
      final sign = s.startsWith('+')
          ? 1
          : s.startsWith(RegExp('[-−–]'))
          ? -1
          : 0;
      return Padding(
        padding: const EdgeInsets.only(top: 7),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: SizedBox(
                width: 15,
                height: 18 * _scale(context),
                child: Icon(
                  switch (sign) {
                    1 => Icons.add_rounded,
                    -1 => Icons.remove_rounded,
                    _ => Icons.circle,
                  },
                  size: sign == 0 ? 5 : 15,
                  color: switch (sign) {
                    1 => p.positive,
                    -1 => p.danger,
                    _ => p.muted,
                  },
                  semanticLabel: switch (sign) {
                    1 => 'For:',
                    -1 => 'Against:',
                    _ => null,
                  },
                ),
              ),
            ),
            Expanded(
              child: Text(
                shownText(sign == 0 ? s : s.substring(1).trim()),
                style: const TextStyle(fontSize: 13.5, height: 1.35),
              ),
            ),
          ],
        ),
      );
    }

    Widget column(AgentOption o) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(shownText(o.name), style: const TextStyle(fontSize: 15, height: 1.3, fontWeight: FontWeight.w600)),
        if (o.value.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Text(shownText(o.value), style: _muted(context, 14)),
          ),
        for (final s in o.points) point(s),
      ],
    );

    return LayoutBuilder(
      builder: (context, box) {
        // Too narrow to read side by side: each keeps its width and the rest is a swipe away.
        final least = 148.0 * math.min<double>(_scale(context), 1.5);
        final width = math.max(least, (box.maxWidth - 1.0 * (options.length - 1)) / options.length);
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, o) in options.indexed) ...[
                  if (i > 0) SizedBox(width: 1, child: ColoredBox(color: p.line)),
                  SizedBox(
                    width: width,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: _pad),
                      child: column(o),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

// Questions

/// A rounded answer to tap. Long ones wrap.
class _Pick extends StatelessWidget {
  const _Pick({required this.label, required this.picked, required this.onTap});
  final String label;
  final bool picked;

  /// Null once it can no longer be chosen.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final fg = picked ? p.onAccent : p.ink;
    return Semantics(
      button: true,
      enabled: onTap != null,
      selected: picked,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Pressable(
          child: AnimatedOpacity(
            duration: Motion.swap,
            opacity: onTap != null || picked ? 1 : 0.45,
            child: AnimatedContainer(
              duration: Motion.swap,
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              decoration: BoxDecoration(
                color: picked ? p.accent : _fill(context),
                borderRadius: BorderRadius.circular(22),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (picked) ...[Icon(Icons.check_rounded, size: 17, color: fg), const SizedBox(width: 6)],
                  Flexible(
                    child: Text(
                      shownText(label),
                      style: TextStyle(color: fg, fontSize: 14.5, height: 1.25, fontWeight: FontWeight.w600),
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

class _Choices extends StatelessWidget {
  const _Choices({required this.options, required this.answer, required this.onAnswer});
  final List<AgentOption> options;
  final String? answer;
  final ValueChanged<String>? onAnswer;

  @override
  Widget build(BuildContext context) {
    final open = answer == null && onAnswer != null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _pad),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final o in options)
            _Pick(
              label: o.name,
              picked: answer?.trim() == o.name,
              onTap: !open
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      onAnswer!(o.name);
                    },
            ),
        ],
      ),
    );
  }
}

/// A few details at once. Send writes them as one message, a line each, which also is how a sent form finds its
/// values again when the chat is reopened.
class _Form extends StatefulWidget {
  const _Form({required this.fields, required this.answer, required this.onAnswer});
  final List<AgentField> fields;
  final String? answer;
  final ValueChanged<String>? onAnswer;

  @override
  State<_Form> createState() => _FormState();
}

class _FormState extends State<_Form> with AutomaticKeepAliveClientMixin {
  static final _date = DateFormat('EEE d MMM y');

  /// What is filled in, as it will be sent.
  late final _values = [for (final f in widget.fields) _start(f)];
  late final _inputs = [
    for (final (i, f) in widget.fields.indexed)
      f.type == 'text' || f.type == 'number' ? TextEditingController(text: _values[i]) : null,
  ];
  var _touched = false;

  /// Typing is kept when the form scrolls out of sight.
  @override
  bool get wantKeepAlive => _touched && widget.answer == null;

  String _start(AgentField f) {
    if (widget.answer case final said?) {
      final line = said.split('\n').where((l) => l.startsWith('${f.label}: ')).firstOrNull;
      return line?.substring(f.label.length + 2) ?? '';
    }
    return switch (f.type) {
      'toggle' => const {'true', 'yes', 'on'}.contains(f.value.toLowerCase()) ? 'yes' : 'no',
      'date' => switch (DateTime.tryParse(f.value)) {
        final d? => _date.format(d),
        null => '',
      },
      'pick' => f.options.contains(f.value) ? f.value : '',
      'number' => double.tryParse(f.value.replaceAll(',', '.')) == null ? '' : f.value,
      _ => f.value,
    };
  }

  @override
  void dispose() {
    for (final c in _inputs) {
      c?.dispose();
    }
    super.dispose();
  }

  void _set(int i, String v) {
    setState(() {
      _values[i] = v;
      _touched = true;
    });
    updateKeepAlive();
  }

  Future<void> _pickDate(int i) async {
    final now = DateTime.now();
    DateTime? current;
    try {
      current = _date.parse(_values[i]);
    } catch (_) {}
    final d = await showDatePicker(
      context: context,
      initialDate: current ?? now,
      firstDate: DateTime(1900),
      lastDate: DateTime(now.year + 20),
    );
    if (d != null && mounted) _set(i, _date.format(d));
  }

  void _send() {
    FocusManager.instance.primaryFocus?.unfocus();
    HapticFeedback.lightImpact();
    widget.onAnswer!(
      [
        for (final (i, f) in widget.fields.indexed)
          if (_values[i].trim().isNotEmpty) '${f.label}: ${_values[i].trim().replaceAll('\n', ' ')}',
      ].join('\n'),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final p = Palette.of(context);
    final open = widget.answer == null && widget.onAnswer != null;
    final filled = [
      for (final (i, f) in widget.fields.indexed)
        if (f.type != 'toggle' && _values[i].trim().isNotEmpty) f,
    ].isNotEmpty;
    final ready = filled || widget.fields.every((f) => f.type == 'toggle');

    Widget field(int i, AgentField f) {
      final name = Text(shownText(f.label), style: _muted(context, 13.5));
      if (f.type == 'toggle') {
        return MergeSemantics(
          child: Row(
            children: [
              Expanded(child: Text(shownText(f.label), style: const TextStyle(fontSize: 15, height: 1.3))),
              Switch(value: _values[i] == 'yes', onChanged: open ? (v) => _set(i, v ? 'yes' : 'no') : null),
            ],
          ),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExcludeSemantics(child: name),
          const SizedBox(height: 6),
          switch (f.type) {
            'pick' => Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final o in f.options)
                  _Pick(
                    label: o,
                    picked: _values[i] == o,
                    onTap: !open
                        ? null
                        : () {
                            HapticFeedback.selectionClick();
                            _set(i, _values[i] == o ? '' : o);
                          },
                  ),
              ],
            ),
            'date' => Semantics(
              button: true,
              label: f.label,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: open ? () => _pickDate(i) : null,
                child: InputDecorator(
                  decoration: InputDecoration(
                    enabled: open,
                    suffixIcon: Icon(Icons.calendar_today_rounded, size: 18, color: p.muted),
                  ),
                  child: Text(
                    _values[i].isEmpty ? 'Pick a date' : _values[i],
                    style: TextStyle(fontSize: 15, color: _values[i].isEmpty ? p.muted : p.ink, fontFeatures: _tabular),
                  ),
                ),
              ),
            ),
            _ => Semantics(
              label: f.label,
              child: TextField(
                controller: _inputs[i],
                enabled: open,
                onChanged: (v) => _set(i, v),
                maxLength: 400,
                minLines: 1,
                maxLines: f.type == 'number' ? 1 : 4,
                textCapitalization: TextCapitalization.sentences,
                keyboardType: f.type == 'number'
                    ? const TextInputType.numberWithOptions(decimal: true, signed: true)
                    : null,
                inputFormatters: [if (f.type == 'number') FilteringTextInputFormatter.allow(RegExp(r'[-\d.,]'))],
                style: const TextStyle(fontSize: 15, fontFeatures: _tabular),
                decoration: const InputDecoration(counterText: ''),
              ),
            ),
          },
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _pad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, f) in widget.fields.indexed) ...[if (i > 0) const SizedBox(height: 14), field(i, f)],
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: widget.answer == null
                ? AiPill(label: 'Send', filled: true, onTap: open && ready ? _send : null)
                : Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'Sent',
                      style: TextStyle(color: p.muted, fontWeight: FontWeight.w600),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

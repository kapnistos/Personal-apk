import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../core/format.dart';
import '../../core/theme.dart';

/// How far back a balance chart looks.
enum ChartPeriod {
  month('1M', 30),
  quarter('3M', 91),
  half('6M', 182),
  year('1Y', 365),
  all('All', null);

  const ChartPeriod(this.label, this.days);
  final String label;

  /// Days shown, or null for everything there is.
  final int? days;

  String get spoken => switch (this) {
    ChartPeriod.month => 'past month',
    ChartPeriod.quarter => 'past 3 months',
    ChartPeriod.half => 'past 6 months',
    ChartPeriod.year => 'past year',
    ChartPeriod.all => 'all time',
  };
}

/// 1M / 3M / 6M / 1Y / All as small chips.
class PeriodChips extends StatelessWidget {
  const PeriodChips({super.key, required this.value, required this.onChanged});
  final ChartPeriod value;
  final ValueChanged<ChartPeriod> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Row(
      children: [
        for (final x in ChartPeriod.values)
          Expanded(
            child: Semantics(
              button: true,
              selected: x == value,
              label: x.spoken,
              excludeSemantics: true,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => onChanged(x),
                child: Container(
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: x == value ? p.raised : null,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    x.label,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: x == value ? FontWeight.w600 : FontWeight.w500,
                      color: x == value ? p.ink : p.muted,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// A line (or stacked areas) over days, read by touch: drag a finger along it to see the value on
/// each day. Layers are stacked bottom to top; the top edge is their total.
class BalanceChart extends StatefulWidget {
  const BalanceChart({
    super.key,
    required this.from,
    required this.layers,
    required this.colors,
    required this.currency,
    this.caption,
    this.layerNames,
    this.height = 180,
  });

  /// The day of the first value.
  final DateTime from;
  final List<List<int>> layers;
  final List<Color> colors;
  final String currency;

  /// Shown above the chart when it is not being touched.
  final Widget? caption;

  /// Names of the layers, for the readout when there is more than one.
  final List<String>? layerNames;
  final double height;

  @override
  State<BalanceChart> createState() => _BalanceChartState();
}

class _BalanceChartState extends State<BalanceChart> {
  final _selected = ValueNotifier<int?>(null);
  late List<int> _totals;

  @override
  void initState() {
    super.initState();
    _totals = _sum(widget.layers);
  }

  @override
  void didUpdateWidget(BalanceChart old) {
    super.didUpdateWidget(old);
    if (!identical(old.layers, widget.layers)) {
      _totals = _sum(widget.layers);
      _selected.value = null;
    }
  }

  @override
  void dispose() {
    _selected.dispose();
    super.dispose();
  }

  static List<int> _sum(List<List<int>> layers) {
    if (layers.isEmpty) return const [];
    final n = layers.first.length;
    return List<int>.generate(n, (i) {
      var t = 0;
      for (final l in layers) {
        t += i < l.length ? l[i] : 0;
      }
      return t;
    });
  }

  int get _count => _totals.length;

  void _pick(Offset local, double width) {
    if (_count == 0 || width <= 0) return;
    final i = _count == 1 ? 0 : (local.dx / width * (_count - 1)).round().clamp(0, _count - 1);
    if (_selected.value != i) _selected.value = i;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final days = _count;
    final last = DateTime(widget.from.year, widget.from.month, widget.from.day + math.max(0, days - 1));
    final sameYear = widget.from.year == last.year && last.year == DateTime.now().year;
    final fmt = DateFormat(sameYear ? 'd MMM' : 'd MMM y');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 40,
          child: ValueListenableBuilder<int?>(
            valueListenable: _selected,
            builder: (context, i, _) {
              if (i == null || i >= days) return Align(alignment: Alignment.centerLeft, child: widget.caption);
              final d = DateTime(widget.from.year, widget.from.month, widget.from.day + i);
              final names = widget.layerNames;
              final split = names != null && widget.layers.length > 1
                  ? [
                      for (var l = 0; l < widget.layers.length; l++)
                        '${names[l]} ${money(widget.layers[l][i], widget.currency)}',
                    ].join(' · ')
                  : null;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '${DateFormat('EEE d MMM y').format(d)}  ${money(_totals[i], widget.currency)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: p.ink,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (split != null)
                    Text(
                      split,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: p.muted),
                    ),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 6),
        LayoutBuilder(
          builder: (context, c) => Semantics(
            label: days == 0
                ? 'No history yet'
                : 'Chart from ${fmt.format(widget.from)} to ${fmt.format(last)}, '
                      'now ${money(_totals.last, widget.currency)}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => _pick(d.localPosition, c.maxWidth),
              onTapUp: (_) => _selected.value = null,
              onHorizontalDragStart: (d) => _pick(d.localPosition, c.maxWidth),
              onHorizontalDragUpdate: (d) => _pick(d.localPosition, c.maxWidth),
              onHorizontalDragEnd: (_) => _selected.value = null,
              onHorizontalDragCancel: () => _selected.value = null,
              child: RepaintBoundary(
                child: Semantics(
                  label: 'Balance chart over time. Touch and drag to read a value.',
                  image: true,
                  child: CustomPaint(
                    size: Size(c.maxWidth, widget.height),
                    painter: _ChartPainter(
                      layers: widget.layers,
                      totals: _totals,
                      colors: widget.colors,
                      selected: _selected,
                      grid: p.line,
                      ink: p.ink,
                      muted: p.muted,
                      surface: p.surface,
                      currency: widget.currency,
                      hidden: hideMoneyAmounts,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (days > 1) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Text(fmt.format(widget.from), style: TextStyle(fontSize: 12.5, color: p.muted)),
              const Spacer(),
              Text(fmt.format(last), style: TextStyle(fontSize: 12.5, color: p.muted)),
            ],
          ),
        ],
      ],
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({
    required this.layers,
    required this.totals,
    required this.colors,
    required this.selected,
    required this.grid,
    required this.ink,
    required this.muted,
    required this.surface,
    required this.currency,
    required this.hidden,
  }) : super(repaint: selected);

  final List<List<int>> layers;
  final List<int> totals;
  final List<Color> colors;
  final ValueNotifier<int?> selected;
  final Color grid;
  final Color ink;
  final Color muted;
  final Color surface;
  final String currency;

  /// The chart keeps its picture between builds, so hiding amounts has to redraw the labels in it.
  final bool hidden;

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final f in const [0.0, 0.5, 1.0]) {
      final y = 8 + (size.height - 16) * f;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }
    final n = totals.length;
    if (n == 0) return;
    var lo = totals.reduce(math.min);
    var hi = totals.reduce(math.max);
    // Stacked areas start from zero so each band's height means something.
    if (layers.length > 1 && lo > 0) lo = 0;
    if (hi == lo) {
      hi += 100;
      lo -= 100;
    }
    final top = 8.0;
    final h = size.height - 16;
    double x(int i) => n == 1 ? size.width / 2 : size.width * i / (n - 1);
    double y(num v) => top + h * (1 - (v - lo) / (hi - lo));

    var base = List<int>.filled(n, 0);
    final stacked = layers.length > 1;
    for (var l = 0; l < layers.length; l++) {
      final layer = layers[l];
      final topVals = List<int>.generate(n, (i) => base[i] + (i < layer.length ? layer[i] : 0));
      final color = colors[l % colors.length];
      final area = Path()..moveTo(x(0), y(topVals[0]));
      for (var i = 1; i < n; i++) {
        area.lineTo(x(i), y(topVals[i]));
      }
      if (stacked && l > 0) {
        for (var i = n - 1; i >= 0; i--) {
          area.lineTo(x(i), y(base[i]));
        }
      } else {
        area
          ..lineTo(x(n - 1), size.height)
          ..lineTo(x(0), size.height);
      }
      area.close();
      canvas.drawPath(area, Paint()..color = color.withValues(alpha: stacked ? 0.28 : 0.12));
      final line = Path()..moveTo(x(0), y(topVals[0]));
      for (var i = 1; i < n; i++) {
        line.lineTo(x(i), y(topVals[i]));
      }
      canvas.drawPath(
        line,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round,
      );
      base = topVals;
    }

    // Highest and lowest, small, in the corner.
    void label(String text, double atY) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(fontSize: 11, color: muted, fontFamily: 'Inter'),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: size.width);
      final r = Rect.fromLTWH(size.width - tp.width - 4, atY, tp.width + 4, tp.height);
      canvas.drawRect(r, Paint()..color = surface.withValues(alpha: 0.8));
      tp.paint(canvas, Offset(size.width - tp.width - 2, atY));
    }

    label(_short(hi), top + 1);
    label(_short(lo), top + h - 14);

    final s = selected.value;
    if (s != null && s < n) {
      canvas.drawLine(
        Offset(x(s), 0),
        Offset(x(s), size.height),
        Paint()
          ..color = muted
          ..strokeWidth = 1,
      );
      final dot = Offset(x(s), y(totals[s]));
      canvas.drawCircle(dot, 5.5, Paint()..color = surface);
      canvas.drawCircle(dot, 4, Paint()..color = colors.last);
    }
  }

  String _short(int cents) {
    if (hidden) return '••••';
    final f = NumberFormat.compactSimpleCurrency(name: currency);
    return f.format(cents / 100);
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      !identical(old.layers, layers) ||
      !identical(old.totals, totals) ||
      old.hidden != hidden ||
      old.currency != currency ||
      old.grid != grid ||
      old.ink != ink ||
      old.surface != surface ||
      old.colors != colors;
}

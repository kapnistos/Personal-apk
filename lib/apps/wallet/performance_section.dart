import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../core/finance/returns.dart';
import '../../core/format.dart';
import '../../core/motion.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'broker_section.dart';
import 'holding_page.dart';

/// Colours for allocation slices, in order of size. Close to the Spread bar's.
const sliceColors = [
  Color(0xFF3A78C9),
  Color(0xFF6650AE),
  Color(0xFF2D8C9E),
  Color(0xFFCF9418),
  Color(0xFF1F7A5A),
  Color(0xFF8A5A44),
];

/// "€12.8K", for chart labels.
String compactMoney(int cents, String currency) =>
    hideMoneyAmounts ? '••••' : NumberFormat.compactSimpleCurrency(name: currency).format(cents / 100);

/// "+4.2%" or "−1.0%".
String percent(double share, {int digits = 1}) =>
    '${share >= 0 ? '+' : '−'}${(share.abs() * 100).toStringAsFixed(digits)}%';

enum _Split {
  holding('Holding'),
  currency('Currency'),
  type('Type');

  const _Split(this.label);
  final String label;
}

/// How the Trading 212 account has done: time-weighted return for a period, value against money
/// put in, where the growth came from, dividends month by month and how the money is spread.
/// Everything shown is worked out once per sync by [BrokerData]; building only lays it out.
class PerformanceSection extends StatefulWidget {
  const PerformanceSection({super.key, required this.data, required this.currency});
  final BrokerData data;
  final String currency;

  @override
  State<PerformanceSection> createState() => _PerformanceSectionState();
}

class _PerformanceSectionState extends State<PerformanceSection> {
  ReturnPeriod _period = ReturnPeriod.year;
  _Split _split = _Split.holding;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final data = widget.data;
    final cur = data.snapshot?.currency ?? widget.currency;
    final ret = data.returnFor(_period);
    final divs = data.dividends;
    final allocation = switch (_split) {
      _Split.holding => topSlices(allocationByAsset(data.positions), 6),
      _Split.currency => topSlices(allocationByCurrency(data.positions), 6),
      _Split.type => allocationByType(data.positions),
    };

    return GroupSection(
      title: 'Performance',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Segmented<ReturnPeriod>(
              values: ReturnPeriod.values,
              value: _period,
              label: (x) => x.label,
              onChanged: (v) => setState(() => _period = v),
            ),
            const SizedBox(height: 14),
            _Headline(ret: ret, firstSync: data.valueHistory.firstSync, currency: cur),
            const SizedBox(height: 12),
            ValueLineChart(points: ret.points, baseline: ret.netDeposits, currency: cur),
            const SizedBox(height: 20),
            const SubHeading('Put in and growth'),
            GrowthBlock(split: data.growth, currency: cur),
            if (!divs.isEmpty) ...[
              const SizedBox(height: 20),
              SubHeading(
                'Dividends, last 12 months',
                trailing: Text(
                  money(divs.trailing12, cur),
                  style: TextStyle(fontWeight: FontWeight.w600, color: p.ink),
                ),
              ),
              DividendBars(income: divs, currency: cur),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DividendsPage())),
                  child: const Text('All dividends'),
                ),
              ),
            ],
            if (data.positions.isNotEmpty) ...[
              SizedBox(height: divs.isEmpty ? 20 : 8),
              const SubHeading('Where it sits'),
              Segmented<_Split>(
                values: _Split.values,
                value: _split,
                label: (x) => x.label,
                onChanged: (v) => setState(() => _split = v),
              ),
              const SizedBox(height: 14),
              AllocationDonut(slices: allocation, currency: cur),
            ],
          ],
        ),
      ),
    );
  }
}

/// A small muted heading inside a card, with an optional figure on the right.
class SubHeading extends StatelessWidget {
  const SubHeading(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.muted),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A row of equal choices, the chosen one raised. Used for periods and splits.
class Segmented<T> extends StatelessWidget {
  const Segmented({super.key, required this.values, required this.value, required this.label, required this.onChanged});
  final List<T> values;
  final T value;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(10)),
      child: Row(
        children: [
          for (final x in values)
            Expanded(
              child: Semantics(
                selected: x == value,
                button: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onChanged(x),
                  child: AnimatedContainer(
                    duration: Motion.press,
                    curve: Motion.out,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: x == value ? p.surface : Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                      border: x == value ? Border.all(color: p.line) : null,
                    ),
                    child: Text(
                      label(x),
                      maxLines: 1,
                      overflow: TextOverflow.fade,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: x == value ? FontWeight.w600 : FontWeight.w500,
                        color: x == value ? p.ink : p.muted,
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
}

class _Headline extends StatelessWidget {
  const _Headline({required this.ret, required this.firstSync, required this.currency});
  final PeriodReturn ret;
  final DateTime? firstSync;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final twr = ret.twr;
    final fmt = DateFormat('d MMM yyyy');
    final from = ret.from, to = ret.to;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.end,
          spacing: 10,
          children: [
            Text(
              twr == null ? '–' : percent(twr),
              style: TextStyle(
                fontFamily: 'Inter',
                fontSize: 32,
                fontWeight: FontWeight.w500,
                letterSpacing: -0.5,
                height: 1.1,
                color: twr == null ? p.muted : (twr < 0 ? p.danger : p.ink),
              ),
            ),
            if (twr != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '${money(ret.gainCents, currency, signed: true)} gain',
                  style: TextStyle(color: ret.gainCents < 0 ? p.danger : p.positive, fontSize: 14),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          twr == null
              ? 'A return shows once there are two days to compare. Each sync adds one.'
              : 'Time-weighted, ${fmt.format(from!)} to ${fmt.format(to!)}. Deposits and withdrawals left out.',
          style: TextStyle(color: p.muted, fontSize: 13),
        ),
        if (ret.approximate && firstSync != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Approximate before ${fmt.format(firstSync!)}, the first sync: rebuilt month by month from trade prices.',
              style: TextStyle(color: p.muted, fontSize: 13, fontStyle: FontStyle.italic),
            ),
          ),
      ],
    );
  }
}

/// Value over time as a line, with a second series (net deposits, or cost) as a dashed step line.
/// Touch or drag along it to read a day; the reading stays until the data changes.
class ValueLineChart extends StatefulWidget {
  const ValueLineChart({
    super.key,
    required this.points,
    this.baseline,
    required this.currency,
    this.valueLabel = 'Value',
    this.baselineLabel = 'Put in, net',
    this.height = 132,
  });
  final List<ValuePoint> points;

  /// Aligned with [points].
  final List<int>? baseline;
  final String currency;
  final String valueLabel;
  final String baselineLabel;
  final double height;

  @override
  State<ValueLineChart> createState() => _ValueLineChartState();
}

class _ValueLineChartState extends State<ValueLineChart> {
  int? _sel;
  late List<ValuePoint> _pts;
  late List<int>? _base;

  /// Each point's place along the x axis, 0–1, spaced by real time.
  late List<double> _x;
  late List<int> _values;
  late List<bool> _approx;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void didUpdateWidget(ValueLineChart old) {
    super.didUpdateWidget(old);
    if (old.points != widget.points || old.baseline != widget.baseline) {
      _sel = null;
      _prepare();
    }
  }

  void _prepare() {
    // A rebuilt history opens on an empty account the day before the first deposit; the line starts
    // where there was money instead, so the rest is not squeezed against the top.
    final all = widget.points, base = widget.baseline;
    var skip = 0;
    while (skip < all.length - 1 && all[skip].cents == 0 && (base == null || base[skip] == 0)) {
      skip++;
    }
    _pts = all.sublist(skip);
    _base = base?.sublist(skip);
    final span = _pts.length < 2 ? 1 : math.max(1, daysBetween(_pts.first.day, _pts.last.day));
    _x = [for (final p in _pts) _pts.length < 2 ? 0.5 : daysBetween(_pts.first.day, p.day) / span];
    _values = [for (final p in _pts) p.cents];
    _approx = [for (final p in _pts) p.approximate];
  }

  void _pick(double dx, double width) {
    if (_pts.isEmpty || width <= 0) return;
    final f = (dx / width).clamp(0.0, 1.0);
    var best = 0;
    for (var i = 1; i < _x.length; i++) {
      if ((_x[i] - f).abs() < (_x[best] - f).abs()) best = i;
    }
    if (best != _sel) setState(() => _sel = best);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    if (_pts.isEmpty) return const SizedBox.shrink();
    final small = TextStyle(color: p.muted, fontSize: 12);
    final i = _sel ?? _pts.length - 1;
    final at = _pts[i];
    final fmt = DateFormat('d MMM yyyy');
    final short = DateFormat('d MMM yy');
    Widget key(Color c, String label, {bool dashed = false}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (dashed)
          for (var k = 0; k < 3; k++)
            Container(width: 4, height: 1.5, margin: const EdgeInsets.only(right: 2), color: c)
        else
          Container(width: 14, height: 2.5, color: c),
        const SizedBox(width: 6),
        Text(label, style: small),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The reading: the touched day, or the latest when nothing is touched.
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                '${fmt.format(at.day)}${at.approximate ? ', approx.' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: small.copyWith(fontSize: 13),
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  money(at.cents, widget.currency),
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.ink),
                ),
                if (_base != null) Text('${widget.baselineLabel} ${money(_base![i], widget.currency)}', style: small),
              ],
            ),
          ],
        ),
        const SizedBox(height: 6),
        LayoutBuilder(
          builder: (context, c) => Semantics(
            label:
                '${widget.valueLabel} from ${money(_pts.first.cents, widget.currency)} to '
                '${money(_pts.last.cents, widget.currency)}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => _pick(d.localPosition.dx, c.maxWidth),
              onHorizontalDragStart: (d) => _pick(d.localPosition.dx, c.maxWidth),
              onHorizontalDragUpdate: (d) => _pick(d.localPosition.dx, c.maxWidth),
              child: SizedBox(
                height: widget.height,
                width: c.maxWidth,
                child: Semantics(
                  label: 'Chart of the value of your investments over time. Touch and drag to read a value.',
                  image: true,
                  child: CustomPaint(
                    painter: ValueLinePainter(
                      x: _x,
                      values: _values,
                      baseline: _base,
                      approximate: _approx,
                      selected: _sel,
                      line: p.accent,
                      faint: p.accent.withValues(alpha: 0.4),
                      deposit: p.muted,
                      grid: p.line,
                      ink: p.ink,
                      label: small,
                      hidden: hideMoneyAmounts,
                      format: (v) => compactMoney(v, widget.currency),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Text(short.format(_pts.first.day), style: small),
            const Spacer(),
            if (_pts.length > 1) Text(short.format(_pts.last.day), style: small),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 14,
          runSpacing: 4,
          children: [
            key(p.accent, widget.valueLabel),
            if (_base != null) key(p.muted, widget.baselineLabel, dashed: true),
          ],
        ),
      ],
    );
  }
}

/// Draws [values] as a line over [x] (0–1), with [baseline] as a dashed step line under it. The part
/// rebuilt from trades is drawn fainter. A selected point gets a guide and a dot.
class ValueLinePainter extends CustomPainter {
  ValueLinePainter({
    required this.x,
    required this.values,
    required this.baseline,
    required this.approximate,
    required this.selected,
    required this.line,
    required this.faint,
    required this.deposit,
    required this.grid,
    required this.ink,
    required this.label,
    required this.format,
    this.hidden = false,
  });
  final List<double> x;
  final List<int> values;
  final List<int>? baseline;
  final List<bool> approximate;
  final int? selected;
  final Color line;
  final Color faint;
  final Color deposit;
  final Color grid;
  final Color ink;
  final TextStyle label;
  final String Function(int cents) format;

  /// Whether [format] masks amounts, so the label is drawn again when that changes.
  final bool hidden;

  @override
  void paint(Canvas canvas, Size size) {
    final n = values.length;
    if (n == 0 || size.width <= 0) return;
    const top = 16.0, bottom = 4.0;
    final all = [...values, ...?baseline];
    var lo = all.reduce(math.min).toDouble(), hi = all.reduce(math.max).toDouble();
    if (hi - lo < 1) {
      hi += math.max(hi.abs() * 0.05, 100);
      lo -= math.max(lo.abs() * 0.05, 100);
    }
    final pad = (hi - lo) * 0.08;
    lo = math.max(0, lo - pad);
    hi += pad;
    double px(int i) => size.width * x[i];
    double py(num v) => top + (size.height - top - bottom) * (1 - (v - lo) / (hi - lo));

    // Top and bottom of the scale, with the top value written above its line.
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, py(hi)), Offset(size.width, py(hi)), gridPaint);
    canvas.drawLine(Offset(0, size.height - bottom), Offset(size.width, size.height - bottom), gridPaint);
    final tp = TextPainter(
      text: TextSpan(
        text: format(hi.round()),
        style: label.copyWith(fontSize: 11, fontFamily: 'Inter'),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(size.width - tp.width, py(hi) - tp.height - 1));

    if (n == 1) {
      canvas.drawCircle(Offset(px(0), py(values[0])), 3.5, Paint()..color = line);
      return;
    }

    final base = baseline;
    if (base != null) {
      // Flat between points, stepping where money came in or went out.
      final dep = Path()..moveTo(px(0), py(base[0]));
      for (var i = 1; i < n; i++) {
        dep
          ..lineTo(px(i), py(base[i - 1]))
          ..lineTo(px(i), py(base[i]));
      }
      final dash = Paint()
        ..color = deposit
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2;
      for (final m in dep.computeMetrics()) {
        for (var at = 0.0; at < m.length; at += 7) {
          canvas.drawPath(m.extractPath(at, math.min(at + 4, m.length)), dash);
        }
      }
    }

    // One stroke per run of approximate or reported points, so the colour changes once.
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    var start = 0;
    for (var i = 1; i <= n; i++) {
      if (i < n && approximate[i] == approximate[start]) continue;
      final path = Path()..moveTo(px(start), py(values[start]));
      for (var k = start + 1; k < math.min(i + 1, n); k++) {
        path.lineTo(px(k), py(values[k]));
      }
      canvas.drawPath(path, stroke..color = approximate[start] ? faint : line);
      start = i;
    }

    final s = selected;
    if (s != null && s < n) {
      canvas.drawLine(
        Offset(px(s), top),
        Offset(px(s), size.height - bottom),
        Paint()
          ..color = ink.withValues(alpha: 0.35)
          ..strokeWidth = 1,
      );
      canvas.drawCircle(Offset(px(s), py(values[s])), 4.5, Paint()..color = line);
      if (base != null) canvas.drawCircle(Offset(px(s), py(base[s])), 3, Paint()..color = deposit);
    } else {
      canvas.drawCircle(Offset(px(n - 1), py(values[n - 1])), 3, Paint()..color = line);
    }
  }

  @override
  bool shouldRepaint(ValueLinePainter old) =>
      old.values != values ||
      old.hidden != hidden ||
      old.baseline != baseline ||
      old.selected != selected ||
      old.line != line ||
      old.x != x ||
      old.grid != grid;
}

/// Put in against worth now, and the parts the growth is made of.
class GrowthBlock extends StatelessWidget {
  const GrowthBlock({super.key, required this.split, required this.currency});
  final GrowthSplit split;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final g = split.growth;
    final put = math.max(0, split.netDeposits);
    Widget stat(String label, String value, {Color? color, CrossAxisAlignment align = CrossAxisAlignment.start}) =>
        Expanded(
          child: Column(
            crossAxisAlignment: align,
            children: [
              Text(label, style: TextStyle(color: p.muted, fontSize: 13)),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  value,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500, color: color ?? p.ink),
                ),
              ),
            ],
          ),
        );
    final parts = [
      ('Price gains, still held', split.unrealised),
      ('Gains taken on sales', split.realised),
      ('Dividends', split.dividends),
      ('Interest on cash', split.interest),
      ('Fees and taxes', split.fees),
      ('Currency and other', split.other),
    ].where((x) => x.$2 != 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            stat('Put in, net', money(split.netDeposits, currency)),
            stat('Worth now', money(split.valueCents, currency)),
            stat(
              'Growth',
              money(g, currency, signed: true),
              color: g < 0 ? p.danger : p.positive,
              align: CrossAxisAlignment.end,
            ),
          ],
        ),
        if (put > 0 && split.valueCents > 0) ...[
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(
              height: 8,
              child: Row(
                children: [
                  Expanded(
                    flex: math.min(put, split.valueCents),
                    child: Container(color: p.muted.withValues(alpha: 0.45)),
                  ),
                  if (g > 0)
                    Expanded(
                      flex: g,
                      child: Container(color: p.positive),
                    ),
                  if (g < 0)
                    Expanded(
                      flex: -g,
                      child: Container(color: p.danger.withValues(alpha: 0.7)),
                    ),
                ],
              ),
            ),
          ),
        ],
        if (parts.isNotEmpty) const SizedBox(height: 8),
        for (final (label, cents) in parts)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Expanded(
                  child: Text(label, style: TextStyle(color: p.muted, fontSize: 14)),
                ),
                Text(
                  money(cents, currency, signed: true),
                  style: TextStyle(fontSize: 14, color: cents < 0 ? p.danger : p.ink),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Twelve months of dividends as bars. Tap a bar to read it.
class DividendBars extends StatefulWidget {
  const DividendBars({super.key, required this.income, required this.currency, this.height = 52});
  final DividendIncome income;
  final String currency;
  final double height;

  @override
  State<DividendBars> createState() => _DividendBarsState();
}

class _DividendBarsState extends State<DividendBars> {
  int? _sel;
  late List<(DateTime, int)> _months;
  late int _best;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void didUpdateWidget(DividendBars old) {
    super.didUpdateWidget(old);
    if (old.income != widget.income) _prepare();
  }

  void _prepare() {
    _months = widget.income.lastMonths(DateTime.now());
    _best = _months.fold(0, (a, m) => math.max(a, m.$2));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final letter = DateFormat('MMMMM');
    final sel = _sel;
    final h = widget.height;
    return Semantics(
      label: 'Dividends by month, most ${money(_best, widget.currency)}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            sel == null
                ? 'Tap a month to read it'
                : '${DateFormat('MMMM yyyy').format(_months[sel].$1)}: ${money(_months[sel].$2, widget.currency)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: sel == null ? p.muted : p.ink),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: h,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final (i, (_, cents)) in _months.indexed)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _sel = _sel == i ? null : i),
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Container(
                          width: 10,
                          height: cents <= 0 || _best == 0 ? 2 : math.max(3, h * cents / _best),
                          decoration: BoxDecoration(
                            color: cents <= 0
                                ? p.line
                                : (sel == null || sel == i ? p.positive : p.positive.withValues(alpha: 0.4)),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              for (final (i, (m, _)) in _months.indexed)
                Expanded(
                  child: Text(
                    letter.format(m),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 11, color: i == sel ? p.ink : p.muted),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A ring split into [slices] with a legend beside it.
class AllocationDonut extends StatelessWidget {
  const AllocationDonut({super.key, required this.slices, required this.currency});
  final List<Slice> slices;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    if (slices.isEmpty) return const SizedBox.shrink();
    final colors = [
      for (final (i, s) in slices.indexed) s.label == 'Other' ? p.muted : sliceColors[i % sliceColors.length],
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox.square(
          dimension: 92,
          child: Semantics(
            label: 'Donut chart of how your investments are split. The split is also listed beside it.',
            image: true,
            child: CustomPaint(
              painter: _DonutPainter(shares: [for (final s in slices) s.share], colors: colors, track: p.raised),
            ),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, s) in slices.indexed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      CircleAvatar(radius: 4.5, backgroundColor: colors[i]),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          s.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 14),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text('${(s.share * 100).round()}%', style: TextStyle(fontSize: 14, color: p.muted)),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DonutPainter extends CustomPainter {
  _DonutPainter({required this.shares, required this.colors, required this.track});
  final List<double> shares;
  final List<Color> colors;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 14.0;
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: size.shortestSide / 2 - stroke / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    canvas.drawArc(rect, 0, math.pi * 2, false, paint..color = track);
    final gap = shares.length > 1 ? 0.03 : 0.0;
    var start = -math.pi / 2;
    for (final (i, s) in shares.indexed) {
      final sweep = s * math.pi * 2;
      if (sweep > gap) canvas.drawArc(rect, start + gap / 2, sweep - gap, false, paint..color = colors[i]);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_DonutPainter old) => old.shares != shares || old.colors != colors || old.track != track;
}

/// Every dividend: by month and year, the last twelve months, yield on cost and per holding.
class DividendsPage extends StatefulWidget {
  const DividendsPage({super.key});

  @override
  State<DividendsPage> createState() => _DividendsPageState();
}

class _DividendsPageState extends State<DividendsPage> {
  Stream<BrokerData>? _stream;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Dividends')),
    body: StreamBuilder<BrokerData>(
      stream: _stream ??= BrokerData.watch(context.db),
      builder: (context, snap) {
        final data = snap.data;
        if (data == null) return const SizedBox.shrink();
        return _DividendsBody(data: data, currency: data.snapshot?.currency ?? context.settings.currency);
      },
    ),
  );
}

class _DividendsBody extends StatelessWidget {
  const _DividendsBody({required this.data, required this.currency});
  final BrokerData data;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final inc = data.dividends;
    final cur = currency;
    if (inc.isEmpty) {
      return const EmptyState(
        icon: Icons.payments_outlined,
        title: 'No dividends yet',
        message: 'Payments from your holdings show here after a sync.',
      );
    }
    final cost = data.costCents;
    final value = data.valueCents;
    final thisYear = inc.byYear[DateTime.now().year] ?? 0;
    final bestYear = inc.years.fold(0, (a, y) => math.max(a, y.$2));
    final fmt = DateFormat('d MMM yyyy');
    Widget stat(String label, String v) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(color: p.muted, fontSize: 13)),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              v,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500, color: p.ink),
            ),
          ),
        ],
      ),
    );
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 8, 16, 32 + MediaQuery.paddingOf(context).bottom),
      children: [
        ContentWidth(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Last 12 months', style: TextStyle(color: p.muted, fontSize: 14)),
                const SizedBox(height: 2),
                Text(
                  money(inc.trailing12, cur),
                  style: TextStyle(fontFamily: 'Inter', fontSize: 34, fontWeight: FontWeight.w500, color: p.ink),
                ),
                Text(
                  'About ${money((inc.trailing12 / 12).round(), cur)} a month',
                  style: TextStyle(color: p.muted, fontSize: 14),
                ),
                const SizedBox(height: 14),
                Row(children: [stat('This year', money(thisYear, cur)), stat('All time', money(inc.total, cur))]),
                const SizedBox(height: 12),
                Row(
                  children: [
                    stat('Yield on cost', cost > 0 ? '${(inc.trailing12 / cost * 100).toStringAsFixed(2)}%' : '–'),
                    stat(
                      'Yield at today\'s value',
                      value > 0 ? '${(inc.trailing12 / value * 100).toStringAsFixed(2)}%' : '–',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        ContentWidth(
          child: GroupSection(
            title: 'By month',
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: DividendBars(income: inc, currency: cur, height: 72),
            ),
          ),
        ),
        const SizedBox(height: 16),
        ContentWidth(
          child: GroupSection(
            title: 'By year',
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                children: [
                  for (final (y, cents) in inc.years)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        children: [
                          SizedBox(width: 44, child: Text('$y', style: const TextStyle(fontSize: 14))),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: FractionallySizedBox(
                                widthFactor: bestYear == 0 ? 0 : math.max(0.02, cents / bestYear),
                                child: Container(
                                  height: 8,
                                  decoration: BoxDecoration(color: p.positive, borderRadius: BorderRadius.circular(3)),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(money(cents, cur), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        ContentWidth(
          child: GroupSection(
            title: 'By holding',
            indent: 16,
            children: [
              for (final h in data.dividendsPerHolding)
                Press(
                  enabled: data.position(h.ticker) != null,
                  child: ListTile(
                    onTap: data.position(h.ticker) == null ? null : () => openHolding(context, h.ticker),
                    title: Text(h.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [
                        'Last 12 months ${money(h.trailing12, cur)}',
                        if (h.yieldOnCost != null) '${(h.yieldOnCost! * 100).toStringAsFixed(2)}% on cost',
                        if (h.costCents == 0) 'no longer held',
                      ].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.muted, fontSize: 13),
                    ),
                    trailing: Text(money(h.total, cur), style: const TextStyle(fontWeight: FontWeight.w500)),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        ContentWidth(
          child: GroupSection(
            title: 'Payments',
            indent: 16,
            children: [
              for (final a in inc.payments.take(60))
                ListTile(
                  dense: true,
                  title: Text(
                    data.position(a.ticker) == null
                        ? (a.name.isNotEmpty ? a.name : shortTicker(a.ticker))
                        : positionName(data.position(a.ticker)!),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15),
                  ),
                  subtitle: Text(fmt.format(dayOf(a.date)), style: TextStyle(color: p.muted, fontSize: 13)),
                  trailing: Text(
                    money(a.amountCents, cur, signed: true),
                    style: TextStyle(color: p.positive, fontWeight: FontWeight.w500),
                  ),
                ),
            ],
          ),
        ),
        if (inc.payments.length > 60)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('The latest 60 payments.', style: TextStyle(color: p.muted, fontSize: 13)),
          ),
      ],
    );
  }
}

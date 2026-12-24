import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../core/db/database.dart';
import '../../core/finance/spending_insights.dart';
import '../../core/finance/own_transfers.dart';
import '../../core/finance/your_share.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'category_page.dart';
import 'merchant_page.dart';
import 'month_bar.dart';
import 'wallet_page.dart' show EntryTile, editEntry;

/// Where the money went in a month: the pace against last month, categories, a calendar of
/// daily spending, weekdays, merchants, the biggest purchases and what stands out.
/// Everything is worked out once when the entries change, never while drawing.
class InsightsPage extends StatefulWidget {
  const InsightsPage({super.key, this.month});

  /// The month to open on; the running month when null.
  final DateTime? month;

  @override
  State<InsightsPage> createState() => _InsightsPageState();
}

class _InsightsPageState extends State<InsightsPage> {
  late DateTime _month;
  StreamSubscription<List<Entry>>? _sub;
  SpendingInsights? _data;
  String _currency = 'EUR';

  @override
  void initState() {
    super.initState();
    final m = widget.month ?? DateTime.now();
    _month = DateTime(m.year, m.month);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final currency = context.settings.currency;
    if (_sub == null || currency != _currency) {
      _currency = currency;
      _listen();
    } else if (_all case final all?) {
      // Settings changed: own transfers may have been switched on or off, or found anew.
      _data = SpendingInsights.compute(all, _month, excludeIds: ownTransferIds(all), currency: currency);
    }
  }

  List<Entry>? _all;

  void _listen() {
    _sub?.cancel();
    final m = _month;
    final currency = _currency;
    // Thirteen months back: last month for the pace line, three more for "usual", the rest for merchants.
    _sub = whileShown(context, context.db.watchEntries(DateTime(m.year, m.month - 13), DateTime(m.year, m.month + 1)))
        .listen((all) {
          if (!mounted || m != _month) return;
          _all = all;
          final data = SpendingInsights.compute(all, m, excludeIds: ownTransferIds(all), currency: currency);
          setState(() => _data = data);
        });
  }

  void _go(DateTime m) {
    final next = DateTime(m.year, m.month);
    if (next == _month) return;
    setState(() {
      _month = next;
      _data = null;
      _all = null;
    });
    _listen();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final d = _data;
    final children = <Widget>[
      ContentWidth(
        child: MonthBar(month: _month, onChanged: _go, latest: DateTime(now.year, now.month)),
      ),
    ];
    if (d != null && d.month == _month) {
      if (d.isEmpty) {
        children.add(
          ContentWidth(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
              child: Text(
                'Nothing spent in ${DateFormat('MMMM y').format(_month)}.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Palette.of(context).muted),
              ),
            ),
          ),
        );
      } else {
        const gap = SizedBox(height: 22);
        children.addAll([
          const SizedBox(height: 8),
          ContentWidth(
            child: _PaceSection(data: d, currency: _currency),
          ),
          gap,
          ContentWidth(
            child: _CategorySection(data: d, currency: _currency),
          ),
          gap,
          ContentWidth(
            child: _CalendarSection(data: d, currency: _currency),
          ),
          gap,
          ContentWidth(
            child: _WeekdaySection(data: d, currency: _currency),
          ),
          if (d.merchants.isNotEmpty) ...[
            gap,
            ContentWidth(
              child: _MerchantSection(data: d, currency: _currency),
            ),
          ],
          gap,
          ContentWidth(
            child: _BiggestSection(data: d, currency: _currency),
          ),
          gap,
          ContentWidth(
            child: _WorthALookSection(data: d, currency: _currency),
          ),
        ]);
      }
    }
    return Scaffold(
      appBar: const HubBar(title: Text('Insights')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + MediaQuery.paddingOf(context).bottom),
        children: children,
      ),
    );
  }
}

void _openCategory(BuildContext context, String category, DateTime month) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => CategoryPage(category: category, month: month),
  ),
);

void _openMerchant(BuildContext context, String key, String name, DateTime month) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => MerchantPage(merchantKey: key, name: name, month: month),
  ),
);

const _tabular = [FontFeature.tabularFigures()];

// ---------------------------------------------------------------------------------------------
// This month so far

class _PaceSection extends StatelessWidget {
  const _PaceSection({required this.data, required this.currency});
  final SpendingInsights data;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final now = DateTime.now();
    final running = data.month == DateTime(now.year, now.month);
    final same = data.lastSameDay;
    final gap = data.spent - same;
    final String line;
    Color tone = p.muted;
    if (data.lastCumulative.isEmpty || data.lastCumulative.last == 0) {
      line = 'Nothing spent last month to compare with';
    } else if (gap.abs() < 100) {
      line = running ? 'Same as by this day last month' : 'Same as last month';
    } else {
      final when = running ? 'than by this day last month' : 'than last month';
      line = gap < 0 ? '${money(-gap, currency)} less $when' : '${money(gap, currency)} more $when';
      tone = gap < 0 ? p.positive : p.danger;
    }
    return GroupSection(
      title: running ? 'This month so far' : 'This month',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                money(data.spent, currency),
                maxLines: 1,
                style: const TextStyle(
                  fontFamily: 'Inter',
                  fontSize: 30,
                  fontWeight: FontWeight.w500,
                  letterSpacing: -0.5,
                  fontFeatures: _tabular,
                ),
              ),
            ),
            const SizedBox(height: 2),
            Text(line, style: TextStyle(color: tone, fontSize: 13.5)),
            const SizedBox(height: 12),
            _CumulativeChart(data: data, currency: currency),
            const SizedBox(height: 8),
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                _Legend(color: TileColors.finance, label: DateFormat.MMMM().format(data.month)),
                _Legend(
                  color: p.muted.withValues(alpha: 0.6),
                  label: DateFormat.MMMM().format(DateTime(data.month.year, data.month.month - 1)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 14,
        height: 3,
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
      ),
      const SizedBox(width: 6),
      Text(label, style: TextStyle(color: Palette.of(context).muted, fontSize: 12.5)),
    ],
  );
}

/// Running totals by day of month, this month against last; drag to read any day.
class _CumulativeChart extends StatefulWidget {
  const _CumulativeChart({required this.data, required this.currency});
  final SpendingInsights data;
  final String currency;

  @override
  State<_CumulativeChart> createState() => _CumulativeChartState();
}

class _CumulativeChartState extends State<_CumulativeChart> {
  // Only the readout and the marker follow the finger; the rest of the page stays put.
  final _day = ValueNotifier<int?>(null);

  @override
  void dispose() {
    _day.dispose();
    super.dispose();
  }

  void _touch(Offset pos, double width) {
    final n = widget.data.daysInMonth;
    _day.value = (pos.dx / width * n).floor().clamp(0, n - 1);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final d = widget.data;
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 18,
              child: ValueListenableBuilder<int?>(
                valueListenable: _day,
                builder: (context, i, _) {
                  if (i == null) {
                    return Text('Touch the chart to read a day', style: TextStyle(color: p.muted, fontSize: 12.5));
                  }
                  final date = DateTime(d.month.year, d.month.month, i + 1);
                  final cur = i < d.cumulative.length ? money(d.cumulative[i], widget.currency) : '–';
                  final last = i < d.lastCumulative.length ? money(d.lastCumulative[i], widget.currency) : '–';
                  return FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '${DateFormat('d MMM').format(date)}: $cur, last month $last',
                      maxLines: 1,
                      style: TextStyle(color: p.ink, fontSize: 12.5, fontFeatures: _tabular),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 6),
            Semantics(
              label: d.cumulative.isEmpty
                  ? 'Spending this month'
                  : 'Spending this month: ${money(d.cumulative.last, widget.currency)} so far'
                        '${d.lastCumulative.length >= d.cumulative.length ? ', last month by the same day '
                                  '${money(d.lastCumulative[d.cumulative.length - 1], widget.currency)}' : ''}',
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (e) => _touch(e.localPosition, w),
                onHorizontalDragStart: (e) => _touch(e.localPosition, w),
                onHorizontalDragUpdate: (e) => _touch(e.localPosition, w),
                child: SizedBox(
                  height: 150,
                  width: w,
                  child: ValueListenableBuilder<int?>(
                    valueListenable: _day,
                    builder: (context, i, _) => CustomPaint(
                      painter: _CumulativePainter(
                        current: d.cumulative,
                        last: d.lastCumulative,
                        days: d.daysInMonth,
                        selected: i,
                        line: TileColors.finance,
                        lastLine: p.muted.withValues(alpha: 0.6),
                        grid: p.line,
                        text: p.muted,
                        maxLabel: shortMoney(_top(d), widget.currency),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  static int _top(SpendingInsights d) {
    final a = d.cumulative.isEmpty ? 0 : d.cumulative.last;
    final b = d.lastCumulative.isEmpty ? 0 : d.lastCumulative[math.min(d.daysInMonth, d.lastCumulative.length) - 1];
    return math.max(math.max(a, b), 1);
  }
}

class _CumulativePainter extends CustomPainter {
  _CumulativePainter({
    required this.current,
    required this.last,
    required this.days,
    required this.selected,
    required this.line,
    required this.lastLine,
    required this.grid,
    required this.text,
    required this.maxLabel,
  });
  final List<int> current;
  final List<int> last;
  final int days;
  final int? selected;
  final Color line;
  final Color lastLine;
  final Color grid;
  final Color text;
  final String maxLabel;

  @override
  void paint(Canvas canvas, Size size) {
    const bottomPad = 16.0;
    const topPad = 4.0;
    final h = size.height - bottomPad;
    final lastN = math.min(last.length, days);
    var top = 1;
    if (current.isNotEmpty) top = math.max(top, current.last);
    if (lastN > 0) top = math.max(top, last[lastN - 1]);
    final yMax = top * 1.1;
    double x(int i) => days <= 1 ? 0 : size.width * i / (days - 1);
    double y(int v) => h - (h - topPad) * v / yMax;

    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var k = 0; k <= 2; k++) {
      final gy = h - (h - topPad) * k / 2;
      canvas.drawLine(Offset(0, gy), Offset(size.width, gy), gridPaint);
    }

    void tp(String s, Offset at, {bool right = false, bool above = false}) {
      final t = TextPainter(
        text: TextSpan(
          text: s,
          style: TextStyle(fontSize: 10.5, color: text, fontFamily: 'Inter'),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      t.paint(canvas, Offset(right ? at.dx - t.width : at.dx, above ? at.dy - t.height : at.dy));
    }

    tp(maxLabel, Offset(0, y(top) - 2), above: true);
    tp('1', Offset(0, h + 3));
    tp('$days', Offset(size.width, h + 3), right: true);

    Path path(List<int> vs, int n) {
      final pa = Path()..moveTo(x(0), y(vs[0]));
      for (var i = 1; i < n; i++) {
        pa.lineTo(x(i), y(vs[i]));
      }
      return pa;
    }

    if (lastN > 0) {
      canvas.drawPath(
        path(last, lastN),
        Paint()
          ..color = lastLine
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeJoin = StrokeJoin.round,
      );
    }
    if (current.isNotEmpty) {
      canvas.drawPath(
        path(current, current.length),
        Paint()
          ..color = line
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
      final end = Offset(x(current.length - 1), y(current.last));
      canvas.drawCircle(end, 4, Paint()..color = line);
    }
    final s = selected;
    if (s != null) {
      final sx = x(s);
      canvas.drawLine(
        Offset(sx, topPad),
        Offset(sx, h),
        Paint()
          ..color = text
          ..strokeWidth = 1,
      );
      if (s < current.length) canvas.drawCircle(Offset(sx, y(current[s])), 3.5, Paint()..color = line);
      if (s < lastN) canvas.drawCircle(Offset(sx, y(last[s])), 3, Paint()..color = lastLine);
    }
  }

  @override
  bool shouldRepaint(_CumulativePainter old) =>
      old.current != current ||
      old.last != last ||
      old.selected != selected ||
      old.maxLabel != maxLabel ||
      old.line != line ||
      old.text != text;
}

// ---------------------------------------------------------------------------------------------
// Categories

class _CategorySection extends StatefulWidget {
  const _CategorySection({required this.data, required this.currency});
  final SpendingInsights data;
  final String currency;

  @override
  State<_CategorySection> createState() => _CategorySectionState();
}

class _CategorySectionState extends State<_CategorySection> {
  bool _all = false;
  late List<CategoryShare> _slices;
  late List<Color> _colors;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void didUpdateWidget(_CategorySection old) {
    super.didUpdateWidget(old);
    if (old.data != widget.data) _prepare();
  }

  void _prepare() {
    _slices = widget.data.topShares();
    _colors = [for (final (i, s) in _slices.indexed) s.isRest ? const Color(0xFF9A958A) : categoryColor(s.category, i)];
  }

  String _label(CategoryShare s) {
    if (!s.isRest) return s.category;
    return _slices.any((x) => x.category == 'Other') ? 'Everything else' : 'Other';
  }

  void _tap(int i) {
    final s = _slices[i];
    if (s.isRest) {
      setState(() => _all = !_all);
    } else {
      _openCategory(context, s.category, widget.data.month);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final d = widget.data;
    final shown = _slices.where((s) => !s.isRest).length;
    final extra = _all ? d.categories.skip(shown).toList() : const <CategoryShare>[];
    Widget row(CategoryShare s, Color color, VoidCallback onTap, {bool indent = false, Widget? tail}) => InkWell(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.fromLTRB(indent ? 34 : 16, 11, 12, 11),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(_label(s), maxLines: 1, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 8),
            Text(
              '${(s.share * 100).round()}%',
              style: TextStyle(color: p.muted, fontSize: 13, fontFeatures: _tabular),
            ),
            const SizedBox(width: 10),
            Text(
              money(s.cents, widget.currency),
              style: const TextStyle(fontWeight: FontWeight.w500, fontFeatures: _tabular),
            ),
            tail ?? Icon(Icons.chevron_right_rounded, size: 20, color: p.muted),
          ],
        ),
      ),
    );
    return GroupSection(
      title: 'Categories',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: _Donut(
                slices: _slices,
                colors: _colors,
                onTap: _tap,
                centre: money(d.spent, widget.currency),
                caption: '${d.categories.length} ${d.categories.length == 1 ? 'category' : 'categories'}',
              ),
            ),
          ),
          Divider(height: 1, color: p.line),
          for (final (i, s) in _slices.indexed)
            row(
              s,
              _colors[i],
              () => _tap(i),
              tail: s.isRest
                  ? Icon(_all ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: p.muted)
                  : null,
            ),
          for (final (i, s) in extra.indexed)
            row(
              s,
              categoryColor(s.category, shown + i),
              () => _openCategory(context, s.category, d.month),
              indent: true,
            ),
        ],
      ),
    );
  }
}

class _Donut extends StatelessWidget {
  const _Donut({
    required this.slices,
    required this.colors,
    required this.onTap,
    required this.centre,
    required this.caption,
  });
  final List<CategoryShare> slices;
  final List<Color> colors;
  final ValueChanged<int> onTap;
  final String centre;
  final String caption;

  static const size = 176.0;
  static const stroke = 26.0;

  int? _hit(Offset pos) {
    const c = Offset(size / 2, size / 2);
    final v = pos - c;
    final r = v.distance;
    if (r < size / 2 - stroke - 8 || r > size / 2 + 4) return null;
    // Angle from twelve o'clock, clockwise, 0..1.
    var a = (math.atan2(v.dy, v.dx) + math.pi / 2) / (2 * math.pi);
    if (a < 0) a += 1;
    final total = slices.fold<int>(0, (s, x) => s + x.cents);
    if (total <= 0) return null;
    var acc = 0.0;
    for (final (i, s) in slices.indexed) {
      acc += s.cents / total;
      if (a <= acc) return i;
    }
    return slices.length - 1;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      label: 'Spending by category',
      child: GestureDetector(
        onTapUp: (e) {
          final i = _hit(e.localPosition);
          if (i != null) onTap(i);
        },
        child: SizedBox(
          width: size,
          height: size,
          child: Semantics(
            label: 'Donut chart of spending by category. Categories are also listed below.',
            image: true,
            child: CustomPaint(
              painter: _DonutPainter(slices: slices, colors: colors, gap: p.surface),
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: stroke + 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          centre,
                          maxLines: 1,
                          style: const TextStyle(
                            fontFamily: 'Inter',
                            fontSize: 20,
                            fontWeight: FontWeight.w500,
                            fontFeatures: _tabular,
                          ),
                        ),
                      ),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(caption, maxLines: 1, style: TextStyle(color: p.muted, fontSize: 12)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DonutPainter extends CustomPainter {
  _DonutPainter({required this.slices, required this.colors, required this.gap});
  final List<CategoryShare> slices;
  final List<Color> colors;
  final Color gap;

  @override
  void paint(Canvas canvas, Size size) {
    final total = slices.fold<int>(0, (s, x) => s + x.cents);
    if (total <= 0) return;
    const stroke = _Donut.stroke;
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: size.width / 2 - stroke / 2);
    var start = -math.pi / 2;
    for (final (i, s) in slices.indexed) {
      final sweep = 2 * math.pi * s.cents / total;
      canvas.drawArc(
        rect,
        start,
        sweep,
        false,
        Paint()
          ..color = colors[i]
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke,
      );
      start += sweep;
    }
    // Thin separators in the card colour so neighbouring slices read apart.
    if (slices.length > 1) {
      start = -math.pi / 2;
      final c = size.center(Offset.zero);
      final sep = Paint()
        ..color = gap
        ..strokeWidth = 2;
      for (final s in slices) {
        final dir = Offset(math.cos(start), math.sin(start));
        canvas.drawLine(c + dir * (size.width / 2 - stroke - 1), c + dir * (size.width / 2 + 1), sep);
        start += 2 * math.pi * s.cents / total;
      }
    }
  }

  @override
  bool shouldRepaint(_DonutPainter old) => old.slices != slices || old.colors != colors || old.gap != gap;
}

// ---------------------------------------------------------------------------------------------
// Calendar

class _CalendarSection extends StatelessWidget {
  const _CalendarSection({required this.data, required this.currency});
  final SpendingInsights data;
  final String currency;

  void _openDay(BuildContext context, int day) {
    final date = DateTime(data.month.year, data.month.month, day);
    final entries = data.onDay(day);
    showSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) {
        final p = Palette.of(context);
        final total = entries.fold<int>(0, (a, e) => a + countedCents(e));
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(0, 8, 0, 16),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                  child: Text(
                    DateFormat('EEEE d MMMM').format(date),
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 21, fontWeight: FontWeight.w500),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    entries.isEmpty ? 'Nothing spent this day' : '${money(total, currency)} spent',
                    style: TextStyle(color: p.muted),
                  ),
                ),
                for (final e in entries) EntryTile(entry: e, currency: currency),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final top = data.daily.fold<int>(0, math.max);
    final lead = data.firstWeekday;
    final cells = lead + data.daysInMonth;
    final rows = (cells / 7).ceil();
    final now = DateTime.now();
    final today = data.month == DateTime(now.year, now.month) ? now.day : null;
    const letters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
    final heat = TileColors.finance;

    Widget cell(int index) {
      final day = index - lead + 1;
      if (day < 1 || day > data.daysInMonth) return const SizedBox.shrink();
      final future = day > data.daysSoFar;
      final v = data.daily[day - 1];
      final level = top == 0 || v == 0 ? 0.0 : 0.18 + 0.72 * math.sqrt(v / top);
      final bg = future ? Colors.transparent : (v == 0 ? p.raised : heat.withValues(alpha: level));
      final fg = level > 0.55 ? textOn(heat) : (future ? p.muted.withValues(alpha: 0.6) : p.ink);
      return Padding(
        padding: const EdgeInsets.all(2),
        child: Material(
          color: bg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: day == today ? BorderSide(color: p.ink, width: 1.4) : BorderSide.none,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: future ? null : () => _openDay(context, day),
            child: Semantics(
              label: '$day, ${v == 0 ? 'nothing spent' : money(v, currency)}',
              excludeSemantics: true,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '$day',
                    style: TextStyle(fontSize: 12.5, color: fg, fontFeatures: _tabular),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return GroupSection(
      title: 'Calendar',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                for (final l in letters)
                  Expanded(
                    child: Center(
                      child: Text(l, style: TextStyle(color: p.muted, fontSize: 11.5)),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            for (var r = 0; r < rows; r++)
              Row(
                children: [
                  for (var c = 0; c < 7; c++) Expanded(child: AspectRatio(aspectRatio: 1.1, child: cell(r * 7 + c))),
                ],
              ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    data.daysSoFar == 0
                        ? ''
                        : '${data.noSpendDays} ${data.noSpendDays == 1 ? 'day' : 'days'} without spending',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.muted, fontSize: 12.5),
                  ),
                ),
                Text('Less', style: TextStyle(color: p.muted, fontSize: 11.5)),
                const SizedBox(width: 4),
                for (final a in const [0.0, 0.3, 0.6, 0.9])
                  Container(
                    width: 10,
                    height: 10,
                    margin: const EdgeInsets.symmetric(horizontal: 1.5),
                    decoration: BoxDecoration(
                      color: a == 0 ? p.raised : heat.withValues(alpha: a),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                const SizedBox(width: 4),
                Text('More', style: TextStyle(color: p.muted, fontSize: 11.5)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// By weekday

class _WeekdaySection extends StatelessWidget {
  const _WeekdaySection({required this.data, required this.currency});
  final SpendingInsights data;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final values = data.byWeekday;
    final top = values.fold<int>(0, math.max);
    const letters = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const barMax = 72.0;
    return GroupSection(
      title: 'By weekday',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 14, 8, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var i = 0; i < 7; i++)
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: 16,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          values[i] == 0 ? '' : shortMoney(values[i], currency),
                          style: TextStyle(
                            fontSize: 11,
                            color: values[i] == top ? p.ink : p.muted,
                            fontFeatures: _tabular,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Container(
                      height: top == 0 ? 3 : math.max(3, barMax * values[i] / top),
                      margin: const EdgeInsets.symmetric(horizontal: 6),
                      decoration: BoxDecoration(
                        color: values[i] == top && top > 0
                            ? TileColors.finance
                            : TileColors.finance.withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(height: 6),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(letters[i], style: TextStyle(fontSize: 11.5, color: p.muted)),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Merchants

class _MerchantSection extends StatelessWidget {
  const _MerchantSection({required this.data, required this.currency});
  final SpendingInsights data;
  final String currency;

  static const shown = 8;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final list = data.merchants.take(shown).toList();
    final top = list.isEmpty ? 1 : math.max(1, list.first.monthCents);
    return GroupSection(
      title: 'Merchants',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, s) in list.indexed) ...[
            if (i > 0) Divider(height: 1, indent: 16, color: p.line),
            InkWell(
              onTap: () => _openMerchant(context, s.key, s.name, data.month),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            s.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w500),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          money(s.monthCents, currency),
                          style: const TextStyle(fontWeight: FontWeight.w500, fontFeatures: _tabular),
                        ),
                        Icon(Icons.chevron_right_rounded, size: 20, color: p.muted),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${s.monthCount} ${s.monthCount == 1 ? 'payment' : 'payments'} · ${s.category}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.muted, fontSize: 13),
                    ),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.only(right: 20),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: s.monthCents / top,
                          minHeight: 4,
                          backgroundColor: p.raised,
                          color: categoryColor(s.category, i),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Biggest purchases and what stands out

class _BiggestSection extends StatelessWidget {
  const _BiggestSection({required this.data, required this.currency});
  final SpendingInsights data;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return GroupSection(
      title: 'Biggest purchases',
      child: Column(
        children: [
          for (final (i, e) in data.biggest.indexed) ...[
            if (i > 0) Divider(height: 1, indent: 72, color: p.line),
            EntryTile(entry: e, currency: currency),
          ],
        ],
      ),
    );
  }
}

class _WorthALookSection extends StatelessWidget {
  const _WorthALookSection({required this.data, required this.currency});
  final SpendingInsights data;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final rows = <Widget>[];
    void add(Widget w) {
      if (rows.isNotEmpty) rows.add(Divider(height: 1, indent: 52, color: p.line));
      rows.add(w);
    }

    for (final u in data.unusual) {
      final (icon, subtitle, onTap) = switch (u.kind) {
        UnusualKind.category => (
          Icons.category_outlined,
          '${money(u.cents, currency)} this month, usually ${money(u.usualCents, currency)}',
          () => _openCategory(context, u.key, data.month),
        ),
        UnusualKind.merchant => (
          Icons.storefront_outlined,
          '${money(u.cents, currency)} this month, usually ${money(u.usualCents, currency)}',
          () => _openMerchant(context, u.key, u.label, data.month),
        ),
        UnusualKind.transaction => (
          Icons.receipt_long_outlined,
          '${money(u.cents, currency)} on ${DateFormat('d MMM').format(u.entry!.date)}, usually about ${money(u.usualCents, currency)}',
          () => editEntry(context, entry: u.entry),
        ),
      };
      add(
        _LookRow(
          icon: icon,
          title: u.label,
          subtitle: subtitle,
          trailing: '${u.ratio.toStringAsFixed(1)}×',
          onTap: onTap,
        ),
      );
    }
    for (final h in data.highlights) {
      add(_LookRow(icon: Icons.insights_rounded, title: h));
    }
    if (rows.isEmpty) {
      rows.add(
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text('Nothing out of the ordinary this month.', style: TextStyle(color: p.muted)),
        ),
      );
    }
    return GroupSection(
      title: 'Worth a look',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
    );
  }
}

class _LookRow extends StatelessWidget {
  const _LookRow({required this.icon, required this.title, this.subtitle, this.trailing, this.onTap});
  final IconData icon;
  final String title;
  final String? subtitle;
  final String? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(icon, size: 20, color: p.muted),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w500)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle!, style: TextStyle(color: p.muted, fontSize: 13)),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              Text(
                trailing!,
                style: TextStyle(color: p.danger, fontWeight: FontWeight.w600, fontFeatures: _tabular),
              ),
            ],
            if (onTap != null) Icon(Icons.chevron_right_rounded, size: 20, color: p.muted),
          ],
        ),
      ),
    );
  }
}

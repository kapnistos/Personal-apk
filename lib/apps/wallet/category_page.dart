import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../core/db/database.dart';
import '../../core/finance/spending_insights.dart';
import '../../core/finance/own_transfers.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'wallet_model.dart';
import 'wallet_page.dart' show EntryTile;

/// Distinct fallbacks for categories the app has no colour for (bank categories, the person's own).
const _spare = [
  Color(0xFF4F6F94),
  Color(0xFFB0573A),
  Color(0xFF5E8C61),
  Color(0xFF8E6C3A),
  Color(0xFF7C6A8F),
  Color(0xFF3F8A8C),
];

/// The colour a category is drawn in on charts; [index] picks a spare one for unknown names.
Color categoryColor(String category, int index) {
  final info = categoryInfo(category);
  if (info.icon == Icons.label_rounded) return _spare[index % _spare.length];
  return info.color;
}

/// Twelve monthly bars with the average as a dashed line. Tap a bar to pick that month.
class HistoryChart extends StatelessWidget {
  const HistoryChart({
    super.key,
    required this.history,
    required this.selected,
    required this.onSelect,
    this.height = 132,
  });
  final SpendHistory history;
  final int selected;
  final ValueChanged<int> onSelect;
  final double height;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final labels = [for (var i = 0; i < 12; i++) DateFormat.MMM().format(history.monthAt(i)).substring(0, 1)];
    return Semantics(
      label: [
        'Spending per month for the last 12 months',
        [
          for (var i = 0; i < 12 && i < history.monthly.length; i++)
            '${DateFormat.MMM().format(history.monthAt(i))} ${money(history.monthly[i], context.settings.currency)}',
        ].join(', '),
        'average ${money(history.average, context.settings.currency)}',
      ].join('. '),
      child: LayoutBuilder(
        builder: (context, box) {
          final col = box.maxWidth / 12;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => onSelect((d.localPosition.dx / col).floor().clamp(0, 11)),
            onHorizontalDragUpdate: (d) => onSelect((d.localPosition.dx / col).floor().clamp(0, 11)),
            child: SizedBox(
              height: height,
              width: box.maxWidth,
              child: Semantics(
                label: 'Bar chart of spending in this category for the last 12 months.',
                image: true,
                child: CustomPaint(
                  painter: _BarsPainter(
                    values: history.monthly,
                    average: history.average,
                    selected: selected,
                    labels: labels,
                    bar: TileColors.finance,
                    rest: TileColors.finance.withValues(alpha: 0.3),
                    guide: p.muted,
                    text: p.muted,
                    selectedText: p.ink,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({
    required this.values,
    required this.average,
    required this.selected,
    required this.labels,
    required this.bar,
    required this.rest,
    required this.guide,
    required this.text,
    required this.selectedText,
  });
  final List<int> values;
  final int average;
  final int selected;
  final List<String> labels;
  final Color bar;
  final Color rest;
  final Color guide;
  final Color text;
  final Color selectedText;

  @override
  void paint(Canvas canvas, Size size) {
    const labelH = 18.0;
    const top = 6.0;
    final base = size.height - labelH;
    final n = values.length;
    final col = size.width / n;
    final barW = math.min(col * 0.6, 22.0);
    final yMax = math.max(values.fold<int>(0, math.max), average).toDouble() * 1.08;
    final scale = yMax <= 0 ? 0.0 : (base - top) / yMax;
    for (var i = 0; i < n; i++) {
      final cx = col * (i + 0.5);
      final h = values[i] == 0 ? 2.0 : math.max(3.0, values[i] * scale);
      final r = RRect.fromRectAndCorners(
        Rect.fromLTWH(cx - barW / 2, base - h, barW, h),
        topLeft: const Radius.circular(4),
        topRight: const Radius.circular(4),
      );
      canvas.drawRRect(r, Paint()..color = i == selected ? bar : rest);
      final tp = TextPainter(
        text: TextSpan(
          text: labels[i],
          style: TextStyle(
            fontFamily: 'Inter',
            fontSize: 11,
            color: i == selected ? selectedText : text,
            fontWeight: i == selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(cx - tp.width / 2, base + 4));
    }
    if (average > 0 && scale > 0) {
      final y = base - average * scale;
      final paint = Paint()
        ..color = guide
        ..strokeWidth = 1.2;
      for (var x = 0.0; x < size.width; x += 7) {
        canvas.drawLine(Offset(x, y), Offset(math.min(x + 3.5, size.width), y), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.values != values ||
      old.average != average ||
      old.selected != selected ||
      old.bar != bar ||
      old.text != text ||
      old.guide != guide;
}

/// The amount for the picked month, with how it compares to the average.
class HistoryHeader extends StatelessWidget {
  const HistoryHeader({super.key, required this.history, required this.selected, required this.currency});
  final SpendHistory history;
  final int selected;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final m = history.monthAt(selected);
    final cents = history.monthly[selected];
    final avg = history.average;
    final diff = cents - avg;
    final now = DateTime.now();
    final running = m.year == now.year && m.month == now.month;
    final String compare;
    Color tone = p.muted;
    if (avg <= 0) {
      compare = 'Not enough history for an average yet';
    } else if (diff.abs() < math.max(100, avg * 0.05)) {
      compare = 'About the same as your average';
    } else if (diff > 0) {
      compare = '${money(diff, currency)} above your average${running ? ' so far' : ''}';
      tone = p.danger;
    } else {
      compare = '${money(-diff, currency)} below your average${running ? ' so far' : ''}';
      tone = p.positive;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(DateFormat('MMMM y').format(m), style: TextStyle(color: p.muted, fontSize: 13.5)),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            money(cents, currency),
            maxLines: 1,
            style: const TextStyle(
              fontFamily: 'Inter',
              fontSize: 30,
              fontWeight: FontWeight.w500,
              letterSpacing: -0.5,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(compare, style: TextStyle(color: tone, fontSize: 13.5)),
        if (avg > 0) ...[
          const SizedBox(height: 2),
          Text('Average ${money(avg, currency)} a month', style: TextStyle(color: p.muted, fontSize: 13.5)),
        ],
      ],
    );
  }
}

/// The picked month's transactions, each opening the usual editor.
class HistoryEntries extends StatelessWidget {
  const HistoryEntries({super.key, required this.entries, required this.month, required this.currency});
  final List<Entry> entries;
  final DateTime month;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final title = 'Transactions in ${DateFormat('MMMM').format(month)}';
    if (entries.isEmpty) {
      return GroupSection(
        title: title,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text('Nothing in this month.', style: TextStyle(color: p.muted)),
        ),
      );
    }
    return GroupSection(
      title: title,
      child: Column(
        children: [
          for (final (i, e) in entries.indexed) ...[
            if (i > 0) Divider(height: 1, indent: 72, color: p.line),
            EntryTile(entry: e, currency: currency),
          ],
        ],
      ),
    );
  }
}

/// One category over the last twelve months: what it costs on average, this month against that,
/// and its transactions.
class CategoryPage extends StatefulWidget {
  const CategoryPage({super.key, required this.category, required this.month});
  final String category;
  final DateTime month;

  @override
  State<CategoryPage> createState() => _CategoryPageState();
}

class _CategoryPageState extends State<CategoryPage> {
  StreamSubscription<List<Entry>>? _sub;
  SpendHistory? _history;
  int _selected = 11;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_sub != null) return;
    final m = DateTime(widget.month.year, widget.month.month);
    _sub = whileShown(context, context.db.watchEntries(DateTime(m.year, m.month - 11), DateTime(m.year, m.month + 1)))
        .listen((all) {
          if (!mounted) return;
          final skip = ownTransferIds(all);
          final h = spendHistory(all, m, (e) => e.category == widget.category, excludeIds: skip);
          setState(() => _history = h);
        });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currency = context.settings.currency;
    final h = _history;
    return Scaffold(
      appBar: HubBar(title: Text(widget.category, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: h == null
          ? const SizedBox.shrink()
          : ListView(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + MediaQuery.paddingOf(context).bottom),
              children: [
                ContentWidth(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
                    child: HistoryHeader(history: h, selected: _selected, currency: currency),
                  ),
                ),
                ContentWidth(
                  child: GroupSection(
                    title: 'Last 12 months',
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 16, 12, 10),
                      child: HistoryChart(
                        history: h,
                        selected: _selected,
                        onSelect: (i) {
                          if (i != _selected) setState(() => _selected = i);
                        },
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                ContentWidth(
                  child: HistoryEntries(
                    entries: h.entriesIn(h.monthAt(_selected)),
                    month: h.monthAt(_selected),
                    currency: currency,
                  ),
                ),
              ],
            ),
    );
  }
}

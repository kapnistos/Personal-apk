import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'calendar_model.dart';

/// The days of [year] something of [occ] is on.
Set<DateTime> busyDays(List<Occurrence> occ, int year) {
  // Each day of the year once: working out when a day starts is slow, and a daily event has all of them.
  final days = [for (var i = 0; i < daysBetween(DateTime(year), DateTime(year + 1)); i++) DateTime(year, 1, 1 + i)];
  final busy = List.filled(days.length, false);
  for (final o in occ) {
    if (o.start.year > year) continue;
    final last = o.end.isAfter(o.start) ? o.end.subtract(const Duration(seconds: 1)) : o.start;
    final first = o.start.year < year ? 0 : daysBetween(days.first, o.start);
    for (var i = first; i < days.length && !days[i].isAfter(last); i++) {
      busy[i] = true;
    }
  }
  return {
    for (final (i, d) in days.indexed)
      if (busy[i]) d,
  };
}

/// Twelve small months. A day with something planned stands out; a month opens with a tap.
class YearView extends StatelessWidget {
  const YearView({super.key, required this.year, required this.occ, required this.firstDay, required this.onMonth});
  final int year;
  final List<Occurrence> occ;
  final int firstDay;

  /// The month, and where on the page it is.
  final void Function(DateTime month, Alignment at) onMonth;

  @override
  Widget build(BuildContext context) => ClockBuilder(
    builder: (context, now) {
      final busy = busyDays(occ, year);
      return LayoutBuilder(
        builder: (context, box) {
          final columns = box.maxWidth >= 900 ? 4 : 3;
          const gap = 16.0;
          final w = (box.maxWidth - 32 - gap * (columns - 1)) / columns;
          return SingleChildScrollView(
            primary: true,
            padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom),
            child: Wrap(
              spacing: gap,
              runSpacing: 22,
              children: [
                for (var m = 1; m <= 12; m++)
                  SizedBox(
                    width: w,
                    child: _Month(
                      month: DateTime(year, m),
                      today: dateOnly(now),
                      busy: busy,
                      firstDay: firstDay,
                      onTap: () => onMonth(
                        DateTime(year, m),
                        Alignment(
                          (m - 1) % columns / (columns - 1) * 2 - 1,
                          (m - 1) ~/ columns / (12 ~/ columns - 1) * 2 - 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      );
    },
  );
}

class _Month extends StatelessWidget {
  const _Month({
    required this.month,
    required this.today,
    required this.busy,
    required this.firstDay,
    required this.onTap,
  });
  final DateTime month, today;
  final Set<DateTime> busy;
  final int firstDay;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final current = month.year == today.year && month.month == today.month;
    final start = monthGridStart(month, firstDay: firstDay);
    final planned = busy.where((d) => d.year == month.year && d.month == month.month).length;
    return Semantics(
      button: true,
      label:
          '${DateFormat.MMMM().format(month)}, '
          '${planned == 0 ? 'nothing planned' : '$planned ${planned == 1 ? 'day' : 'days'} with events'}',
      excludeSemantics: true,
      onTap: onTap,
      child: Press(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                DateFormat.MMMM().format(month),
                maxLines: 1,
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: current ? p.accent : p.ink),
              ),
              const SizedBox(height: 6),
              AspectRatio(
                aspectRatio: 7 / 6.4,
                child: CustomPaint(
                  painter: _Days(
                    month: month,
                    start: start,
                    today: today,
                    busy: {
                      for (final d in busy)
                        if (d.month == month.month) d.day,
                    },
                    palette: p,
                    style: DefaultTextStyle.of(context).style,
                  ),
                  size: Size.infinite,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Painted rather than built: a year is 365 little texts.
class _Days extends CustomPainter {
  const _Days({
    required this.month,
    required this.start,
    required this.today,
    required this.busy,
    required this.palette,
    required this.style,
  });
  final DateTime month, start, today;
  final Set<int> busy;
  final Palette palette;
  final TextStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width / 7, h = size.height / 6;
    final days = DateTime(month.year, month.month + 1, 0).day;
    final lead = daysBetween(start, month);
    for (var d = 1; d <= days; d++) {
      final i = lead + d - 1;
      final at = Offset((i % 7 + 0.5) * w, (i ~/ 7 + 0.5) * h);
      final now = month.year == today.year && month.month == today.month && d == today.day;
      if (now) canvas.drawCircle(at, w * 0.56, Paint()..color = palette.accent);
      final planned = busy.contains(d);
      final text = TextPainter(
        text: TextSpan(
          text: '$d',
          style: style.copyWith(
            fontSize: w * 0.62,
            height: 1,
            letterSpacing: -0.2,
            fontWeight: now || planned ? FontWeight.w700 : FontWeight.w400,
            color: now
                ? palette.onAccent
                : planned
                ? palette.ink
                : palette.muted.withValues(alpha: 0.75),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(canvas, at - Offset(text.width / 2, text.height / 2));
      text.dispose();
    }
  }

  @override
  bool shouldRepaint(_Days old) =>
      old.month != month ||
      old.start != start ||
      old.today != today ||
      old.palette != palette ||
      old.busy.length != busy.length ||
      !old.busy.containsAll(busy);
}

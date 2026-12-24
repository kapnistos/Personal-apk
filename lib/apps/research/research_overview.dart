import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/theme.dart';
import 'research_page.dart' show ResearchSectionPage, openResearchEditor;
import 'research_schema.dart';
import 'research_store.dart';
import 'research_tests_page.dart' show ResearchTestsPage;

/// The Research home's overview: where the plan stands, how testing is going,
/// what is due, and the reading list, drawn from the rows themselves.

/// Average progress of a plan phase's milestones (Done counts as 100).
class PhaseProgress {
  const PhaseProgress(this.phase, this.percent, this.milestones);
  final String phase;
  final double percent;
  final int milestones;
}

List<PhaseProgress> planProgress(List<ResearchItem> rows) {
  final byPhase = <String, List<double>>{};
  for (final r in rows.where((r) => r.section == 'plan')) {
    final m = researchFields(r);
    final phase = '${m['phase'] ?? ''}'.trim().isEmpty ? 'No phase' : '${m['phase']}'.trim();
    final pct = m['status'] == 'Done' ? 100.0 : (num.tryParse('${m['progress'] ?? ''}')?.toDouble() ?? 0).clamp(0, 100);
    (byPhase[phase] ??= []).add(pct.toDouble());
  }
  final out = [
    for (final e in byPhase.entries)
      PhaseProgress(e.key, e.value.reduce((a, b) => a + b) / e.value.length, e.value.length),
  ]..sort((a, b) => naturalCompare(a.phase, b.phase));
  return out;
}

/// Tests per month for the last [months] months, oldest first: (month start, all, done).
List<(DateTime, int, int)> testsPerMonth(List<ResearchItem> rows, {DateTime? now, int months = 12}) {
  final n = now ?? DateTime.now();
  final first = DateTime(n.year, n.month - months + 1);
  final all = List.filled(months, 0), done = List.filled(months, 0);
  for (final r in rows.where((r) => r.section == 'tests')) {
    final m = researchFields(r);
    final d = DateTime.tryParse('${m['date'] ?? ''}');
    if (d == null) continue;
    final i = (d.year - first.year) * 12 + d.month - first.month;
    if (i < 0 || i >= months) continue;
    all[i]++;
    if (m['status'] == 'Done') done[i]++;
  }
  return [for (var i = 0; i < months; i++) (DateTime(first.year, first.month + i), all[i], done[i])];
}

/// Planned tests not yet done, with specimens done out of planned.
List<(ResearchItem, int, int)> testingProgress(List<ResearchItem> rows) {
  final out = <(ResearchItem, int, int)>[];
  for (final r in rows.where((r) => r.section == 'testplan')) {
    final m = researchFields(r);
    final qty = num.tryParse('${m['qty'] ?? ''}')?.toInt() ?? 0;
    if (qty <= 0 || isDoneItem(m)) continue;
    out.add((r, (num.tryParse('${m['done'] ?? ''}')?.toInt() ?? 0).clamp(0, qty), qty));
  }
  out.sort((a, b) => (a.$2 / a.$3).compareTo(b.$2 / b.$3));
  return out;
}

/// Papers by reading status, in reading order.
Map<String, int> readingStatus(List<ResearchItem> rows) {
  final out = {'To read': 0, 'Reading': 0, 'Read': 0, 'Cited': 0};
  for (final r in rows.where((r) => r.section == 'papers')) {
    final s = '${researchFields(r)['status'] ?? 'To read'}';
    out[s] = (out[s] ?? 0) + 1;
  }
  return out;
}

/// Open rows with a date in the next [days] days, or overdue, soonest first.
List<(ResearchItem, ResearchSection, DateTime)> comingUp(List<ResearchItem> rows, {DateTime? now, int days = 14}) {
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final until = addDays(today, days + 1);
  final out = <(ResearchItem, ResearchSection, DateTime)>[];
  for (final r in rows) {
    final s = researchSection(r.section);
    if (s == null) continue;
    final m = researchFields(r);
    if (isDoneItem(m)) continue;
    final key = switch (r.section) {
      'anneal' => 'end',
      _ => s.field('due') != null ? 'due' : null,
    };
    if (key == null) continue;
    final d = DateTime.tryParse('${m[key] ?? ''}');
    if (d == null || !d.isBefore(until)) continue;
    out.add((r, s, d));
  }
  out.sort((a, b) => a.$3.compareTo(b.$3));
  return out;
}

class ResearchOverview extends StatelessWidget {
  const ResearchOverview({super.key, required this.rows});
  final List<ResearchItem> rows;

  @override
  Widget build(BuildContext context) {
    final phases = planProgress(rows);
    final months = testsPerMonth(rows);
    final testing = testingProgress(rows);
    final reading = readingStatus(rows);
    final due = comingUp(rows);
    final anyTests = months.any((m) => m.$2 > 0);
    final anyPapers = reading.values.any((v) => v > 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (due.isNotEmpty) ...[
          GroupSection(
            title: 'Coming up',
            children: [for (final (r, s, d) in due.take(6)) _DueRow(row: r, section: s, date: d)],
          ),
          const SizedBox(height: 16),
        ],
        if (phases.isNotEmpty) ...[
          _Panel(
            title: 'Research plan',
            onTap: () {
              final sec = researchSection('plan');
              if (sec != null) {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => ResearchSectionPage(section: sec)));
              }
            },
            child: Column(
              children: [
                for (final ph in phases)
                  _BarRow(label: ph.phase, value: ph.percent / 100, trailing: '${ph.percent.round()}%'),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (anyTests) ...[
          _Panel(
            title: 'Tests per month',
            caption: 'Last 12 months. Darker part: done.',
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ResearchTestsPage())),
            child: _MonthColumns(months: months),
          ),
          const SizedBox(height: 16),
        ],
        if (testing.isNotEmpty) ...[
          _Panel(
            title: 'Testing plan',
            caption: 'Specimens tested out of planned',
            onTap: () {
              final sec = researchSection('testplan');
              if (sec != null) {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => ResearchSectionPage(section: sec)));
              }
            },
            child: Column(
              children: [
                for (final (r, done, qty) in testing.take(6))
                  _BarRow(
                    label: r.title,
                    value: done / qty,
                    trailing: '$done/$qty',
                    onTap: () {
                      final sec = researchSection('testplan');
                      if (sec != null) openResearchEditor(context, sec, row: r);
                    },
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (anyPapers) ...[
          _Panel(
            title: 'Reading list',
            onTap: () {
              final sec = researchSection('papers');
              if (sec != null) {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => ResearchSectionPage(section: sec)));
              }
            },
            child: _ReadingBar(counts: reading),
          ),
          const SizedBox(height: 16),
        ],
      ],
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.title, required this.child, this.caption, this.onTap});
  final String title;
  final String? caption;
  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Material(
      color: p.raised,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          decoration: BoxDecoration(
            border: Border.all(color: p.line),
            borderRadius: BorderRadius.circular(22),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(fontFamily: display, fontSize: 17, color: p.ink),
                    ),
                  ),
                  if (onTap != null) Icon(Icons.chevron_right_rounded, size: 18, color: p.muted),
                ],
              ),
              if (caption != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(caption!, style: TextStyle(fontSize: 12.5, color: p.muted)),
                ),
              const SizedBox(height: 12),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class _BarRow extends StatelessWidget {
  const _BarRow({required this.label, required this.value, required this.trailing, this.onTap});
  final String label;
  final double value;
  final String trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final body = Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Semantics(
        label: '$label, $trailing',
        excludeSemantics: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.ink),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  trailing,
                  style: TextStyle(color: p.muted, fontFeatures: const [FontFeature.tabularFigures()]),
                ),
              ],
            ),
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: SizedBox(
                height: 5,
                child: Stack(
                  children: [
                    Positioned.fill(child: ColoredBox(color: p.surface)),
                    Positioned.fill(
                      child: FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: value.clamp(0, 1).toDouble(),
                        heightFactor: 1,
                        child: ColoredBox(color: p.accent),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (onTap == null) return body;
    return InkWell(borderRadius: BorderRadius.circular(8), onTap: onTap, child: body);
  }
}

class _MonthColumns extends StatelessWidget {
  const _MonthColumns({required this.months});
  final List<(DateTime, int, int)> months;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final peak = months.map((m) => m.$2).fold(1, (a, b) => a > b ? a : b);
    final fmt = DateFormat('MMM');
    return SizedBox(
      // The bars, and two lines of text that grow with the text size.
      height: 88 + MediaQuery.textScalerOf(context).scale(32),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final (month, all, done) in months)
            Expanded(
              child: Semantics(
                label: '${DateFormat('MMMM y').format(month)}: $all tests, $done done',
                excludeSemantics: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2.5),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (all > 0) Text('$all', style: TextStyle(fontSize: 10.5, color: p.muted)),
                      const SizedBox(height: 2),
                      SizedBox(
                        height: 80 * all / peak,
                        child: Column(
                          children: [
                            if (all - done > 0)
                              Expanded(
                                flex: all - done,
                                child: ColoredBox(
                                  color: p.accent.withValues(alpha: 0.35),
                                  child: const SizedBox.expand(),
                                ),
                              ),
                            if (done > 0)
                              Expanded(
                                flex: done,
                                child: ColoredBox(color: p.accent, child: const SizedBox.expand()),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(fmt.format(month).substring(0, 1), style: TextStyle(fontSize: 10.5, color: p.muted)),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ReadingBar extends StatelessWidget {
  const _ReadingBar({required this.counts});
  final Map<String, int> counts;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final total = counts.values.fold(0, (a, b) => a + b);
    final shades = [p.raised, p.accent.withValues(alpha: 0.45), p.accent, p.positive];
    final entries = counts.entries.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: SizedBox(
            height: 10,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < entries.length; i++)
                  if (entries[i].value > 0)
                    Expanded(
                      flex: entries[i].value,
                      child: ColoredBox(color: shades[i % shades.length]),
                    ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 14,
          runSpacing: 6,
          children: [
            for (var i = 0; i < entries.length; i++)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: shades[i % shades.length],
                      border: Border.all(color: p.line),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text('${entries[i].key} ${entries[i].value}', style: TextStyle(fontSize: 13, color: p.muted)),
                ],
              ),
          ],
        ),
        if (total > 0)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '${((counts['Read']! + counts['Cited']!) * 100 / total).round()}% of $total papers read',
              style: TextStyle(fontSize: 12.5, color: p.muted),
            ),
          ),
      ],
    );
  }
}

class _DueRow extends StatelessWidget {
  const _DueRow({required this.row, required this.section, required this.date});
  final ResearchItem row;
  final ResearchSection section;
  final DateTime date;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // Calendar days: the day after the clocks go forward is only 23 hours away.
    final days = daysBetween(DateTime.now(), date);
    final when = days < 0
        ? '${-days} ${days == -1 ? 'day' : 'days'} late'
        : days == 0
        ? 'Today'
        : days == 1
        ? 'Tomorrow'
        : DateFormat('EEE d MMM').format(date);
    return Press(
      child: ListTile(
        title: Text(row.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(section.title, style: TextStyle(color: p.muted)),
        trailing: Text(when, style: TextStyle(color: days < 0 ? p.danger : p.muted)),
        onTap: () => openResearchEditor(context, section, row: row),
      ),
    );
  }
}

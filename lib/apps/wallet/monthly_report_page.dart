import 'dart:async';
import 'dart:math' as math;

import 'package:drift/drift.dart' show OrderingTerm;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../core/db/database.dart';
import '../../core/finance/balances.dart';
import '../../core/finance/monthly_report.dart';
import '../../core/finance/spending_insights.dart' show shortMoney;
import '../../core/finance/own_transfers.dart';
import '../../core/finance/wallet_currency.dart';
import '../../core/finance/your_share.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'category_page.dart';
import 'merchant_page.dart';
import 'month_bar.dart';
import 'pace.dart' show isBought;
import 'wallet_model.dart' show categoryInfo;

import 'package:hub/core/snack.dart';

/// The month in one page, like a bank's monthly statement summary. The rows are read once when
/// the data changes and the report is worked out when they or the month change, never while drawing.
class MonthlyReportPage extends StatefulWidget {
  const MonthlyReportPage({super.key, this.month});

  /// The month to open on; when null, last month during the first week, otherwise this one.
  final DateTime? month;

  @override
  State<MonthlyReportPage> createState() => _MonthlyReportPageState();
}

/// Everything the report reads from the database.
class _Rows {
  const _Rows({
    required this.entries,
    required this.budgets,
    required this.accounts,
    required this.snapshots,
    required this.moves,
    required this.goals,
    required this.holdings,
    required this.activity,
    this.broker,
  });
  final List<Entry> entries;
  final List<Budget> budgets;
  final List<Account> accounts;
  final List<BalanceSnapshot> snapshots;
  final List<SavingsMove> moves;
  final List<SavingsGoal> goals;
  final List<Holding> holdings;
  final List<InvestActivityData> activity;
  final PortfolioSnapshot? broker;

  /// What moved at the broker, in the wallet's currency. Nothing while that can't be told (see wallet_currency.dart).
  List<InvestActivityData> activityIn(String wallet) {
    final factor = brokerFactor(accounts, broker, wallet);
    if (factor == null) return const [];
    return factor == 1
        ? activity
        : [for (final a in activity) a.copyWith(amountCents: (a.amountCents * factor).round(), currency: wallet)];
  }
}

class _MonthlyReportPageState extends State<MonthlyReportPage> {
  late DateTime _month;
  StreamSubscription<void>? _sub;
  _Rows? _rows;
  Set<int> _transfers = const {};
  MonthlyReport? _report;
  String _currency = 'EUR';
  var _loading = 0;

  @override
  void initState() {
    super.initState();
    final m = widget.month ?? defaultReportMonth(DateTime.now());
    _month = DateTime(m.year, m.month);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final currency = context.settings.currency;
    if (_sub == null) {
      _currency = currency;
      _listen();
    } else {
      // A settings change: the currency, or own transfers switched on or off or found anew.
      _currency = currency;
      if (_rows case final rows?) _transfers = ownTransferIds(rows.entries);
      _compute(rebuild: false); // build follows anyway
    }
  }

  void _listen() {
    final db = context.db;
    // Rests while another page is on top.
    _sub = whileShown(
      context,
      db
          .customSelect(
            // Streams with the same text are one stream, whatever they read from.
            "SELECT 'monthly report'",
            readsFrom: {
              db.entries,
              db.budgets,
              db.accounts,
              db.balanceSnapshots,
              db.savingsMoves,
              db.savingsGoals,
              db.holdings,
              db.investActivity,
              db.portfolioSnapshots,
            },
          )
          .watch(),
    ).listen((_) => _load(db));
  }

  Future<void> _load(AppDatabase db) async {
    final ticket = ++_loading;
    final rows = _Rows(
      entries: await db.select(db.entries).get(),
      budgets: await db.select(db.budgets).get(),
      accounts: await db.select(db.accounts).get(),
      snapshots: await db.select(db.balanceSnapshots).get(),
      moves: await db.select(db.savingsMoves).get(),
      goals: await db.select(db.savingsGoals).get(),
      holdings: await db.select(db.holdings).get(),
      activity: await db.select(db.investActivity).get(),
      broker:
          await (db.select(db.portfolioSnapshots)
                ..orderBy([(s) => OrderingTerm.desc(s.day)])
                ..limit(1))
              .getSingleOrNull(),
    );
    if (!mounted || ticket != _loading) return;
    _rows = rows;
    _transfers = ownTransferIds(rows.entries);
    _compute();
  }

  void _compute({bool rebuild = true}) {
    final rows = _rows;
    if (rows == null) return;
    final now = DateTime.now();
    final m = _month;
    final start = DateTime(m.year, m.month, 0);
    final worth = m.isAfter(DateTime(now.year, now.month))
        ? null
        : netWorthSeries(
            accounts: rows.accounts,
            entries: rows.entries,
            snapshots: rows.snapshots,
            moves: rows.moves,
            boughtGoals: {
              for (final g in rows.goals)
                if (isBought(g)) g.id,
            },
            holdings: rows.holdings,
            from: start,
            now: now,
            currency: _currency,
          );
    final hasBalances = rows.accounts.any((a) => a.balanceAt != null) || rows.snapshots.isNotEmpty;
    final report = MonthlyReport.compute(
      entries: rows.entries,
      month: m,
      now: now,
      excludeIds: _transfers,
      budgets: rows.budgets,
      netWorth: hasBalances || rows.moves.isNotEmpty || rows.holdings.isNotEmpty ? worth : null,
      activity: rows.activityIn(_currency),
      currency: _currency,
    );
    if (rebuild) {
      setState(() => _report = report);
    } else {
      _report = report;
    }
  }

  void _go(DateTime m) {
    final next = DateTime(m.year, m.month);
    if (next == _month) return;
    setState(() {
      _month = next;
      _report = null;
    });
    _compute();
  }

  Future<void> _share(MonthlyReport r) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: r.shareText(DateFormat('MMMM y').format(r.month))));
    messenger.showOnly(const SnackBar(persist: false, content: Text('Summary copied')));
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Reading the switch here redraws the page when it flips: amounts are formatted while drawing.
    final hidden = context.settings.hideAmounts;
    final now = DateTime.now();
    final r = _report;
    final children = <Widget>[
      ContentWidth(
        child: MonthBar(month: _month, onChanged: _go, latest: DateTime(now.year, now.month)),
      ),
    ];
    if (r == null || r.month != _month) {
      children.add(const ContentWidth(child: Skeleton(lines: 4, leading: false)));
    } else if (r.isEmpty) {
      children.add(
        ContentWidth(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
            child: Text(
              'Nothing recorded in ${DateFormat('MMMM y').format(_month)}.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Palette.of(context).muted),
            ),
          ),
        ),
      );
    } else {
      const gap = SizedBox(height: 22);
      final c = _currency;
      final highlights = r.highlights;
      children.addAll([
        const SizedBox(height: 8),
        ContentWidth(
          child: _Headline(report: r, currency: c),
        ),
        if (highlights.isNotEmpty) ...[gap, ContentWidth(child: _Highlights(lines: highlights))],
        gap,
        ContentWidth(
          child: _InOutSection(report: r, currency: c, hidden: hidden),
        ),
        if (r.categories.isNotEmpty) ...[
          gap,
          ContentWidth(
            child: _CategorySection(report: r, currency: c),
          ),
        ],
        if (r.merchants.isNotEmpty) ...[
          gap,
          ContentWidth(
            child: _MerchantSection(report: r, currency: c),
          ),
        ],
        gap,
        ContentWidth(
          child: _ActivitySection(report: r, currency: c),
        ),
        if (r.budgets.isNotEmpty) ...[
          gap,
          ContentWidth(
            child: _BudgetSection(report: r, currency: c),
          ),
        ],
        if (r.netWorthChange != null || r.dividendsCents > 0) ...[
          gap,
          ContentWidth(
            child: _WorthSection(report: r, currency: c),
          ),
        ],
        gap,
        ContentWidth(
          child: OutlinedButton.icon(
            onPressed: () => _share(r),
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('Share as text'),
          ),
        ),
      ]);
    }
    return Scaffold(
      appBar: const HubBar(title: Text('Monthly report')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + MediaQuery.paddingOf(context).bottom),
        children: children,
      ),
    );
  }
}

const _tabular = [FontFeature.tabularFigures()];

/// "12% more than last month", or null when there is nothing to compare with.
String? _versus(double? ratio, String what) {
  if (ratio == null) return null;
  if (ratio.abs() < 0.005) return 'Same as $what';
  return '${percent(ratio.abs())} ${ratio > 0 ? 'more' : 'less'} than $what';
}

// ---------------------------------------------------------------------------------------------
// Headline

class _Headline extends StatelessWidget {
  const _Headline({required this.report, required this.currency});
  final MonthlyReport report;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final r = report;
    final rate = r.savingsRate;
    return GroupSection(
      title: r.complete ? DateFormat('MMMM y').format(r.month) : '${DateFormat.MMMM().format(r.month)} so far',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Left over', style: TextStyle(color: p.muted, fontSize: 13)),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                money(r.net, currency, signed: true),
                maxLines: 1,
                style: TextStyle(
                  fontFamily: 'Inter',
                  fontSize: 30,
                  fontWeight: FontWeight.w500,
                  letterSpacing: -0.5,
                  color: r.net < 0 ? p.danger : p.ink,
                  fontFeatures: _tabular,
                ),
              ),
            ),
            if (rate != null) ...[
              const SizedBox(height: 2),
              Text(
                rate >= 0 ? 'Savings rate ${percent(rate)}' : 'Spent more than came in',
                style: TextStyle(color: rate >= 0 ? p.positive : p.danger, fontSize: 13.5),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _Figure(
                    label: 'Money in',
                    value: money(r.moneyIn, currency),
                    lines: [_versus(r.inVsPrevious, 'last month'), _versus(r.inVsAverage, 'usual')],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _Figure(
                    label: 'Money out',
                    value: money(r.moneyOut, currency),
                    lines: [_versus(r.outVsPrevious, 'last month'), _versus(r.outVsAverage, 'usual')],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Figure extends StatelessWidget {
  const _Figure({required this.label, required this.value, this.lines = const []});
  final String label;
  final String value;
  final List<String?> lines;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(color: p.muted, fontSize: 12.5)),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, fontFeatures: _tabular),
          ),
        ),
        for (final l in lines)
          if (l != null) Text(l, style: TextStyle(color: p.muted, fontSize: 12)),
      ],
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Highlights

class _Highlights extends StatelessWidget {
  const _Highlights({required this.lines});
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return GroupSection(
      title: 'Highlights',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          children: [
            for (final l in lines)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 7),
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: const BoxDecoration(color: TileColors.finance, shape: BoxShape.circle),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(l, style: TextStyle(color: p.ink, fontSize: 14.5)),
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
// In and out, last six months

class _InOutSection extends StatelessWidget {
  const _InOutSection({required this.report, required this.currency, required this.hidden});
  final MonthlyReport report;
  final String currency;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget key(Color c, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3)),
        ),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(color: p.muted, fontSize: 12.5)),
      ],
    );
    return GroupSection(
      title: 'Last six months',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 150,
              child: Semantics(
                label: [
                  'Money in and out, last six months',
                  for (final m in report.history)
                    '${DateFormat.MMM().format(m.month)}: in ${hidden ? 'hidden' : money(m.moneyIn, currency)}, '
                        'out ${hidden ? 'hidden' : money(m.moneyOut, currency)}',
                ].join('. '),
                child: CustomPaint(
                  painter: _InOutPainter(
                    months: report.history,
                    inColor: p.positive,
                    outColor: TileColors.finance,
                    label: p.muted,
                    line: p.line,
                    currency: currency,
                    hidden: hidden,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(spacing: 16, runSpacing: 4, children: [key(p.positive, 'In'), key(TileColors.finance, 'Out')]),
          ],
        ),
      ),
    );
  }
}

class _InOutPainter extends CustomPainter {
  _InOutPainter({
    required this.months,
    required this.inColor,
    required this.outColor,
    required this.label,
    required this.line,
    required this.currency,
    required this.hidden,
  });
  final List<MonthFlow> months;
  final Color inColor;
  final Color outColor;
  final Color label;
  final Color line;
  final String currency;
  final bool hidden;

  TextPainter _text(String s, {double size = 11, Color? color, FontWeight weight = FontWeight.w400}) => TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(fontFamily: 'Inter', fontSize: size, color: color ?? label, fontWeight: weight),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    if (months.isEmpty) return;
    final top = months.fold<int>(0, (m, f) => math.max(m, math.max(f.moneyIn, f.moneyOut)));
    final bottomLabels = 18.0;
    final topLabel = 16.0;
    final chartH = size.height - bottomLabels - topLabel;
    final base = topLabel + chartH;
    canvas.drawLine(Offset(0, base), Offset(size.width, base), Paint()..color = line);
    if (!hidden && top > 0) {
      _text(shortMoney(top, currency)).paint(canvas, Offset.zero);
      final dash = Paint()
        ..color = line
        ..strokeWidth = 1;
      for (var x = 0.0; x < size.width; x += 6) {
        canvas.drawLine(Offset(x, topLabel), Offset(math.min(x + 3, size.width), topLabel), dash);
      }
    }
    final slot = size.width / months.length;
    final bar = math.min(14.0, (slot - 10) / 2).clamp(3.0, 14.0);
    for (var i = 0; i < months.length; i++) {
      final f = months[i];
      final cx = slot * i + slot / 2;
      final last = i == months.length - 1;
      void drawBar(int cents, double left, Color c) {
        if (top <= 0 || cents <= 0) return;
        final h = math.max(2.0, chartH * cents / top);
        final rect = RRect.fromRectAndCorners(
          Rect.fromLTWH(left, base - h, bar, h),
          topLeft: const Radius.circular(3),
          topRight: const Radius.circular(3),
        );
        canvas.drawRRect(rect, Paint()..color = last ? c : c.withValues(alpha: 0.45));
      }

      drawBar(f.moneyIn, cx - bar - 1, inColor);
      drawBar(f.moneyOut, cx + 1, outColor);
      final t = _text(
        DateFormat.MMM().format(f.month),
        color: last ? null : label.withValues(alpha: 0.8),
        weight: last ? FontWeight.w600 : FontWeight.w400,
      );
      t.paint(canvas, Offset(cx - t.width / 2, base + 4));
    }
  }

  @override
  bool shouldRepaint(_InOutPainter old) =>
      old.months != months ||
      old.inColor != inColor ||
      old.outColor != outColor ||
      old.label != label ||
      old.line != line ||
      old.currency != currency ||
      old.hidden != hidden;
}

// ---------------------------------------------------------------------------------------------
// Categories

class _CategorySection extends StatelessWidget {
  const _CategorySection({required this.report, required this.currency});
  final MonthlyReport report;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final top = report.topCategories;
    final max = top.isEmpty ? 1 : top.first.cents;
    return GroupSection(
      title: 'Where it went',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          children: [
            for (final c in top)
              InkWell(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => CategoryPage(category: c.category, month: report.month),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              c.category,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(money(c.cents, currency), style: const TextStyle(fontFeatures: _tabular)),
                        ],
                      ),
                      const SizedBox(height: 6),
                      _Bar(fraction: max <= 0 ? 0 : c.cents / max, color: categoryInfo(c.category).color),
                      const SizedBox(height: 4),
                      Text(_change(c), style: TextStyle(color: _tone(p, c), fontSize: 12.5)),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _change(CategoryChange c) {
    if (report.previous == null) return '${c.count} ${c.count == 1 ? 'payment' : 'payments'}';
    if (c.previousCents == 0) return 'Nothing last month';
    if (c.change.abs() < 100) return 'About the same as last month';
    final word = c.change > 0 ? 'more' : 'less';
    return '${money(c.change.abs(), currency)} $word than last month';
  }

  Color _tone(Palette p, CategoryChange c) {
    if (report.previous == null || c.previousCents == 0 || c.change.abs() < 100) return p.muted;
    return c.change > 0 ? p.danger : p.positive;
  }
}

/// A thin, rounded bar filled to [fraction].
class _Bar extends StatelessWidget {
  const _Bar({required this.fraction, required this.color});
  final double fraction;
  final Color color;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(3),
    child: SizedBox(
      height: 6,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: Palette.of(context).raised),
          FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: fraction.clamp(0.0, 1.0),
            child: ColoredBox(color: color),
          ),
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------------------------------------
// Merchants

class _MerchantSection extends StatelessWidget {
  const _MerchantSection({required this.report, required this.currency});
  final MonthlyReport report;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return GroupSection(
      title: 'Top places',
      child: Column(
        children: [
          for (final (i, s) in report.topMerchants.indexed)
            ListTile(
              dense: true,
              leading: SizedBox(
                width: 22,
                child: Text(
                  '${i + 1}',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: p.muted, fontWeight: FontWeight.w600),
                ),
              ),
              minLeadingWidth: 22,
              title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${s.count} ${s.count == 1 ? 'payment' : 'payments'}', style: TextStyle(color: p.muted)),
              trailing: Text(money(s.cents, currency), style: const TextStyle(fontFeatures: _tabular)),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => MerchantPage(merchantKey: s.key, name: s.name, month: report.month),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Rows of plain figures

class _Line extends StatelessWidget {
  const _Line({required this.label, required this.value, this.detail, this.valueColor});
  final String label;
  final String value;
  final String? detail;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(fontSize: 14.5)),
                if (detail != null)
                  Text(
                    detail!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.muted, fontSize: 12.5),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(fontWeight: FontWeight.w500, color: valueColor ?? p.ink, fontFeatures: _tabular),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActivitySection extends StatelessWidget {
  const _ActivitySection({required this.report, required this.currency});
  final MonthlyReport report;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final r = report;
    final big = r.biggest;
    return GroupSection(
      title: 'Activity',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          children: [
            _Line(label: 'Transactions', value: '${r.transactions}', detail: '${r.purchases} of them spending'),
            _Line(
              label: 'Days without spending',
              value: '${r.noSpendDays}',
              detail: r.complete ? 'Out of ${r.daysCounted}' : 'Out of ${r.daysCounted} so far',
            ),
            if (big != null)
              _Line(
                label: 'Biggest purchase',
                value: money(countedCents(big), currency),
                detail: '${_entryName(big)}, ${DateFormat('d MMM').format(big.date)}',
              ),
            if (r.recurringCount > 0)
              _Line(
                label: 'Recurring payments',
                value: money(r.recurringCents, currency),
                detail: r.moneyOut <= 0
                    ? '${r.recurringCount} payments'
                    : '${r.recurringCount} payments, ${percent(r.recurringCents / r.moneyOut)} of spending',
              ),
          ],
        ),
      ),
    );
  }

  static String _entryName(Entry e) {
    final c = e.counterparty.trim();
    if (c.isNotEmpty) return c;
    final n = e.note.trim();
    return n.isNotEmpty ? n : e.category;
  }
}

class _BudgetSection extends StatelessWidget {
  const _BudgetSection({required this.report, required this.currency});
  final MonthlyReport report;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final r = report;
    return GroupSection(
      title: r.complete ? 'Budgets' : 'Budgets so far',
      trailing: Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Text('${r.budgetsKept} of ${r.budgets.length} kept', style: TextStyle(color: p.muted, fontSize: 13)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          children: [
            for (final b in r.budgets)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            b.category,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          b.kept ? 'Kept' : 'Over',
                          style: TextStyle(color: b.kept ? p.positive : p.danger, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    _Bar(
                      fraction: b.budgetCents <= 0 ? 1 : b.spentCents / b.budgetCents,
                      color: b.kept ? p.positive : p.danger,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${money(b.spentCents, currency)} of ${money(b.budgetCents, currency)}',
                      style: TextStyle(color: p.muted, fontSize: 12.5, fontFeatures: _tabular),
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

class _WorthSection extends StatelessWidget {
  const _WorthSection({required this.report, required this.currency});
  final MonthlyReport report;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final r = report;
    Color tone(int v) => v < 0 ? p.danger : (v > 0 ? p.positive : p.ink);
    final worth = r.netWorthChange;
    final inv = r.investChange;
    final growth = r.investGrowth;
    return GroupSection(
      title: 'Net worth and investing',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          children: [
            if (worth != null)
              _Line(
                label: 'Net worth',
                value: money(worth, currency, signed: true),
                valueColor: tone(worth),
                detail: r.netWorthEnd == null ? null : 'Now ${money(r.netWorthEnd!, currency)}',
              ),
            if (inv != null && (inv != 0 || r.investContributions != 0 || (r.investEnd ?? 0) != 0))
              _Line(
                label: 'Investments',
                value: money(inv, currency, signed: true),
                valueColor: tone(inv),
                detail: r.investContributions == 0
                    ? null
                    : '${money(r.investContributions, currency, signed: true)} put in or taken out',
              ),
            if (growth != null && r.investContributions != 0)
              _Line(label: 'Market movement', value: money(growth, currency, signed: true), valueColor: tone(growth)),
            if (r.dividendsCents > 0)
              _Line(
                label: 'Dividends received',
                value: money(r.dividendsCents, currency),
                detail: '${r.dividendCount} ${r.dividendCount == 1 ? 'payment' : 'payments'}',
              ),
          ],
        ),
      ),
    );
  }
}

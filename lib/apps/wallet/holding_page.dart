import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/finance/returns.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'broker_section.dart';
import 'performance_section.dart';

Future<void> openHolding(BuildContext context, String ticker) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => HoldingPage(ticker: ticker)));

/// What is worked out for one holding, once per sync.
class _HoldingView {
  _HoldingView(this.data, this.ticker)
    : position = data.position(ticker),
      activity = positionActivity(data.activity, ticker) {
    final pos = position;
    history = pos == null ? null : positionHistory(data.activity, pos);
    dividends = data.dividendsPerHolding.where((d) => d.ticker == ticker).firstOrNull;
    final all = data.positions.fold(0, (a, p) => a + p.valueCents);
    share = pos == null || all == 0 ? null : pos.valueCents / all;
    since = pos?.openedAt ?? activity.where((a) => a.kind == 'buy').lastOrNull?.date;
  }

  final BrokerData data;
  final String ticker;
  final BrokerPosition? position;
  final List<InvestActivityData> activity;
  late final PositionHistory? history;
  late final HoldingDividends? dividends;
  late final double? share;
  late final DateTime? since;

  final Map<ReturnPeriod, (List<ValuePoint>, List<int>)> _periods = {};

  /// The history inside [period], with its cost line.
  (List<ValuePoint>, List<int>) inPeriod(ReturnPeriod period) => _periods[period] ??= () {
    final h = history!;
    final pts = pointsSince(h.points, period.start(DateTime.now()));
    return (pts, h.cost.sublist(h.points.length - pts.length));
  }();

  String get name {
    final pos = position;
    if (pos != null) return positionName(pos);
    final named = activity.where((a) => a.name.isNotEmpty).firstOrNull;
    return named?.name ?? shortTicker(ticker);
  }
}

/// One Trading 212 holding: what it is worth, what it cost, how it got there, and its trades and
/// dividends.
class HoldingPage extends StatefulWidget {
  const HoldingPage({super.key, required this.ticker});
  final String ticker;

  @override
  State<HoldingPage> createState() => _HoldingPageState();
}

class _HoldingPageState extends State<HoldingPage> {
  _HoldingView? _view;
  ReturnPeriod _period = ReturnPeriod.all;

  _HoldingView _viewOf(BrokerData data) {
    final v = _view;
    if (v != null && identical(v.data, data)) return v;
    return _view = _HoldingView(data, widget.ticker);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(shortTicker(widget.ticker))),
    body: WatchBuilder<BrokerData>(
      watch: () => BrokerData.watch(context.db),
      builder: (context, snap) {
        final data = snap.data;
        if (data == null) return const SizedBox.shrink();
        return _body(context, _viewOf(data), data.snapshot?.currency ?? context.settings.currency);
      },
    ),
  );

  Widget _body(BuildContext context, _HoldingView v, String cur) {
    final p = Palette.of(context);
    final pos = v.position;
    final dateFmt = DateFormat('d MMM yyyy');
    if (pos == null && v.activity.isEmpty) {
      return const EmptyState(
        icon: Icons.show_chart_rounded,
        title: 'Not held any more',
        message: 'This holding is no longer in the account, and no trades for it are known.',
      );
    }
    final pnl = pos?.unrealisedCents ?? 0;
    final pnlShare = pos == null || pos.costCents == 0 ? null : pnl / pos.costCents;
    final unit = pos == null ? null : NumberFormat.simpleCurrency(name: pos.currency);
    final divs = v.dividends;

    Widget row(String label, String value, {Color? color}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: TextStyle(color: p.muted, fontSize: 14.5)),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500, color: color ?? p.ink),
            ),
          ),
        ],
      ),
    );

    return ListView(
      padding: EdgeInsets.fromLTRB(16, 4, 16, 32 + MediaQuery.paddingOf(context).bottom),
      children: [
        ContentWidth(
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  v.name,
                  style: TextStyle(fontFamily: 'Inter', fontSize: 22, fontWeight: FontWeight.w500, color: p.ink),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    shortTicker(v.ticker),
                    if (pos != null) pos.currency.toUpperCase(),
                    if (pos != null) guessAssetType(pos.name, pos.ticker),
                    if (pos != null && pos.isin.isNotEmpty) pos.isin,
                  ].join(' · '),
                  style: TextStyle(color: p.muted, fontSize: 13.5),
                ),
                if (pos != null) ...[
                  const SizedBox(height: 14),
                  BigAmount(money(pos.valueCents, cur), size: 34),
                  const SizedBox(height: 4),
                  Text(
                    '${money(pnl, cur, signed: true)}${pnlShare == null ? '' : ' (${percent(pnlShare)})'} since bought',
                    style: TextStyle(color: pnl < 0 ? p.danger : p.positive, fontSize: 14.5),
                  ),
                ] else
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text('No longer held.', style: TextStyle(color: p.muted)),
                  ),
              ],
            ),
          ),
        ),
        if (v.history != null) ...[
          ContentWidth(
            child: GroupSection(
              title: 'Value over time',
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Segmented<ReturnPeriod>(
                      values: ReturnPeriod.values,
                      value: _period,
                      label: (x) => x.label,
                      onChanged: (x) => setState(() => _period = x),
                    ),
                    const SizedBox(height: 14),
                    Builder(
                      builder: (context) {
                        final (pts, cost) = v.inPeriod(_period);
                        return ValueLineChart(points: pts, baseline: cost, currency: cur, baselineLabel: 'Cost');
                      },
                    ),
                    const SizedBox(height: 8),
                    Text(
                      v.history!.points.length < 2
                          ? 'No trades for this holding are known yet, so there is only today\'s value.'
                          : v.history!.complete
                          ? 'Approximate before today: the quantity held at each date times the last price it '
                                'traded at.'
                          : 'Approximate before today, and too low early on: some trades are older than the '
                                'history the broker returned.',
                      style: TextStyle(color: p.muted, fontSize: 13, fontStyle: FontStyle.italic),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (pos != null) ...[
          ContentWidth(
            child: GroupSection(
              title: 'Position',
              indent: 16,
              children: [
                row('Quantity', _qty(pos.quantity)),
                row('Average price', unit!.format(pos.averagePrice)),
                row('Current price', unit.format(pos.currentPrice)),
                row('Value', money(pos.valueCents, cur)),
                row('Cost', money(pos.costCents, cur)),
                row(
                  'Return',
                  '${money(pnl, cur, signed: true)}${pnlShare == null ? '' : '  ${percent(pnlShare)}'}',
                  color: pnl < 0 ? p.danger : p.positive,
                ),
                if (pos.fxImpactCents != 0 || pos.currency.toUpperCase() != cur.toUpperCase())
                  row(
                    'Currency effect',
                    money(pos.fxImpactCents, cur, signed: true),
                    color: pos.fxImpactCents < 0 ? p.danger : null,
                  ),
                if (v.share != null) row('Share of holdings', '${(v.share! * 100).toStringAsFixed(1)}%'),
                if (v.since != null) row('Held since', dateFmt.format(dayOf(v.since!))),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (divs != null) ...[
          ContentWidth(
            child: GroupSection(
              title: 'Dividends',
              indent: 16,
              children: [
                row('Received in total', money(divs.total, cur)),
                row('Last 12 months', money(divs.trailing12, cur)),
                if (divs.yieldOnCost != null) row('Yield on cost', '${(divs.yieldOnCost! * 100).toStringAsFixed(2)}%'),
                if (divs.currentYield != null)
                  row('Yield at today\'s value', '${(divs.currentYield! * 100).toStringAsFixed(2)}%'),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (v.activity.isNotEmpty)
          ContentWidth(
            child: GroupSection(
              title: 'Trades and dividends',
              indent: 16,
              children: [for (final a in v.activity) _ActivityRow(a: a, currency: cur)],
            ),
          ),
      ],
    );
  }

  static String _qty(double q) => hideMoneyAmounts
      ? '••••'
      : q == q.roundToDouble()
      ? q.toStringAsFixed(0)
      : q.toStringAsFixed(6).replaceFirst(RegExp(r'0+$'), '');
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({required this.a, required this.currency});
  final InvestActivityData a;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final qty = _HoldingPageState._qty(a.quantity);
    final title = switch (a.kind) {
      'buy' => a.quantity > 0 ? 'Bought $qty' : 'Bought',
      'sell' => a.quantity > 0 ? 'Sold $qty' : 'Sold',
      _ => 'Dividend',
    };
    final details = [
      DateFormat('d MMM yyyy').format(dayOf(a.date)),
      if (a.kind != 'dividend' && a.price > 0) 'at ${a.price.toStringAsFixed(2)}',
      if (a.realisedCents != null && a.realisedCents != 0) 'result ${money(a.realisedCents!, currency, signed: true)}',
    ].join(' · ');
    return ListTile(
      dense: true,
      title: Text(title, style: const TextStyle(fontSize: 15)),
      subtitle: Text(
        details,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: p.muted, fontSize: 13),
      ),
      trailing: Text(
        money(a.amountCents, currency, signed: true),
        style: TextStyle(fontWeight: FontWeight.w500, color: a.kind == 'dividend' ? p.positive : p.ink),
      ),
    );
  }
}

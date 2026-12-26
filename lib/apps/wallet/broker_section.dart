import 'package:drift/drift.dart' show OrderingTerm;
import 'package:flutter/material.dart';

import '../../core/build_switches.dart';
import '../../core/db/database.dart';
import '../../core/finance/fx.dart' show dayKey;
import '../../core/finance/wallet_currency.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/theme.dart';
import '../../core/finance/returns.dart';
import 'connections_page.dart';
import 'holding_page.dart';

/// The Spread bar's key and colour for everything held at the broker.
const brokerKind = 'broker:trading212';
const brokerColor = Color(0xFF5B6B7A);

/// What the broker sync knows, for the Investing tab. One is built per database change; the
/// figures derived from it are worked out on first use and kept, so widgets never redo them while
/// building.
class BrokerData {
  BrokerData({
    required this.positions,
    this.snapshot,
    this.snapshots = const [],
    required this.activity,
    this.accounts = const [],
  });
  final List<BrokerPosition> positions;
  final PortfolioSnapshot? snapshot;
  final List<PortfolioSnapshot> snapshots;
  final List<InvestActivityData> activity;
  final List<Account> accounts;

  /// [cents] of the broker's own currency in [wallet], the wallet's, or null while that can't be told.
  int? inWallet(int cents, String wallet) {
    final factor = brokerFactor(accounts, snapshot, wallet);
    return factor == null ? null : (cents * factor).round();
  }

  bool get isEmpty => positions.isEmpty && snapshot == null;
  int get valueCents => snapshot?.investedValueCents ?? positions.fold(0, (a, p) => a + p.valueCents);
  int get costCents => snapshot?.costCents ?? positions.fold(0, (a, p) => a + p.costCents);

  int dividendsIn(int year) =>
      activity.where((a) => a.kind == 'dividend' && a.date.year == year).fold(0, (s, a) => s + a.amountCents);
  int get netDeposits =>
      activity.where((a) => a.kind == 'deposit' || a.kind == 'withdrawal').fold(0, (s, a) => s + a.amountCents);

  /// Cash plus positions.
  int get totalCents => (snapshot?.cashCents ?? 0) + valueCents;

  int get unrealisedCents => snapshot?.unrealisedCents ?? positions.fold(0, (a, x) => a + x.unrealisedCents);

  /// Rebuilt month-ends before the first sync, then every synced day.
  late final ValueHistory valueHistory = ValueHistory.of(snapshots, activity);

  late final DividendIncome dividends = dividendIncome(activity);

  late final GrowthSplit growth = growthSplit(
    valueCents: totalCents,
    unrealisedCents: unrealisedCents,
    realisedCents: snapshot?.realisedCents,
    activity: activity,
  );

  late final List<HoldingDividends> dividendsPerHolding = dividendsByHolding(activity, positions);

  final Map<ReturnPeriod, PeriodReturn> _returns = {};

  /// Return over [period], worked out once.
  PeriodReturn returnFor(ReturnPeriod period) => _returns[period] ??= periodReturn(valueHistory, period);

  BrokerPosition? position(String ticker) => positions.where((p) => p.ticker == ticker).firstOrNull;

  static Stream<BrokerData> watch(AppDatabase db) {
    final positions = (db.select(db.brokerPositions)..orderBy([(p) => OrderingTerm.desc(p.valueCents)])).watch();
    return positions.asyncMap((ps) async {
      final snaps = await (db.select(db.portfolioSnapshots)..orderBy([(s) => OrderingTerm.asc(s.day)])).get();
      final act = await db.select(db.investActivity).get();
      final accounts = await (db.select(db.accounts)..where((a) => a.kind.equals('broker'))).get();
      return BrokerData(positions: ps, snapshot: snaps.lastOrNull, snapshots: snaps, activity: act, accounts: accounts);
    });
  }
}

/// Trading 212, as last synced: cash, profit and loss, dividends and every position.
class BrokerSection extends StatelessWidget {
  const BrokerSection({super.key, required this.data, required this.currency});
  final BrokerData data;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = data.snapshot;
    final cur = s?.currency ?? currency;
    final year = DateTime.now().year;
    Widget stat(String label, String value, {Color? color}) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(color: p.muted, fontSize: 13)),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500, color: color ?? p.ink),
          ),
        ],
      ),
    );
    final unreal = data.unrealisedCents;
    return GroupSection(
      title: 'Trading 212',
      trailing: hasBankLinks
          ? IconButton(
              tooltip: 'Connections',
              icon: const Icon(Icons.tune_rounded, size: 20),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ConnectionsPage())),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Column(
              children: [
                Row(
                  children: [
                    stat('Invested', money(data.valueCents, cur)),
                    stat('Cash', money(s?.cashCents ?? 0, cur)),
                    stat('Unrealised', money(unreal, cur, signed: true), color: unreal < 0 ? p.danger : p.positive),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    stat('Realised', money(s?.realisedCents ?? 0, cur, signed: true)),
                    stat('Dividends $year', money(data.dividendsIn(year), cur)),
                    stat('Put in, net', money(data.netDeposits, cur)),
                  ],
                ),
              ],
            ),
          ),
          for (final x in data.positions) ...[
            const Divider(height: 1),
            Press(
              child: ListTile(
                onTap: () => openHolding(context, x.ticker),
                title: Text(positionName(x), maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  '${_qty(x.quantity)} × ${x.currentPrice.toStringAsFixed(2)} ${x.currency} · ${shortTicker(x.ticker)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.muted),
                ),
                trailing: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(money(x.valueCents, cur), style: const TextStyle(fontWeight: FontWeight.w500)),
                    Text(
                      x.costCents == 0
                          ? money(x.unrealisedCents, cur, signed: true)
                          : '${x.unrealisedCents < 0 ? '' : '+'}${(x.unrealisedCents / x.costCents * 100).toStringAsFixed(1)}%',
                      style: TextStyle(fontSize: 13, color: x.unrealisedCents < 0 ? p.danger : p.positive),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (s != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
              child: Text(
                'Synced ${s.day == dayKey(DateTime.now()) ? 'today' : 'on ${s.day}'}. Read-only: no orders are ever placed.',
                style: TextStyle(color: p.muted, fontSize: 13),
              ),
            ),
        ],
      ),
    );
  }

  // Prices are public: how many there are would give the hidden value away.
  static String _qty(double q) => hideMoneyAmounts
      ? '••••'
      : q == q.roundToDouble()
      ? q.toStringAsFixed(0)
      : q.toStringAsFixed(4).replaceFirst(RegExp(r'0+$'), '');
}

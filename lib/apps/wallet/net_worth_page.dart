import 'package:flutter/material.dart';

import '../../core/build_switches.dart';
import '../../core/db/database.dart';
import '../../core/finance/balances.dart';
import '../../core/finance/wallet_currency.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'account_page.dart';
import 'accounts_page.dart' show editAccount;
import 'balance_chart.dart';
import 'pace.dart' show isBought;

const cashColor = Color(0xFF4F7FB8);
const investColor = Color(0xFFC9873A);

/// One line of the breakdown: an account, money set aside or holdings kept by hand.
class WorthPart {
  const WorthPart({required this.name, required this.cents, required this.color, this.account, this.detail = ''});
  final String name;
  final int cents;
  final Color color;
  final Account? account;
  final String detail;
}

/// Everything the net worth page shows, worked out once per database change.
class NetWorthView {
  NetWorthView({required this.series, required this.assets, required this.owed, required this.now});

  final NetWorthSeries series;
  final List<WorthPart> assets;
  final List<WorthPart> owed;
  final DateTime now;

  int get total => series.latest;
  int get assetTotal => assets.fold(0, (t, x) => t + x.cents);

  /// Change since the same day a month ago and a year ago; null when the history is shorter.
  int? changeSince(DateTime then) {
    final v = series.at(then);
    return v == null ? null : total - v;
  }

  static NetWorthView build({
    required List<Account> accounts,
    required List<Entry> entries,
    required List<BalanceSnapshot> snapshots,
    required List<SavingsMove> moves,
    required List<SavingsGoal> goals,
    required List<Holding> holdings,
    required DateTime now,
    required String currency,
  }) {
    final bought = {
      for (final g in goals)
        if (isBought(g)) g.id,
    };
    final cap = DateTime(now.year - AccountView.maxYears, now.month, now.day);
    final from = historyStart(
      accounts: accounts,
      entries: entries,
      snapshots: snapshots,
      moves: moves,
      now: now,
      cap: cap,
    );
    final series = netWorthSeries(
      accounts: accounts,
      entries: entries,
      snapshots: snapshots,
      moves: moves,
      boughtGoals: bought,
      holdings: holdings,
      from: from,
      now: now,
      currency: currency,
    );
    final (assets, owed) = partsOf(
      accounts: accounts,
      entries: entries,
      snapshots: snapshots,
      moves: moves,
      bought: bought,
      holdings: holdings,
      now: now,
      currency: currency,
    );
    return NetWorthView(series: series, assets: assets, owed: owed, now: now);
  }

  /// What each account, the savings goals and hand-kept holdings hold today: assets, then what is owed.
  static (List<WorthPart>, List<WorthPart>) partsOf({
    required List<Account> accounts,
    required List<Entry> entries,
    required List<BalanceSnapshot> snapshots,
    required List<SavingsMove> moves,
    required Set<int> bought,
    required List<Holding> holdings,
    required DateTime now,
    required String currency,
  }) {
    final byAccount = <String, List<Entry>>{};
    for (final e in entries) {
      (byAccount[e.account.trim().toLowerCase()] ??= []).add(e);
    }
    final assets = <WorthPart>[];
    final owed = <WorthPart>[];
    for (final a in accounts) {
      final mine = byAccount[a.name.trim().toLowerCase()] ?? const <Entry>[];
      final snaps = snapshotsInWallet(a, snapshots, currency);
      if (a.balanceAt == null && snaps.isEmpty) continue;
      final b = currentBalance(a, [for (final e in mine) (date: e.date, delta: entryDelta(e))], now);
      final part = WorthPart(
        name: a.name,
        cents: b,
        color: Color(a.color),
        account: a,
        detail: isInvestmentAccount(a) ? 'Investments' : (a.number.isEmpty ? 'Cash' : 'Cash · •••• ${a.number}'),
      );
      (b < 0 ? owed : assets).add(part);
    }
    final saved = moves.where((m) => !bought.contains(m.goalId)).fold<int>(0, (t, m) => t + m.amountCents);
    if (saved != 0) {
      assets.add(WorthPart(name: 'Savings goals', cents: saved, color: const Color(0xFF4F7546), detail: 'Set aside'));
    }
    final held = holdings.fold<int>(0, (t, h) => t + (h.units * h.price * 100).round());
    if (held != 0) {
      assets.add(WorthPart(name: 'Holdings', cents: held, color: investColor, detail: 'Kept by hand'));
    }
    assets.sort((a, b) => b.cents.compareTo(a.cents));
    owed.sort((a, b) => a.cents.compareTo(b.cents));
    return (assets, owed);
  }

  static Future<NetWorthView> load(AppDatabase db, {DateTime? at}) async => build(
    accounts: await db.select(db.accounts).get(),
    entries: await db.select(db.entries).get(),
    snapshots: await db.select(db.balanceSnapshots).get(),
    moves: await db.select(db.savingsMoves).get(),
    goals: await db.select(db.savingsGoals).get(),
    holdings: await db.select(db.holdings).get(),
    now: at ?? DateTime.now(),
    currency: await walletCurrency(db),
  );

  static Stream<NetWorthView> watch(AppDatabase db) => db
      .customSelect(
        "SELECT 'net worth'",
        readsFrom: {db.accounts, db.entries, db.balanceSnapshots, db.savingsMoves, db.savingsGoals, db.holdings},
      )
      .watch()
      .asyncMap((_) => load(db));
}

/// Net worth over time, cash against investments, and what it is made of.
class NetWorthPage extends StatefulWidget {
  const NetWorthPage({super.key});

  @override
  State<NetWorthPage> createState() => _NetWorthPageState();
}

class _NetWorthPageState extends State<NetWorthPage> {
  Stream<NetWorthView>? _stream;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _stream ??= NetWorthView.watch(context.db);
  }

  @override
  Widget build(BuildContext context) {
    final currency = context.settings.currency;
    return Scaffold(
      appBar: HubBar(title: const Text('Net worth')),
      body: WatchBuilder<NetWorthView>(
        watch: () => _stream!,
        builder: (context, snap) {
          final v = snap.data;
          if (v == null) return const SizedBox.shrink();
          return ListView(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 32 + MediaQuery.paddingOf(context).bottom),
            children: [
              ContentWidth(
                child: _Top(view: v, currency: currency),
              ),
              const SizedBox(height: 20),
              ContentWidth(
                child: _WorthChart(view: v, currency: currency),
              ),
              const SizedBox(height: 20),
              ContentWidth(
                child: _Parts(title: 'Assets', parts: v.assets, of: v.assetTotal, currency: currency),
              ),
              if (v.owed.isNotEmpty) ...[
                const SizedBox(height: 20),
                ContentWidth(
                  child: _Parts(
                    title: 'Owed',
                    parts: v.owed,
                    of: v.owed.fold(0, (t, x) => t - x.cents),
                    currency: currency,
                  ),
                ),
              ],
              if (v.assets.isEmpty && v.owed.isEmpty) ...[
                const SizedBox(height: 12),
                EmptyState(
                  icon: Icons.account_balance_outlined,
                  title: 'Nothing counted yet',
                  message: hasBankLinks
                      ? 'Set the balance of an account, link a bank or add a savings goal to see your net worth.'
                      : 'Set the balance of an account or add a savings goal to see your net worth.',
                  action: OutlinedButton(onPressed: () => editAccount(context), child: const Text('Add an account')),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _Top extends StatelessWidget {
  const _Top({required this.view, required this.currency});
  final NetWorthView view;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final n = view.now;
    final month = view.changeSince(addMonths(DateTime(n.year, n.month, n.day), -1));
    final year = view.changeSince(DateTime(n.year - 1, n.month, n.day));
    final s = view.series;
    final cash = s.isEmpty ? 0 : s.cash.last;
    final inv = s.isEmpty ? 0 : s.investments.last;
    Widget change(String label, int? cents) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: p.muted),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              cents == null ? 'No data yet' : money(cents, currency, signed: true),
              maxLines: 1,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: cents == null
                    ? p.muted
                    : cents < 0
                    ? p.danger
                    : cents > 0
                    ? p.positive
                    : p.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
    Widget dot(Color c, String label, int cents) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: c, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            '$label ${money(cents, currency)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13.5, color: p.muted),
          ),
        ),
      ],
    );
    final totalText = money(view.total, currency);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Everything you own, minus what you owe', style: TextStyle(fontSize: 14, color: p.muted)),
        const SizedBox(height: 4),
        Semantics(
          label: 'Net worth $totalText',
          excludeSemantics: true,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: BigAmount(totalText, size: 40, color: view.total < 0 ? p.danger : p.ink),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [dot(cashColor, 'Cash', cash), dot(investColor, 'Investments', inv)],
        ),
        const SizedBox(height: 16),
        Row(
          children: [change('Since a month ago', month), const SizedBox(width: 12), change('Since a year ago', year)],
        ),
      ],
    );
  }
}

class _WorthChart extends StatefulWidget {
  const _WorthChart({required this.view, required this.currency});
  final NetWorthView view;
  final String currency;

  @override
  State<_WorthChart> createState() => _WorthChartState();
}

class _WorthChartState extends State<_WorthChart> {
  var _period = ChartPeriod.year;
  NetWorthSeries? _source;
  ChartPeriod? _cutFor;
  late NetWorthSeries _cut;
  late List<List<int>> _layers;

  void _slice() {
    final s = widget.view.series;
    if (identical(s, _source) && _cutFor == _period) return;
    _source = s;
    _cutFor = _period;
    _cut = s.tail(_period.days);
    _layers = [_cut.cash, _cut.investments];
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    _slice();
    final s = _cut;
    Widget body;
    if (s.length < 2) {
      body = Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Text(
          'Not enough history yet. The chart fills in as entries come in and accounts sync.',
          style: TextStyle(color: p.muted),
        ),
      );
    } else {
      final change = s.total(s.length - 1) - s.total(0);
      body = Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BalanceChart(
              from: s.from,
              layers: _layers,
              colors: const [cashColor, investColor],
              layerNames: const ['Cash', 'Investments'],
              currency: widget.currency,
              caption: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: money(change, widget.currency, signed: true),
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: change < 0
                            ? p.danger
                            : change > 0
                            ? p.positive
                            : p.ink,
                      ),
                    ),
                    TextSpan(
                      text: _period == ChartPeriod.all ? ' over the whole history' : ' over the ${_period.spoken}',
                    ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: p.muted),
              ),
            ),
            const SizedBox(height: 10),
            PeriodChips(value: _period, onChanged: (x) => setState(() => _period = x)),
          ],
        ),
      );
    }
    return GroupSection(
      title: 'Over time',
      child: Padding(padding: const EdgeInsets.only(top: 8), child: body),
    );
  }
}

/// Horizontal bars, one per account, with each one's share.
class _Parts extends StatelessWidget {
  const _Parts({required this.title, required this.parts, required this.of, required this.currency});
  final String title;
  final List<WorthPart> parts;
  final int of;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    if (parts.isEmpty) return const SizedBox.shrink();
    return GroupSection(
      title: title,
      trailing: Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Text(
          money(title == 'Owed' ? -of : of, currency),
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.ink),
        ),
      ),
      child: Column(
        children: [
          for (var i = 0; i < parts.length; i++) ...[
            if (i > 0) Divider(height: 1, indent: 16, color: p.line),
            _PartRow(part: parts[i], of: of, currency: currency),
          ],
        ],
      ),
    );
  }
}

class _PartRow extends StatelessWidget {
  const _PartRow({required this.part, required this.of, required this.currency});
  final WorthPart part;
  final int of;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final share = of <= 0 ? 0.0 : (part.cents.abs() / of).clamp(0.0, 1.0);
    final pct = (share * 100).round();
    final a = part.account;
    return InkWell(
      onTap: a == null
          ? null
          : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => AccountPage(accountId: a.id))),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    part.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: p.ink),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  money(part.cents, currency),
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                    color: part.cents < 0 ? p.danger : p.ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(
                  child: Text(
                    part.detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: p.muted),
                  ),
                ),
                Text('$pct%', style: TextStyle(fontSize: 13, color: p.muted)),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: SizedBox(
                height: 6,
                child: Stack(
                  children: [
                    Positioned.fill(child: ColoredBox(color: p.raised)),
                    FractionallySizedBox(
                      widthFactor: share,
                      heightFactor: 1,
                      child: ColoredBox(color: part.color),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Net worth" with its total, at the top of the account list; opens [NetWorthPage].
class NetWorthRow extends StatefulWidget {
  const NetWorthRow({super.key, required this.currency});
  final String currency;

  @override
  State<NetWorthRow> createState() => _NetWorthRowState();
}

class _NetWorthRowState extends State<NetWorthRow> {
  Stream<int>? _stream;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final db = context.db;
    // Only today's total is needed here, so no history is worked out.
    _stream ??= db
        .customSelect(
          "SELECT 'net worth today'",
          readsFrom: {db.accounts, db.entries, db.balanceSnapshots, db.savingsMoves, db.savingsGoals, db.holdings},
        )
        .watch()
        .asyncMap((_) async {
          final goals = await db.select(db.savingsGoals).get();
          final accounts = await db.select(db.accounts).get();
          // A balance already holds what came before it, so only entries after the oldest one add to it.
          final since = [for (final a in accounts) ?a.balanceAt]..sort();
          final (assets, owed) = NetWorthView.partsOf(
            accounts: accounts,
            entries: since.isEmpty ? const [] : await db.entriesFrom(since.first),
            snapshots: await db.select(db.balanceSnapshots).get(),
            moves: await db.select(db.savingsMoves).get(),
            bought: {
              for (final g in goals)
                if (isBought(g)) g.id,
            },
            holdings: await db.select(db.holdings).get(),
            now: DateTime.now(),
            currency: await walletCurrency(db),
          );
          return [...assets, ...owed].fold<int>(0, (t, x) => t + x.cents);
        });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return WatchBuilder<int>(
      watch: () => _stream!,
      builder: (context, snap) {
        final total = snap.data;
        return InkWell(
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NetWorthPage())),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Net worth',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.ink),
                  ),
                ),
                if (total != null)
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(
                        money(total, widget.currency),
                        maxLines: 1,
                        style: TextStyle(
                          fontFamily: 'Inter',
                          fontSize: 20,
                          fontWeight: FontWeight.w500,
                          color: p.ink,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                Icon(Icons.chevron_right_rounded, color: p.muted),
              ],
            ),
          ),
        );
      },
    );
  }
}

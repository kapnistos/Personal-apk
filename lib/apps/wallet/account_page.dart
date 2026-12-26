import 'package:drift/drift.dart' show OrderingTerm, StringExpressionOperators;
import 'package:flutter/material.dart';

import '../../shell/shell.dart' show aboveBar;
import '../../core/db/database.dart';
import '../../core/finance/balances.dart';
import '../../core/build_switches.dart';
import '../../core/finance/bank_consent.dart';
import '../../core/finance/secrets.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'accounts_page.dart';
import 'balance_chart.dart';
import '../../core/finance/wallet_currency.dart';
import 'connections_page.dart';
import 'wallet_logic.dart' show EntrySearch;
import 'wallet_model.dart';
import 'wallet_page.dart' show EntryTile, WalletPage, editEntry;

/// Everything one account page shows, worked out once per database change.
class AccountView {
  AccountView({
    required this.account,
    required this.state,
    required this.entries,
    required this.subs,
    required this.history,
    required this.portfolio,
    required this.connection,
    required this.now,
  });

  final Account account;
  final AccountState state;

  /// Newest first.
  final List<Entry> entries;
  final List<Subscription> subs;
  final AccountHistory history;

  /// Broker accounts: cash plus invested value per day, from the broker's own snapshots.
  final List<int?>? portfolio;
  final FinConnection? connection;
  final DateTime now;

  static const maxYears = 5;

  static Future<AccountView?> load(AppDatabase db, int id, {DateTime? at}) async {
    final now = at ?? DateTime.now();
    final a = await (db.select(db.accounts)..where((x) => x.id.equals(id))).getSingleOrNull();
    if (a == null) return null;
    final entries =
        await (db.select(db.entries)
              ..where((e) => e.account.lower().equals(a.name.toLowerCase()))
              ..orderBy([(e) => OrderingTerm.desc(e.date), (e) => OrderingTerm.desc(e.id)]))
            .get();
    final subs = await db.select(db.subscriptions).get();
    final snaps = await (db.select(
      db.balanceSnapshots,
    )..where((s) => s.account.lower().equals(a.name.toLowerCase()))).get();
    final cap = DateTime(now.year - maxYears, now.month, now.day);
    final from = historyStart(accounts: [a], entries: entries, snapshots: snaps, now: now, cap: cap);
    final wallet = await walletCurrency(db);
    final history = AccountHistory.of(a, entries: entries, snapshots: snaps, from: from, now: now, currency: wallet);
    List<int?>? portfolio;
    if (isInvestmentAccount(a) && a.provider.isNotEmpty) {
      final ps = await (db.select(db.portfolioSnapshots)..where((s) => s.provider.equals(a.provider))).get();
      final latest = ps.isEmpty ? null : ps.reduce((x, y) => x.day.compareTo(y.day) > 0 ? x : y);
      // The broker's figures are in its own currency, this page is in the wallet's.
      final factor = brokerFactor([a], latest, wallet);
      if (ps.isNotEmpty && factor != null) {
        final first = ps.map((s) => s.day).reduce((x, y) => x.compareTo(y) <= 0 ? x : y);
        final start = DateTime.tryParse(first) ?? now;
        portfolio = carryForward(start.isBefore(cap) ? cap : start, now, {
          for (final s in ps) s.day: ((s.cashCents + s.investedValueCents) * factor).round(),
        });
      }
    }
    FinConnection? conn;
    if (a.connectionId != null) {
      conn = await (db.select(db.finConnections)..where((c) => c.id.equals(a.connectionId!))).getSingleOrNull();
    }
    return AccountView(
      account: a,
      state: AccountState(a, entries, subs, now: now),
      entries: entries,
      subs: subs,
      history: history,
      portfolio: portfolio,
      connection: conn,
      now: now,
    );
  }

  static Stream<AccountView?> watch(AppDatabase db, int id) => db
      .customSelect(
        // Streams with the same text are one stream, whatever they read from.
        "SELECT 'account'",
        readsFrom: {
          db.accounts,
          db.entries,
          db.subscriptions,
          db.balanceSnapshots,
          db.portfolioSnapshots,
          db.finConnections,
        },
      )
      .watch()
      .asyncMap((_) => load(db, id));
}

String accountKindLabel(Account a) => switch (a.kind) {
  'savings' => 'Savings account',
  'card' => 'Credit card',
  'broker' => 'Investment account',
  _ => 'Current account',
};

/// Where the account's numbers come from: the bank's or broker's name, or "Kept by hand".
String accountSource(Account a, FinConnection? c) => switch (a.provider) {
  '' => 'Kept by hand',
  'trading212' => 'Trading 212',
  _ => c?.institution ?? 'Linked bank',
};

/// One account: balance, how it moved, this month and every transaction on it.
class AccountPage extends StatefulWidget {
  const AccountPage({super.key, required this.accountId, this.secrets});
  final int accountId;

  /// For tests.
  final FinanceSecrets? secrets;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  Stream<AccountView?>? _stream;
  final _search = TextEditingController();

  /// Whether the bank key is on this device, so Reconnect works here (only on the computer).
  bool _bankKeyHere = false;

  @override
  void initState() {
    super.initState();
    if (!hasBankLinks) return;
    (widget.secrets ?? FinanceSecrets()).enableBanking().then((k) {
      if (mounted && k != null) setState(() => _bankKeyHere = true);
    }, onError: (_) {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _stream ??= AccountView.watch(context.db, widget.accountId);
  }

  @override
  void didUpdateWidget(AccountPage old) {
    super.didUpdateWidget(old);
    if (old.accountId != widget.accountId) {
      _stream = AccountView.watch(context.db, widget.accountId);
      _search.clear();
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currency = context.settings.currency;
    return WatchBuilder<AccountView?>(
      watch: () => _stream!,
      args: _stream,
      builder: (context, snap) {
        final v = snap.data;
        if (v == null) {
          return Scaffold(
            appBar: HubBar(),
            body: snap.connectionState == ConnectionState.waiting
                ? const SizedBox.shrink()
                : const EmptyState(
                    icon: Icons.account_balance_outlined,
                    title: 'Account removed',
                    message: 'This account is no longer in your wallet.',
                  ),
          );
        }
        final a = v.account;
        Widget block(Widget child, {double bottom = 16}) => SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, bottom),
            child: ContentWidth(child: child),
          ),
        );
        return Scaffold(
          appBar: HubBar(
            title: Text(a.name),
            actions: [
              IconButton(
                tooltip: 'Edit account',
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => editAccount(context, account: a),
              ),
              const SizedBox(width: 4),
            ],
          ),
          floatingActionButton: isInvestmentAccount(a)
              ? null
              : aboveBar(
                  FloatingActionButton.extended(
                    heroTag: 'account-add',
                    onPressed: () => editEntry(context, account: a.name),
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('Add'),
                  ),
                ),
          body: CustomScrollView(
            slivers: [
              block(_Header(view: v, currency: currency, bankKeyHere: _bankKeyHere), bottom: 20),
              block(_HistoryCard(view: v, currency: currency), bottom: 20),
              block(_ThisMonth(state: v.state, currency: currency), bottom: 20),
              if (!isInvestmentAccount(a) || v.state.recurring.isNotEmpty)
                block(_Recurring(view: v, currency: currency), bottom: 20),
              if (isInvestmentAccount(a) && v.entries.isEmpty)
                block(
                  OutlinedButton.icon(
                    onPressed: () =>
                        Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WalletPage(initialTab: 2))),
                    icon: const Icon(Icons.show_chart_rounded, size: 18),
                    label: const Text('Positions and activity'),
                  ),
                  bottom: 40,
                )
              else
                _Transactions(view: v, currency: currency, search: _search),
              SliverToBoxAdapter(child: SizedBox(height: 96 + MediaQuery.paddingOf(context).bottom)),
            ],
          ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.view, required this.currency, this.bankKeyHere = false});
  final AccountView view;
  final String currency;
  final bool bankKeyHere;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final a = view.account;
    final s = view.state;
    final c = view.connection;
    final initial = a.name.trim().isEmpty ? '?' : a.name.trim().characters.first.toUpperCase();
    final sub = [accountSource(a, c), if (a.number.isNotEmpty) '•••• ${a.number}', accountKindLabel(a)].join(' · ');
    final linked = a.provider.isNotEmpty;
    final synced = a.syncedAt ?? c?.lastSyncAt;
    String? consent;
    var warn = false;
    if (c != null) {
      final days = consentDaysLeft(c, view.now);
      final level = consentLevel(c, view.now);
      if (level == ConsentLevel.ended) {
        consent = bankKeyHere
            ? 'Consent ended. Reconnect to keep it up to date.'
            : 'Consent ended. Reconnect on your computer to keep it up to date.';
        warn = true;
      } else if (c.status == 'error') {
        consent = c.lastError.isEmpty ? 'The last sync failed.' : 'The last sync failed: ${c.lastError}';
        warn = true;
      } else if (level == ConsentLevel.warn) {
        consent = '${bankAccessEndsText(c.institution, days)} · ${reconnectHint(keyHere: bankKeyHere)}';
        warn = true;
      } else if (level == ConsentLevel.info) {
        consent = accessEndsText(days);
      }
    }
    final balanceText = money(s.balance, currency);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: Color(a.color), shape: BoxShape.circle),
              child: Text(
                initial,
                style: TextStyle(color: textOn(Color(a.color)), fontSize: 17, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                sub,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: p.muted),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (s.hasBalance || view.history.hasBalance)
          Semantics(
            label: 'Balance $balanceText',
            excludeSemantics: true,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: BigAmount(balanceText, size: 40, color: s.balance < 0 ? p.danger : p.ink),
            ),
          )
        else
          Text(
            'No balance yet',
            style: TextStyle(fontFamily: 'Inter', fontSize: 28, color: p.muted),
          ),
        const SizedBox(height: 6),
        if (linked && synced != null)
          Text(
            'Synced ${relativeTime(synced, now: view.now)}',
            style: TextStyle(fontSize: 13.5, color: p.muted),
          )
        else if (!linked && a.balanceAt != null)
          Text(
            'Set ${relativeTime(a.balanceAt!, now: view.now)}. Entries on ${a.name} since then are counted in.',
            style: TextStyle(fontSize: 13.5, color: p.muted),
          ),
        if (consent != null) ...[
          const SizedBox(height: 10),
          Material(
            color: p.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: warn ? p.accent.withValues(alpha: 0.5) : p.line),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: hasBankLinks
                  ? () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ConnectionsPage()))
                  : null,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                child: Row(
                  children: [
                    Icon(
                      warn ? Icons.link_off_rounded : Icons.verified_user_outlined,
                      size: 20,
                      color: warn ? p.accent : p.muted,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(consent, style: TextStyle(fontSize: 14, color: warn ? p.ink : p.muted)),
                    ),
                    if (hasBankLinks) Icon(Icons.chevron_right_rounded, color: p.muted),
                  ],
                ),
              ),
            ),
          ),
        ],
        if (!linked) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => setAccountBalance(context, a),
            icon: const Icon(Icons.account_balance_wallet_outlined, size: 18),
            label: const Text('Set current balance'),
          ),
        ],
      ],
    );
  }
}

/// Balance over time (or portfolio value for a broker), with period chips.
class _HistoryCard extends StatefulWidget {
  const _HistoryCard({required this.view, required this.currency});
  final AccountView view;
  final String currency;

  @override
  State<_HistoryCard> createState() => _HistoryCardState();
}

class _HistoryCardState extends State<_HistoryCard> {
  var _period = ChartPeriod.quarter;
  List<int?>? _source;
  ChartPeriod? _cutFor;
  ({DateTime from, List<int> values})? _cut;

  /// The chosen period of the series, with the days before anything was known left off.
  ({DateTime from, List<int> values}) _slice(List<int?> all, DateTime from) {
    if (identical(all, _source) && _cutFor == _period && _cut != null) return _cut!;
    final days = _period.days;
    var start = days == null || days >= all.length ? 0 : all.length - days;
    while (start < all.length && all[start] == null) {
      start++;
    }
    final values = [for (var i = start; i < all.length; i++) all[i] ?? 0];
    _source = all;
    _cutFor = _period;
    return _cut = (from: DateTime(from.year, from.month, from.day + start), values: values);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final v = widget.view;
    final broker = v.portfolio != null;
    final all = v.portfolio ?? v.history.values;
    final allFrom = broker ? DateTime(v.now.year, v.now.month, v.now.day - (all.length - 1)) : v.history.from;
    final show = v.history.hasBalance || broker;
    final cut = show ? _slice(all, allFrom) : null;
    final color = broker ? const Color(0xFF5B6B7A) : Color(v.account.color);
    Widget body;
    if (cut == null || cut.values.length < 2) {
      body = Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Text(
          !show
              ? 'Set the balance your banking app shows to see how it moves from here on.'
              : 'Not enough history yet. The chart fills in as entries come in and the account syncs.',
          style: TextStyle(color: p.muted),
        ),
      );
    } else {
      final change = cut.values.last - cut.values.first;
      body = Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BalanceChart(
              from: cut.from,
              layers: [cut.values],
              colors: [color],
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
                    TextSpan(text: ' over the ${_period.spoken == 'all time' ? 'whole history' : _period.spoken}'),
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
      title: broker ? 'Portfolio value' : 'Balance',
      trailing: broker
          ? TextButton(
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WalletPage(initialTab: 2))),
              child: const Text('Investing'),
            )
          : null,
      child: Padding(padding: const EdgeInsets.only(top: 8), child: body),
    );
  }
}

class _ThisMonth extends StatelessWidget {
  const _ThisMonth({required this.state, required this.currency});
  final AccountState state;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final net = state.monthIn - state.monthOut;
    Widget stat(String label, int cents, {bool signed = false, Color? color}) => Expanded(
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
              money(cents, currency, signed: signed),
              maxLines: 1,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: color ?? p.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
    return GroupSection(
      title: 'This month',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Row(
          children: [
            stat('Money in', state.monthIn, color: state.monthIn > 0 ? p.positive : null),
            const SizedBox(width: 8),
            stat('Money out', state.monthOut),
            const SizedBox(width: 8),
            stat('Net', net, signed: true, color: net < 0 ? p.danger : null),
          ],
        ),
      ),
    );
  }
}

class _Recurring extends StatelessWidget {
  const _Recurring({required this.view, required this.currency});
  final AccountView view;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final a = view.account;
    final s = view.state;
    return GroupSection(
      title: 'Recurring on this account',
      trailing: TextButton(onPressed: () => assignRecurring(context, a, view.subs), child: const Text('Choose')),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          children: [
            if (s.recurring.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Text(
                  'Pick which of your recurring payments and income go through ${a.name}.',
                  style: TextStyle(color: p.muted),
                ),
              ),
            for (final r in s.recurring)
              ListTile(
                dense: true,
                leading: Icon(categoryInfo(r.category).icon, color: categoryInfo(r.category).color, size: 20),
                title: Text(
                  r.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
                subtitle: Text(
                  '${periodLabel(r.periodMonths)} · next ${friendlyDay(r.nextDate)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Text(
                  money(r.kind.sign * r.amountCents, currency, signed: true),
                  style: TextStyle(fontWeight: FontWeight.w600, color: r.kind.sign > 0 ? p.positive : p.ink),
                ),
              ),
            if (s.recurring.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('Per month', style: TextStyle(color: p.muted)),
                    ),
                    Text(money(s.monthly, currency, signed: true), style: const TextStyle(fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            if (s.dueThisMonth != 0 && s.hasBalance)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('After this month\'s bills', style: TextStyle(color: p.muted)),
                    ),
                    Text(money(s.afterBills, currency), style: const TextStyle(fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The account's transactions, newest first and grouped by day, with a search field. Only this part
/// rebuilds while typing.
class _Transactions extends StatefulWidget {
  const _Transactions({required this.view, required this.currency, required this.search});
  final AccountView view;
  final String currency;
  final TextEditingController search;

  @override
  State<_Transactions> createState() => _TransactionsState();
}

class _TransactionsState extends State<_Transactions> {
  List<Entry>? _for;
  String? _query;
  List<(DateTime, List<Entry>)> _days = const [];

  List<(DateTime, List<Entry>)> _group(List<Entry> entries, String query) {
    if (identical(entries, _for) && query == _query) return _days;
    final out = <(DateTime, List<Entry>)>[], dayOf = daysOf();
    final wanted = EntrySearch(query);
    for (final e in entries) {
      if (!wanted.matches(e)) continue;
      final d = dayOf(e.date);
      if (out.isNotEmpty && out.last.$1 == d) {
        out.last.$2.add(e);
      } else {
        out.add((d, [e]));
      }
    }
    _for = entries;
    _query = query;
    return _days = out;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final v = widget.view;
    final currency = widget.currency;
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: ContentWidth(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 16, 8),
              child: Text(
                'Transactions',
                style: TextStyle(
                  fontFamily: 'Inter',
                  fontSize: 20,
                  fontWeight: FontWeight.w500,
                  letterSpacing: -0.4,
                  color: p.ink,
                ),
              ),
            ),
          ),
        ),
        if (v.entries.length > 3)
          SliverToBoxAdapter(
            child: ContentWidth(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  controller: widget.search,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Search ${v.account.name}',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: ListenableBuilder(
                      listenable: widget.search,
                      builder: (context, _) => widget.search.text.isEmpty
                          ? const SizedBox.shrink()
                          : IconButton(
                              tooltip: 'Clear search',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: widget.search.clear,
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: widget.search,
          builder: (context, value, _) {
            final days = _group(v.entries, value.text);
            if (days.isEmpty) {
              return SliverToBoxAdapter(
                child: ContentWidth(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                    child: Text(
                      v.entries.isEmpty
                          ? 'Nothing booked on ${v.account.name} yet. Entries whose account is "${v.account.name}" '
                                'show up here, including bank imports and recurring payments.'
                          : 'Nothing matches "${value.text.trim()}".',
                      style: TextStyle(color: p.muted),
                    ),
                  ),
                ),
              );
            }
            return SliverList.builder(
              itemCount: days.length,
              itemBuilder: (context, i) {
                final (d, list) = days[i];
                final total = list.fold<int>(0, (s, e) => s + entryDelta(e));
                return ContentWidth(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  friendlyDay(d, now: v.now),
                                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.ink),
                                ),
                              ),
                              Text(
                                money(total, currency, signed: true),
                                style: TextStyle(fontSize: 14, color: p.muted),
                              ),
                            ],
                          ),
                        ),
                        Material(
                          color: p.surface,
                          borderRadius: BorderRadius.circular(14),
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            children: [
                              for (var j = 0; j < list.length; j++) ...[
                                if (j > 0) const Divider(indent: 68, height: 1),
                                EntryTile(entry: list[j], currency: currency),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
      ],
    );
  }
}

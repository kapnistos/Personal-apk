import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../shell/shell.dart' show Shell, aboveBar;

import 'package:intl/intl.dart';

import '../../core/build_switches.dart';
import '../../core/db/database.dart';
import '../../core/finance/forecast.dart';
import '../../core/finance/own_transfers.dart';
import '../../core/finance/splits_store.dart';
import '../../core/finance/your_share.dart';
import '../../core/finance/currency_change.dart';
import '../../core/format.dart';
import '../../core/motion.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'account_page.dart';
import 'accounts_page.dart';
import 'analysis_page.dart';
import 'bank_import.dart';
import 'connections_page.dart';
import 'duplicates_page.dart';
import 'entry_suggest.dart';
import 'entry_undo.dart';
import 'goals_page.dart';
import 'import_preview.dart';
import 'insights.dart';
import 'insights_page.dart';
import 'investing_page.dart';
import 'month_bar.dart' show pickMonth;
import 'monthly_report_page.dart';
import 'net_worth_page.dart';
import 'own_transfers_page.dart';
import 'pace_card.dart';
import 'performance_section.dart' show compactMoney;
import 'planner_page.dart';
import 'savings_page.dart';
import 'split_follow.dart';
import 'splits_page.dart';
import 'transactions_page.dart';
import 'year_page.dart';
import 'subscriptions_page.dart';
import 'wallet_logic.dart';
import 'wallet_model.dart';

import 'package:hub/core/snack.dart';

const _wideBreakpoint = 820.0;
const _wideMaxWidth = 1040.0;

class WalletPage extends StatefulWidget {
  const WalletPage({super.key, this.initialTab = 0});

  /// 0 Spending, 1 Savings, 2 Investing, 3 Goals.
  final int initialTab;

  @override
  State<WalletPage> createState() => _WalletPageState();
}

class _WalletPageState extends State<WalletPage> with SingleTickerProviderStateMixin {
  late final _tabs = TabController(
    length: 4,
    vsync: this,
    initialIndex: widget.initialTab,
    animationDuration: Motion.reduced(context) ? Duration.zero : Motion.move,
  )..addListener(() => setState(() {}));

  /// Whether amounts from outside are still in another currency than the one they are shown in (wallet_currency.dart).
  bool _behind = false;

  @override
  void initState() {
    super.initState();
    _settle();
  }

  Future<void> _settle() async {
    var done = false;
    try {
      done = await WalletCurrency(context.db).settle();
    } catch (_) {
      // Told on the page.
    }
    if (mounted && _behind == done) setState(() => _behind = !done);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Widget _notConverted(BuildContext context) => ContentWidth(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'What came from your bank is not in ${context.settings.currency} yet, so totals are wrong. Ember needs '
              'the internet once for the exchange rates.',
              style: TextStyle(color: Palette.of(context).danger, fontSize: 13.5, height: 1.4),
            ),
          ),
          TextButton(onPressed: _settle, child: const Text('Try again')),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final hidden = context.settings.hideAmounts;
    // Spending has its own round Add button at the top of the page.
    final fab = switch (_tabs.index) {
      0 => null,
      1 => FloatingActionButton.extended(
        heroTag: 'wallet-goal',
        onPressed: () => editGoal(context),
        icon: const Icon(Icons.savings_outlined),
        label: const Text('New goal'),
      ),
      3 => FloatingActionButton.extended(
        heroTag: 'wallet-purchase',
        onPressed: () => editPurchaseGoal(context),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Plan a purchase'),
      ),
      _ => FloatingActionButton.extended(
        heroTag: 'wallet-holding',
        onPressed: () => editHolding(context),
        icon: const Icon(Icons.add_chart_rounded),
        label: const Text('Add holding'),
      ),
    };
    final canPop = ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
    final hasMenu = !canPop && Shell.hasMenu(context);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 68,
        centerTitle: true,
        automaticallyImplyLeading: false,
        leadingWidth: 72,
        leading: canPop
            ? Center(
                child: _RoundButton(
                  size: 40,
                  icon: Icons.arrow_back_rounded,
                  tooltip: 'Back',
                  onTap: () => Navigator.of(context).maybePop(),
                ),
              )
            : hasMenu
            ? Center(
                child: _RoundButton(
                  size: 40,
                  icon: Icons.drag_handle_rounded,
                  tooltip: 'Menu',
                  onTap: () => Shell.openMenu(context),
                ),
              )
            : null,
        title: const Text(
          'Wallet',
          style: TextStyle(fontFamily: display, fontSize: 20, fontWeight: FontWeight.w500, letterSpacing: -0.3),
        ),
        actions: [
          IconButton(
            tooltip: hidden ? 'Show amounts' : 'Hide amounts',
            style: IconButton.styleFrom(
              backgroundColor: p.surface,
              side: BorderSide(color: p.line),
              fixedSize: const Size(40, 40),
            ),
            iconSize: 20,
            icon: Icon(
              hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined,
              color: hidden ? p.accent : p.ink,
            ),
            onPressed: () {
              HapticFeedback.selectionClick();
              context.settings.setHideAmounts(!hidden);
            },
          ),
          const SizedBox(width: 6),
          PopupMenuButton<String>(
            tooltip: 'More',
            style: IconButton.styleFrom(
              backgroundColor: p.surface,
              side: BorderSide(color: p.line),
              fixedSize: const Size(40, 40),
            ),
            icon: Icon(Icons.more_horiz_rounded, size: 20, color: p.ink),
            onSelected: (v) {
              if (v == 'transactions') {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TransactionsPage()));
              }
              if (v == 'insights') {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const InsightsPage()));
              }
              if (v == 'report') {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MonthlyReportPage()));
              }
              if (v == 'analysis') {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AnalysisPage()));
              }
              if (v == 'recurring') {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SubscriptionsPage()));
              }
              if (v == 'import') importBankFile(context);
              if (v == 'banks') showBankHelp(context);
              if (hasBankLinks) {
                if (v == 'connections') {
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ConnectionsPage()));
                }
              }
              if (v == 'year') Navigator.of(context).push(MaterialPageRoute(builder: (_) => const YearPage()));
              if (v == 'duplicates') {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DuplicatesPage()));
              }
              if (v == 'export') exportEntries(context);
              if (v == 'budget') editSpendTarget(context);
              if (v == 'planner') Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PlannerPage()));
              if (v == 'splits') Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SplitsPage()));
              if (v == 'own') Navigator.of(context).push(MaterialPageRoute(builder: (_) => const OwnTransfersPage()));
            },
            itemBuilder: (_) => [
              if (hasBankLinks) const PopupMenuItem(value: 'connections', child: Text('Connections and sync')),
              const PopupMenuItem(value: 'insights', child: Text('Insights')),
              const PopupMenuItem(value: 'report', child: Text('Monthly report')),
              const PopupMenuItem(value: 'planner', child: Text('Plan ahead')),
              const PopupMenuItem(value: 'analysis', child: Text('Analysis and budgets')),
              const PopupMenuItem(value: 'transactions', child: Text('All transactions')),
              const PopupMenuItem(value: 'splits', child: Text('Shared expenses')),
              const PopupMenuItem(value: 'own', child: Text('Transfers between my accounts')),
              const PopupMenuItem(value: 'recurring', child: Text('Recurring payments')),
              const PopupMenuItem(value: 'budget', child: Text('Monthly budget')),
              const PopupMenuItem(value: 'year', child: Text('Year overview and taxes')),
              const PopupMenuItem(value: 'import', child: Text('Import bank export')),
              const PopupMenuItem(value: 'duplicates', child: Text('Possible duplicates')),
              const PopupMenuItem(value: 'export', child: Text('Export to CSV')),
              const PopupMenuItem(
                value: 'banks',
                child: Text(hasBankLinks ? 'Linking your banks' : 'Files from your bank'),
              ),
            ],
          ),
          const SizedBox(width: 12),
        ],
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(MediaQuery.textScalerOf(context).scale(16) + 36),
          child: _PillTabs(controller: _tabs, labels: const ['Spending', 'Savings', 'Investing', 'Goals']),
        ),
      ),
      floatingActionButton: aboveBar(fab),
      body: Column(
        children: [
          if (_behind) _notConverted(context),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              // Sideways swipes inside Spending change the month, so tabs change by tapping.
              physics: const NeverScrollableScrollPhysics(),
              children: [
                for (final (i, tab) in const [_SpendingTab(), SavingsTab(), InvestingTab(), GoalsTab()].indexed)
                  // Spending is kept while another tab is open: it rests then.
                  TickerMode(
                    enabled: i == _tabs.index || (_tabs.indexIsChanging && i == _tabs.previousIndex),
                    child: tab,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Shrinks a little while pressed, then springs back, so taps feel physical.
class _Press extends StatefulWidget {
  const _Press({required this.child, this.onTap});
  final Widget child;
  final VoidCallback? onTap;

  @override
  State<_Press> createState() => _PressState();
}

class _PressState extends State<_Press> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onTap == null) return widget.child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _set(true),
      onTapUp: (_) => _set(false),
      onTapCancel: () => _set(false),
      onTap: widget.onTap,
      child: AnimatedScale(scale: _down ? 0.95 : 1, duration: Motion.press, curve: Motion.out, child: widget.child),
    );
  }
}

/// A round, flat button on the raised surface: back, menu, previous and next month.
class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.tooltip, this.onTap, this.size = 48});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: onTap != null,
        label: tooltip,
        excludeSemantics: true,
        child: _Press(
          onTap: onTap,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: p.surface,
              shape: BoxShape.circle,
              border: Border.all(color: p.line),
            ),
            child: Icon(icon, size: size * 0.46, color: onTap == null ? p.muted.withValues(alpha: 0.5) : p.ink),
          ),
        ),
      ),
    );
  }
}

/// Spending / Savings / Investing / Goals as clean Revolut-style capsule pills.
class _PillTabs extends StatelessWidget {
  const _PillTabs({required this.controller, required this.labels});
  final TabController controller;
  final List<String> labels;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final maxWidth = MediaQuery.sizeOf(context).width >= _wideBreakpoint ? _wideMaxWidth : 720.0;
    return ContentWidth(
      maxWidth: maxWidth,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: Align(
          alignment: Alignment.centerLeft,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < labels.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Semantics(
                      selected: controller.index == i,
                      button: true,
                      child: _Press(
                        onTap: () => controller.animateTo(i),
                        child: AnimatedContainer(
                          duration: Motion.press,
                          curve: Motion.out,
                          constraints: const BoxConstraints(minHeight: 36),
                          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 7),
                          decoration: BoxDecoration(
                            color: controller.index == i ? p.ink : p.surface,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: controller.index == i ? p.ink : p.line),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            labels[i],
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: controller.index == i ? p.background : p.muted,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SpendingTab extends StatefulWidget {
  const _SpendingTab();

  @override
  State<_SpendingTab> createState() => _SpendingTabState();
}

class _SpendingTabState extends State<_SpendingTab> with AutomaticKeepAliveClientMixin {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  EntryKind? _filter;
  bool _searching = false;
  bool _allTime = false;
  bool _showMoreInsights = false;
  final _search = TextEditingController();

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _closeSearch() => setState(() {
    _searching = false;
    _search.clear();
  });

  Widget _searchField(Palette p, {double horizontalPadding = 16}) => RepaintBoundary(
    child: Padding(
      padding: EdgeInsets.fromLTRB(horizontalPadding, 0, horizontalPadding, 10),
      child: TextField(
        controller: _search,
        autofocus: true,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: _allTime ? 'Search all transactions' : 'Search this month',
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: IconButton(
            tooltip: 'Close search',
            icon: const Icon(Icons.close_rounded),
            onPressed: _closeSearch,
          ),
        ),
      ),
    ),
  );

  DateTime get _latest => DateTime(DateTime.now().year, DateTime.now().month + 12);

  void _go(DateTime m) {
    final target = DateTime(m.year, m.month);
    if (target.isAfter(_latest)) return;
    setState(() => _month = target);
  }

  /// Compact month header with round previous / next buttons; tapping the name opens the month picker.
  Widget _monthRow(Palette p, bool isCurrent) {
    final next = DateTime(_month.year, _month.month + 1);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: _Press(
              onTap: () async {
                final picked = await pickMonth(context, _month, latest: _latest);
                if (picked != null) _go(picked);
              },
              child: Semantics(
                button: true,
                hint: 'Pick a month',
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            DateFormat('MMMM y').format(_month),
                            maxLines: 1,
                            style: TextStyle(
                              fontFamily: display,
                              fontSize: 22,
                              fontWeight: FontWeight.w500,
                              letterSpacing: -0.5,
                              color: p.ink,
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(Icons.keyboard_arrow_down_rounded, size: 20, color: p.muted),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!isCurrent)
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(38, 38),
                foregroundColor: p.accent,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => _go(DateTime(DateTime.now().year, DateTime.now().month)),
              child: const Text('Now'),
            ),
          const SizedBox(width: 4),
          _RoundButton(
            size: 38,
            icon: Icons.chevron_left_rounded,
            tooltip: 'Previous month',
            onTap: () => _go(DateTime(_month.year, _month.month - 1)),
          ),
          const SizedBox(width: 8),
          _RoundButton(
            size: 38,
            icon: Icons.chevron_right_rounded,
            tooltip: 'Next month',
            onTap: next.isAfter(_latest) ? null : () => _go(next),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final db = context.db;
    final currency = context.settings.currency;
    final next = DateTime(_month.year, _month.month + 1);
    final isCurrent = _month == DateTime(DateTime.now().year, DateTime.now().month);
    return WatchBuilder<List<Entry>>(
      watch: () => db.watchEntries(_month, next),
      args: (_month, next),
      builder: (context, snap) {
        // While the new month loads, the old month's rows must not show under the new title.
        final all = (snap.data ?? const <Entry>[])
            .where((e) => !e.date.isBefore(_month) && e.date.isBefore(next))
            .toList();
        // Totals count only what has happened so far; planned entries dated after today still list below.
        final summary = MonthSummary(bookedSoFar(all, DateTime.now()));
        final p = Palette.of(context);
        final wide = MediaQuery.sizeOf(context).width >= _wideBreakpoint;
        final maxWidth = wide ? _wideMaxWidth : 720.0;
        final showOwnTransfers = summary.ownTransfers > 0 || !context.settings.leaveOutOwnTransfers;

        Widget block(Widget child, {double bottom = 14}) => SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, bottom),
            child: ContentWidth(maxWidth: maxWidth, child: child),
          ),
        );

        final heroCard = _Press(
          onTap: () => editSpendTarget(context),
          child: SpendingHero(month: _month, monthEntries: all, currency: currency, compact: true),
        );

        Widget transactionsHeader({double horizontalPadding = 16}) => Padding(
          padding: EdgeInsets.fromLTRB(horizontalPadding, 2, horizontalPadding, 6),
          child: Row(
            children: [
              const Expanded(child: SectionLabel('Transactions')),
              IconButton(
                tooltip: _searching ? 'Close search' : 'Search transactions',
                visualDensity: VisualDensity.compact,
                icon: Icon(_searching ? Icons.close_rounded : Icons.search_rounded, size: 20),
                onPressed: () {
                  if (_searching) {
                    _closeSearch();
                  } else {
                    setState(() => _searching = true);
                  }
                },
              ),
              TextButton(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact, foregroundColor: p.accent),
                onPressed: () =>
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TransactionsPage())),
                child: const Text('See all'),
              ),
            ],
          ),
        );

        Widget filterStrip({double horizontalPadding = 16}) => SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            children: [
              Center(
                child: _ScopeSwitch(allTime: _allTime, onChanged: (v) => setState(() => _allTime = v)),
              ),
              const SizedBox(width: 8),
              for (final k in [null, EntryKind.expense, EntryKind.subscription, EntryKind.income, EntryKind.tax])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    label: Text(k == null ? 'All' : k.label),
                    selected: _filter == k,
                    onSelected: (_) => setState(() => _filter = k),
                  ),
                ),
            ],
          ),
        );

        Widget ownTransfersBanner({double horizontalPadding = 16}) => Padding(
          padding: EdgeInsets.fromLTRB(horizontalPadding, 4, horizontalPadding, 4),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const OwnTransfersPage())),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.line),
              ),
              child: Row(
                children: [
                  Icon(Icons.swap_horiz_rounded, size: 16, color: p.muted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.settings.leaveOutOwnTransfers
                          ? '${money(summary.ownTransfers, currency)} in own transfers left out'
                          : 'Own transfers counted in totals',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: p.muted),
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, size: 17, color: p.muted),
                ],
              ),
            ),
          ),
        );

        Widget transactionsFeed({required bool sliver}) => _TransactionsFeed(
          month: _month,
          monthEntries: all,
          allTime: _allTime,
          filter: _filter,
          search: _search,
          currency: currency,
          maxWidth: maxWidth,
          sliver: sliver,
        );

        final paceCard = PaceCard(month: _month, monthEntries: all, currency: currency);
        final moreInsights = _MoreInsightsCard(
          expanded: _showMoreInsights,
          onToggle: () => setState(() => _showMoreInsights = !_showMoreInsights),
          summary: summary,
          month: _month,
          all: all,
          currency: currency,
          isCurrent: isCurrent,
          onPick: _go,
        );

        return GestureDetector(
          // Swipe sideways to change month.
          onHorizontalDragEnd: (d) {
            final v = d.primaryVelocity ?? 0;
            if (v.abs() < 300) return;
            _go(DateTime(_month.year, _month.month + (v < 0 ? 1 : -1)));
          },
          child: CustomScrollView(
            primary: PrimaryScrollController.maybeOf(context) != null,
            slivers: [
              SliverToBoxAdapter(
                child: ContentWidth(maxWidth: maxWidth, child: _monthRow(p, isCurrent)),
              ),
              if (hasBankLinks) const SliverToBoxAdapter(child: ConnectionBanner()),
              if (wide) ...[
                block(
                  isCurrent
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 6,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [heroCard, const SizedBox(height: 14), const _Actions()],
                              ),
                            ),
                            const SizedBox(width: 20),
                            Expanded(flex: 5, child: _AccountsList(currency: currency)),
                          ],
                        )
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(flex: 6, child: heroCard),
                            const SizedBox(width: 20),
                            const Expanded(flex: 4, child: _Actions()),
                          ],
                        ),
                  bottom: 18,
                ),
                block(
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 6,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            transactionsHeader(horizontalPadding: 0),
                            if (_searching) _searchField(p, horizontalPadding: 0),
                            filterStrip(horizontalPadding: 0),
                            if (showOwnTransfers) ownTransfersBanner(horizontalPadding: 0),
                            RepaintBoundary(child: transactionsFeed(sliver: false)),
                          ],
                        ),
                      ),
                      const SizedBox(width: 20),
                      Expanded(
                        flex: 4,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [paceCard, const SizedBox(height: 14), moreInsights],
                        ),
                      ),
                    ],
                  ),
                  bottom: 24,
                ),
              ] else ...[
                block(heroCard, bottom: 14),
                block(const _Actions(), bottom: 14),
                if (isCurrent) block(_AccountsList(currency: currency), bottom: 16),
                SliverToBoxAdapter(
                  child: ContentWidth(maxWidth: maxWidth, child: transactionsHeader()),
                ),
                if (_searching)
                  SliverToBoxAdapter(
                    child: ContentWidth(maxWidth: maxWidth, child: _searchField(p)),
                  ),
                SliverToBoxAdapter(
                  child: ContentWidth(maxWidth: maxWidth, child: filterStrip()),
                ),
                if (showOwnTransfers)
                  SliverToBoxAdapter(
                    child: ContentWidth(maxWidth: maxWidth, child: ownTransfersBanner()),
                  ),
                transactionsFeed(sliver: true),
                block(paceCard, bottom: 14),
                block(moreInsights, bottom: 24),
              ],
              // Room for the system gesture bar, or the bottom bar when Wallet is a tab.
              SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom)),
            ],
          ),
        );
      },
    );
  }
}

/// Compact This month | All toggle pill in the Transactions header.
class _ScopeSwitch extends StatelessWidget {
  const _ScopeSwitch({required this.allTime, required this.onChanged});
  final bool allTime;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget item(String label, bool active, bool value) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (allTime != value) onChanged(value);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: active ? p.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: active ? Border.all(color: p.line) : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active ? p.ink : p.muted,
          ),
        ),
      ),
    );
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(999)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [item('This month', !allTime, false), item('All time', allTime, true)],
      ),
    );
  }
}

/// The transactions under the month, one card per day. On a phone it is a lazy sliver, so a search through
/// years builds only the days on screen; beside the insights on a wide window it is a plain column, cut at
/// [_columnCap] rows.
class _TransactionsFeed extends StatelessWidget {
  const _TransactionsFeed({
    required this.month,
    required this.monthEntries,
    required this.allTime,
    required this.filter,
    required this.search,
    required this.currency,
    required this.maxWidth,
    required this.sliver,
  });

  final DateTime month;
  final List<Entry> monthEntries;
  final bool allTime;
  final EntryKind? filter;
  final TextEditingController search;
  final String currency;
  final double maxWidth;
  final bool sliver;

  static const _allTimePreviewCap = 80;
  static const _columnCap = 200;

  @override
  Widget build(BuildContext context) {
    if (!allTime) return _feed(monthEntries);
    return WatchBuilder<List<Entry>>(
      watch: () => context.db.watchAllEntries(),
      builder: (context, snap) => _feed(snap.data ?? monthEntries),
    );
  }

  Widget _feed(List<Entry> source) => ValueListenableBuilder<TextEditingValue>(
    valueListenable: search,
    builder: (context, value, _) {
      final query = value.text.trim();
      final wanted = EntrySearch(query);
      final filtered = [
        for (final e in source)
          if ((filter == null || e.kind == filter) && wanted.matches(e)) e,
      ];
      // All time without a search is a preview above the insights; the full list has its own page.
      final cap = allTime && query.isEmpty
          ? _allTimePreviewCap
          : sliver
          ? filtered.length
          : _columnCap;
      final byDay = <DateTime, List<Entry>>{}, dayOf = daysOf();
      for (final e in filtered.take(cap)) {
        (byDay[dayOf(e.date)] ??= []).add(e);
      }
      final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));

      Widget wrap(Widget child, {double bottom = 0}) =>
          Padding(padding: EdgeInsets.fromLTRB(sliver ? 16 : 0, 4, sliver ? 16 : 0, bottom), child: child);
      final rows = <Widget Function()>[
        if (days.isEmpty)
          () => EmptyState(
            icon: Icons.receipt_long_rounded,
            title: query.isNotEmpty ? 'No matches' : 'No entries',
            message: monthEntries.isEmpty && !allTime
                ? 'Add an expense, or import a file from your bank.'
                : query.isNotEmpty
                ? 'Nothing matches "$query".${allTime ? '' : ' Try another word or switch to All time.'}'
                : 'Nothing of this type yet',
            action: monthEntries.isEmpty && !allTime && query.isEmpty
                ? OutlinedButton(onPressed: () => editEntry(context), child: const Text('Add an expense'))
                : null,
          ),
        for (final d in days)
          () => wrap(_DayGroup(key: ValueKey(d), day: d, entries: byDay[d]!, currency: currency), bottom: 8),
        if (filtered.length > cap)
          () => wrap(
            OutlinedButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => TransactionsPage(initialMonth: allTime ? null : month, initialQuery: query),
                ),
              ),
              child: Text('View all ${filtered.length} transactions'),
            ),
          ),
        () => const SizedBox(height: 14),
      ];
      Widget column() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final r in rows) r()]);
      if (!sliver) return column();
      // A usual month is built in one go and scrolls smoothest; longer lists come in day by day.
      if (filtered.length <= _allTimePreviewCap || cap == _allTimePreviewCap) {
        return SliverToBoxAdapter(
          child: ContentWidth(maxWidth: maxWidth, child: column()),
        );
      }
      return SliverList.builder(
        itemCount: rows.length,
        itemBuilder: (context, i) => ContentWidth(maxWidth: maxWidth, child: rows[i]()),
      );
    },
  );
}

/// What a day came to: only the person's share of a split bill, and nothing for money moved between their own
/// accounts, the same as the month's totals above the list.
int dayTotal(Iterable<Entry> entries, {required bool leaveOutOwn}) =>
    entries.fold(0, (t, e) => leaveOutOwn && isOwnTransfer(e) ? t : t + e.kind.sign * countedCents(e));

class _DayGroup extends StatelessWidget {
  const _DayGroup({super.key, required this.day, required this.entries, required this.currency});
  final DateTime day;
  final List<Entry> entries;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final total = dayTotal(entries, leaveOutOwn: context.settings.leaveOutOwnTransfers);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  friendlyDay(day),
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.muted),
                ),
              ),
              Text(money(total, currency, signed: true), style: TextStyle(fontSize: 13, color: p.muted)),
            ],
          ),
        ),
        RepaintBoundary(
          child: Material(
            color: p.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: p.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final (j, e) in entries.indexed)
                  Column(
                    key: ValueKey(e.id),
                    children: [
                      if (j > 0) const Divider(indent: 68, height: 1),
                      _SwipeToDelete(
                        key: const ValueKey('entry'),
                        entry: e,
                        child: EntryTile(entry: e, currency: currency),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _MoreInsightsCard extends StatelessWidget {
  const _MoreInsightsCard({
    required this.expanded,
    required this.onToggle,
    required this.summary,
    required this.month,
    required this.all,
    required this.currency,
    required this.isCurrent,
    required this.onPick,
  });

  final bool expanded;
  final VoidCallback onToggle;
  final MonthSummary summary;
  final DateTime month;
  final List<Entry> all;
  final String currency;
  final bool isCurrent;
  final ValueChanged<DateTime> onPick;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onToggle,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: p.line),
            ),
            child: Row(
              children: [
                Icon(Icons.analytics_outlined, size: 20, color: p.accent),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'More insights & charts',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.ink),
                      ),
                      Text(
                        '6-month trend, categories, patterns & forecast',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, color: p.muted),
                      ),
                    ],
                  ),
                ),
                Icon(expanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded, color: p.muted),
              ],
            ),
          ),
        ),
        if (expanded) ...[
          const SizedBox(height: 14),
          _Trend(month: month, currency: currency, onPick: onPick),
          if (isCurrent) ...[const SizedBox(height: 14), _Upcoming(currency: currency)],
          const SizedBox(height: 14),
          _Breakdown(summary: summary, month: month, currency: currency),
          const SizedBox(height: 14),
          InsightsCard(month: month, thisMonth: summary.byCategory, currency: currency),
          const SizedBox(height: 14),
          PatternsCard(entries: all, currency: currency),
          if (isCurrent) ...[const SizedBox(height: 14), _ForecastCard(currency: currency)],
        ],
      ],
    );
  }
}

/// Add (solid), Insights, Plan and Recurring as crisp Revolut-style circular quick actions.
class _Actions extends StatelessWidget {
  const _Actions();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget action(IconData icon, String label, VoidCallback onTap, {bool primary = false}) => Expanded(
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: _Press(
          onTap: onTap,
          child: Column(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: primary ? p.accent : p.surface,
                  shape: BoxShape.circle,
                  border: primary ? null : Border.all(color: p.line),
                ),
                child: Icon(icon, size: 22, color: primary ? p.onAccent : p.ink),
              ),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: p.ink),
              ),
            ],
          ),
        ),
      ),
    );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            action(Icons.add_rounded, 'Add', () => editEntry(context), primary: true),
            action(
              Icons.donut_large_rounded,
              'Insights',
              () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const InsightsPage())),
            ),
            action(
              Icons.event_note_rounded,
              'Plan',
              () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PlannerPage())),
            ),
            action(
              Icons.autorenew_rounded,
              'Recurring',
              () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SubscriptionsPage())),
            ),
          ],
        ),
      ),
    );
  }
}

/// Accounts header + sleek horizontal row of compact Revolut-style account cards.
class _AccountsList extends StatelessWidget {
  const _AccountsList({required this.currency});
  final String currency;

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    final p = Palette.of(context);
    final stripHeight = 56 + MediaQuery.textScalerOf(context).scale(36);
    return WatchBuilder<List<Account>>(
      watch: () => db.watchAccounts(),
      builder: (context, snap) {
        final accounts = snap.data ?? const <Account>[];
        return WatchBuilder<List<Subscription>>(
          watch: () => db.watchSubscriptions(),
          builder: (context, subSnap) {
            final subs = subSnap.data ?? const <Subscription>[];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      const Expanded(child: SectionLabel('Accounts')),
                      TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: p.muted,
                          minimumSize: const Size(0, 34),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: const TextStyle(fontFamily: 'Inter', fontSize: 13, fontWeight: FontWeight.w500),
                        ),
                        onPressed: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NetWorthPage())),
                        child: const Text('Net worth'),
                      ),
                      const SizedBox(width: 2),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          foregroundColor: p.accent,
                          minimumSize: const Size(0, 34),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, fontWeight: FontWeight.w600),
                        ),
                        onPressed: () => editAccount(context),
                        icon: const Icon(Icons.add_rounded, size: 17),
                        label: const Text('Add'),
                      ),
                    ],
                  ),
                ),
                if (accounts.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: p.line),
                    ),
                    child: Text(
                      'Add your bank cards to see each balance here',
                      style: TextStyle(fontSize: 13.5, color: p.muted),
                    ),
                  )
                else
                  SizedBox(
                    height: stripHeight,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: accounts.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 10),
                      itemBuilder: (context, i) {
                        final acc = accounts[i];
                        return WatchBuilder<List<Entry>>(
                          watch: () => db.watchAccountEntries(acc.name, from: AccountState.needsFrom(acc)),
                          args: (acc.name, AccountState.needsFrom(acc)),
                          builder: (context, e) => _AccountCard(
                            state: AccountState(acc, e.data ?? const <Entry>[], subs),
                            currency: currency,
                          ),
                        );
                      },
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({required this.state, required this.currency});
  final AccountState state;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final a = state.account;
    final initial = a.name.trim().isEmpty ? '?' : a.name.trim().characters.first.toUpperCase();
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => AccountPage(accountId: a.id))),
      child: Container(
        width: 142,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: p.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: Color(a.color), shape: BoxShape.circle),
                  child: Text(
                    initial,
                    style: TextStyle(color: textOn(Color(a.color)), fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    a.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.ink),
                  ),
                ),
              ],
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: state.hasBalance
                  ? Text(
                      money(state.balance, currency),
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w700,
                        color: p.ink,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    )
                  : Text(
                      'Set balance',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.accent),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Six months of spending, so a month can be judged against the ones before.
class _Trend extends StatelessWidget {
  const _Trend({required this.month, required this.currency, required this.onPick});
  final DateTime month;
  final String currency;
  final ValueChanged<DateTime> onPick;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final leaveOut = context.settings.leaveOutOwnTransfers;
    final first = DateTime(month.year, month.month - 5);
    final end = DateTime(month.year, month.month + 1);
    return WatchBuilder<List<Entry>>(
      watch: () => context.db.watchEntries(first, end),
      args: (first, end),
      builder: (context, snap) {
        final months = [for (var i = 0; i < 6; i++) DateTime(first.year, first.month + i)];
        final out = {for (final m in months) m: 0};
        // Planned entries dated after today are not spent yet.
        final entries = bookedSoFar(snap.data ?? const <Entry>[], DateTime.now());
        final skip = ownTransferIds(entries, enabled: leaveOut);
        for (final e in entries) {
          if (e.kind.sign >= 0 || skip.contains(e.id)) continue;
          final k = DateTime(e.date.year, e.date.month);
          if (out.containsKey(k)) out[k] = out[k]! + countedCents(e);
        }
        final maxV = out.values.fold<int>(1, math.max);
        // Compare with the other months that have spending, not with itself.
        final others = [
          for (final e in out.entries)
            if (e.key != month && e.value > 0) e.value,
        ];
        final avg = others.isEmpty ? 0.0 : others.fold<int>(0, (a, b) => a + b) / others.length;
        return WalletSection(
          title: 'Spending, last 6 months',
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  // Bars plus two labels that grow with the text size.
                  height: 76 + MediaQuery.textScalerOf(context).scale(38),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final m in months)
                        Expanded(
                          child: Semantics(
                            button: true,
                            label: '${DateFormat.MMMM().format(m)}, ${money(out[m]!, currency)} spent',
                            excludeSemantics: true,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => onPick(m),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  if (m == month && out[m]! > 0)
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        compactMoney(out[m]!, currency),
                                        maxLines: 1,
                                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                  const SizedBox(height: 4),
                                  Container(
                                    height: math.max(3, 64 * out[m]! / maxV),
                                    margin: const EdgeInsets.symmetric(horizontal: 8),
                                    decoration: BoxDecoration(
                                      color: m == month ? p.accent : p.accent.withValues(alpha: 0.28),
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    DateFormat.MMM().format(m),
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.clip,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: m == month ? p.ink : p.muted,
                                      fontWeight: m == month ? FontWeight.w600 : FontWeight.w400,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (avg > 0 && out[month]! > 0) ...[
                  const SizedBox(height: 10),
                  Text(
                    (out[month]! / avg - 1).abs() < 0.03
                        ? 'About the same as your average month'
                        : out[month]! > avg
                        ? '${((out[month]! / avg - 1) * 100).round()}% above your average month'
                        : '${((1 - out[month]! / avg) * 100).round()}% below your average month',
                    style: TextStyle(color: p.muted, fontSize: 13.5),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Recurring payments and income due in the next 30 days.
class _Upcoming extends StatelessWidget {
  const _Upcoming({required this.currency});
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return WatchBuilder<List<Subscription>>(
      watch: () => context.db.watchSubscriptions(),
      builder: (context, snap) {
        final due = billCalendar(snap.data ?? const <Subscription>[], DateTime.now());
        if (due.isEmpty) return const SizedBox.shrink();
        final total = due.fold<int>(0, (t, b) => t + b.sub.kind.sign * b.sub.amountCents);
        return WalletSection(
          title: 'Next 30 days',
          trailing: Padding(
            padding: const EdgeInsets.only(right: 4),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(money(total, currency, signed: true), style: TextStyle(color: p.muted, fontSize: 13.5)),
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              children: [
                for (final b in due.take(6))
                  ListTile(
                    dense: true,
                    leading: Icon(
                      categoryInfo(b.sub.category).icon,
                      color: categoryInfo(b.sub.category).color,
                      size: 20,
                    ),
                    title: Text(
                      b.sub.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                    subtitle: Text(friendlyDay(b.date)),
                    trailing: Text(
                      money(b.sub.kind.sign * b.sub.amountCents, currency, signed: true),
                      style: TextStyle(fontWeight: FontWeight.w600, color: b.sub.kind.sign > 0 ? p.positive : p.ink),
                    ),
                    onTap: () =>
                        Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SubscriptionsPage())),
                  ),
                if (due.length > 6)
                  TextButton(
                    onPressed: () =>
                        Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SubscriptionsPage())),
                    child: Text('See all ${due.length}'),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Breakdown extends StatelessWidget {
  const _Breakdown({required this.summary, required this.month, required this.currency});
  final MonthSummary summary;
  final DateTime month;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final settings = context.settings;
    final settingsBudgets = parseCategoryBudgets(settings.raw(categoryBudgetsKey));
    return WatchBuilder<List<Budget>>(
      watch: () => context.db.watchBudgets(),
      builder: (context, snap) {
        final budgets = mergeCategoryBudgets(settingsBudgets, snap.data ?? const <Budget>[]);
        if (summary.out == 0 && budgets.isEmpty) return const SizedBox.shrink();
        final spent = {...summary.byCategory, for (final k in budgets.keys) k: summary.byCategory[k] ?? 0};
        final cats = spent.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
        final now = DateTime.now();
        final status = {
          for (final k in budgets.keys) k: budgetStatus(spent: spent[k]!, budget: budgets[k]!, month: month, now: now),
        };
        final alerts = {for (final k in budgets.keys) k: budgetAlertLevel(spent[k]!, budgets[k]!)};
        final over100Count = alerts.values.where((a) => a == BudgetAlert.over100).length;
        final warn80Count = alerts.values.where((a) => a == BudgetAlert.warn80).length;
        final overCount = status.values.where((s) => s.state == BudgetState.over).length;
        final watchCount = status.values.where((s) => s.state == BudgetState.watch).length;
        // Budgeted categories first so their progress is easy to find, then the rest by size.
        final ordered = [
          ...cats.where((c) => budgets.containsKey(c.key)),
          ...cats.where((c) => !budgets.containsKey(c.key) && c.value > 0).take(8),
        ];
        return WalletSection(
          title: 'Where it went',
          trailing: budgets.isEmpty
              ? TextButton(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AnalysisPage())),
                  child: const Text('Analysis'),
                )
              : Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: _StatusPill(
                    text: over100Count > 0 || overCount > 0
                        ? '${math.max(over100Count, overCount)} over'
                        : warn80Count > 0
                        ? '$warn80Count at 80%+'
                        : watchCount > 0
                        ? '$watchCount ahead of pace'
                        : 'Budgets on track',
                    color: over100Count > 0 || overCount > 0
                        ? p.danger
                        : warn80Count > 0 || watchCount > 0
                        ? paceAmber(context)
                        : p.positive,
                  ),
                ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
            child: Column(
              children: [
                if (summary.out > 0) ...[
                  // Stacked bar of the month's outgoings.
                  ClipRRect(
                    borderRadius: BorderRadius.circular(5),
                    child: SizedBox(
                      height: 10,
                      child: Row(
                        children: [
                          for (final c in cats.where((c) => c.value > 0))
                            Expanded(
                              flex: math.max(1, (c.value * 1000 / summary.out).round()),
                              child: Container(
                                color: categoryInfo(c.key).color,
                                margin: const EdgeInsets.only(right: 1.5),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                for (final c in ordered)
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _editBudget(context, c.key, budgets[c.key], budgets),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: status[c.key] == null
                          ? Row(
                              children: [
                                Icon(categoryInfo(c.key).icon, size: 18, color: categoryInfo(c.key).color),
                                const SizedBox(width: 10),
                                Expanded(child: Text(c.key, maxLines: 1, overflow: TextOverflow.ellipsis)),
                                Text(money(c.value, currency), style: const TextStyle(fontWeight: FontWeight.w600)),
                              ],
                            )
                          : _BudgetRow(
                              category: c.key,
                              status: status[c.key]!,
                              alert: alerts[c.key] ?? BudgetAlert.none,
                              currency: currency,
                            ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    budgets.isEmpty ? 'Tap a category to set a monthly budget' : 'Tap a category to change its budget',
                    style: TextStyle(fontSize: 12.5, color: p.muted),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _editBudget(BuildContext context, String category, int? current, Map<String, int> all) async {
    final c = TextEditingController(text: current == null ? '' : moneyInput(current));
    final db = context.db;
    final settings = context.settings;
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Budget for $category'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(hintText: 'Per month, empty for none', suffixText: currency),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('Save')),
        ],
      ),
    );
    // Not disposed here: the dialog still rebuilds with it while it fades out, which crashed.
    if (v == null) return;
    final cents = parseMoney(v);
    // Typos like "abc" or "-50" must not wipe a budget; only an empty field removes it.
    if (v.trim().isNotEmpty && (cents == null || cents <= 0)) return;
    await db.setBudget(category, cents);
    final updated = Map<String, int>.from(all);
    if (cents == null || cents <= 0) {
      updated.remove(category);
    } else {
      updated[category] = cents;
    }
    await settings.setRaw(categoryBudgetsKey, encodeCategoryBudgets(updated));
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 160),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    ),
  );
}

/// A budgeted category: spent against budget, where an even pace would be today, and a plain verdict.
class _BudgetRow extends StatelessWidget {
  const _BudgetRow({required this.category, required this.status, required this.alert, required this.currency});
  final String category;
  final BudgetStatus status;
  final BudgetAlert alert;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final amber = paceAmber(context);
    final info = categoryInfo(category);
    final color = switch (alert) {
      BudgetAlert.over100 => p.danger,
      BudgetAlert.warn80 => amber,
      BudgetAlert.none => switch (status.state) {
        BudgetState.over => p.danger,
        BudgetState.watch => amber,
        BudgetState.onTrack => p.positive,
      },
    };
    final label = switch (alert) {
      BudgetAlert.over100 => 'Over 100%',
      BudgetAlert.warn80 => '80%+ used',
      BudgetAlert.none => status.label,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(info.icon, size: 18, color: info.color),
            const SizedBox(width: 10),
            Expanded(child: Text(category, maxLines: 1, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 8),
            _StatusPill(text: label, color: color),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(left: 28, top: 8),
          child: LayoutBuilder(
            builder: (context, box) => Stack(
              clipBehavior: Clip.none,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    minHeight: 7,
                    value: status.fraction,
                    backgroundColor: p.raised,
                    color: alert == BudgetAlert.over100 || status.state == BudgetState.over
                        ? p.danger
                        : (alert == BudgetAlert.warn80 ? amber : info.color),
                  ),
                ),
                // Where spending would be today at an even pace.
                if (status.paceFraction < 1)
                  Positioned(
                    left: (box.maxWidth * status.paceFraction - 1).clamp(0, box.maxWidth - 2).toDouble(),
                    top: -2,
                    child: Container(width: 2, height: 11, color: p.ink.withValues(alpha: 0.6)),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 28, top: 6),
          child: Text(
            status.left >= 0
                ? '${money(status.spent, currency)} of ${money(status.budget, currency)} · ${money(status.left, currency)} left'
                : '${money(status.spent, currency)} of ${money(status.budget, currency)} · ${money(-status.left, currency)} over',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: p.muted),
          ),
        ),
      ],
    );
  }
}

/// Compact 3-month cash-flow forecast card on Spending; taps through to full Analysis.
class _ForecastCard extends StatelessWidget {
  const _ForecastCard({required this.currency});
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final db = context.db;
    final now = DateTime.now();
    final since = addMonths(dateOnly(now), -4);
    final until = addDays(dateOnly(now), 2);
    return WatchBuilder<List<Entry>>(
      watch: () => db.watchEntries(since, until),
      args: (since, until),
      builder: (context, entrySnap) => WatchBuilder<List<Subscription>>(
        watch: () => db.watchSubscriptions(),
        builder: (context, subSnap) => WatchBuilder<List<Account>>(
          watch: () => db.watchAccounts(),
          builder: (context, accSnap) {
            final entries = entrySnap.data ?? const <Entry>[];
            final subs = subSnap.data ?? const <Subscription>[];
            final accounts = accSnap.data ?? const <Account>[];
            if (entries.isEmpty && subs.isEmpty) return const SizedBox.shrink();

            final byAccount = <String, List<Entry>>{};
            for (final e in entries) {
              (byAccount[e.account.trim().toLowerCase()] ??= []).add(e);
            }
            var balance = 0;
            for (final a in accounts) {
              if (a.balanceAt == null || a.kind == 'broker') continue;
              balance += AccountState(a, byAccount[a.name.trim().toLowerCase()] ?? const [], subs, now: now).balance;
            }
            final forecast = buildCashFlowForecast(entries, subs, months: 3, currentBalanceCents: balance, now: now);
            return WalletSection(
              title: 'Cash-flow forecast',
              trailing: TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AnalysisPage())),
                child: const Text('Analysis'),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < forecast.length; i++) ...[
                    if (i > 0) const Divider(indent: 16),
                    ListTile(
                      dense: true,
                      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AnalysisPage())),
                      title: Text(DateFormat('MMMM').format(forecast[i].month)),
                      subtitle: Text(
                        'In ${money(forecast[i].projectedIncomeCents, currency)} · '
                        'Out ${money(forecast[i].recurringBillsCents + forecast[i].discretionarySpendCents, currency)}',
                        style: TextStyle(color: p.muted, fontSize: 12.5),
                      ),
                      trailing: Text(
                        money(forecast[i].netCashFlowCents, currency, signed: true),
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: forecast[i].netCashFlowCents >= 0 ? p.positive : p.danger,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class EntryTile extends StatelessWidget {
  const EntryTile({super.key, required this.entry, required this.currency});
  final Entry entry;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final info = categoryInfo(entry.category);
    final sign = entry.kind.sign;
    return ListTile(
      onTap: () => editEntry(context, entry: entry),
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(color: info.color, shape: BoxShape.circle),
        child: Icon(info.icon, size: 20, color: textOn(info.color)),
      ),
      title: Text(entry.note.isEmpty ? entry.category : entry.note, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: ValueListenableBuilder(
        valueListenable: SplitsStore.of(context.db).byEntryId,
        builder: (context, splits, _) => Text(
          [
            if (splits[entry.id] case final split?) 'Split · your share ${money(split.shareOf('me'), currency)}',
            if (entry.note.isNotEmpty) entry.category,
            if (entry.kind != EntryKind.expense) entry.kind.label,
            if (entry.kind != EntryKind.transfer && isOwnTransfer(entry)) 'Between your accounts',
            if (entry.kind == EntryKind.income && countedCents(entry) == 0) 'Paid back to you',
            if (entry.account.isNotEmpty) entry.account,
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: p.muted, fontSize: 13.5),
        ),
      ),
      trailing: Text(
        money(sign * entry.amountCents, currency, signed: sign != 0),
        style: TextStyle(
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
          color: sign > 0 ? p.positive : p.ink,
        ),
      ),
    );
  }
}

/// Swipe an entry left to delete it, with a moment to undo.
class _SwipeToDelete extends StatelessWidget {
  const _SwipeToDelete({super.key, required this.entry, required this.child});
  final Entry entry;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Dismissible(
      key: ValueKey('entry-${entry.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        color: p.danger,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 22),
        child: Icon(Icons.delete_outline_rounded, color: textOn(p.danger)),
      ),
      onDismissed: (_) {
        final label = entry.note.isEmpty ? entry.category : entry.note;
        deleteEntryWithUndo(context, entry, message: '$label deleted');
      },
      child: child,
    );
  }
}

Future<void> editEntry(BuildContext context, {Entry? entry, String? account}) {
  return showSheet(
    context: context,
    isScrollControlled: true,
    builder: (_) => _EntryEditor(entry: entry, account: account),
  );
}

class _EntryEditor extends StatefulWidget {
  const _EntryEditor({this.entry, this.account});
  final Entry? entry;
  final String? account;

  @override
  State<_EntryEditor> createState() => _EntryEditorState();
}

class _EntryEditorState extends State<_EntryEditor> {
  late EntryKind _kind = widget.entry?.kind ?? EntryKind.expense;
  late String _category = widget.entry?.category ?? categoriesByKind[_kind]!.first.name;
  late final _amount = TextEditingController(
    text: widget.entry == null ? '' : (widget.entry!.amountCents / 100).toStringAsFixed(2),
  );
  late final _note = TextEditingController(text: widget.entry?.note ?? '');
  late final _account = TextEditingController(text: widget.entry?.account ?? widget.account ?? '');
  late DateTime _date = widget.entry?.date ?? DateTime.now();
  bool _saving = false;
  String? _amountError;

  /// Names used before, to fill in the category and account along with the note. Only for a new entry.
  List<KnownNote> _known = const [];

  @override
  void initState() {
    super.initState();
    if (widget.entry != null) return;
    knownNotes(context.db).then((v) {
      if (mounted) setState(() => _known = v);
    }, onError: (_) {});
  }

  void _fill(KnownNote k) => setState(() {
    _note.text = k.note;
    _note.selection = TextSelection.collapsed(offset: k.note.length);
    _kind = k.kind;
    _category = k.category;
    if (_account.text.trim().isEmpty) _account.text = k.account;
  });

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    _account.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final cents = parseMoney(_amount.text)?.abs();
    if (_saving) return;
    if (cents == null || cents == 0) {
      setState(() => _amountError = 'Enter an amount');
      return;
    }
    // A second tap while saving would book the entry (and its round-up) twice.
    _saving = true;
    final messenger = ScaffoldMessenger.of(context);
    final db = context.db;
    final roundUp = context.settings.raw(roundUpKey);
    final companion = EntriesCompanion(
      amountCents: Value(cents),
      kind: Value(_kind),
      category: Value(_category),
      note: Value(_note.text.trim()),
      account: Value(_account.text.trim()),
      date: Value(_date),
    );
    if (widget.entry == null) {
      await db.addEntry(companion);
      if (_kind == EntryKind.expense) {
        final label = _note.text.trim().isEmpty ? _category : _note.text.trim();
        await applyRoundUp(db, roundUp, cents, label);
      }
    } else {
      final was = widget.entry!;
      // Only what this sheet shows: a bank sync may have filled in the rest while it was open. A category
      // picked here is the person's choice, so rules and later syncs leave it alone.
      final refiled = _category != was.category || _kind != was.kind;
      await (db.update(db.entries)..where((e) => e.id.equals(was.id))).write(
        companion.copyWith(categoryLocked: refiled ? const Value(true) : const Value.absent()),
      );
      if (cents != was.amountCents) {
        final said = await followSplit(db, was.id, cents);
        if (said != null) messenger.showOnly(SnackBar(persist: false, content: Text(said)));
      }
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final cats = categoriesByKind[_kind]!;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PillToggle<EntryKind>(
              dense: true,
              options: [
                for (final k in [EntryKind.expense, EntryKind.subscription, EntryKind.income, EntryKind.tax])
                  (k, k == EntryKind.subscription ? 'Sub' : k.label),
              ],
              value: _kind == EntryKind.transfer ? EntryKind.expense : _kind,
              onChanged: (k) => setState(() {
                _kind = k;
                _category = categoriesByKind[_kind]!.first.name;
              }),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _amount,
              autofocus: widget.entry == null,
              onChanged: (_) {
                if (_amountError != null) setState(() => _amountError = null);
              },
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w600),
              decoration: InputDecoration(
                hintText: '0.00',
                errorText: _amountError,
                prefixText: '${NumberFormat.simpleCurrency(name: context.settings.currency).currencySymbol} ',
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in cats)
                  ChoiceChip(
                    showCheckmark: false,
                    avatar: Icon(c.icon, size: 17, color: _category == c.name ? p.onAccent : c.color),
                    label: Text(c.name),
                    selected: _category == c.name,
                    onSelected: (_) => setState(() => _category = c.name),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _note,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'Note (shop, who, what)'),
            ),
            if (_known.isNotEmpty)
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _note,
                builder: (context, value, _) {
                  final found = suggestNotes(_known, value.text);
                  if (found.isEmpty) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final k in found)
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            avatar: Icon(
                              categoryInfo(k.category).icon,
                              size: 16,
                              color: categoryInfo(k.category).color,
                            ),
                            label: Text(k.note, maxLines: 1, overflow: TextOverflow.ellipsis),
                            tooltip: '${k.note}, ${k.category}',
                            onPressed: () => _fill(k),
                          ),
                      ],
                    ),
                  );
                },
              ),
            AccountChips(controller: _account),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _account,
                    decoration: const InputDecoration(hintText: 'Account (e.g. Current account)'),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  onPressed: () async {
                    final first = DateTime(2000);
                    final last = addDays(DateTime.now(), 365);
                    // An imported entry can sit outside the range, which the picker does not allow.
                    final initial = _date.isBefore(first) ? first : (_date.isAfter(last) ? last : _date);
                    final d = await showDatePicker(
                      context: context,
                      initialDate: initial,
                      firstDate: _date.isBefore(first) ? DateTime(_date.year) : first,
                      lastDate: last,
                    );
                    if (!mounted) return;
                    if (d != null) setState(() => _date = DateTime(d.year, d.month, d.day, _date.hour, _date.minute));
                  },
                  icon: const Icon(Icons.event_outlined, size: 18),
                  label: Text(friendlyDay(_date)),
                ),
              ],
            ),
            if (widget.entry != null && _kind != EntryKind.transfer) ...[
              const SizedBox(height: 8),
              OwnTransferTile(entry: widget.entry!, padding: EdgeInsets.zero),
            ],
            const SizedBox(height: 18),
            Row(
              children: [
                if (widget.entry != null)
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: p.danger),
                    onPressed: () {
                      deleteEntryWithUndo(context, widget.entry!);
                      Navigator.pop(context);
                    },
                    icon: const Icon(Icons.delete_outline_rounded),
                    label: const Text('Delete'),
                  ),
                const Spacer(),
                if (widget.entry != null && _kind == EntryKind.expense)
                  TextButton.icon(
                    onPressed: () => openSplitSheet(context, entry: widget.entry),
                    icon: const Icon(Icons.call_split_rounded, size: 18),
                    label: const Text('Split'),
                  ),
                FilledButton(onPressed: _save, child: Text(widget.entry == null ? 'Add' : 'Save')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> importBankFile(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  final List<PlatformFile> picked;
  try {
    picked = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['csv', 'txt', 'tab']);
  } catch (_) {
    messenger.showOnly(const SnackBar(persist: false, content: Text('Could not open the file picker')));
    return;
  }
  final file = picked.firstOrNull;
  if (file == null) return;

  ImportResult result;
  try {
    final text = _decode(await file.xFile.readAsBytes());
    result = parseBankExport(text, fileName: file.name);
  } on ImportException catch (e) {
    messenger.showOnly(SnackBar(persist: false, content: Text(e.message)));
    return;
  } catch (_) {
    messenger.showOnly(const SnackBar(persist: false, content: Text('Could not read that file')));
    return;
  }
  if (!context.mounted) return;
  if (result.rows.isEmpty) {
    messenger.showOnly(const SnackBar(persist: false, content: Text('No completed transactions in that file.')));
    return;
  }
  final added = await Navigator.of(context)
      .push<int>(MaterialPageRoute(builder: (_) => ImportPreviewPage(result: result)));
  if (added == null) return;
  messenger.showOnly(
    SnackBar(
      persist: false,
      content: Text('$added ${added == 1 ? 'transaction' : 'transactions'} added from ${result.format}'),
    ),
  );
}

String _decode(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    // Older bank exports are often Windows-1252 / Latin-1.
    return latin1.decode(bytes);
  }
}

void showBankHelp(BuildContext context) {
  final p = Palette.of(context);
  Widget bank(String name, String how) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(how, style: TextStyle(color: p.muted, height: 1.4)),
      ],
    ),
  );
  showSheet(
    context: context,
    isScrollControlled: true,
    builder: (_) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              hasBankLinks ? 'Linking your banks' : 'Files from your bank',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            bank(
              'Revolut',
              'In the Revolut app: Account → Statement → Excel/CSV, pick the months, share the file to this phone or PC, then Import here.',
            ),
            bank('ABN AMRO', 'In Internet Banking: Download transactions → format TXT. Import the .TXT file here.'),
            bank(
              'Eurobank',
              'In e-Banking: open the account, Transactions → Export (Excel/CSV). Save as CSV and import it here.',
            ),
            bank('Another bank', 'Download your transactions as a CSV file with a header row, and import it here.'),
            if (hasBankLinks) ...[
              const SizedBox(height: 4),
              Text(
                'Or let your bank send them by itself: More, Connections and sync links your accounts read-only.',
                style: TextStyle(color: p.muted, fontSize: 13.5, height: 1.45),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

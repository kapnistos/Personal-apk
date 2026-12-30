import 'dart:math' as math;

import 'package:drift/drift.dart' show InsertMode, OrderingTerm, Value;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/finance/categorize.dart';
import '../../core/finance/forecast.dart';
import '../../core/finance/own_transfers.dart';
import '../../core/finance/transfers.dart';
import '../../core/finance/your_share.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'accounts_page.dart' show AccountState;
import 'insights.dart' show WalletSection, paceAmber;
import 'own_transfers_page.dart';
import 'transactions_page.dart';
import 'wallet_model.dart';

import 'package:hub/core/snack.dart';

/// Transfer-adjusted cash flow, category breakdown, month-over-month comparison,
/// category budgets (with 80%/100% alerts), cash-flow forecast, detected transfers,
/// and categorization rules editor.
class AnalysisPage extends StatefulWidget {
  const AnalysisPage({super.key});

  @override
  State<AnalysisPage> createState() => _AnalysisPageState();
}

class _AnalysisPageState extends State<AnalysisPage> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  void _go(DateTime m) => setState(() => _month = DateTime(m.year, m.month));

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final db = context.db;
    final settings = context.settings;
    final currency = settings.currency;
    final now = DateTime.now();
    final isCurrent = _month == DateTime(now.year, now.month);
    final prevMonth = DateTime(_month.year, _month.month - 1);
    final nextMonth = DateTime(_month.year, _month.month + 1);

    // The month on screen and the one before, with a few days on each side to pair transfers.
    final windowStart = addDays(prevMonth, -3);
    final windowEnd = addDays(nextMonth, 3);

    return Scaffold(
      appBar: HubBar(
        title: const Text('Analysis'),
        actions: [
          IconButton(
            tooltip: 'All transactions',
            icon: const Icon(Icons.receipt_long_rounded),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TransactionsPage())),
          ),
        ],
      ),
      body: WatchBuilder<List<Entry>>(
        watch: () => db.watchEntries(windowStart, windowEnd),
        args: (windowStart, windowEnd),
        builder: (context, entrySnap) {
          final allEntries = entrySnap.data ?? const <Entry>[];
          final leaveOut = settings.leaveOutOwnTransfers;
          final transfers = detectTransfers(allEntries);
          final skip = ownTransferIds(allEntries, enabled: leaveOut);

          final thisEntries = bookedSoFar(
            allEntries.where((e) => !e.date.isBefore(_month) && e.date.isBefore(nextMonth)),
            now,
          );
          // Ten days of this month against the first ten of the last one, not against all of it.
          final prevEnd = comparableEnd(_month, now);
          final prevEntries = allEntries.where((e) => !e.date.isBefore(prevMonth) && e.date.isBefore(prevEnd)).toList();

          final cur = _AdjustedSummary.from(thisEntries, skip);
          final prev = _AdjustedSummary.from(prevEntries, skip);

          final monthTransfers = transfers.pairs.where((pair) {
            final outIn = !pair.outgoing.date.isBefore(_month) && pair.outgoing.date.isBefore(nextMonth);
            final inIn = !pair.incoming.date.isBefore(_month) && pair.incoming.date.isBefore(nextMonth);
            return outIn || inIn;
          }).toList();

          return WatchBuilder<List<Budget>>(
            watch: db.watchBudgets,
            builder: (context, budgetSnap) {
              final settingsBudgets = parseCategoryBudgets(settings.raw(categoryBudgetsKey));
              final budgets = mergeCategoryBudgets(settingsBudgets, budgetSnap.data ?? const <Budget>[]);

              return WatchBuilder<List<Subscription>>(
                watch: db.watchSubscriptions,
                builder: (context, subSnap) {
                  final subs = subSnap.data ?? const <Subscription>[];

                  return WatchBuilder<List<Account>>(
                    watch: db.watchAccounts,
                    builder: (context, accSnap) {
                      final accounts = accSnap.data ?? const <Account>[];

                      return WatchBuilder<List<CategoryRule>>(
                        watch: () => (db.select(
                          db.categoryRules,
                        )..orderBy([(r) => OrderingTerm.desc(r.priority), (r) => OrderingTerm.asc(r.id)])).watch(),
                        builder: (context, ruleSnap) {
                          final rules = ruleSnap.data ?? const <CategoryRule>[];

                          return ListView(
                            padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + MediaQuery.paddingOf(context).bottom),
                            children: [
                              ContentWidth(child: _monthBar(p, isCurrent)),
                              const SizedBox(height: 10),
                              ContentWidth(
                                child: _NetCashFlowCard(
                                  cur: cur,
                                  transferCount: monthTransfers.length,
                                  leaveOutOwnTransfers: leaveOut,
                                  onToggleLeaveOut: settings.setLeaveOutOwnTransfers,
                                  onOpenOwnTransfers: () =>
                                      Navigator.of(context)
                                          .push(MaterialPageRoute(builder: (_) => const OwnTransfersPage())),
                                  currency: currency,
                                ),
                              ),
                              const SizedBox(height: 16),
                              // A month that has not begun has nothing to compare.
                              if (!_month.isAfter(now)) ...[
                                ContentWidth(
                                  child: _MonthComparisonCard(
                                    cur: cur,
                                    prev: prev,
                                    prevMonth: prevMonth,
                                    prevEnd: prevEnd,
                                    currency: currency,
                                  ),
                                ),
                                const SizedBox(height: 16),
                              ],
                              ContentWidth(
                                child: _CategoryBarsCard(cur: cur, month: _month, currency: currency),
                              ),
                              const SizedBox(height: 16),
                              ContentWidth(
                                child: _CategoryBudgetsCard(
                                  budgets: budgets,
                                  spentByCategory: cur.byCategory,
                                  currency: currency,
                                  onEdit: (cat, limit) => _editBudget(context, cat, limit, budgets),
                                  onAdd: () => _pickBudgetCategory(context, budgets),
                                ),
                              ),
                              const SizedBox(height: 16),
                              _AheadSection(accounts: accounts, subs: subs, currency: currency),
                              if (monthTransfers.isNotEmpty) ...[
                                const SizedBox(height: 16),
                                ContentWidth(
                                  child: _TransfersCard(
                                    pairs: monthTransfers,
                                    currency: currency,
                                    onMarkTransfer: (pair) => _markPairAsTransfer(context, pair),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 16),
                              ContentWidth(
                                child: _CategoryRulesCard(
                                  rules: rules,
                                  onAdd: () => _editRule(context, null),
                                  onEdit: (r) => _editRule(context, r),
                                  onDelete: (r) => _deleteRule(context, r),
                                ),
                              ),
                            ],
                          );
                        },
                      );
                    },
                  );
                },
              );
            },
          );
        },
      ),
    );
  }

  Widget _monthBar(Palette p, bool isCurrent) {
    return Row(
      children: [
        Expanded(
          child: Text(
            DateFormat('MMMM y').format(_month),
            style: TextStyle(fontFamily: display, fontSize: 26, fontWeight: FontWeight.w500, color: p.ink),
          ),
        ),
        if (!isCurrent)
          TextButton(
            onPressed: () => _go(DateTime(DateTime.now().year, DateTime.now().month)),
            child: const Text('Now'),
          ),
        IconButton(
          tooltip: 'Previous month',
          onPressed: () => _go(DateTime(_month.year, _month.month - 1)),
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        IconButton(
          tooltip: 'Next month',
          onPressed: () => _go(DateTime(_month.year, _month.month + 1)),
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }

  Future<void> _saveBudgetsBoth(BuildContext context, String category, int? cents, Map<String, int> current) async {
    final db = context.db;
    final settings = context.settings;
    await db.setBudget(category, cents);
    final nextMap = Map<String, int>.from(current);
    if (cents == null || cents <= 0) {
      nextMap.remove(category);
    } else {
      nextMap[category] = cents;
    }
    await settings.setRaw(categoryBudgetsKey, encodeCategoryBudgets(nextMap));
  }

  Future<void> _pickBudgetCategory(BuildContext context, Map<String, int> existing) async {
    final currency = context.settings.currency;
    final allCats = [
      for (final kind in [EntryKind.expense, EntryKind.subscription, EntryKind.tax])
        for (final c in categoriesByKind[kind]!) c.name,
    ];
    final chosen = await showSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text('Pick category', style: Theme.of(ctx).textTheme.titleLarge),
            ),
            for (final cat in allCats)
              ListTile(
                leading: Icon(categoryInfo(cat).icon, color: categoryInfo(cat).color),
                title: Text(cat),
                trailing: existing.containsKey(cat) ? Text(money(existing[cat]!, currency)) : null,
                onTap: () => Navigator.pop(ctx, cat),
              ),
          ],
        ),
      ),
    );
    if (chosen != null && context.mounted) {
      await _editBudget(context, chosen, existing[chosen], existing);
    }
  }

  Future<void> _editBudget(BuildContext context, String category, int? current, Map<String, int> all) async {
    final ctrl = TextEditingController(text: current == null ? '' : moneyInput(current));
    final currency = context.settings.currency;
    final res = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Budget for $category'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(hintText: 'Monthly limit (empty removes)', suffixText: currency),
        ),
        actions: [
          if (current != null) TextButton(onPressed: () => Navigator.pop(d, ''), child: const Text('Remove')),
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, ctrl.text), child: const Text('Save')),
        ],
      ),
    );
    if (res == null || !context.mounted) return;
    final cents = parseMoney(res);
    if (res.trim().isNotEmpty && (cents == null || cents <= 0)) return;
    await _saveBudgetsBoth(context, category, cents, all);
  }

  Future<void> _markPairAsTransfer(BuildContext context, TransferPair pair) async {
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    await db.transaction(() async {
      await setTransferMark(db, pair.outgoing, true);
      await setTransferMark(db, pair.incoming, true);
    });
    messenger.showOnly(const SnackBar(persist: false, content: Text('Marked both as own transfers')));
  }

  Future<void> _deleteRule(BuildContext context, CategoryRule rule) async {
    final db = context.db;
    await (db.delete(db.categoryRules)..where((r) => r.id.equals(rule.id))).go();
    if (context.mounted) {
      showUndo(context, 'Rule "${rule.pattern}" removed', () async {
        await db.into(db.categoryRules).insert(rule, mode: InsertMode.insertOrReplace);
      });
    }
  }

  Future<void> _editRule(BuildContext context, CategoryRule? rule) async {
    await showSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => Hub(
        db: context.db,
        settings: context.settings,
        child: _RuleEditorSheet(rule: rule),
      ),
    );
  }
}

/// The forecast and the repeating payments found. Both are about now, whichever month is on screen, so
/// they read their own year of entries.
class _AheadSection extends StatelessWidget {
  const _AheadSection({required this.accounts, required this.subs, required this.currency});

  final List<Account> accounts;
  final List<Subscription> subs;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    var from = addMonths(DateTime(now.year, now.month), -13);
    // A balance set longer ago needs everything booked since.
    for (final a in accounts) {
      final at = a.balanceAt;
      if (at != null && a.kind != 'broker' && at.isBefore(from)) from = dateOnly(at);
    }
    final until = DateTime(now.year, now.month + 1);
    return WatchBuilder<List<Entry>>(
      watch: () => context.db.watchEntries(from, until),
      args: (from, until),
      builder: (context, snap) {
        final entries = snap.data ?? const <Entry>[];
        final forecast = buildCashFlowForecast(
          entries,
          subs,
          months: 3,
          currentBalanceCents: _totalLiquidBalance(entries, now),
          now: now,
        );
        final found = detectRecurringPayments(bookedSoFar(entries, now));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ContentWidth(
              child: _ForecastSection(forecast: forecast, currency: currency),
            ),
            if (found.isNotEmpty) ...[
              const SizedBox(height: 16),
              ContentWidth(
                child: _DetectedRecurringCard(items: found, currency: currency),
              ),
            ],
          ],
        );
      },
    );
  }

  int _totalLiquidBalance(List<Entry> entries, DateTime now) {
    final byAccount = <String, List<Entry>>{};
    for (final e in entries) {
      (byAccount[e.account.trim().toLowerCase()] ??= []).add(e);
    }
    var total = 0;
    for (final a in accounts) {
      if (a.balanceAt == null || a.kind == 'broker') continue;
      total += AccountState(a, byAccount[a.name.trim().toLowerCase()] ?? const [], subs, now: now).balance;
    }
    return total;
  }
}

class _AdjustedSummary {
  _AdjustedSummary({required this.income, required this.expenses, required this.byCategory});

  factory _AdjustedSummary.from(List<Entry> entries, Set<int> transferIds) {
    var inc = 0;
    var exp = 0;
    final cats = <String, int>{};
    for (final e in entries) {
      if (e.kind == EntryKind.transfer || transferIds.contains(e.id)) continue;
      if (e.kind == EntryKind.income) {
        inc += countedCents(e);
      } else {
        exp += countedCents(e);
        cats[e.category] = (cats[e.category] ?? 0) + countedCents(e);
      }
    }
    return _AdjustedSummary(income: inc, expenses: exp, byCategory: cats);
  }

  final int income;
  final int expenses;
  final Map<String, int> byCategory;

  int get net => income - expenses;
}

class _NetCashFlowCard extends StatelessWidget {
  const _NetCashFlowCard({
    required this.cur,
    required this.transferCount,
    required this.leaveOutOwnTransfers,
    required this.onToggleLeaveOut,
    required this.onOpenOwnTransfers,
    required this.currency,
  });

  final _AdjustedSummary cur;
  final int transferCount;
  final bool leaveOutOwnTransfers;
  final ValueChanged<bool> onToggleLeaveOut;
  final VoidCallback onOpenOwnTransfers;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final rate = cur.income > 0 ? (cur.net / cur.income * 100) : null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  const SectionLabel('Left over this month'),
                  InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => onToggleLeaveOut(!leaveOutOwnTransfers),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      child: Text(
                        leaveOutOwnTransfers ? 'Own transfers left out' : 'Own transfers counted',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.accent),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            BigAmount(money(cur.net, currency, signed: true), size: 36, color: cur.net >= 0 ? p.positive : p.danger),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Income', style: TextStyle(color: p.muted, fontSize: 13)),
                      const SizedBox(height: 2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          money(cur.income, currency),
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.positive),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Expenses', style: TextStyle(color: p.muted, fontSize: 13)),
                      const SizedBox(height: 2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          money(cur.expenses, currency),
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.ink),
                        ),
                      ),
                    ],
                  ),
                ),
                if (rate != null)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('Saved', style: TextStyle(color: p.muted, fontSize: 13)),
                      const SizedBox(height: 2),
                      Text(
                        '${rate.toStringAsFixed(0)}%',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.ink),
                      ),
                    ],
                  ),
              ],
            ),
            if (transferCount > 0 || !leaveOutOwnTransfers) ...[
              const SizedBox(height: 10),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: onOpenOwnTransfers,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          transferCount > 0
                              ? '$transferCount own-account ${transferCount == 1 ? 'transfer' : 'transfers'} '
                                    '${leaveOutOwnTransfers ? 'left out of totals.' : 'counted in totals.'}'
                              : 'Own-account transfers are currently counted in totals.',
                          style: TextStyle(color: p.muted, fontSize: 12.5),
                        ),
                      ),
                      Text(
                        'Manage',
                        style: TextStyle(color: p.accent, fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Up to which day, not included, the month before [month] is compared with it: as many days as [month] has had by
/// [now], and all of it once [month] is over.
DateTime comparableEnd(DateTime month, DateTime now) {
  final prev = DateTime(month.year, month.month - 1);
  final tomorrow = addDays(dateOnly(now), 1);
  if (tomorrow.isBefore(month) || !tomorrow.isBefore(DateTime(month.year, month.month + 1))) return month;
  final end = addDays(prev, daysBetween(month, tomorrow));
  // 30 March has no counterpart in February.
  return end.isBefore(month) ? end : month;
}

class _MonthComparisonCard extends StatelessWidget {
  const _MonthComparisonCard({
    required this.cur,
    required this.prev,
    required this.prevMonth,
    required this.prevEnd,
    required this.currency,
  });

  final _AdjustedSummary cur;
  final _AdjustedSummary prev;
  final DateTime prevMonth;

  /// The first day of it that does not count: see [comparableEnd].
  final DateTime prevEnd;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final prevLabel = DateFormat('MMMM').format(prevMonth);
    final days = daysBetween(prevMonth, prevEnd);
    final whole = !prevEnd.isBefore(DateTime(prevMonth.year, prevMonth.month + 1));
    final stretch = whole ? prevLabel : '${days == 1 ? '1' : '1–$days'} $prevLabel';

    Widget deltaTile(String label, int nowVal, int prevVal, {bool invertGood = false}) {
      final diff = nowVal - prevVal;
      final pct = prevVal == 0 ? null : (diff / prevVal * 100);
      final good = invertGood ? diff <= 0 : diff >= 0;
      final color = diff == 0 ? p.muted : (good ? p.positive : p.danger);
      return Expanded(
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(10)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: TextStyle(color: p.muted, fontSize: 12.5)),
              const SizedBox(height: 4),
              Text(
                money(diff, currency, signed: true),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5, color: color),
              ),
              if (pct != null)
                Text(
                  '${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(0)}% vs $prevLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: p.muted),
                ),
            ],
          ),
        ),
      );
    }

    return WalletSection(
      title: 'Compared with $stretch',
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: prev.income == 0 && prev.expenses == 0
            ? Text(
                whole ? 'No entries recorded in $prevLabel yet.' : 'Nothing recorded for $stretch.',
                style: TextStyle(color: p.muted),
              )
            : Row(
                children: [
                  deltaTile('Income', cur.income, prev.income),
                  const SizedBox(width: 8),
                  deltaTile('Spending', cur.expenses, prev.expenses, invertGood: true),
                  const SizedBox(width: 8),
                  deltaTile('Net', cur.net, prev.net),
                ],
              ),
      ),
    );
  }
}

class _CategoryBarsCard extends StatelessWidget {
  const _CategoryBarsCard({required this.cur, required this.month, required this.currency});

  final _AdjustedSummary cur;
  final DateTime month;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final sorted = cur.byCategory.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final maxCat = sorted.isEmpty ? 1 : math.max(1, sorted.first.value);

    return WalletSection(
      title: 'Spending by category',
      child: sorted.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(16),
              child: Text('No spending this month.', style: TextStyle(color: p.muted)),
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Column(
                children: [
                  for (final entry in sorted)
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => TransactionsPage(initialCategory: entry.key, initialMonth: month),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(categoryInfo(entry.key).icon, size: 17, color: categoryInfo(entry.key).color),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    entry.key,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w500),
                                  ),
                                ),
                                Text(
                                  cur.expenses > 0
                                      ? '${(entry.value * 100 / cur.expenses).round()}% · ${money(entry.value, currency)}'
                                      : money(entry.value, currency),
                                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                minHeight: 7,
                                value: (entry.value / maxCat).clamp(0.0, 1.0),
                                backgroundColor: p.raised,
                                color: categoryInfo(entry.key).color,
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
  }
}

class _CategoryBudgetsCard extends StatelessWidget {
  const _CategoryBudgetsCard({
    required this.budgets,
    required this.spentByCategory,
    required this.currency,
    required this.onEdit,
    required this.onAdd,
  });

  final Map<String, int> budgets;
  final Map<String, int> spentByCategory;
  final String currency;
  final void Function(String category, int limitCents) onEdit;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final keys = budgets.keys.toList()..sort();

    return WalletSection(
      title: 'Category budgets',
      trailing: TextButton.icon(
        onPressed: onAdd,
        icon: const Icon(Icons.add_rounded, size: 18),
        label: const Text('Add'),
      ),
      child: keys.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Set monthly limits per category to receive 80% and 100% alerts.',
                style: TextStyle(color: p.muted),
              ),
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              child: Column(
                children: [
                  for (final cat in keys)
                    () {
                      final limit = budgets[cat]!;
                      final spent = spentByCategory[cat] ?? 0;
                      final alert = budgetAlertLevel(spent, limit);
                      final color = switch (alert) {
                        BudgetAlert.over100 => p.danger,
                        BudgetAlert.warn80 => paceAmber(context),
                        BudgetAlert.none => p.positive,
                      };
                      final badge = switch (alert) {
                        BudgetAlert.over100 => 'Over 100%',
                        BudgetAlert.warn80 => '80%+ used',
                        BudgetAlert.none => '${(spent * 100 / limit).round()}%',
                      };
                      return InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => onEdit(cat, limit),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(categoryInfo(cat).icon, size: 18, color: categoryInfo(cat).color),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(cat, style: const TextStyle(fontWeight: FontWeight.w500)),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: color.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      badge,
                                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  minHeight: 7,
                                  value: (spent / limit).clamp(0.0, 1.0),
                                  backgroundColor: p.raised,
                                  color: color,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${money(spent, currency)} of ${money(limit, currency)}',
                                style: TextStyle(fontSize: 12.5, color: p.muted),
                              ),
                            ],
                          ),
                        ),
                      );
                    }(),
                ],
              ),
            ),
    );
  }
}

class _ForecastSection extends StatelessWidget {
  const _ForecastSection({required this.forecast, required this.currency});

  final List<CashFlowForecastMonth> forecast;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return WalletSection(
      title: 'The next three months',
      child: Column(
        children: [
          for (var i = 0; i < forecast.length; i++) ...[
            if (i > 0) const Divider(indent: 16),
            () {
              final m = forecast[i];
              final below = crampedText(context);
              final end = Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: below ? CrossAxisAlignment.start : CrossAxisAlignment.end,
                children: [
                  Text(
                    money(m.netCashFlowCents, currency, signed: true),
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: m.netCashFlowCents >= 0 ? p.positive : p.danger,
                    ),
                  ),
                  Text(
                    'End ${money(m.projectedEndingBalanceCents, currency)}',
                    style: TextStyle(fontSize: 12, color: p.muted),
                  ),
                ],
              );
              return ListTile(
                title: Text(DateFormat('MMMM y').format(m.month), style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'In ${money(m.projectedIncomeCents, currency)} · Bills ${money(m.recurringBillsCents, currency)} · '
                      'Spend ${money(m.discretionarySpendCents, currency)}',
                      style: TextStyle(color: p.muted, fontSize: 13),
                    ),
                    if (below) ...[const SizedBox(height: 4), end],
                  ],
                ),
                trailing: below ? null : end,
              );
            }(),
          ],
        ],
      ),
    );
  }
}

class _DetectedRecurringCard extends StatelessWidget {
  const _DetectedRecurringCard({required this.items, required this.currency});

  final List<DetectedRecurring> items;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return WalletSection(
      title: 'Detected recurring payments',
      child: Column(
        children: [
          for (var i = 0; i < items.take(6).length; i++) ...[
            if (i > 0) const Divider(indent: 16),
            ListTile(
              dense: true,
              title: Text(items[i].merchant, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${items[i].cadence.label} · ${items[i].occurrences}x · Next ~${friendlyDay(items[i].nextExpectedDate)}',
                style: TextStyle(color: p.muted, fontSize: 12.5),
              ),
              trailing: Text(
                money(items[i].averageCents, currency),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TransfersCard extends StatelessWidget {
  const _TransfersCard({required this.pairs, required this.currency, required this.onMarkTransfer});

  final List<TransferPair> pairs;
  final String currency;
  final void Function(TransferPair pair) onMarkTransfer;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return WalletSection(
      title: 'Detected own-account transfers',
      child: Column(
        children: [
          for (var i = 0; i < pairs.length; i++) ...[
            if (i > 0) const Divider(indent: 16),
            ListTile(
              title: Text(
                '${pairs[i].outgoing.account} → ${pairs[i].incoming.account}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${friendlyDay(pairs[i].outgoing.date)} · ${money(pairs[i].amountCents, currency)}',
                style: TextStyle(color: p.muted, fontSize: 13),
              ),
              trailing:
                  pairs[i].outgoing.transferMark == TransferMark.own &&
                      pairs[i].incoming.transferMark == TransferMark.own
                  ? Text('Marked', style: TextStyle(color: p.muted, fontSize: 13))
                  : TextButton(onPressed: () => onMarkTransfer(pairs[i]), child: const Text('Mark transfer')),
            ),
          ],
        ],
      ),
    );
  }
}

class _CategoryRulesCard extends StatelessWidget {
  const _CategoryRulesCard({required this.rules, required this.onAdd, required this.onEdit, required this.onDelete});

  final List<CategoryRule> rules;
  final VoidCallback onAdd;
  final void Function(CategoryRule rule) onEdit;
  final void Function(CategoryRule rule) onDelete;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return WalletSection(
      title: 'Categorization rules',
      trailing: TextButton.icon(
        onPressed: onAdd,
        icon: const Icon(Icons.add_rounded, size: 18),
        label: const Text('Add'),
      ),
      child: rules.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Override a transaction category or add a rule to auto-categorize future syncs.',
                style: TextStyle(color: p.muted),
              ),
            )
          : Column(
              children: [
                for (var i = 0; i < rules.length; i++) ...[
                  if (i > 0) const Divider(indent: 16),
                  ListTile(
                    onTap: () => onEdit(rules[i]),
                    title: Text(rules[i].pattern, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [
                        rules[i].category,
                        if (rules[i].kind != null) rules[i].kind!,
                        rules[i].field,
                        if (rules[i].fromOverride) 'learned',
                      ].join(' · '),
                      style: TextStyle(color: p.muted, fontSize: 12.5),
                    ),
                    trailing: IconButton(
                      tooltip: 'Delete rule',
                      icon: Icon(Icons.delete_outline_rounded, color: p.muted, size: 20),
                      onPressed: () => onDelete(rules[i]),
                    ),
                  ),
                ],
              ],
            ),
    );
  }
}

class _RuleEditorSheet extends StatefulWidget {
  const _RuleEditorSheet({this.rule});
  final CategoryRule? rule;

  @override
  State<_RuleEditorSheet> createState() => _RuleEditorSheetState();
}

class _RuleEditorSheetState extends State<_RuleEditorSheet> {
  late final _pattern = TextEditingController(text: widget.rule?.pattern ?? '');
  late String _field = widget.rule?.field ?? 'any';
  late EntryKind _kind = EntryKind.values.where((k) => k.name == widget.rule?.kind).firstOrNull ?? EntryKind.expense;
  late String _category = widget.rule?.category ?? categoriesByKind[_kind]!.first.name;
  late final _priority = TextEditingController(text: '${widget.rule?.priority ?? 10}');
  bool _saving = false;

  @override
  void dispose() {
    _pattern.dispose();
    _priority.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final pat = _pattern.text.trim();
    if (_saving || pat.isEmpty) return;
    _saving = true;
    final db = context.db;
    final prio = int.tryParse(_priority.text.trim()) ?? 10;
    if (widget.rule == null) {
      await learnCategoryRule(db, merchant: pat, category: _category, kind: _kind.name, field: _field, priority: prio);
    } else {
      await (db.update(db.categoryRules)..where((r) => r.id.equals(widget.rule!.id))).write(
        CategoryRulesCompanion(
          pattern: Value(pat),
          field: Value(_field),
          category: Value(_category),
          kind: Value(_kind.name),
          priority: Value(prio),
        ),
      );
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final cats = categoriesByKind[_kind] ?? categoriesByKind[EntryKind.expense]!;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.rule == null ? 'New rule' : 'Edit rule', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            TextField(
              controller: _pattern,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Match text or IBAN', hintText: 'e.g. Coffee Roasters'),
            ),
            const SizedBox(height: 12),
            PillToggle<String>(
              dense: true,
              options: const [('any', 'Any text'), ('counterparty', 'Payee'), ('iban', 'IBAN')],
              value: _field,
              onChanged: (v) => setState(() => _field = v),
            ),
            const SizedBox(height: 12),
            PillToggle<EntryKind>(
              dense: true,
              options: const [
                (EntryKind.expense, 'Expense'),
                (EntryKind.subscription, 'Sub'),
                (EntryKind.income, 'Income'),
                (EntryKind.transfer, 'Transfer'),
              ],
              value: _kind == EntryKind.tax ? EntryKind.expense : _kind,
              onChanged: (k) => setState(() {
                _kind = k;
                if (!categoriesByKind[k]!.any((c) => c.name == _category)) {
                  _category = categoriesByKind[k]!.first.name;
                }
              }),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in cats)
                  ChoiceChip(
                    avatar: Icon(c.icon, size: 17, color: c.color),
                    label: Text(c.name),
                    selected: _category == c.name,
                    onSelected: (_) => setState(() => _category = c.name),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _priority,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Priority (higher wins)'),
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(onPressed: _save, child: const Text('Save')),
            ),
          ],
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/db/database.dart';
import '../core/finance/forecast.dart' show categoryBudgetsKey, mergeCategoryBudgets, parseCategoryBudgets;
import '../core/format.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/watch_builder.dart';

/// Right-hand desktop inspector panel showing live Wallet accounts and monthly budgets (`Ember on PC`).
class WalletInspectorPanel extends StatelessWidget {
  const WalletInspectorPanel({super.key, required this.onClose, this.onOpenWallet});

  final VoidCallback onClose;
  final VoidCallback? onOpenWallet;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = context.settings;
    final db = context.db;
    final hidden = s.hideAmounts;
    final currency = s.currency;
    final now = DateTime.now();
    final month = DateTime(now.year, now.month);
    final monthEnd = DateTime(now.year, now.month + 1);
    final settingsBudgets = parseCategoryBudgets(s.raw(categoryBudgetsKey));

    return Container(
      width: 320,
      decoration: BoxDecoration(
        color: p.surface,
        border: Border(left: BorderSide(color: p.line)),
      ),
      child: SafeArea(
        left: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 10, 10),
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: onOpenWallet,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          'Wallet overview',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.ink),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: hidden ? 'Show amounts' : 'Hide amounts',
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      s.setHideAmounts(!hidden);
                    },
                    icon: Icon(
                      hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                      size: 19,
                      color: hidden ? p.accent : p.muted,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close inspector',
                    onPressed: onClose,
                    icon: Icon(Icons.close_rounded, size: 19, color: p.muted),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: p.line),
            Expanded(
              child: WatchBuilder<List<Account>>(
                watch: () => db.watchAccounts(),
                builder: (context, aSnap) {
                  final accounts = aSnap.data ?? const <Account>[];
                  final total = accounts.fold<int>(0, (sum, a) => sum + a.balanceCents);
                  return WatchBuilder<List<Entry>>(
                    watch: () => db.watchEntries(month, monthEnd),
                    args: (month, monthEnd),
                    builder: (context, eSnap) {
                      final entries = eSnap.data ?? const <Entry>[];
                      final spentByCat = <String, int>{};
                      for (final e in entries) {
                        if (e.kind == EntryKind.expense) {
                          spentByCat[e.category] = (spentByCat[e.category] ?? 0) + e.amountCents;
                        }
                      }
                      return WatchBuilder<List<Budget>>(
                        watch: () => db.watchBudgets(),
                        builder: (context, bSnap) {
                          final budgets = mergeCategoryBudgets(settingsBudgets, bSnap.data ?? const <Budget>[]);
                          final budgetCats = budgets.keys.toList()..sort();
                          return ListView(
                            padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
                            children: [
                              Text(
                                money(total, currency),
                                style: TextStyle(
                                  fontSize: 32,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.9,
                                  color: p.ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                accounts.isEmpty
                                    ? 'No linked accounts yet'
                                    : 'Across ${accounts.length} account${accounts.length == 1 ? '' : 's'}',
                                style: TextStyle(fontSize: 13.5, color: p.muted),
                              ),
                              const SizedBox(height: 18),
                              if (accounts.isNotEmpty) ...[
                                for (var i = 0; i < accounts.length; i++) ...[
                                  if (i > 0) Divider(height: 1, color: p.line),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 11),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            accounts[i].name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500, color: p.ink),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          money(accounts[i].balanceCents, accounts[i].currency),
                                          style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: p.ink),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 18),
                              ],
                              if (budgetCats.isNotEmpty) ...[
                                Text(
                                  'Monthly budget',
                                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.ink),
                                ),
                                const SizedBox(height: 12),
                                for (final cat in budgetCats.take(6)) ...[
                                  Builder(
                                    builder: (context) {
                                      final limit = budgets[cat]!;
                                      final spent = spentByCat[cat] ?? 0;
                                      final left = limit - spent;
                                      final ratio = limit > 0 ? (spent / limit).clamp(0.0, 1.0) : 0.0;
                                      return Padding(
                                        padding: const EdgeInsets.only(bottom: 12),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.stretch,
                                          children: [
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    cat,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: TextStyle(fontSize: 14, color: p.ink),
                                                  ),
                                                ),
                                                Text(
                                                  left >= 0
                                                      ? '${money(left, currency)} left'
                                                      : '${money(-left, currency)} over',
                                                  style: TextStyle(
                                                    fontSize: 13,
                                                    color: left < 0 ? p.danger : p.muted,
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 6),
                                            ClipRRect(
                                              borderRadius: BorderRadius.circular(999),
                                              child: LinearProgressIndicator(
                                                value: ratio,
                                                minHeight: 5,
                                                backgroundColor: p.raised,
                                                valueColor: AlwaysStoppedAnimation<Color>(
                                                  left < 0 ? p.danger : p.muted.withValues(alpha: 0.45),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ],
                            ],
                          );
                        },
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

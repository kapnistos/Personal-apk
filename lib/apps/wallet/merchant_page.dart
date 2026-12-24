import 'dart:async';

import 'package:drift/drift.dart' show BooleanExpressionOperators, Value;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/finance/categorize.dart';
import '../../core/finance/spending_insights.dart';
import '../../core/finance/own_transfers.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'category_change.dart';
import 'category_page.dart';
import 'wallet_model.dart';

import 'package:hub/core/snack.dart';

/// Puts every transaction from one merchant in [category]: adds (or updates) a rule so future
/// synced payments land there too, and moves past ones that came from a bank or an import.
/// Entries typed in by hand and categories picked by hand are left alone.
/// Returns how many past transactions changed.
Future<int> applyMerchantCategory(
  AppDatabase db, {
  required String name,
  required String key,
  required String category,
}) async => (await moveMerchant(db, name: name, key: key, category: category)).changed;

/// [applyMerchantCategory], with what is needed to put it all back: the past payments and the rule.
Future<({int changed, CategoryEdit? edit})> moveMerchant(
  AppDatabase db, {
  required String name,
  required String key,
  required String category,
}) async {
  if (name.trim().isEmpty || category.trim().isEmpty) return (changed: 0, edit: null);
  return db.transaction(() async {
    final rules = {for (final r in await db.select(db.categoryRules).get()) r.id: r};
    final ruleId = (await learnCategoryRule(
      db,
      merchant: name,
      category: category,
      recategorizeExisting: false,
    )).ruleId;
    final moved = <Entry>[];
    final rows = await (db.select(
      db.entries,
    )..where((e) => e.categoryLocked.equals(false) & e.source.equals('manual').not())).get();
    for (final e in rows) {
      if (!isSpending(e) || e.category == category || merchantKey(e) != key) continue;
      await (db.update(db.entries)..where((x) => x.id.equals(e.id))).write(EntriesCompanion(category: Value(category)));
      moved.add(e);
    }
    return (changed: moved.length, edit: CategoryEdit(moved, ruleId, rules[ruleId]));
  });
}

/// One merchant: what is spent there each month, how often and how much, and its transactions.
class MerchantPage extends StatefulWidget {
  const MerchantPage({super.key, required this.merchantKey, required this.month, this.name = ''});
  final String merchantKey;
  final DateTime month;

  /// Shown until the data arrives.
  final String name;

  @override
  State<MerchantPage> createState() => _MerchantPageState();
}

class _MerchantPageState extends State<MerchantPage> {
  StreamSubscription<List<Entry>>? _sub;
  SpendHistory? _history;
  MerchantStats? _stats;
  int _selected = 11;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_sub != null) return;
    final m = DateTime(widget.month.year, widget.month.month);
    // All of it, so "first seen" is true; the filter runs once per change, not per frame.
    _sub = whileShown(context, context.db.watchEntries(DateTime(1970), DateTime(m.year, m.month + 1))).listen((all) {
      if (!mounted) return;
      final skip = ownTransferIds(all);
      final h = spendHistory(all, m, (e) => merchantKey(e) == widget.merchantKey, excludeIds: skip);
      final s = merchantStats(all, widget.merchantKey, m, excludeIds: skip);
      setState(() {
        _history = h;
        _stats = s;
      });
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _pickCategory(MerchantStats s) async {
    final names = [
      for (final k in const [EntryKind.expense, EntryKind.subscription, EntryKind.tax])
        for (final c in categoriesByKind[k]!) c.name,
    ];
    if (!names.contains(s.category)) names.insert(0, s.category);
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Category for all'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Past payments to ${s.name} from your bank move to this category, and new ones will too.',
              style: TextStyle(color: Palette.of(context).muted, fontSize: 13.5),
            ),
          ),
          for (final n in names)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(n),
              child: Row(
                children: [
                  Icon(categoryInfo(n).icon, size: 20, color: categoryColor(n, 0)),
                  const SizedBox(width: 12),
                  Expanded(child: Text(n)),
                  if (n == s.category) Icon(Icons.check_rounded, size: 20, color: Palette.of(context).muted),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    final (:changed, :edit) = await moveMerchant(db, name: s.name, key: s.key, category: picked);
    messenger.showOnly(
      SnackBar(
        persist: false,
        content: Text(
          changed == 0
              ? 'New payments to ${s.name} will go to $picked'
              : '$changed ${changed == 1 ? 'payment' : 'payments'} moved to $picked',
        ),
        action: edit == null ? null : SnackBarAction(label: 'Undo', onPressed: () => edit.undo(db)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final currency = context.settings.currency;
    final h = _history;
    final s = _stats;
    final title = s?.name ?? widget.name;
    Widget fact(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: TextStyle(color: p.muted)),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w500, fontFeatures: [FontFeature.tabularFigures()]),
            ),
          ),
        ],
      ),
    );
    final fmt = DateFormat('d MMM y');
    return Scaffold(
      appBar: HubBar(title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: h == null
          ? const SizedBox.shrink()
          : ListView(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + MediaQuery.paddingOf(context).bottom),
              children: [
                ContentWidth(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
                    child: HistoryHeader(history: h, selected: _selected, currency: currency),
                  ),
                ),
                ContentWidth(
                  child: GroupSection(
                    title: 'Last 12 months',
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 16, 12, 10),
                      child: HistoryChart(
                        history: h,
                        selected: _selected,
                        onSelect: (i) {
                          if (i != _selected) setState(() => _selected = i);
                        },
                      ),
                    ),
                  ),
                ),
                if (s != null) ...[
                  const SizedBox(height: 20),
                  ContentWidth(
                    child: GroupSection(
                      title: 'Overall',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          fact('Total spent', money(s.total, currency)),
                          fact('Payments', '${s.count}'),
                          fact('Average payment', money(s.average, currency)),
                          fact('First seen', fmt.format(s.firstSeen)),
                          fact('Last seen', fmt.format(s.lastSeen)),
                          Divider(height: 1, color: p.line),
                          InkWell(
                            onTap: () => _pickCategory(s),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        const Text('Category', style: TextStyle(fontWeight: FontWeight.w500)),
                                        Text(
                                          'Change it for all past and future payments',
                                          style: TextStyle(color: p.muted, fontSize: 13),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      s.category,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: p.muted),
                                    ),
                                  ),
                                  Icon(Icons.chevron_right_rounded, color: p.muted),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                ContentWidth(
                  child: HistoryEntries(
                    entries: h.entriesIn(h.monthAt(_selected)),
                    month: h.monthAt(_selected),
                    currency: currency,
                  ),
                ),
              ],
            ),
    );
  }
}

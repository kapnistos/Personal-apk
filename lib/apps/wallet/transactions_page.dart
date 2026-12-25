import 'dart:convert';
import 'dart:typed_data';

import 'package:csv/csv.dart';
import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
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
import 'category_change.dart';
import 'duplicates_page.dart';
import 'entry_undo.dart';
import 'month_bar.dart' show pickMonth;
import 'wallet_logic.dart';
import 'own_transfers_page.dart';
import 'wallet_model.dart';
import 'wallet_page.dart' show editEntry;

import 'package:hub/core/snack.dart';

enum TxDirectionFilter { all, expense, income, transfer }

enum TxSourceFilter { all, bank, manual }

/// A stretch of time to look at, from [from] up to but not including [until].
class TxPeriod {
  const TxPeriod(this.label, this.from, this.until);
  TxPeriod.month(DateTime m)
    : this(DateFormat('MMMM y').format(m), DateTime(m.year, m.month), DateTime(m.year, m.month + 1));

  final String label;
  final DateTime from;
  final DateTime until;

  bool holds(DateTime d) => !d.isBefore(from) && d.isBefore(until);

  static List<TxPeriod> presets(DateTime now) {
    final next = DateTime(now.year, now.month + 1);
    return [
      TxPeriod('This month', DateTime(now.year, now.month), next),
      TxPeriod('Last month', DateTime(now.year, now.month - 1), DateTime(now.year, now.month)),
      TxPeriod('Last 3 months', DateTime(now.year, now.month - 2), next),
      TxPeriod('This year', DateTime(now.year), DateTime(now.year + 1)),
      TxPeriod('Last year', DateTime(now.year - 1), DateTime(now.year)),
    ];
  }
}

/// Encodes [entries] to RFC-4180 CSV using `package:csv`.
String transactionsToCsv(List<Entry> entries, {String currency = 'EUR'}) {
  final rows = <List<dynamic>>[
    [
      ...['Date', 'Kind', 'Category', 'Amount', 'Currency', 'Original Amount', 'Account', 'Counterparty', 'Note'],
      ...['Source', 'Original Currency'],
    ],
    for (final e in entries)
      [
        DateFormat('yyyy-MM-dd').format(e.date),
        e.kind.name,
        e.category,
        (e.kind.sign * e.amountCents / 100).toStringAsFixed(2),
        // Amounts are kept in the wallet's currency. Naming the bank's here made a $12 payment read as "11.20 USD", and
        // converted it a second time when the file was imported again.
        currency,
        e.originalCents == null ? '' : (e.originalCents! / 100).toStringAsFixed(2),
        e.account,
        e.counterparty,
        e.note,
        e.source,
        e.originalCents == null ? '' : e.currency,
      ],
  ];
  return csv.encode(rows);
}

/// Unified searchable and filterable transaction list across all accounts,
/// with inline category override (rule learning), dedup/transfer awareness, and CSV export.
class TransactionsPage extends StatefulWidget {
  const TransactionsPage({
    super.key,
    this.initialAccount,
    this.initialCategory,
    this.initialMonth,
    this.initialQuery = '',
  });

  final String? initialAccount;
  final String? initialCategory;

  /// Opens on this month alone; every month when null.
  final DateTime? initialMonth;
  final String initialQuery;

  @override
  State<TransactionsPage> createState() => _TransactionsPageState();
}

class _TransactionsPageState extends State<TransactionsPage> {
  late final _search = TextEditingController(text: widget.initialQuery);
  late String? _account = widget.initialAccount;
  late String? _category = widget.initialCategory;
  TxDirectionFilter _direction = TxDirectionFilter.all;
  TxSourceFilter _source = TxSourceFilter.all;
  bool _hideDuplicates = false;
  late TxPeriod? _period = widget.initialMonth == null ? null : TxPeriod.month(widget.initialMonth!);

  /// What the whole list was last worked out from, and the result. Typing in the search box rebuilds the
  /// page on every letter; going through years of transactions again each time made it stutter.
  (List<Entry>, int, bool)? _workedOutFrom;
  late DedupResult _dedup;
  late Set<int> _duplicateIds;
  late Set<int> _ownIds;
  late Set<int> _skipIds;
  late List<String> _entryAccounts;
  late List<String> _categoryNames;
  late Map<int, String> _texts;

  void _workOut(List<Entry> all, bool leaveOut) {
    final was = _workedOutFrom;
    if (was != null && identical(was.$1, all) && was.$2 == ownTransfersRevision && was.$3 == leaveOut) return;
    _workedOutFrom = (all, ownTransfersRevision, leaveOut);
    _dedup = dedupEntries(all);
    _duplicateIds = _dedup.duplicateIds;
    _ownIds = findOwnTransfers(all, hints: currentTransferHints);
    // What ownTransferIds(all) gives, without scanning every transaction a second time.
    _skipIds = {
      for (final e in all)
        if (e.kind == EntryKind.transfer || (leaveOut && (_ownIds.contains(e.id) || isOwnTransfer(e)))) e.id,
    };
    _texts = {for (final e in all) e.id: '${EntrySearch.textOf(e)} ${e.source}'.toLowerCase()};
    _entryAccounts = {
      for (final e in all)
        if (e.account.trim().isNotEmpty) e.account.trim(),
    }.toList();
    _categoryNames = {
      for (final e in all)
        if (e.category.trim().isNotEmpty) e.category.trim(),
    }.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _exportFiltered(List<Entry> rows) async {
    final messenger = ScaffoldMessenger.of(context);
    final content = transactionsToCsv(rows, currency: context.settingsOnce.currency);
    try {
      final bytes = Uint8List.fromList(utf8.encode(content));
      final saved = await FilePicker.saveFile(
        dialogTitle: 'Export transactions CSV',
        fileName: 'ember-transactions-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.csv',
        bytes: bytes,
        mimeType: 'text/csv',
      );
      if (saved == null) return;
      messenger.showOnly(SnackBar(persist: false, content: Text('Exported ${rows.length} transactions')));
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Could not export: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final db = context.db;
    final settings = context.settings;
    final currency = settings.currency;
    final leaveOut = settings.leaveOutOwnTransfers;

    return WatchBuilder<List<Entry>>(
      watch: db.watchAllEntries,
      builder: (context, entrySnap) {
        final all = entrySnap.data ?? const <Entry>[];
        _workOut(all, leaveOut);
        final dedup = _dedup;
        final ownIds = _ownIds;
        final skipIds = _skipIds;

        return WatchBuilder<List<Account>>(
          watch: db.watchAccounts,
          builder: (context, accSnap) {
            final accounts = accSnap.data ?? const <Account>[];
            final accountNames = <String>{
              for (final a in accounts)
                if (a.name.trim().isNotEmpty) a.name.trim(),
              ..._entryAccounts,
            }.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

            final categoryNames = _categoryNames;

            final baseList = _hideDuplicates ? dedup.unique : all;
            final filtered = <Entry>[];
            final wanted = EntrySearch(_search.text);
            final period = _period;
            for (final e in baseList) {
              if (period != null && !period.holds(e.date)) continue;
              if (_account != null && e.account.trim().toLowerCase() != _account!.toLowerCase()) continue;
              if (_category != null && e.category.trim().toLowerCase() != _category!.toLowerCase()) continue;
              final isTransfer = ownIds.contains(e.id);
              final excluded = skipIds.contains(e.id);
              final dirOk = switch (_direction) {
                TxDirectionFilter.all => true,
                TxDirectionFilter.expense => !excluded && e.kind.sign < 0,
                TxDirectionFilter.income => !excluded && e.kind == EntryKind.income,
                TxDirectionFilter.transfer => isTransfer,
              };
              if (!dirOk) continue;
              final srcOk = switch (_source) {
                TxSourceFilter.all => true,
                TxSourceFilter.bank => e.source != 'manual',
                TxSourceFilter.manual => e.source == 'manual',
              };
              if (!srcOk) continue;
              if (!wanted.matches(e, _texts[e.id])) continue;
              filtered.add(e);
            }

            final byDay = <DateTime, List<Entry>>{}, dayOf = daysOf();
            for (final e in filtered) {
              (byDay[dayOf(e.date)] ??= []).add(e);
            }
            final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));

            var totalIn = 0;
            var totalOut = 0;
            for (final e in filtered) {
              if (skipIds.contains(e.id)) continue;
              if (e.kind == EntryKind.income) {
                totalIn += countedCents(e);
              } else {
                totalOut += countedCents(e);
              }
            }

            return Scaffold(
              appBar: HubBar(
                title: const Text('Transactions'),
                actions: [
                  IconButton(
                    tooltip: 'Own transfers',
                    icon: const Icon(Icons.swap_horiz_rounded),
                    onPressed: () =>
                        Navigator.of(context).push(MaterialPageRoute(builder: (_) => const OwnTransfersPage())),
                  ),
                  IconButton(
                    tooltip: 'Possible duplicates',
                    icon: const Icon(Icons.difference_outlined),
                    onPressed: () =>
                        Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DuplicatesPage())),
                  ),
                  IconButton(
                    tooltip: 'Export filtered CSV',
                    icon: const Icon(Icons.download_rounded),
                    onPressed: filtered.isEmpty ? null : () => _exportFiltered(filtered),
                  ),
                ],
              ),
              body: CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: ContentWidth(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                        child: TextField(
                          controller: _search,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            hintText: 'Search merchant, note, category or amount',
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: _search.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: 'Clear search',
                                    icon: const Icon(Icons.close_rounded),
                                    onPressed: () => setState(() => _search.clear()),
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: ContentWidth(
                      child: SizedBox(
                        height: 44,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Center(
                                child: _PeriodPicker(value: _period, onPick: (v) => setState(() => _period = v)),
                              ),
                            ),
                            for (final d in TxDirectionFilter.values)
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: ChoiceChip(
                                  label: Text(switch (d) {
                                    TxDirectionFilter.all => 'All',
                                    TxDirectionFilter.expense => 'Expense',
                                    TxDirectionFilter.income => 'Income',
                                    TxDirectionFilter.transfer => 'Transfer',
                                  }),
                                  selected: _direction == d,
                                  onSelected: (_) => setState(() => _direction = d),
                                ),
                              ),
                            const SizedBox(width: 4),
                            for (final s in TxSourceFilter.values)
                              if (s != TxSourceFilter.all)
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: FilterChip(
                                    label: Text(s == TxSourceFilter.bank ? 'Bank' : 'Manual'),
                                    selected: _source == s,
                                    onSelected: (on) => setState(() => _source = on ? s : TxSourceFilter.all),
                                  ),
                                ),
                            if (dedup.duplicates.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: FilterChip(
                                  label: Text('Hide ${dedup.duplicates.length} dup'),
                                  selected: _hideDuplicates,
                                  onSelected: (on) => setState(() => _hideDuplicates = on),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: ContentWidth(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: _FilterDropdown(
                                label: _account ?? 'All accounts',
                                active: _account != null,
                                items: [null, ...accountNames],
                                itemLabel: (v) => v ?? 'All accounts',
                                onPick: (v) => setState(() => _account = v),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: _FilterDropdown(
                                label: _category ?? 'All categories',
                                active: _category != null,
                                items: [null, ...categoryNames],
                                itemLabel: (v) => v ?? 'All categories',
                                onPick: (v) => setState(() => _category = v),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: ContentWidth(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                        child: Wrap(
                          spacing: 12,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '${filtered.length} ${filtered.length == 1 ? 'entry' : 'entries'}',
                              style: TextStyle(color: p.muted, fontSize: 13.5, fontWeight: FontWeight.w500),
                            ),
                            if (totalIn > 0)
                              Text(
                                'In ${money(totalIn, currency)}',
                                style: TextStyle(color: p.positive, fontSize: 13.5, fontWeight: FontWeight.w600),
                              ),
                            if (totalOut > 0)
                              Text(
                                'Out ${money(totalOut, currency)}',
                                style: TextStyle(color: p.ink, fontSize: 13.5, fontWeight: FontWeight.w600),
                              ),
                            FilterChip(
                              visualDensity: VisualDensity.compact,
                              label: Text(leaveOut ? 'Own transfers left out' : 'Own transfers counted'),
                              selected: leaveOut,
                              onSelected: (on) => context.settingsOnce.setLeaveOutOwnTransfers(on),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (days.isEmpty)
                    const SliverToBoxAdapter(
                      child: EmptyState(
                        icon: Icons.receipt_long_rounded,
                        title: 'No matching transactions',
                        message: 'Try clearing a filter or searching with another keyword.',
                      ),
                    )
                  else
                    SliverList.builder(
                      itemCount: days.length,
                      itemBuilder: (context, idx) {
                        final day = days[idx];
                        final list = byDay[day]!;
                        return ContentWidth(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(16, 4, 16, idx == days.length - 1 ? 36 : 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
                                  child: Text(
                                    friendlyDay(day),
                                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: p.ink),
                                  ),
                                ),
                                GroupCard(
                                  indent: 68,
                                  children: [
                                    for (final e in list)
                                      _TransactionRow(
                                        entry: e,
                                        currency: currency,
                                        isMatchedTransfer: ownIds.contains(e.id),
                                        isDuplicate: _duplicateIds.contains(e.id),
                                        onTap: () => _openQuickSheet(context, e),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom)),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _openQuickSheet(BuildContext context, Entry entry) async {
    await showSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => Hub(
        db: context.db,
        settings: context.settings,
        child: _QuickCategorySheet(entry: entry),
      ),
    );
  }
}

class _PeriodPicker extends StatelessWidget {
  const _PeriodPicker({required this.value, required this.onPick});
  final TxPeriod? value;
  final ValueChanged<TxPeriod?> onPick;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final active = value != null;
    final now = DateTime.now();
    final month = DateTime(now.year, now.month);
    return PopupMenuButton<TxPeriod?>(
      tooltip: 'Choose a period',
      // A tap on "All time" gives null, which the menu would take for "nothing chosen".
      itemBuilder: (_) => [
        PopupMenuItem(onTap: () => onPick(null), child: const Text('All time')),
        for (final x in TxPeriod.presets(now)) PopupMenuItem(onTap: () => onPick(x), child: Text(x.label)),
        PopupMenuItem(
          onTap: () async {
            final picked = await pickMonth(context, value?.from ?? month, latest: DateTime(now.year, now.month + 12));
            if (picked != null) onPick(TxPeriod.month(picked));
          },
          child: const Text('Pick a month'),
        ),
      ],
      child: Container(
        constraints: const BoxConstraints(minHeight: 32),
        padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
        decoration: BoxDecoration(
          color: active ? Color.alphaBlend(p.accent.withValues(alpha: 0.12), p.surface) : p.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: active ? p.accent.withValues(alpha: 0.4) : p.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              value?.label ?? 'All time',
              style: TextStyle(fontSize: 13.5, fontWeight: active ? FontWeight.w600 : FontWeight.w500, color: p.ink),
            ),
            Icon(Icons.arrow_drop_down_rounded, color: p.muted, size: 20),
          ],
        ),
      ),
    );
  }
}

class _FilterDropdown extends StatelessWidget {
  const _FilterDropdown({
    required this.label,
    required this.active,
    required this.items,
    required this.itemLabel,
    required this.onPick,
  });

  final String label;
  final bool active;
  final List<String?> items;
  final String Function(String?) itemLabel;
  final ValueChanged<String?> onPick;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return PopupMenuButton<String>(
      onSelected: (v) => onPick(v.isEmpty ? null : v),
      itemBuilder: (_) => [
        for (final item in items) PopupMenuItem<String>(value: item ?? '', child: Text(itemLabel(item))),
      ],
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: active ? Color.alphaBlend(p.accent.withValues(alpha: 0.12), p.surface) : p.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: active ? p.accent.withValues(alpha: 0.4) : p.line),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13.5, fontWeight: active ? FontWeight.w600 : FontWeight.w500, color: p.ink),
              ),
            ),
            Icon(Icons.arrow_drop_down_rounded, color: p.muted, size: 20),
          ],
        ),
      ),
    );
  }
}

class _TransactionRow extends StatelessWidget {
  const _TransactionRow({
    required this.entry,
    required this.currency,
    required this.isMatchedTransfer,
    required this.isDuplicate,
    required this.onTap,
  });

  final Entry entry;
  final String currency;
  final bool isMatchedTransfer;
  final bool isDuplicate;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final info = categoryInfo(entry.category);
    final sign = entry.kind.sign;
    final title = entry.note.trim().isNotEmpty
        ? entry.note.trim()
        : (entry.counterparty.trim().isNotEmpty ? entry.counterparty.trim() : entry.category);

    final meta = <String>[
      entry.category,
      if (entry.account.trim().isNotEmpty) entry.account.trim(),
      if (entry.source != 'manual') entry.source,
      if (isMatchedTransfer && entry.kind != EntryKind.transfer) 'Between your accounts',
      if (!isMatchedTransfer && countedCents(entry) != entry.amountCents)
        entry.kind == EntryKind.income && countedCents(entry) == 0
            ? 'Paid back to you'
            : 'your share ${money(countedCents(entry), currency)}',
      if (isDuplicate) 'Possible dup',
    ];

    return Press(
      child: ListTile(
        onTap: onTap,
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(color: info.color, shape: BoxShape.circle),
          child: Icon(info.icon, size: 20, color: textOn(info.color)),
        ),
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          meta.join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: p.muted, fontSize: 13),
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              money(sign * entry.amountCents, currency, signed: sign != 0),
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: sign > 0 ? p.positive : (sign == 0 ? p.muted : p.ink),
              ),
            ),
            if (entry.currency != currency && entry.originalCents != null)
              Text(money(entry.originalCents!, entry.currency), style: TextStyle(fontSize: 11.5, color: p.muted)),
          ],
        ),
      ),
    );
  }
}

class _QuickCategorySheet extends StatefulWidget {
  const _QuickCategorySheet({required this.entry});
  final Entry entry;

  @override
  State<_QuickCategorySheet> createState() => _QuickCategorySheetState();
}

class _QuickCategorySheetState extends State<_QuickCategorySheet> {
  late EntryKind _kind = widget.entry.kind;
  late String _category = widget.entry.category;
  bool _learnRule = true;
  bool _saving = false;
  late String? _mark = widget.entry.transferMark;

  String get _merchantHint {
    if (widget.entry.counterparty.trim().isNotEmpty) return widget.entry.counterparty.trim();
    return widget.entry.note.trim();
  }

  Future<void> _applyCategory(String category, {EntryKind? kind}) async {
    if (_saving) return;
    setState(() => _saving = true);
    final db = context.db;
    final targetKind = kind ?? _kind;
    final messenger = ScaffoldMessenger.of(context);

    final change = await changeCategory(
      db,
      widget.entry,
      category: category,
      kind: targetKind,
      learnAs: _learnRule ? _merchantHint : '',
    );
    final learnedCount = change.others;

    if (!mounted) return;
    Navigator.pop(context);
    messenger.showOnly(
      SnackBar(
        persist: false,
        content: Text(
          learnedCount > 0
              ? 'Categorized as $category (+$learnedCount matching entries updated)'
              : 'Categorized as $category',
        ),
        action: SnackBarAction(label: 'Undo', onPressed: () => change.undo(db)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final currency = context.settings.currency;
    final cats = categoriesByKind[_kind] ?? categoriesByKind[EntryKind.expense]!;
    final merchant = _merchantHint;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        merchant.isEmpty ? widget.entry.category : merchant,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${money(widget.entry.kind.sign * widget.entry.amountCents, currency, signed: widget.entry.kind.sign != 0)} · ${friendlyDay(widget.entry.date)}',
                        style: TextStyle(color: p.muted, fontSize: 13.5),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: () {
                    // With the transfer switch as it is now, or the editor would save the old one back.
                    final e = widget.entry.copyWith(transferMark: Value(_mark));
                    final nav = Navigator.of(context);
                    nav.pop();
                    editEntry(nav.context, entry: e);
                  },
                  child: const Text('Edit'),
                ),
              ],
            ),
            const SizedBox(height: 14),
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
                final list = categoriesByKind[k]!;
                if (!list.any((c) => c.name == _category)) {
                  _category = list.first.name;
                }
              }),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in cats)
                  ChoiceChip(
                    avatar: Icon(c.icon, size: 17, color: _category == c.name ? p.onAccent : c.color),
                    label: Text(c.name),
                    selected: _category == c.name,
                    onSelected: (_) => _applyCategory(c.name),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            OwnTransferTile(entry: widget.entry, padding: EdgeInsets.zero, onChanged: (m) => _mark = m),
            if (merchant.isNotEmpty) ...[
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Always categorize "$merchant" this way', style: const TextStyle(fontSize: 14.5)),
                subtitle: Text(
                  'Saves a rule and updates unlocked matches',
                  style: TextStyle(color: p.muted, fontSize: 12.5),
                ),
                value: _learnRule,
                onChanged: (v) => setState(() => _learnRule = v),
              ),
            ],
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: p.danger),
                onPressed: () {
                  deleteEntryWithUndo(context, widget.entry);
                  Navigator.pop(context);
                },
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('Delete entry'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

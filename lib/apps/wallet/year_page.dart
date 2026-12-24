import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/finance/own_transfers.dart';
import '../../core/finance/your_share.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'wallet_model.dart';

import 'package:hub/core/snack.dart';

/// Percentage of income saved, rounded to the nearest whole percent.
/// Returns null when [incomeCents] is zero or negative.
int? savingsRatePercent(int incomeCents, int expenseCents) {
  if (incomeCents <= 0) return null;
  return ((incomeCents - expenseCents) * 100 / incomeCents).round();
}

/// Plain-text yearly recap suitable for copying to the clipboard.
/// When [hideAmounts] is true, all monetary figures and the savings rate are masked as `••••`.
String formatYearSummary({
  required int year,
  required int incomeCents,
  required int expenseCents,
  required String currency,
  required bool hideAmounts,
}) {
  final netCents = incomeCents - expenseCents;
  final rate = savingsRatePercent(incomeCents, expenseCents);
  final incomeText = hideAmounts ? '••••' : money(incomeCents, currency, forceShow: true);
  final expenseText = hideAmounts ? '••••' : money(expenseCents, currency, forceShow: true);
  final netText = hideAmounts ? '••••' : money(netCents, currency, signed: true, forceShow: true);
  final rateText = hideAmounts ? '••••' : (rate == null ? '—' : '$rate%');
  return [
    '$year summary',
    'Came in: $incomeText',
    'Went out: $expenseText',
    'Left over: $netText',
    if (rate != null || hideAmounts) 'Savings rate: $rateText',
  ].join('\n');
}

/// Twelve months side by side: what came in, what went out, taxes and savings rate.
class YearPage extends StatefulWidget {
  const YearPage({super.key});

  @override
  State<YearPage> createState() => _YearPageState();
}

class _YearPageState extends State<YearPage> {
  int _year = DateTime.now().year;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final settings = context.settings;
    final currency = settings.currency;
    final hideAmounts = settings.hideAmounts;
    return WatchBuilder<List<Entry>>(
      watch: () => context.db.watchEntries(DateTime(_year), DateTime(_year + 1)),
      args: _year,
      builder: (context, snap) {
        final inYear = (snap.data ?? const <Entry>[]).where((e) => e.date.year == _year).toList();
        // Planned entries dated after today have not come in or gone out yet.
        final entries = bookedSoFar(inYear, DateTime.now());
        final year = MonthSummary(entries);
        final taxes = year.byKind[EntryKind.tax] ?? 0;
        final rate = savingsRatePercent(year.income, year.out);
        final months = [
          for (var m = 1; m <= 12; m++) (m, MonthSummary(entries.where((e) => e.date.month == m).toList())),
        ];
        final taxByCategory = <String, int>{};
        // The same rules as the Taxes figure above, so the list adds up to it.
        final own = ownTransferIds(entries);
        for (final e in entries.where((e) => e.kind == EntryKind.tax && !own.contains(e.id))) {
          taxByCategory[e.category] = (taxByCategory[e.category] ?? 0) + countedCents(e);
        }
        return Scaffold(
          appBar: HubBar(
            title: Text('$_year'),
            actions: [
              IconButton(
                tooltip: 'Copy year summary',
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final summary = formatYearSummary(
                    year: _year,
                    incomeCents: year.income,
                    expenseCents: year.out,
                    currency: currency,
                    hideAmounts: hideAmounts,
                  );
                  await Clipboard.setData(ClipboardData(text: summary));
                  if (!mounted) return;
                  messenger.showOnly(const SnackBar(persist: false, content: Text('Year summary copied')));
                },
                icon: const Icon(Icons.copy_outlined),
              ),
              IconButton(
                tooltip: 'Previous year',
                onPressed: () => setState(() => _year--),
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              IconButton(
                tooltip: 'Next year',
                onPressed: _year >= DateTime.now().year ? null : () => setState(() => _year++),
                icon: const Icon(Icons.chevron_right_rounded),
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              ContentWidth(
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 24,
                          runSpacing: 14,
                          children: [
                            _Stat('Came in', money(year.income, currency), p.positive),
                            _Stat('Went out', money(year.out, currency), p.ink),
                            _Stat('Left over', money(year.net, currency, signed: true), p.ink),
                            _Stat('Taxes', money(taxes, currency), p.ink),
                          ],
                        ),
                        if (rate != null) ...[
                          const SizedBox(height: 14),
                          _SavingsRateHighlight(rate: rate, hideAmounts: hideAmounts),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              ContentWidth(
                child: GroupSection(
                  title: 'Month by month',
                  child: Column(
                    children: [
                      for (final (m, s) in months)
                        if (s.income != 0 || s.out != 0)
                          ListTile(
                            dense: true,
                            title: Text(DateFormat.MMMM().format(DateTime(_year, m))),
                            subtitle: Text(
                              'In ${money(s.income, currency)} · Out ${money(s.out, currency)}',
                              style: TextStyle(color: p.muted),
                            ),
                            trailing: Text(
                              money(s.net, currency, signed: true),
                              style: TextStyle(fontWeight: FontWeight.w600, color: s.net >= 0 ? p.positive : p.danger),
                            ),
                          ),
                      if (months.every((x) => x.$2.income == 0 && x.$2.out == 0))
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                          child: Text('No entries in $_year.', style: TextStyle(color: p.muted)),
                        ),
                      const SizedBox(height: 6),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              ContentWidth(
                child: GroupSection(
                  title: 'Taxes paid',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final MapEntry(key: k, value: v) in taxByCategory.entries)
                        ListTile(
                          dense: true,
                          leading: Icon(categoryInfo(k).icon, color: categoryInfo(k).color),
                          title: Text(k),
                          trailing: Text(money(v, currency)),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                        child: Text(
                          taxByCategory.isEmpty
                              ? 'Add taxes as "Tax" entries to see them here. Handy for the yearly '
                                    'aangifte in the Netherlands and the Greek E1.'
                              : 'Useful for your yearly tax return. Export the year as CSV from the Wallet menu.',
                          style: TextStyle(color: p.muted, fontSize: 14),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SavingsRateHighlight extends StatelessWidget {
  const _SavingsRateHighlight({required this.rate, required this.hideAmounts});
  final int rate;
  final bool hideAmounts;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final Color tone = hideAmounts ? p.muted : (rate > 0 ? p.positive : (rate < 0 ? p.danger : p.muted));
    final IconData icon = hideAmounts || rate >= 0 ? Icons.savings_outlined : Icons.trending_down_rounded;
    final String label = hideAmounts
        ? '••••'
        : (rate >= 0 ? 'Saved $rate% of income' : 'Spent ${-rate}% more than income');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.line),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: tone),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: hideAmounts ? p.muted : (rate < 0 ? p.danger : p.ink),
              ),
            ),
          ),
          if (!hideAmounts) Text('$rate%', style: numeralStyle(15, color: tone)),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat(this.label, this.value, this.color);
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SectionLabel(label),
      const SizedBox(height: 4),
      Text(value, style: numeralStyle(22, color: color)),
    ],
  );
}

/// Every wallet entry as CSV, readable by Excel and Google Sheets.
String entriesToCsv(List<Entry> entries) {
  String q(String s) => '"${s.replaceAll('"', '""')}"';
  final b = StringBuffer('date,kind,category,amount,note,account\n');
  for (final e in entries) {
    b.writeln(
      [
        DateFormat('yyyy-MM-dd').format(e.date),
        e.kind.name,
        q(e.category),
        (e.kind.sign * e.amountCents / 100).toStringAsFixed(2),
        q(e.note),
        q(e.account),
      ].join(','),
    );
  }
  return b.toString();
}

Future<void> exportEntries(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  final entries = await context.db.watchEntries(DateTime(2000), DateTime(2100)).first;
  final csv = entriesToCsv(entries);
  try {
    final bytes = Uint8List.fromList(utf8.encode(csv));
    final saved = await FilePicker.saveFile(
      dialogTitle: 'Save wallet export',
      fileName: 'ember-wallet-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.csv',
      bytes: bytes,
      mimeType: 'text/csv',
    );
    if (saved == null) return;
    messenger.showOnly(SnackBar(persist: false, content: Text('Saved ${entries.length} entries')));
  } catch (e) {
    messenger.showOnly(SnackBar(persist: false, content: Text('Could not save: $e')));
  }
}

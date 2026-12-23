import 'package:drift/drift.dart' show OrderingTerm, Value;
import 'package:flutter/material.dart';

import '../../core/db/database.dart';
import '../../core/finance/own_transfers.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import 'wallet_model.dart';

/// Wallet > Own transfers: the on/off switch, the person's name as banks show it, and every
/// transaction Ember treats as money moving between their own accounts, each one correctable.
class OwnTransfersPage extends StatefulWidget {
  const OwnTransfersPage({super.key});

  @override
  State<OwnTransfersPage> createState() => _OwnTransfersPageState();
}

class _OwnTransfersPageState extends State<OwnTransfersPage> {
  late final _names = TextEditingController(text: context.settingsOnce.raw(ownNamesKey) ?? '');
  bool _showAll = false;

  @override
  void dispose() {
    _names.dispose();
    super.dispose();
  }

  Future<void> _saveNames() => context.settingsOnce.setRaw(ownNamesKey, _names.text.trim());

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final db = context.db;
    final p = Palette.of(context);
    final currency = s.currency;
    return PopScope(
      // Going back with the keyboard still open keeps what was typed.
      onPopInvokedWithResult: (_, _) => _saveNames(),
      child: Scaffold(
        appBar: HubBar(title: const Text('Own transfers')),
        body: StreamBuilder<List<Entry>>(
          stream: (db.select(
            db.entries,
          )..orderBy([(e) => OrderingTerm.desc(e.date), (e) => OrderingTerm.desc(e.id)])).watch(),
          builder: (context, snap) {
            final all = snap.data ?? const <Entry>[];
            final found = findOwnTransfers(all, hints: currentTransferHints);
            final shown = [
              for (final e in all)
                if (found.contains(e.id) || e.transferMark == TransferMark.not) e,
            ];
            final visible = _showAll ? shown : shown.take(60).toList();
            final now = DateTime.now();
            final month = DateTime(now.year, now.month);
            final moved = shown
                .where((e) => found.contains(e.id) && e.kind.sign < 0 && !e.date.isBefore(month))
                .fold<int>(0, (t, e) => t + e.amountCents);
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                Text(
                  'Money you move between your own accounts, like ABN AMRO to Revolut or a top-up, is not '
                  'income or spending. Every transaction still shows as normal; these are only left out of '
                  'totals, reports, budgets and what the AI tells you.',
                  style: TextStyle(color: p.muted, height: 1.4),
                ),
                const SizedBox(height: 14),
                GroupCard(
                  children: [
                    SwitchListTile(
                      secondary: const RowIcon(Icons.swap_horiz_rounded),
                      title: const Text('Leave out transfers between my accounts'),
                      subtitle: Text(
                        s.leaveOutOwnTransfers
                            ? 'On: income and spending show only real money in and out'
                            : 'Off: they count as income and spending again',
                        style: TextStyle(color: p.muted),
                      ),
                      value: s.leaveOutOwnTransfers,
                      onChanged: s.setLeaveOutOwnTransfers,
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                      child: TextField(
                        controller: _names,
                        decoration: const InputDecoration(
                          labelText: 'Your name as banks show it',
                          hintText: 'e.g. Jane Doe, J Doe',
                          helperText: 'Payments with this name count as your own',
                        ),
                        textCapitalization: TextCapitalization.words,
                        onSubmitted: (_) => _saveNames(),
                        onTapOutside: (_) {
                          FocusScope.of(context).unfocus();
                          _saveNames();
                        },
                      ),
                    ),
                  ],
                ),
                GroupLabel(
                  shown.isEmpty
                      ? 'None found yet'
                      : '${shown.length} ${shown.length == 1 ? 'transaction' : 'transactions'}'
                            '${moved > 0 ? ' · ${money(moved, currency)} moved this month' : ''}',
                ),
                if (shown.isEmpty)
                  Text(
                    'When the same amount leaves one of your accounts and lands in another within a few days, '
                    'it shows up here.',
                    style: TextStyle(color: p.muted),
                  )
                else
                  GroupCard(
                    indent: 70,
                    children: [
                      for (final e in visible)
                        Press(
                          child: ListTile(
                            leading: RowIcon(
                              e.transferMark == TransferMark.not ? Icons.block_rounded : Icons.swap_horiz_rounded,
                            ),
                            title: Text(
                              e.note.trim().isNotEmpty
                                  ? e.note.trim()
                                  : (e.counterparty.isEmpty ? e.category : e.counterparty),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              [friendlyDay(e.date), if (e.account.isNotEmpty) e.account, transferReason(e)].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: p.muted, fontSize: 13),
                            ),
                            trailing: Text(
                              money(e.kind.sign * e.amountCents, currency, signed: e.kind.sign != 0),
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: e.transferMark == TransferMark.not ? p.ink : p.muted,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                            onTap: () => showTransferMarkSheet(context, e),
                          ),
                        ),
                    ],
                  ),
                if (!_showAll && shown.length > visible.length)
                  TextButton(onPressed: () => setState(() => _showAll = true), child: const Text('Show all')),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Why [e] counts (or doesn't) as a transfer between the person's accounts, in a few words.
String transferReason(Entry e) => switch (e.transferMark) {
  TransferMark.not => 'Not a transfer, you said',
  TransferMark.own => 'Marked by you',
  TransferMark.iban => 'Sent to your own account',
  _ => e.kind == EntryKind.transfer ? 'Kind is Transfer' : 'Found by Ember',
};

/// A sheet to mark or unmark one transaction.
Future<void> showTransferMarkSheet(BuildContext context, Entry entry) => showSheet<void>(
  context: context,
  showDragHandle: true,
  builder: (context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
      child: OwnTransferTile(entry: entry),
    ),
  ),
);

/// The "Transfer between your accounts" switch for one transaction, with a way back to automatic.
/// Writes straight away; [onChanged] gets the new mark so a sheet that saves the whole entry later
/// keeps it.
class OwnTransferTile extends StatefulWidget {
  const OwnTransferTile({
    super.key,
    required this.entry,
    this.onChanged,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
  });

  final Entry entry;
  final EdgeInsets padding;
  final ValueChanged<String?>? onChanged;

  @override
  State<OwnTransferTile> createState() => _OwnTransferTileState();
}

class _OwnTransferTileState extends State<OwnTransferTile> {
  late String? _mark = widget.entry.transferMark;

  Entry get _current => widget.entry.copyWith(transferMark: Value(_mark));

  Future<void> _set(bool? own) async {
    final mark = own == null ? null : (own ? TransferMark.own : TransferMark.not);
    setState(() => _mark = mark);
    widget.onChanged?.call(mark);
    await setTransferMark(context.db, widget.entry, own);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = context.settings;
    final on = isOwnTransfer(_current);
    final auto = _mark == null || _mark == TransferMark.iban;
    final detail = widget.entry.kind == EntryKind.transfer
        ? 'Edit entry kind from Transfer to Expense or Income to count it'
        : on
        ? (s.leaveOutOwnTransfers ? 'Left out of income and spending' : 'Counted, since leaving them out is off')
        : 'Counts as ${widget.entry.kind.sign > 0 ? 'income' : 'spending'}';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: widget.padding,
          secondary: const RowIcon(Icons.swap_horiz_rounded),
          title: const Text('Transfer between your accounts'),
          subtitle: Text('${transferReason(_current)} · $detail', style: TextStyle(color: p.muted, fontSize: 13)),
          value: on,
          onChanged: widget.entry.kind == EntryKind.transfer ? null : (v) => _set(v),
        ),
        if (!auto)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.only(left: widget.padding.left / 2),
              child: TextButton(onPressed: () => _set(null), child: const Text('Let Ember decide')),
            ),
          ),
      ],
    );
  }
}

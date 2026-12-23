import 'package:flutter/material.dart';

import '../../core/db/database.dart';
import '../../core/finance/duplicates.dart';
import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import 'wallet_model.dart';

/// Payments that look like they are in the wallet twice. Nothing happens to them until Merge is tapped,
/// and a merge can be undone.
class DuplicatesPage extends StatefulWidget {
  const DuplicatesPage({super.key});

  @override
  State<DuplicatesPage> createState() => _DuplicatesPageState();
}

class _DuplicatesPageState extends State<DuplicatesPage> {
  (List<Entry>, String)? _from;
  List<DuplicatePair> _pairs = const [];
  bool _busy = false;

  Set<String> _notThese(String raw) => raw.split(',').where((s) => s.isNotEmpty).toSet();

  List<DuplicatePair> _find(List<Entry> all, String raw) {
    final was = _from;
    if (was == null || !identical(was.$1, all) || was.$2 != raw) {
      _from = (all, raw);
      _pairs = findDuplicates(all, notThese: _notThese(raw));
    }
    return _pairs;
  }

  Future<void> _merge(DuplicatePair pair) async {
    if (_busy) return;
    _busy = true;
    try {
      final undo = await mergeDuplicate(context.db, pair);
      if (mounted) showUndo(context, 'Merged into one', undo);
    } finally {
      _busy = false;
    }
  }

  Future<void> _keepBoth(DuplicatePair pair) async {
    final settings = context.settingsOnce;
    final before = settings.raw(notDuplicatesKey) ?? '';
    final keys = _notThese(before).toList()..add(pair.key);
    // The newest few hundred answers are plenty.
    await settings.setRaw(notDuplicatesKey, keys.skip(keys.length > 400 ? keys.length - 400 : 0).join(','));
    if (mounted) showUndo(context, 'Kept both', () => settings.setRaw(notDuplicatesKey, before));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final settings = context.settings;
    final currency = settings.currency;
    final now = DateTime.now();
    final from = DateTime(now.year - 1, now.month);
    final until = addDays(dateOnly(now), 1);
    return Scaffold(
      appBar: HubBar(title: const Text('Possible duplicates')),
      body: WatchBuilder<List<Entry>>(
        watch: () => context.db.watchEntries(from, until),
        args: (from, until),
        builder: (context, snap) {
          final all = snap.data;
          if (all == null) return const SizedBox.shrink();
          final pairs = _find(all, settings.raw(notDuplicatesKey) ?? '');
          if (pairs.isEmpty) {
            return const EmptyState(
              icon: Icons.done_all_rounded,
              title: 'No duplicates found',
              message: 'A payment you typed in and your bank adds again later shows up here.',
            );
          }
          return ListView.builder(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 32 + MediaQuery.paddingOf(context).bottom),
            itemCount: pairs.length + 1,
            itemBuilder: (context, i) {
              if (i == 0) {
                return ContentWidth(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                    child: Text(
                      'These look like one payment that is in your wallet twice. Merging keeps the first of the two, '
                      'with the category you chose.',
                      style: TextStyle(color: p.muted, height: 1.4),
                    ),
                  ),
                );
              }
              final pair = pairs[i - 1];
              return ContentWidth(
                key: ValueKey(pair.key),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: GroupCard(
                    children: [
                      _Side(entry: pair.keep, currency: currency, stays: true),
                      _Side(entry: pair.drop, currency: currency, stays: false),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 4, 12, 8),
                        child: Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 8,
                          children: [
                            TextButton(onPressed: () => _keepBoth(pair), child: const Text('Keep both')),
                            FilledButton(onPressed: () => _merge(pair), child: const Text('Merge')),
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
    );
  }
}

class _Side extends StatelessWidget {
  const _Side({required this.entry, required this.currency, required this.stays});
  final Entry entry;
  final String currency;
  final bool stays;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final e = entry;
    final name = e.note.trim().isNotEmpty
        ? e.note.trim()
        : e.counterparty.trim().isNotEmpty
        ? e.counterparty.trim()
        : e.category;
    final origin = switch (entryOrigin(e)) {
      'manual' => 'Typed in',
      'sub' => 'Recurring payment',
      'csv' => 'From a file',
      _ => 'From the bank',
    };
    return ListTile(
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [stays ? 'Stays' : 'Goes', origin, friendlyDay(e.date), e.category].join(' · '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: p.muted, fontSize: 13),
      ),
      trailing: Text(
        money(e.kind.sign * e.amountCents, currency, signed: e.kind.sign != 0),
        style: TextStyle(fontWeight: FontWeight.w600, color: e.kind.sign > 0 ? p.positive : p.ink),
      ),
    );
  }
}

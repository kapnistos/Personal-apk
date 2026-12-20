import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../apps/wallet/savings_page.dart' show confirmDelete;
import '../core/db/database.dart';
import '../core/format.dart';
import '../core/press.dart';
import '../core/recently_deleted.dart';
import '../core/settings.dart';
import '../core/snack.dart';
import '../core/sync/sync_service.dart';
import '../core/theme.dart';
import '../core/watch_builder.dart';
import '../core/widgets.dart';

/// Settings → Recently deleted: what was deleted on this device in the last 30 days, by hand or by another device
/// through sync, ready to come back.
class RecentlyDeletedPage extends StatefulWidget {
  const RecentlyDeletedPage({super.key});

  @override
  State<RecentlyDeletedPage> createState() => _RecentlyDeletedPageState();
}

class _RecentlyDeletedPageState extends State<RecentlyDeletedPage> {
  /// The table to show, or null for everything.
  String? _only;

  static const _names = {
    'todos': 'Tasks',
    'notes': 'Notes',
    'events': 'Events',
    'calendars': 'Calendars',
    'shopping_items': 'Shopping',
    'spaces': 'Spaces',
    'space_items': 'In spaces',
    'habits': 'Habits',
    'entries': 'Wallet',
    'subscriptions': 'Recurring',
    'savings_goals': 'Goals',
    'holdings': 'Investments',
    'applications': 'Internships',
    'accounts': 'Accounts',
  };

  static const _icons = {
    'todos': Icons.check_circle_outline_rounded,
    'notes': Icons.sticky_note_2_outlined,
    'events': Icons.event_outlined,
    'calendars': Icons.calendar_month_outlined,
    'shopping_items': Icons.shopping_basket_outlined,
    'spaces': Icons.folder_outlined,
    'space_items': Icons.bookmark_border_rounded,
    'habits': Icons.repeat_rounded,
    'entries': Icons.receipt_long_outlined,
    'subscriptions': Icons.autorenew_rounded,
    'savings_goals': Icons.flag_outlined,
    'holdings': Icons.show_chart_rounded,
    'applications': Icons.work_outline_rounded,
    'accounts': Icons.account_balance_outlined,
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Looking here is what the note in Settings asks for.
    SyncService.instance.seenBigDeletion(context.db);
  }

  Future<void> _bringBack(DeletedItem d) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await context.db.bringBack(d);
    messenger.showOnly(
      SnackBar(persist: false, content: Text(ok ? '${_title(d)} is back' : 'Couldn\'t bring back ${_title(d)}')),
    );
  }

  Future<void> _bringBackDay(List<DeletedItem> items) async {
    final messenger = ScaffoldMessenger.of(context);
    final n = await context.db.bringBackAll(items);
    messenger.showOnly(SnackBar(persist: false, content: Text('$n ${n == 1 ? 'item is' : 'items are'} back')));
  }

  Future<void> _empty() async {
    final db = context.db;
    if (await confirmDelete(context, 'Delete everything here for good? It can\'t be brought back after this.')) {
      await db.forgetAllDeleted();
    }
  }

  Future<void> _forget(DeletedItem d) async {
    final db = context.db;
    if (await confirmDelete(context, 'Delete "${_title(d)}" for good? It can\'t be brought back after this.')) {
      await db.forgetDeleted(d);
    }
  }

  static String _title(DeletedItem d) {
    final t = d.label.trim().split('\n').first;
    return t.isEmpty ? 'No name' : t;
  }

  String _detail(DeletedItem d, String currency) {
    final row = (jsonDecode(d.data) as Map).cast<String, Object?>();
    final left = keepDeletedDays - daysBetween(DateTime.fromMillisecondsSinceEpoch(d.at), DateTime.now());
    return [
      deletedKind(d.tbl, row),
      if (row['amount_cents'] case final int cents) money(cents, currency),
      DateFormat.Hm().format(DateTime.fromMillisecondsSinceEpoch(d.at)),
      if (left <= 7) left <= 1 ? 'last day' : '$left days left',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final currency = context.settings.currency;
    return WatchBuilder<List<DeletedItem>>(
      watch: () => context.db.watchRecentlyDeleted(),
      builder: (context, snap) {
        final all = snap.data ?? const <DeletedItem>[];
        final kinds = [
          for (final t in _names.keys)
            if (all.any((d) => d.tbl == t)) t,
        ];
        final only = kinds.contains(_only) ? _only : null;
        // One group a day, newest first.
        final days = <DateTime, List<DeletedItem>>{};
        for (final d in all) {
          if (only != null && d.tbl != only) continue;
          (days[dateOnly(DateTime.fromMillisecondsSinceEpoch(d.at))] ??= []).add(d);
        }
        final rows = <Widget>[
          if (kinds.length > 1)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final t in [null, ...kinds])
                    ChoiceChip(
                      label: Text(t == null ? 'All' : _names[t]!),
                      selected: only == t,
                      onSelected: (_) => setState(() => _only = t),
                    ),
                ],
              ),
            ),
          for (final MapEntry(key: day, value: items) in days.entries) ...[
            Row(
              children: [
                Expanded(child: SectionLabel('${friendlyDay(day)} · ${items.length}')),
                if (items.length > 1)
                  TextButton(
                    onPressed: () => _bringBackDay(items),
                    child: Text('Bring back all', semanticsLabel: 'Bring back all from ${friendlyDay(day)}'),
                  ),
              ],
            ),
            for (final d in items)
              ListTile(
                key: ValueKey('deleted-${d.id}'),
                contentPadding: const EdgeInsets.only(left: 4),
                leading: RowIcon(_icons[d.tbl] ?? Icons.delete_outline_rounded),
                title: Text(_title(d), maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text(_detail(d, currency), style: TextStyle(color: p.muted)),
                trailing: IconButton(
                  tooltip: 'Bring back ${_title(d)}',
                  icon: const Icon(Icons.restore_rounded),
                  onPressed: () => _bringBack(d),
                ),
                onLongPress: () => _forget(d),
              ),
            const SizedBox(height: 12),
          ],
        ];
        return Scaffold(
          appBar: HubBar(
            title: const Text('Recently deleted'),
            actions: [if (all.isNotEmpty) TextButton(onPressed: _empty, child: const Text('Empty'))],
          ),
          body: !snap.hasData
              ? const SizedBox.shrink()
              : all.isEmpty
              ? const EmptyState(
                  icon: Icons.restore_from_trash_outlined,
                  title: 'Nothing deleted',
                  message: 'What you delete stays here for $keepDeletedDays days, so you can bring it back.',
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                  itemCount: rows.length + 1,
                  itemBuilder: (context, i) => ContentWidth(
                    child: i == 0
                        ? Padding(
                            padding: const EdgeInsets.only(bottom: 14),
                            child: Text(
                              'Kept on this device for $keepDeletedDays days. Hold an item to delete it for good.',
                              style: TextStyle(color: p.muted, height: 1.4),
                            ),
                          )
                        : rows[i - 1],
                  ),
                ),
        );
      },
    );
  }
}

/// At the top of Settings after another device deleted a lot at once: says so, and where to get it back.
class BigDeletionCard extends StatelessWidget {
  const BigDeletionCard({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: SyncService.instance.bigDeletion,
    builder: (context, big, _) {
      if (big == null) return const SizedBox.shrink();
      final p = Palette.of(context);
      return Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child: GroupCard(
          key: const ValueKey('big-deletion'),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${big.count} things were deleted',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'They were deleted on your other device and sync took that over here, '
                    '${friendlyDay(big.at)} at ${DateFormat.Hm().format(big.at)}. '
                    'If that wasn\'t you, you can bring them back.',
                    style: TextStyle(color: p.muted, height: 1.4),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton(
                        onPressed: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RecentlyDeletedPage())),
                        child: const Text('Show them'),
                      ),
                      TextButton(
                        onPressed: () => SyncService.instance.seenBigDeletion(context.db),
                        child: const Text('That\'s fine'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

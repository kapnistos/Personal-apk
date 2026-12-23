import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/backup.dart';
import '../core/format.dart';
import '../core/missing_from_backup.dart';
import '../core/press.dart';
import '../core/recently_deleted.dart';
import '../core/settings.dart';
import '../core/snack.dart';
import '../core/theme.dart';
import '../core/widgets.dart';

/// What a backup holds that is not in Ember any more, to pick from. Opened from Backup and export.
class MissingPage extends StatefulWidget {
  const MissingPage({super.key, required this.compare});
  final BackupCompare compare;

  @override
  State<MissingPage> createState() => _MissingPageState();
}

class _MissingPageState extends State<MissingPage> {
  late final _groups = () {
    final out = <String, List<MissingItem>>{};
    for (final m in widget.compare.missing) {
      (out[deletedGroup(m.table, m.row)] ??= []).add(m);
    }
    return out;
  }();
  final _picked = <MissingItem>{};
  bool _busy = false;

  Future<void> _bringBack() async {
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    setState(() => _busy = true);
    try {
      await requireSafetyBackup(db, 'merge');
      final n = await widget.compare.bringBack(_picked);
      nav.pop();
      messenger.showOnly(SnackBar(persist: false, content: Text('$n ${n == 1 ? 'item is' : 'items are'} back')));
    } on NoSafetyCopy catch (e) {
      if (mounted) setState(() => _busy = false);
      messenger.showOnly(SnackBar(persist: false, content: Text('$e')));
    } catch (_) {
      if (mounted) setState(() => _busy = false);
      messenger.showOnly(const SnackBar(persist: false, content: Text('That did not work. Nothing was changed.')));
    }
  }

  String _detail(MissingItem m, String currency) => [
    deletedKind(m.table, m.row),
    if (m.row['amount_cents'] case final int cents) money(cents, currency),
    if (m.due case final due?) DateFormat('d MMM y').format(due),
  ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final currency = context.settings.currency;
    final rows = <Widget>[
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Text(
          'These are in the backup but not in Ember now. Pick what should come back; everything else stays as it is.',
          style: TextStyle(color: p.muted, height: 1.4),
        ),
      ),
      for (final MapEntry(key: name, value: items) in _groups.entries) ...[
        Row(
          children: [
            Expanded(child: SectionLabel('$name · ${items.length}')),
            TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(
                      () => items.every(_picked.contains) ? _picked.removeAll(items) : _picked.addAll(items),
                    ),
              child: Text(
                items.every(_picked.contains) ? 'None' : 'All',
                semanticsLabel: items.every(_picked.contains) ? 'Pick no $name' : 'Pick all $name',
              ),
            ),
          ],
        ),
        for (final m in items)
          CheckboxListTile(
            key: ValueKey('missing-${m.gid}'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _picked.contains(m),
            onChanged: _busy ? null : (v) => setState(() => v == true ? _picked.add(m) : _picked.remove(m)),
            title: Text(
              m.label.isEmpty ? 'No name' : m.label.split('\n').first,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(_detail(m, currency), style: TextStyle(color: p.muted)),
          ),
        const SizedBox(height: 12),
      ],
    ];
    return Scaffold(
      appBar: HubBar(title: const Text('Missing from Ember')),
      body: widget.compare.missing.isEmpty
          ? const EmptyState(
              icon: Icons.check_circle_outline_rounded,
              title: 'Nothing is missing',
              message: 'Everything in this backup is still in Ember.',
            )
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              itemCount: rows.length,
              itemBuilder: (context, i) => ContentWidth(child: rows[i]),
            ),
      bottomNavigationBar: widget.compare.missing.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: FilledButton(
                  onPressed: _picked.isEmpty || _busy ? null : _bringBack,
                  child: Text(
                    _busy
                        ? 'Bringing back…'
                        : _picked.isEmpty
                        ? 'Pick what to bring back'
                        : 'Bring back ${_picked.length}',
                  ),
                ),
              ),
            ),
    );
  }
}

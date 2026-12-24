import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/recently_deleted.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';

/// The money that went into and out of a goal, each line with a button to remove it.
///
/// It stands in a sheet, and a sheet covers the message at the bottom of the page: the Undo is a line in the list.
class MoveHistory extends StatefulWidget {
  const MoveHistory({super.key, required this.moves, required this.currency});
  final List<SavingsMove> moves;
  final String currency;

  @override
  State<MoveHistory> createState() => _MoveHistoryState();
}

class _MoveHistoryState extends State<MoveHistory> {
  (SavingsMove, List<DeletedItem>)? _removed;

  Future<void> _remove(SavingsMove m) async {
    final db = context.db;
    final gone = await db.deletedBy(() => db.deleteMove(m.id));
    if (mounted && gone.isNotEmpty) setState(() => _removed = (m, gone));
  }

  Future<void> _undo(List<DeletedItem> gone) async {
    final db = context.db;
    setState(() => _removed = null);
    await db.bringBackAll(gone);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    String amount(SavingsMove m) => money(m.amountCents, widget.currency, signed: true);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_removed case (final m, final gone))
          Semantics(
            liveRegion: true,
            child: Row(
              children: [
                Expanded(
                  child: Text('${amount(m)} removed', style: TextStyle(color: p.muted)),
                ),
                TextButton(onPressed: () => _undo(gone), child: const Text('Undo')),
              ],
            ),
          ),
        if (widget.moves.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('Nothing put aside yet', style: TextStyle(color: p.muted)),
          ),
        for (final m in widget.moves)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: Icon(
              m.amountCents >= 0 ? Icons.south_west_rounded : Icons.north_east_rounded,
              size: 18,
              color: m.amountCents >= 0 ? p.positive : p.danger,
            ),
            title: Text(amount(m), style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text([DateFormat('d MMM y').format(m.date), if (m.note.isNotEmpty) m.note].join(' · ')),
            trailing: IconButton(
              tooltip: 'Remove',
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: () => _remove(m),
            ),
          ),
      ],
    );
  }
}

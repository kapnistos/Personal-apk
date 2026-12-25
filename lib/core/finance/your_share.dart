import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../db/database.dart';
import '../format.dart';
import 'splits.dart';
import 'transfers.dart' show normalizeEntryDescription;

/// What an entry really cost, or brought in, once shared bills are taken into account.
///
/// Paying €60 for a dinner that three people share is €20 of spending, and the €40 the others pay
/// back is not income. Every total of income and spending adds up [countedCents]; account balances
/// and the transaction lists keep the full [Entry.amountCents], since that is what the bank moved.
///
/// The figures come from the split book, read into memory by [refreshYourShare] (the same way
/// own_transfers.dart keeps its scan), so a total can be worked out while drawing.
///
/// The MCP server runs this file without Flutter, so nothing here may import it.

/// Entry id -> cents of it that are other people's.
Map<int, int> _others = const {};

/// The part of [e] that counts as the person's own spending or income.
int countedCents(Entry e) {
  totalsAsked?.call();
  return math.max(0, e.amountCents - (_others[e.id] ?? 0));
}

/// Set while the app has not yet looked through all transactions (OwnTransferWatcher.whenAsked): the first total that is
/// worked out calls it.
void Function()? totalsAsked;

/// For tests.
void setOthersShares(Map<int, int> value) => _others = value;

/// Works out, for each of [entries], how much belongs to others. [gidOf] gives an entry's sync id,
/// which is how the split book names it.
///
/// * An expense you split: the others' shares, paid back or not.
/// * A payment from someone settling up: the whole of what they paid back. When it came in through the
///   bank, it is found by the same amount, their name and a date within a week of the settling.
Map<int, int> othersShares(SplitBook book, Iterable<Entry> entries, Map<int, String> gidOf) {
  final byGid = <String, int>{};
  for (final r in book.records) {
    final gid = r.entryGid;
    if (gid == null || r.paidBy != splitMe) continue;
    byGid[gid] = r.shares.where((s) => s.person != splitMe).fold(0, (t, s) => t + s.cents);
  }
  for (final s in book.settlements) {
    final gid = s.entryGid;
    if (gid != null && s.incoming) byGid[gid] = (byGid[gid] ?? 0) + s.cents;
  }
  final names = {for (final p in book.people) p.id: p.name};
  // Before a payment remembered its wallet entry, "Settle up" booked it as a refund with this note.
  final paidBack = {for (final n in names.values) '$n paid back'};
  final loose = [
    for (final s in book.settlements)
      if (s.incoming && s.entryGid == null) s,
  ];
  final out = <int, int>{};
  for (final e in entries) {
    final cents = byGid[gidOf[e.id]];
    if (cents != null && cents > 0) {
      out[e.id] = cents;
    } else if (e.kind == EntryKind.income && e.category == 'Refund' && paidBack.contains(e.note)) {
      out[e.id] = e.amountCents;
      final i = loose.indexWhere((s) => _isPayment(s, names[s.person] ?? '', e, anyText: true));
      if (i >= 0) loose.removeAt(i);
    }
  }
  for (final s in loose) {
    final name = names[s.person] ?? '';
    Entry? best;
    for (final e in entries) {
      if (out.containsKey(e.id) || !_isPayment(s, name, e)) continue;
      if (best == null || _away(s, e) < _away(s, best)) best = e;
    }
    if (best != null) out[best.id] = best.amountCents;
  }
  return out;
}

int _away(SplitSettlement s, Entry e) => daysBetween(dateOnly(s.date), dateOnly(e.date)).abs();

/// Whether income [e] is the payment [s] that [name] made.
bool _isPayment(SplitSettlement s, String name, Entry e, {bool anyText = false}) {
  if (e.kind != EntryKind.income || e.amountCents != s.cents || _away(s, e) > 7) return false;
  final words = normalizeEntryDescription(name).split(' ');
  if (words.first.length < 2) return false;
  final text = normalizeEntryDescription('${e.counterparty} ${e.note}').split(' ');
  return anyText ? e.note == '$name paid back' : text.contains(words.first);
}

/// Reads the split book from [db] again. Returns whether any entry's share changed.
Future<bool> refreshYourShare(AppDatabase db) async {
  final row = await (db.select(db.researchMeta)..where((m) => m.key.equals(splitsKey))).getSingleOrNull();
  final book = SplitBook.decode(row?.value);
  var next = const <int, int>{};
  if (!book.isEmpty) {
    final linked = {for (final r in book.records) ?r.entryGid, for (final s in book.settlements) ?s.entryGid};
    final payments = {
      for (final s in book.settlements)
        if (s.incoming && s.entryGid == null) s.cents,
    };
    final gids = <int, String>{};
    if (linked.isNotEmpty) {
      final found = await db
          .customSelect(
            'SELECT id, gid FROM entries WHERE gid IN (${List.filled(linked.length, '?').join(',')})',
            variables: [for (final g in linked) Variable<String>(g)],
          )
          .get();
      for (final r in found) {
        gids[r.read<int>('id')] = r.read<String>('gid');
      }
    }
    final rows =
        await (db.select(db.entries)..where(
              (e) =>
                  e.id.isIn(gids.keys) |
                  (e.category.equals('Refund') & e.note.like('% paid back')) |
                  (e.kind.equalsValue(EntryKind.income) & e.amountCents.isIn(payments)),
            ))
            .get();
    next = othersShares(book, rows, gids);
  }
  final changed = next.length != _others.length || next.entries.any((e) => _others[e.key] != e.value);
  _others = next;
  return changed;
}

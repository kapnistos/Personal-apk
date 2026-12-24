import '../../core/db/database.dart';
import '../../core/finance/splits.dart';
import '../../core/finance/splits_store.dart';

/// [r] for a bill that turned out to be [total]: equal and percentage splits are worked out again, typed
/// amounts stay and whoever paid takes the difference. Null when that can't be done without guessing: someone
/// has settled their part already, the typed amounts are more than the new total, or whoever paid has no part in it.
SplitRecord? resplit(SplitRecord r, int total) {
  if (total <= 0 || r.totalCents <= 0) return null;
  if (r.shares.any((s) => s.settled && s.person != r.paidBy)) return null;
  final people = [for (final s in r.shares) s.person];
  final payerIn = people.contains(r.paidBy);
  // Paid for others only: the difference is nobody's until the person says whose.
  if (r.mode == SplitMode.amount && !payerIn) return null;
  final shares = switch (r.mode) {
    SplitMode.equal => splitEqual(total, people, payer: r.paidBy),
    SplitMode.percent => splitByPercent(total, {
      for (final s in r.shares)
        if (s.person != r.paidBy) s.person: s.cents * 100 / r.totalCents,
    }, payer: payerIn ? r.paidBy : people.first),
    SplitMode.amount => splitByAmount(total, {
      for (final s in r.shares)
        if (s.person != r.paidBy) s.person: s.cents,
    }, payer: r.paidBy),
  };
  if (shares == null) return null;
  return SplitRecord(
    id: r.id,
    entryGid: r.entryGid,
    date: r.date,
    title: r.title,
    totalCents: total,
    paidBy: r.paidBy,
    shares: shares,
    mode: r.mode,
  );
}

/// Keeps the split of entry [entryId] in step after its amount became [cents]. Without this the others' shares
/// stayed as they were and the whole difference counted as the person's own spending. Returns a line to show, or
/// null when the entry isn't split or nothing changed.
Future<String?> followSplit(AppDatabase db, int entryId, int cents) async {
  final store = SplitsStore.of(db);
  final gid = await store.entryGid(entryId);
  if (gid == null) return null;
  final record = (await store.read()).forEntry(gid);
  if (record == null || record.totalCents == cents) return null;
  final next = resplit(record, cents);
  if (next == null) return 'This bill is split. Open Split to check the shares.';
  await store.update((b) => b.putRecord(next));
  return 'The split now uses the new amount';
}

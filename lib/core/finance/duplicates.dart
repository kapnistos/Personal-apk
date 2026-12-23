import 'package:drift/drift.dart';

import '../db/database.dart';
import '../format.dart';
import 'splits_store.dart';
import 'transfers.dart' show normalizeEntryDescription;

/// Finding the same payment twice in the wallet: typed in by hand and synced by the bank later, booked
/// from a recurring item and then by the bank, or read from a file the bank link already covers.
///
/// Nothing here changes anything by itself. [mergeDuplicate] runs when the person taps Merge.

/// Raw settings key for the pairs the person said are two different payments, as "id-id,id-id".
const notDuplicatesKey = 'wallet.notDuplicates';

/// How far apart, in days, one payment can be dated by hand and by the bank.
const duplicateDays = 4;

/// The same payment, twice. [keep] stays when they are merged.
class DuplicatePair {
  const DuplicatePair(this.keep, this.drop);
  final Entry keep;
  final Entry drop;

  String get key => keep.id < drop.id ? '${keep.id}-${drop.id}' : '${drop.id}-${keep.id}';
}

/// Where an entry came from: the provider that synced it, 'csv', 'sub' (booked from a recurring item)
/// or 'manual'.
String entryOrigin(Entry e) {
  if (e.source != 'manual') return e.source;
  final key = e.importKey ?? '';
  if (key.startsWith('sub:')) return 'sub';
  if (key.startsWith('csv:') || key.startsWith('revolut:') || key.startsWith('abn:')) return 'csv';
  return 'manual';
}

/// The bank's own row is worth most: it cannot be edited away and would come back with the next sync.
int _worth(Entry e) => switch (entryOrigin(e)) {
  'manual' => 0,
  'sub' => 1,
  'csv' => 2,
  _ => 3,
};

/// Words that say how something was paid, not to whom.
const _paymentWords = {
  'payment',
  'card',
  'transfer',
  'betaling',
  'betaalautomaat',
  'sepa',
  'ideal',
  'overboeking',
  'pos',
};

/// Whether two descriptions can name the same shop or person: "Netflix" and "NETFLIX.COM Amsterdam".
bool similarNames(String a, String b) {
  final x = normalizeEntryDescription(a), y = normalizeEntryDescription(b);
  if (x.isEmpty || y.isEmpty) return false;
  if (x == y || ' $x '.contains(' $y ') || ' $y '.contains(' $x ')) return true;
  String first(String s) =>
      s.split(' ').firstWhere((w) => w.length >= 4 && !_paymentWords.contains(w), orElse: () => '');
  final f = first(x);
  return f.isNotEmpty && f == first(y);
}

/// Whether [a] and [b] look like one payment that is in the wallet twice.
bool looksLikeSamePayment(Entry a, Entry b) {
  if (a.id == b.id || a.amountCents != b.amountCents) return false;
  if ((a.kind == EntryKind.income) != (b.kind == EntryKind.income)) return false;
  if ((a.kind == EntryKind.transfer) != (b.kind == EntryKind.transfer)) return false;
  final x = a.account.trim().toLowerCase(), y = b.account.trim().toLowerCase();
  if (x.isNotEmpty && y.isNotEmpty && x != y) return false;
  final from = entryOrigin(a), to = entryOrigin(b);
  // One bank does not list a payment twice: two equal rows are two payments.
  if (from == to && from != 'manual') return false;
  final apart = daysBetween(dateOnly(a.date), dateOnly(b.date)).abs();
  // Two typed in by hand: only when they are on the same day.
  if (apart > (from == to ? 0 : duplicateDays)) return false;
  for (final s in [a.note, a.counterparty]) {
    for (final t in [b.note, b.counterparty]) {
      if (similarNames(s, t)) return true;
    }
  }
  // Typed in without a name: the category has to say it.
  bool bare(Entry e) => e.note.trim().isEmpty && e.counterparty.trim().isEmpty;
  return (bare(a) || bare(b)) && a.category == b.category;
}

/// Every pair in [entries] that looks like one payment, newest first. An entry is in one pair at most.
/// [notThese] holds the keys of pairs the person turned down.
List<DuplicatePair> findDuplicates(Iterable<Entry> entries, {Set<String> notThese = const {}}) {
  final byAmount = <int, List<Entry>>{};
  for (final e in entries) {
    (byAmount[e.amountCents] ??= []).add(e);
  }
  final out = <DuplicatePair>[];
  for (final list in byAmount.values) {
    if (list.length < 2) continue;
    list.sort((a, b) => a.date.compareTo(b.date));
    final close = <(int, DuplicatePair)>[];
    for (var i = 0; i < list.length; i++) {
      for (var j = i + 1; j < list.length; j++) {
        final apart = daysBetween(dateOnly(list[i].date), dateOnly(list[j].date));
        if (apart > duplicateDays) break;
        if (!looksLikeSamePayment(list[i], list[j])) continue;
        final a = list[i], b = list[j];
        final byWorth = _worth(b) - _worth(a);
        final pair = byWorth > 0 || (byWorth == 0 && b.id < a.id) ? DuplicatePair(b, a) : DuplicatePair(a, b);
        if (!notThese.contains(pair.key)) close.add((apart, pair));
      }
    }
    close.sort((a, b) => a.$1.compareTo(b.$1));
    final used = <int>{};
    for (final (_, pair) in close) {
      if (used.contains(pair.keep.id) || used.contains(pair.drop.id)) continue;
      used.addAll([pair.keep.id, pair.drop.id]);
      out.add(pair);
    }
  }
  return out..sort((a, b) => b.keep.date.compareTo(a.keep.date));
}

/// Makes one entry of [pair]: the kept one takes over what the person set on the other (its category,
/// the recurring item it paid, the split) and the other is deleted. Returns a way to undo it all.
Future<Future<void> Function()> mergeDuplicate(AppDatabase db, DuplicatePair pair) async {
  final keep = pair.keep, drop = pair.drop;
  final store = SplitsStore.of(db);
  final keepGid = await store.entryGid(keep.id);
  final dropGid = await store.entryGid(drop.id);
  final book = await store.read();
  final moveSplit = keepGid != null && dropGid != null && book.linksEntry(dropGid) && !book.linksEntry(keepGid);

  // The bank only guesses a category; one from a person or their recurring item is better.
  final takeCategory = !keep.categoryLocked && drop.category != 'Other' && (drop.categoryLocked || _worth(drop) < 2);
  final next = keep.copyWith(
    category: takeCategory ? drop.category : keep.category,
    kind: takeCategory ? drop.kind : keep.kind,
    categoryLocked: keep.categoryLocked || takeCategory,
    note: keep.note.trim().isEmpty ? drop.note : keep.note,
    account: keep.account.trim().isEmpty ? drop.account : keep.account,
    subscriptionId: Value(keep.subscriptionId ?? drop.subscriptionId),
    transferMark: Value(keep.transferMark ?? drop.transferMark),
  );
  await db.transaction(() async {
    await db.updateEntry(next);
    await db.deleteEntry(drop.id);
  });
  if (moveSplit) await store.update((b) => b.moveEntryLink(dropGid, keepGid));

  return () async {
    await db.transaction(() async {
      await db.updateEntry(keep);
      await db.restoreEntry(drop);
    });
    if (!moveSplit) return;
    // It came back under a new sync id.
    final gid = await store.entryGid(drop.id);
    if (gid != null) await store.update((b) => b.moveEntryLink(keepGid, gid));
  };
}

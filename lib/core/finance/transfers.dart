import 'dart:math' as math;

import '../db/database.dart';
import '../format.dart';

/// Lowercases, strips Greek accents/final sigma and collapses punctuation/spaces
/// so duplicate transaction descriptions compare reliably.
///
/// Runs over every transaction there is, so plain English letters, nearly all of them, skip the patterns.
String normalizeEntryDescription(String s) {
  final lower = s.toLowerCase();
  final out = StringBuffer();
  var gap = false;
  for (var i = 0; i < lower.length; i++) {
    final c = lower.codeUnitAt(i);
    if (c > 127) {
      final plain = lower.replaceAllMapped(_accented, (m) => _plain[_accents.indexOf(m[0]!)]);
      return plain.replaceAll(_gaps, ' ').trim();
    }
    if ((c >= 0x61 && c <= 0x7a) || (c >= 0x30 && c <= 0x39)) {
      if (gap && out.isNotEmpty) out.writeCharCode(0x20);
      gap = false;
      out.writeCharCode(c);
    } else {
      gap = true;
    }
  }
  return out.toString();
}

const _accents = 'άέήίόύώϊϋΐΰς';
const _plain = 'αεηιουωιυιυσ';
final _accented = RegExp('[$_accents]');
final _gaps = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// Result of [dedupEntries], separating unique transactions from detected duplicates.
class DedupResult {
  const DedupResult({required this.unique, required this.duplicates});

  final List<Entry> unique;
  final List<Entry> duplicates;

  Set<int> get duplicateIds => {for (final e in duplicates) e.id};
}

bool _isSameDirection(Entry a, Entry b) {
  if (a.kind == EntryKind.transfer || b.kind == EntryKind.transfer) {
    return a.kind == b.kind;
  }
  return (a.kind == EntryKind.income) == (b.kind == EntryKind.income);
}

int _entryPriority(Entry e) =>
    (e.categoryLocked ? 4 : 0) + (e.source == 'enablebanking' ? 2 : 0) + (e.importKey != null ? 1 : 0);

String _normalizedRef(Entry e) {
  final raw = e.note.trim().isNotEmpty ? e.note : e.counterparty;
  return normalizeEntryDescription(raw);
}

/// Detects and filters duplicate transactions: same account, date within ±1 day,
/// identical amount and direction, and matching normalized description or import key.
DedupResult dedupEntries(List<Entry> entries) {
  final unique = <Entry>[];
  final duplicates = <Entry>[];
  // Only entries on the same account for the same amount can match, so each looks at those alone.
  final places = <(String, int), List<int>>{};
  final refs = <String>[];

  for (final e in entries) {
    final ref = _normalizedRef(e);
    final eDay = dateOnly(e.date);
    final same = places[(e.account.trim().toLowerCase(), e.amountCents)] ??= [];

    var matchIdx = -1;
    for (final i in same) {
      final k = unique[i];
      if (!_isSameDirection(k, e)) continue;
      if (daysBetween(dateOnly(k.date), eDay).abs() > 1) continue;

      final sameImportKey = e.importKey != null && k.importKey != null && e.importKey == k.importKey;
      final sameDesc = ref.isNotEmpty && ref == refs[i];
      if (sameImportKey || sameDesc) {
        matchIdx = i;
        break;
      }
    }

    if (matchIdx < 0) {
      same.add(unique.length);
      unique.add(e);
      refs.add(ref);
    } else if (_entryPriority(e) > _entryPriority(unique[matchIdx])) {
      duplicates.add(unique[matchIdx]);
      unique[matchIdx] = e;
      refs[matchIdx] = ref;
    } else {
      duplicates.add(e);
    }
  }

  return DedupResult(unique: unique, duplicates: duplicates);
}

/// A matched outgoing + incoming pair representing a transfer between own accounts.
class TransferPair {
  const TransferPair({required this.outgoing, required this.incoming});

  final Entry outgoing;
  final Entry incoming;

  int get amountCents => outgoing.amountCents;
}

/// Output of [detectTransfers].
class TransferMatchResult {
  const TransferMatchResult({required this.pairs, required this.matchedIds});

  final List<TransferPair> pairs;
  final Set<int> matchedIds;
}

/// Matches opposite-sign transactions of equal (or FX-equivalent within 2%) amount
/// across different accounts within ±3 calendar days. Entries the person marked as not a transfer
/// ('not' in [Entry.transferMark]) never pair.
///
/// [fxToEur] optionally maps non-EUR currency codes to EUR multipliers (`1 unit = rate EUR`)
/// when [Entry.originalCents] is set; otherwise [Entry.amountCents] (already in EUR) is used.
TransferMatchResult detectTransfers(List<Entry> entries, {Map<String, double>? fxToEur}) {
  int eurCents(Entry e) {
    if (fxToEur != null && e.currency != 'EUR' && e.originalCents != null) {
      final rate = fxToEur[e.currency];
      if (rate != null && rate > 0) return (e.originalCents!.abs() * rate).round();
    }
    return e.amountCents.abs();
  }

  bool isOutgoing(Entry e) =>
      e.kind == EntryKind.expense || e.kind == EntryKind.subscription || e.kind == EntryKind.tax;

  final outgoingIndices = <int>[];
  // Incoming ones by calendar day, so each outgoing one only looks at the week around it.
  final incomingByDay = <int, List<int>>{};
  int dayNo(DateTime d) => DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/ 86400000;
  for (var i = 0; i < entries.length; i++) {
    final e = entries[i];
    if (e.account.trim().isEmpty || e.amountCents <= 0 || e.transferMark == 'not') continue;
    if (isOutgoing(e)) {
      outgoingIndices.add(i);
    } else if (e.kind == EntryKind.income) {
      (incomingByDay[dayNo(e.date)] ??= []).add(i);
    }
  }

  final candidates = <({int outIdx, int inIdx, int dayDiff, double relDiff})>[];
  for (final oi in outgoingIndices) {
    final out = entries[oi];
    final outAcc = out.account.trim().toLowerCase();
    final outDay = dayNo(out.date);
    final outEur = eurCents(out);
    if (outEur <= 0) continue;

    for (var d = -3; d <= 3; d++) {
      for (final ii in incomingByDay[outDay + d] ?? const <int>[]) {
        final inc = entries[ii];
        final incAcc = inc.account.trim().toLowerCase();
        if (incAcc == outAcc) continue;
        final incEur = eurCents(inc);
        if (incEur <= 0) continue;
        final relDiff = (outEur - incEur).abs() / math.max(outEur, incEur);
        if (relDiff <= 0.02) {
          candidates.add((outIdx: oi, inIdx: ii, dayDiff: d.abs(), relDiff: relDiff));
        }
      }
    }
  }

  candidates.sort((a, b) {
    final d = a.dayDiff.compareTo(b.dayDiff);
    if (d != 0) return d;
    final r = a.relDiff.compareTo(b.relDiff);
    if (r != 0) return r;
    final o = a.outIdx.compareTo(b.outIdx);
    return o != 0 ? o : a.inIdx.compareTo(b.inIdx);
  });

  final usedOut = <int>{};
  final usedIn = <int>{};
  final pairs = <TransferPair>[];
  final matchedIds = <int>{};

  for (final c in candidates) {
    if (usedOut.contains(c.outIdx) || usedIn.contains(c.inIdx)) continue;
    usedOut.add(c.outIdx);
    usedIn.add(c.inIdx);
    final out = entries[c.outIdx];
    final inc = entries[c.inIdx];
    pairs.add(TransferPair(outgoing: out, incoming: inc));
    matchedIds.add(out.id);
    matchedIds.add(inc.id);
  }

  return TransferMatchResult(pairs: pairs, matchedIds: matchedIds);
}

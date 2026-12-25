/// Shared and split expenses: who paid, who owes what, and settling up.
///
/// Pure Dart, no database. Amounts are cents. "me" is the owner of the app; everyone
/// else is a [SplitPerson] referred to by id. A positive balance means the person owes
/// me; a negative one means I owe them.
library;

import 'dart:convert';
import 'dart:math' as math;

/// Where the split book is saved. It lives in the small key-value table that already syncs
/// between devices (research_meta), so the phone and the laptop see the same balances
/// without a schema change. App settings stay on each device, so they are not used here.
const splitsKey = 'wallet.splits';

/// The id that stands for the owner of the app in shares and payers.
const splitMe = 'me';

/// How many records and settlements are kept before old, finished ones are dropped.
const splitHistoryCap = 400;

enum SplitMode { equal, amount, percent }

class SplitPerson {
  const SplitPerson(this.id, this.name);
  final String id;
  final String name;
}

class SplitShare {
  const SplitShare(this.person, this.cents, {this.settled = false});
  final String person;
  final int cents;

  /// Paid back (or written off as paid) for this one split.
  final bool settled;

  SplitShare copyWith({int? cents, bool? settled}) =>
      SplitShare(person, cents ?? this.cents, settled: settled ?? this.settled);
}

class SplitRecord {
  const SplitRecord({
    required this.id,
    required this.date,
    required this.title,
    required this.totalCents,
    required this.paidBy,
    required this.shares,
    this.entryGid,
    this.mode = SplitMode.equal,
  });

  final String id;

  /// The sync id of the wallet entry this split belongs to, if any.
  final String? entryGid;
  final DateTime date;
  final String title;
  final int totalCents;

  /// [splitMe] or a person id.
  final String paidBy;
  final List<SplitShare> shares;
  final SplitMode mode;

  int shareOf(String person) {
    for (final s in shares) {
      if (s.person == person) return s.cents;
    }
    return 0;
  }

  bool involves(String person) => paidBy == person || shares.any((s) => s.person == person && s.cents > 0);

  /// What this split means between me and [person]: positive when they owe me, ignoring settled shares.
  int openWith(String person) {
    if (person == splitMe) return 0;
    if (paidBy == splitMe) {
      return shares.where((s) => s.person == person && !s.settled).fold(0, (a, s) => a + s.cents);
    }
    if (paidBy == person) {
      return -shares.where((s) => s.person == splitMe && !s.settled).fold(0, (a, s) => a + s.cents);
    }
    return 0;
  }

  /// Every share owed to the payer is settled.
  bool get finished => shares.every((s) => s.person == paidBy || s.settled || s.cents == 0);

  SplitRecord copyWith({List<SplitShare>? shares, String? title, DateTime? date}) => SplitRecord(
    id: id,
    entryGid: entryGid,
    date: date ?? this.date,
    title: title ?? this.title,
    totalCents: totalCents,
    paidBy: paidBy,
    shares: shares ?? this.shares,
    mode: mode,
  );
}

/// Money that moved between me and a person outside a split.
class SplitSettlement {
  const SplitSettlement({
    required this.id,
    required this.person,
    required this.cents,
    required this.date,
    required this.incoming,
    this.closed = false,
    this.entryGid,
  });
  final String id;
  final String person;
  final int cents;
  final DateTime date;

  /// True when they paid me, false when I paid them.
  final bool incoming;

  /// Already netted against shares that are now marked settled; no longer counts.
  final bool closed;

  /// The sync id of the wallet entry this money arrived as, if it is in the wallet.
  final String? entryGid;

  /// How this payment changes what [person] owes me.
  int get effect => incoming ? -cents : cents;

  SplitSettlement close() => SplitSettlement(
    id: id,
    person: person,
    cents: cents,
    date: date,
    incoming: incoming,
    closed: true,
    entryGid: entryGid,
  );
}

/// One payment that clears debts: [from] pays [to].
class SplitTransfer {
  const SplitTransfer(this.from, this.to, this.cents);
  final String from;
  final String to;
  final int cents;

  @override
  bool operator ==(Object other) =>
      other is SplitTransfer && other.from == from && other.to == to && other.cents == cents;

  @override
  int get hashCode => Object.hash(from, to, cents);

  @override
  String toString() => '$from -> $to $cents';
}

// Splitting.

/// [total] shared equally by [people]; the cents that do not divide go to [payer]
/// (or the first person when the payer is not among them).
List<SplitShare> splitEqual(int total, List<String> people, {required String payer}) {
  if (people.isEmpty) return const [];
  final base = total ~/ people.length;
  final rest = total - base * people.length;
  final gets = people.contains(payer) ? payer : people.first;
  return [for (final p in people) SplitShare(p, base + (p == gets ? rest : 0))];
}

/// Shares typed as amounts. Whatever is left over (or missing) lands on [payer], so the
/// shares always add up to [total]. Returns null when the typed amounts exceed the total.
List<SplitShare>? splitByAmount(int total, Map<String, int> amounts, {required String payer}) {
  final typed = amounts.values.fold(0, (a, b) => a + b);
  if (typed > total || amounts.values.any((c) => c < 0)) return null;
  final rest = total - typed;
  final out = [for (final e in amounts.entries) SplitShare(e.key, e.value + (e.key == payer ? rest : 0))];
  if (rest > 0 && !amounts.containsKey(payer)) out.add(SplitShare(payer, rest));
  return out;
}

/// Shares as percentages that should add to 100. Each is rounded down to the cent and
/// the remainder goes to [payer]. Returns null when they add to more than 100.
List<SplitShare>? splitByPercent(int total, Map<String, double> percents, {required String payer}) {
  final sum = percents.values.fold(0.0, (a, b) => a + b);
  if (sum > 100.0001 || percents.values.any((v) => v < 0)) return null;
  final amounts = {for (final e in percents.entries) e.key: (total * e.value / 100 + 1e-9).floor()};
  return splitByAmount(total, amounts, payer: payer);
}

/// Cents still to place when amounts are typed: positive means not all of [total] is assigned.
int unassignedCents(int total, Iterable<int> typed) => total - typed.fold(0, (a, b) => a + b);

// Balances.

/// What each person owes me (positive) or I owe them (negative), leaving out zeros.
Map<String, int> balances(SplitBook book) {
  final out = <String, int>{};
  for (final r in book.records) {
    for (final p in {r.paidBy, ...r.shares.map((s) => s.person)}) {
      if (p == splitMe) continue;
      final v = r.openWith(p);
      if (v != 0) out[p] = (out[p] ?? 0) + v;
    }
  }
  for (final s in book.settlements) {
    if (s.closed) continue;
    out[s.person] = (out[s.person] ?? 0) + s.effect;
  }
  out.removeWhere((_, v) => v == 0);
  return out;
}

int balanceWith(SplitBook book, String person) => balances(book)[person] ?? 0;

/// Total owed to me and total I owe, both positive.
({int owedToMe, int iOwe}) balanceTotals(SplitBook book) {
  var inn = 0, out = 0;
  for (final v in balances(book).values) {
    if (v > 0) inn += v;
    if (v < 0) out -= v;
  }
  return (owedToMe: inn, iOwe: out);
}

/// The fewest payments that clear every open share in the group, people other than me included.
List<SplitTransfer> simplifyDebts(SplitBook book) {
  final net = <String, int>{};
  void move(String debtor, String creditor, int c) {
    net[debtor] = (net[debtor] ?? 0) - c;
    net[creditor] = (net[creditor] ?? 0) + c;
  }

  for (final r in book.records) {
    for (final s in r.shares) {
      if (s.person == r.paidBy || s.settled || s.cents == 0) continue;
      move(s.person, r.paidBy, s.cents);
    }
  }
  for (final s in book.settlements) {
    if (s.closed) continue;
    s.incoming ? move(splitMe, s.person, s.cents) : move(s.person, splitMe, s.cents);
  }
  return simplifyNet(net);
}

/// Greedy matching of the largest debtor with the largest creditor. [net] is positive for
/// people who are owed money. Ties break on the id so the answer is stable.
List<SplitTransfer> simplifyNet(Map<String, int> net) {
  final debtors = [
    for (final e in net.entries)
      if (e.value < 0) MapEntry(e.key, -e.value),
  ];
  final creditors = [
    for (final e in net.entries)
      if (e.value > 0) MapEntry(e.key, e.value),
  ];
  int order(MapEntry<String, int> a, MapEntry<String, int> b) {
    final c = b.value.compareTo(a.value);
    return c != 0 ? c : a.key.compareTo(b.key);
  }

  final out = <SplitTransfer>[];
  while (debtors.isNotEmpty && creditors.isNotEmpty) {
    debtors.sort(order);
    creditors.sort(order);
    final d = debtors.first, c = creditors.first;
    final amount = math.min(d.value, c.value);
    out.add(SplitTransfer(d.key, c.key, amount));
    debtors[0] = MapEntry(d.key, d.value - amount);
    creditors[0] = MapEntry(c.key, c.value - amount);
    debtors.removeWhere((e) => e.value == 0);
    creditors.removeWhere((e) => e.value == 0);
  }
  return out;
}

// Your share.

/// What a split entry really cost me: my share when I paid, null when it is not split.
int? yourShareCentsFor(SplitBook book, String? entryGid) {
  if (entryGid == null) return null;
  final r = book.forEntry(entryGid);
  if (r == null) return null;
  return r.shareOf(splitMe);
}

// The book.

class SplitBook {
  const SplitBook({this.people = const [], this.records = const [], this.settlements = const []});

  static const empty = SplitBook();

  final List<SplitPerson> people;

  /// Newest first.
  final List<SplitRecord> records;

  /// Newest first.
  final List<SplitSettlement> settlements;

  bool get isEmpty => people.isEmpty && records.isEmpty && settlements.isEmpty;

  SplitPerson? person(String id) {
    for (final p in people) {
      if (p.id == id) return p;
    }
    return null;
  }

  String nameOf(String id) => id == splitMe ? 'You' : (person(id)?.name ?? 'Someone');

  /// Whether a split or a payment is linked to wallet entry [gid].
  bool linksEntry(String gid) => records.any((r) => r.entryGid == gid) || settlements.any((s) => s.entryGid == gid);

  SplitRecord? forEntry(String gid) {
    for (final r in records) {
      if (r.entryGid == gid) return r;
    }
    return null;
  }

  SplitBook copyWith({List<SplitPerson>? people, List<SplitRecord>? records, List<SplitSettlement>? settlements}) =>
      SplitBook(
        people: people ?? this.people,
        records: records ?? this.records,
        settlements: settlements ?? this.settlements,
      );

  /// Adds someone, or returns the book unchanged when the name is already there.
  (SplitBook, String) addPerson(String name, {String? id}) {
    final clean = name.trim();
    for (final p in people) {
      if (p.name.toLowerCase() == clean.toLowerCase()) return (this, p.id);
    }
    final newId = id ?? newSplitId();
    return (copyWith(people: [...people, SplitPerson(newId, clean)]), newId);
  }

  SplitBook renamePerson(String id, String name) =>
      copyWith(people: [for (final p in people) p.id == id ? SplitPerson(id, name.trim()) : p]);

  /// Removes a person who no longer appears anywhere.
  SplitBook removePerson(String id) {
    if (records.any((r) => r.involves(id)) || settlements.any((s) => s.person == id)) return this;
    return copyWith(
      people: [
        for (final p in people)
          if (p.id != id) p,
      ],
    );
  }

  /// Adds or replaces a split (one per entry), newest first.
  SplitBook putRecord(SplitRecord r) {
    final rest = [
      for (final x in records)
        if (x.id != r.id && (r.entryGid == null || x.entryGid != r.entryGid)) x,
    ];
    return copyWith(records: _byDate([r, ...rest], (x) => x.date)).tidy();
  }

  SplitBook removeRecord(String id) => copyWith(
    records: [
      for (final r in records)
        if (r.id != id) r,
    ],
  ).tidy();

  /// Marks one person's share of one split as paid (or not).
  SplitBook setShareSettled(String recordId, String person, bool settled) => copyWith(
    records: [
      for (final r in records)
        r.id == recordId
            ? r.copyWith(shares: [for (final s in r.shares) s.person == person ? s.copyWith(settled: settled) : s])
            : r,
    ],
  ).tidy();

  /// Records money moving between me and [person], in whichever direction clears the balance.
  /// Leaving [cents] out settles all of it; a smaller amount is a partial payment.
  SplitBook settleUp(String person, {int? cents, DateTime? date, String? id, String? entryGid}) {
    final owed = balanceWith(this, person);
    if (owed == 0) return this;
    final amount = cents ?? owed.abs();
    if (amount <= 0) return this;
    final s = SplitSettlement(
      id: id ?? newSplitId(),
      person: person,
      cents: amount,
      date: date ?? DateTime.now(),
      incoming: owed > 0,
      entryGid: entryGid,
    );
    return copyWith(settlements: _byDate([s, ...settlements], (x) => x.date)).tidy();
  }

  /// Records a payment with an explicit direction (they paid me when [incoming]).
  SplitBook addSettlement(String person, int cents, {required bool incoming, DateTime? date, String? id}) {
    if (cents <= 0) return this;
    final s = SplitSettlement(
      id: id ?? newSplitId(),
      person: person,
      cents: cents,
      date: date ?? DateTime.now(),
      incoming: incoming,
    );
    return copyWith(settlements: _byDate([s, ...settlements], (x) => x.date)).tidy();
  }

  /// The same book after the amounts of some wallet entries changed currency: [factors] says by how much, per sync id,
  /// and [round] leaves out coins the new currency does not have. The shares still add up to the whole.
  SplitBook scaled(Map<String, double> factors, int Function(int cents) round) {
    int by(int cents, double f) => round((cents * f).round());
    SplitRecord record(SplitRecord r, double f) {
      final total = by(r.totalCents, f);
      final shares = [for (final s in r.shares) s.copyWith(cents: by(s.cents, f))];
      if (shares.isNotEmpty) {
        final whole = r.shares.fold<int>(0, (t, s) => t + s.cents) == r.totalCents;
        final off = total - shares.fold<int>(0, (t, s) => t + s.cents);
        if (whole && off != 0) shares[0] = shares[0].copyWith(cents: shares[0].cents + off);
      }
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

    return copyWith(
      records: [
        for (final r in records)
          if (factors[r.entryGid] case final f?) record(r, f) else r,
      ],
      settlements: [
        for (final s in settlements)
          if (factors[s.entryGid] case final f?)
            SplitSettlement(
              id: s.id,
              person: s.person,
              cents: by(s.cents, f),
              date: s.date,
              incoming: s.incoming,
              closed: s.closed,
              entryGid: s.entryGid,
            )
          else
            s,
      ],
    );
  }

  /// Points everything linked to wallet entry [from] at [to], for when two entries become one.
  SplitBook moveEntryLink(String from, String to) => copyWith(
    records: [
      for (final r in records)
        r.entryGid != from
            ? r
            : SplitRecord(
                id: r.id,
                entryGid: to,
                date: r.date,
                title: r.title,
                totalCents: r.totalCents,
                paidBy: r.paidBy,
                shares: r.shares,
                mode: r.mode,
              ),
    ],
    settlements: [
      for (final s in settlements)
        s.entryGid != from
            ? s
            : SplitSettlement(
                id: s.id,
                person: s.person,
                cents: s.cents,
                date: s.date,
                incoming: s.incoming,
                closed: s.closed,
                entryGid: to,
              ),
    ],
  );

  SplitBook removeSettlement(String id) => copyWith(
    settlements: [
      for (final s in settlements)
        if (s.id != id) s,
    ],
  );

  /// When someone's balance is back at zero, marks their open shares settled and their
  /// payments closed, then drops the oldest finished history beyond [splitHistoryCap].
  SplitBook tidy() {
    final b = balances(this);
    final zero = {
      for (final p in people)
        if (!b.containsKey(p.id)) p.id,
    };
    var recs = records;
    var sets = settlements;
    if (zero.isNotEmpty) {
      recs = [
        for (final r in recs)
          if (r.paidBy == splitMe && r.shares.any((s) => zero.contains(s.person) && !s.settled))
            r.copyWith(shares: [for (final s in r.shares) zero.contains(s.person) ? s.copyWith(settled: true) : s])
          else if (zero.contains(r.paidBy) && r.shares.any((s) => s.person == splitMe && !s.settled))
            r.copyWith(shares: [for (final s in r.shares) s.person == splitMe ? s.copyWith(settled: true) : s])
          else
            r,
      ];
      sets = [for (final s in sets) zero.contains(s.person) && !s.closed ? s.close() : s];
    }
    if (recs.length > splitHistoryCap) {
      var drop = recs.length - splitHistoryCap;
      final keep = <SplitRecord>[];
      for (final r in recs.reversed) {
        if (drop > 0 && r.finished) {
          drop--;
          continue;
        }
        keep.add(r);
      }
      recs = keep.reversed.toList();
    }
    if (sets.length > splitHistoryCap) {
      var drop = sets.length - splitHistoryCap;
      final keep = <SplitSettlement>[];
      for (final s in sets.reversed) {
        if (drop > 0 && s.closed) {
          drop--;
          continue;
        }
        keep.add(s);
      }
      sets = keep.reversed.toList();
    }
    return SplitBook(people: people, records: recs, settlements: sets);
  }

  // Storage: short keys keep the saved value small.

  String encode() => jsonEncode({
    'v': 1,
    'p': [
      for (final p in people) [p.id, p.name],
    ],
    's': [
      for (final r in records)
        {
          'i': r.id,
          if (r.entryGid != null) 'g': r.entryGid,
          'd': _day(r.date),
          't': r.title,
          'a': r.totalCents,
          'b': r.paidBy,
          if (r.mode != SplitMode.equal) 'm': r.mode.index,
          'h': [
            for (final s in r.shares) [s.person, s.cents, if (s.settled) 1],
          ],
        },
    ],
    'x': [
      for (final s in settlements)
        [
          s.id,
          s.person,
          s.cents,
          _day(s.date),
          s.incoming ? 1 : 0,
          if (s.closed || s.entryGid != null) s.closed ? 1 : 0,
          ?s.entryGid,
        ],
    ],
  });

  /// Reads a saved book; anything unreadable gives an empty book rather than an error.
  static SplitBook decode(String? raw) {
    if (raw == null || raw.isEmpty) return empty;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final people = [
        for (final p in (m['p'] as List? ?? const []))
          if (p is List && p.length >= 2) SplitPerson('${p[0]}', '${p[1]}'),
      ];
      final records = <SplitRecord>[];
      for (final r in (m['s'] as List? ?? const [])) {
        if (r is! Map) continue;
        final mode = r['m'] is int ? r['m'] as int : 0;
        records.add(
          SplitRecord(
            id: '${r['i']}',
            entryGid: r['g'] as String?,
            date: DateTime.tryParse('${r['d']}') ?? DateTime(2000),
            title: '${r['t'] ?? ''}',
            totalCents: (r['a'] as num?)?.toInt() ?? 0,
            paidBy: '${r['b'] ?? splitMe}',
            mode: SplitMode.values[mode.clamp(0, SplitMode.values.length - 1)],
            shares: [
              for (final s in (r['h'] as List? ?? const []))
                if (s is List && s.length >= 2)
                  SplitShare('${s[0]}', (s[1] as num).toInt(), settled: s.length > 2 && s[2] == 1),
            ],
          ),
        );
      }
      final settlements = [
        for (final s in (m['x'] as List? ?? const []))
          if (s is List && s.length >= 5)
            SplitSettlement(
              id: '${s[0]}',
              person: '${s[1]}',
              cents: (s[2] as num).toInt(),
              date: DateTime.tryParse('${s[3]}') ?? DateTime(2000),
              incoming: s[4] == 1,
              closed: s.length > 5 && s[5] == 1,
              entryGid: s.length > 6 ? '${s[6]}' : null,
            ),
      ];
      return SplitBook(people: people, records: records, settlements: settlements);
    } catch (_) {
      return empty;
    }
  }
}

final _rand = math.Random();

/// A short id, unique enough for one person's split history across devices.
String newSplitId() =>
    DateTime.now().microsecondsSinceEpoch.toRadixString(36) + _rand.nextInt(1 << 20).toRadixString(36).padLeft(4, '0');

String _day(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

List<T> _byDate<T>(List<T> items, DateTime Function(T) date) {
  final indexed = items.indexed.toList()
    ..sort((a, b) {
      final c = date(b.$2).compareTo(date(a.$2));
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return [for (final e in indexed) e.$2];
}

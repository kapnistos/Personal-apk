import 'dart:async';
import 'dart:isolate';

import 'package:drift/drift.dart';

import '../db/database.dart';
import 'transfers.dart';
import 'your_share.dart';

/// Money moving between the person's own accounts (ABN AMRO to Revolut, a top-up, savings) is
/// neither income nor spending. Every transaction stays visible as it is; this file decides which
/// ones are such transfers, so income, spending, reports, budgets and the AI can leave them out.
///
/// A transaction counts as a transfer between the person's accounts when:
///   * they said so ([Entry.transferMark] 'own'), or the bank named one of their accounts as the
///     other side ('iban', set when the transaction was synced);
///   * it has the kind "Transfer";
///   * it pairs with the opposite amount on another of their accounts within three days;
///   * the other side is their own name as banks show it (Wallet > Own transfers);
///   * the other side is the bank or broker of another of their accounts (a top-up of Revolut
///     from ABN AMRO, a deposit at Trading 212), or the bank calls it a top-up or a transfer
///     between own accounts.
/// 'not' always wins: the person said it is real income or spending.
///
/// The MCP server runs this file without Flutter, so nothing here may import it.

/// Raw setting: 'off' counts own transfers as income and spending again. On by default.
const ownTransfersKey = 'money.ownTransfers';

/// Raw setting: the person's own name(s) as banks show them, separated by commas or new lines.
const ownNamesKey = 'money.ownNames';

/// Values of [Entry.transferMark].
abstract final class TransferMark {
  static const own = 'own';
  static const not = 'not';
  static const iban = 'iban';
}

/// Whether own transfers are left out of totals. Mirrors [ownTransfersKey]; set by AppSettings.
bool excludeOwnTransfers = true;

/// What [findOwnTransfers] needs to know about the person besides the transactions.
class TransferHints {
  const TransferHints({this.institutions = const {}, this.ownNames = const []});

  /// Account name (lowercase, trimmed) -> brand of its bank or broker, as [brandKey] gives it.
  final Map<String, String> institutions;

  /// The person's names as banks show them.
  final List<String> ownNames;
}

const _generic = {
  'bank',
  'banka',
  'nv',
  'n',
  'v',
  'bv',
  'ltd',
  'limited',
  'uab',
  'sa',
  'ag',
  'plc',
  'se',
  'the',
  'of',
  'group',
  'payments',
  'payment',
  'europe',
  'uk',
  'lt',
  'nl',
  'gr',
  'card',
  'account',
  'invest',
  'cfd',
  'isa',
  'current',
  'savings',
  'spaarrekening',
  'betaalrekening',
  'rekening',
  'ireland',
  'eu',
  'inc',
};

/// "ABN AMRO Bank N.V." -> "abnamro", "Trading 212 UK Ltd" -> "trading212", "Revolut Bank UAB" -> "revolut".
String brandKey(String name) {
  final words = normalizeEntryDescription(name).split(' ').where((w) => w.isNotEmpty && !_generic.contains(w));
  return words.join();
}

/// Banks and brokers whose name on the other side of a payment means money went to the person's
/// own account there, when they keep an account there by hand. Linked accounts use their bank's name.
const knownBrands = {
  'abnamro',
  'revolut',
  'eurobank',
  'ing',
  'rabobank',
  'bunq',
  'n26',
  'wise',
  'trading212',
  'degiro',
  'knab',
  'asn',
  'sns',
  'triodos',
  'piraeus',
  'alphabank',
  'alpha',
  'nbg',
  'ethniki',
  'trade republic',
  'traderepublic',
  'interactivebrokers',
  'flatex',
  'meesman',
  'brand new day',
  'brandnewday',
};

/// Bank wording for money between own accounts, either direction.
final _ownWords = RegExp(
  r'(^|\s)(eigen rekening|own account|between (your|own) accounts|'
  r'μεταφορα (σε|μεταξυ) (ιδιο|ιδιων|δικο|λογαριασμ)\w*)',
);

/// Money coming in as a top-up ("Top-Up by *1234", "Apple Pay top-up"). Outgoing top-ups are left to
/// the other rules, since topping up a phone or a travel card is real spending.
final _topUpIn = RegExp(r'(^|\s)(top ?up|topup|opwaarder\w*)(\s|$)');

bool _namesMatch(String counterparty, List<String> ownNames) {
  final cp = normalizeEntryDescription(counterparty).split(' ').where((w) => w.isNotEmpty).toList();
  if (cp.isEmpty) return false;
  for (final raw in ownNames) {
    final own = normalizeEntryDescription(raw).split(' ').where((w) => w.isNotEmpty).toList();
    if (own.isEmpty) continue;
    final surname = own.last;
    if (surname.length < 3 || !cp.contains(surname)) continue;
    if (own.length == 1) return true;
    final first = own.first;
    // Banks write "A JANSEN", "Alex Jansen" or "JANSEN A.". A relative with the
    // same surname but another first name is not the person.
    final others = cp.where((w) => w != surname);
    if (others.isEmpty) continue;
    if (others.any((w) => w == first || (w.length == 1 && w == first[0]))) return true;
  }
  return false;
}

String _brandOf(Entry e, TransferHints hints) =>
    hints.institutions[e.account.trim().toLowerCase()] ?? brandKey(e.account);

/// Whether an entry by itself looks like a transfer. One Wallet page adds up the same entries a dozen times, in lists
/// of its own each time, and reading the texts is nearly all of the work. Neither an entry nor a set of hints ever
/// changes, so an answer holds until there are new hints.
var _looks = Expando<bool>();
TransferHints? _looksFor;

/// The ids of [entries] that are transfers between the person's own accounts, by the rules above.
/// Does not look at [excludeOwnTransfers]; [ownTransferIds] does.
Set<int> findOwnTransfers(List<Entry> entries, {TransferHints hints = const TransferHints()}) {
  if (!identical(hints, _looksFor)) {
    _looks = Expando();
    _looksFor = hints;
  }
  final brands = hints.institutions.values.where((b) => b.length >= 3).toSet();
  // The same shops come back again and again, so each name is looked at once.
  final brandOf = <String, String>{};

  bool looksOwn(Entry e) {
    if (e.kind == EntryKind.transfer || e.transferMark == TransferMark.own || e.transferMark == TransferMark.iban) {
      return true;
    }
    final who = e.counterparty.trim();
    if (hints.ownNames.isNotEmpty && who.isNotEmpty && _namesMatch(who, hints.ownNames)) return true;
    final text = normalizeEntryDescription('${e.counterparty} ${e.note}');
    if (_ownWords.hasMatch(text) || (e.kind == EntryKind.income && _topUpIn.hasMatch(text))) return true;
    if (who.isEmpty || e.account.trim().isEmpty) return false;
    final mine = _brandOf(e, hints);
    final theirs = brandOf[who] ??= brandKey(who);
    bool hit(String b) => b != mine && (b.length >= 5 ? theirs.startsWith(b) : theirs == b);
    return theirs.length >= 3 && brands.any(hit);
  }

  final ids = <int>{};
  final pool = <Entry>[];
  for (final e in entries) {
    if (e.transferMark == TransferMark.not) continue;
    pool.add(e);
    if (_looks[e] ??= looksOwn(e)) ids.add(e.id);
  }
  ids.addAll(detectTransfers(pool).matchedIds);
  return ids;
}

// The latest result over every transaction in the database, kept fresh by [OwnTransferWatcher].
// It finds pairs whose two halves fall in different months, which a month's list alone can't.
Set<int> _known = {};
TransferHints _hints = const TransferHints();

/// The hints the last refresh used.
TransferHints get currentTransferHints {
  totalsAsked?.call();
  return _hints;
}

/// The ids in [entries] to leave out of income and spending: none when the person switched this
/// off, otherwise what [findOwnTransfers] finds in [entries] plus what the last full scan found.
Set<int> ownTransferIds(List<Entry> entries, {bool? enabled}) {
  totalsAsked?.call();
  if (!(enabled ?? excludeOwnTransfers)) {
    return {
      for (final e in entries)
        if (e.kind == EntryKind.transfer) e.id,
    };
  }
  final ids = findOwnTransfers(entries, hints: _hints);
  for (final e in entries) {
    if (e.transferMark != TransferMark.not && _known.contains(e.id)) ids.add(e.id);
  }
  return ids;
}

/// Whether [e] is a transfer between the person's own accounts, whatever the on/off setting says.
/// For labels; totals use [ownTransferIds].
bool isOwnTransfer(Entry e) {
  totalsAsked?.call();
  if (e.transferMark == TransferMark.not) return false;
  if (e.kind == EntryKind.transfer || e.transferMark == TransferMark.own || e.transferMark == TransferMark.iban) {
    return true;
  }
  return _known.contains(e.id);
}

/// Reads the hints (accounts, their banks, the person's names) from [db].
Future<TransferHints> loadTransferHints(AppDatabase db) async {
  final conns = {for (final c in await db.select(db.finConnections).get()) c.id: c.institution};
  final institutions = <String, String>{};
  for (final a in await db.select(db.accounts).get()) {
    final inst = a.connectionId == null ? null : conns[a.connectionId];
    final String brand;
    if (inst != null && inst.isNotEmpty) {
      brand = brandKey(inst);
    } else if (a.provider == 'trading212') {
      brand = 'trading212';
    } else {
      // A hand-kept account counts only when its name is a bank's: "Cash" or "Holiday" are not.
      final b = brandKey(a.name);
      brand = knownBrands.contains(b) || knownBrands.any((k) => k.length >= 4 && b.startsWith(k)) ? b : '';
    }
    if (brand.isNotEmpty) institutions[a.name.trim().toLowerCase()] = brand;
  }
  final settings = await db.readSettings();
  final names = (settings[ownNamesKey] ?? '')
      .split(RegExp(r'[,\n;]'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  return TransferHints(institutions: institutions, ownNames: names);
}

/// Goes up with every [refreshOwnTransfers], so a screen can keep what it worked out until then.
int get ownTransfersRevision => _revision;
int _revision = 0;

/// From this many transactions on, the full scan runs in its own isolate. Changed only by tests.
int isolateScanFrom = 400;

/// Every transaction, read in parts: 20,000 at once keep the screen waiting for a fifth of a second. One that changes
/// in between brings a new scan.
Future<List<Entry>> _allEntries(AppDatabase db) async {
  const part = 1000;
  final all = <Entry>[];
  while (true) {
    final after = all.isEmpty ? null : all.last.id;
    final q = db.select(db.entries)
      ..orderBy([(e) => OrderingTerm.asc(e.id)])
      ..limit(part);
    if (after != null) q.where((e) => e.id.isBiggerThanValue(after));
    final next = await q.get();
    all.addAll(next);
    if (next.length < part) return all;
  }
}

Future<void>? _firstScan;

/// Done when the first look through all transactions is, which this starts if it still waits to be asked. What works
/// out a total to keep or to send (a notification) waits for this; a screen just draws again.
Future<void> ownTransfersReady() {
  totalsAsked?.call();
  return _firstScan ?? Future.value();
}

/// Scans every transaction in [db] again and remembers the result. Returns whether it changed.
/// Code that runs without the app's watcher (the MCP server, the AI's tools) calls this first.
Future<bool> refreshOwnTransfers(AppDatabase db) async {
  final settings = await db.readSettings();
  excludeOwnTransfers = settings[ownTransfersKey] != 'off';
  final shares = await refreshYourShare(db);
  _hints = await loadTransferHints(db);
  final all = await _allEntries(db);
  final hints = _hints;
  // Years of bank transactions take a while to look through: off the main thread, so scrolling stays smooth.
  final next = all.length < isolateScanFrom
      ? findOwnTransfers(all, hints: hints)
      : await Isolate.run(() => findOwnTransfers(all, hints: hints));
  final changed = next.length != _known.length || !next.containsAll(_known);
  _known = next;
  _revision++;
  return changed || shares;
}

/// Keeps the full scan fresh while the app runs, and tells [onChange] when it found something new.
class OwnTransferWatcher {
  OwnTransferWatcher(this.db, this.onChange);

  final AppDatabase db;
  final void Function() onChange;
  StreamSubscription<void>? _sub;
  StreamSubscription<void>? _splits;
  Timer? _wait;
  int _run = 0;

  /// A bank sync or a sync from the other device writes many rows in a row: one scan after the last is enough.
  static const settle = Duration(milliseconds: 300);

  /// Starts with the first total anything works out, so a start that shows no money does not pay for it.
  void whenAsked() => totalsAsked = start;

  void start() {
    totalsAsked = null;
    if (_sub != null) return;
    _sub = db.tableUpdates(TableUpdateQuery.onAllTables([db.entries, db.accounts, db.finConnections])).listen((_) {
      _wait?.cancel();
      _wait = Timer(settle, _refresh);
    });
    // The split book lives in this table: a new split changes what counts, not what is a transfer.
    _splits = db.tableUpdates(TableUpdateQuery.onTable(db.researchMeta)).listen((_) async {
      try {
        if (await refreshYourShare(db)) onChange();
      } catch (_) {
        // As below.
      }
    });
    final first = _firstScan = _refresh();
    first.whenComplete(() {
      if (identical(_firstScan, first)) _firstScan = null;
    });
  }

  Future<void> _refresh() async {
    final run = ++_run;
    try {
      final changed = await refreshOwnTransfers(db);
      if (run == _run && changed) onChange();
    } catch (_) {
      // A closed database during shutdown or a test; the next change tries again.
    }
  }

  Future<void> stop() async {
    if (totalsAsked == start) totalsAsked = null;
    _wait?.cancel();
    await _sub?.cancel();
    await _splits?.cancel();
    _sub = null;
    _splits = null;
  }
}

/// Saves the person's choice for [entry]: true "is a transfer between my accounts", false "is not",
/// null "let Ember decide".
Future<void> setTransferMark(AppDatabase db, Entry entry, bool? own) async {
  await (db.update(db.entries)..where((e) => e.id.equals(entry.id))).write(
    EntriesCompanion(transferMark: Value(own == null ? null : (own ? TransferMark.own : TransferMark.not))),
  );
}

/// Whether [iban], the other side of a bank transaction, is one of the person's own accounts,
/// known by the last four digits Ember keeps of each ([Account.number]).
bool isOwnIban(String iban, Set<String> ownLast4) {
  final clean = iban.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
  // A real IBAN (15 to 34 characters, two letters first), not an internal reference.
  if (clean.length < 15 || !RegExp(r'^[A-Z]{2}\d{2}').hasMatch(clean)) return false;
  return ownLast4.contains(clean.substring(clean.length - 4));
}

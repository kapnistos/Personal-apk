import 'package:drift/drift.dart';

import '../db/database.dart';
import 'fx.dart';
import 'splits_store.dart';
import 'wallet_currency.dart';

/// Brings what came from outside into the wallet's currency when that changes; see wallet_currency.dart for the rule.
class WalletCurrency {
  WalletCurrency(this.db, {EcbRates? fx}) : fx = fx ?? EcbRates(db);

  final AppDatabase db;
  final EcbRates fx;

  /// Changes the currency of the wallet to [to], together with what came from outside. False, with nothing changed, when
  /// there is no exchange rate for it and none can be fetched.
  Future<bool> change(String to) => _alone(() => _convert(to, save: true));

  /// Converts what is not in the wallet's currency yet: money synced before the rule above, or a restored backup
  /// ([imported]: rows of it may have been converted into another currency than the wallet's). Does nothing for a wallet
  /// that was always in euro. False when rates are missing.
  Future<bool> settle({bool imported = false}) async {
    final raw = await db.readSettings();
    if ((raw[walletConvertedKey] ?? '').isEmpty && (raw['currency'] ?? 'EUR') == 'EUR') return true;
    return _alone(() => _settle(imported));
  }

  Future<bool> _settle(bool imported) async {
    final to = await walletCurrency(db);
    final was = (await db.readSettings())[walletConvertedKey] ?? '';
    // Another device may have fetched something before it heard of the new currency.
    if (was == to && !imported && !(await _outside()).any((e) => e.originalCents == null && e.currency != to)) {
      return true;
    }
    return _convert(to, save: false);
  }

  static final _last = Expando<Future<void>>();

  /// One at a time: a second one starting from the same figures would convert the shares of split bills twice.
  Future<bool> _alone(Future<bool> Function() run) {
    final before = _last[db];
    final next = before == null ? run() : before.then((_) => run());
    _last[db] = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  /// Whether anything in the wallet came from outside, so choosing another currency means converting.
  Future<bool> hasOutside() async =>
      (await _outside()).isNotEmpty || (await db.select(db.accounts).get()).any((a) => a.provider.isNotEmpty);

  /// The entries whose amount came from a bank: synced, from a file, or booked by Ember and then confirmed by the bank.
  Future<List<Entry>> _outside() => (db.select(
    db.entries,
  )..where((e) => e.source.isNotIn(['manual']) | (e.importKey.like('sub:%') & e.counterparty.equals('').not()))).get();

  Future<bool> _convert(String to, {required bool save}) async {
    var plan = await _plan(to);
    if (plan == null) {
      try {
        await fx.refresh();
      } catch (_) {
        return false;
      }
      plan = await _plan(to);
      if (plan == null) return false;
    }
    final p = plan;
    // Shares of a split bill are written down apart from the entry, and have to stay the same part of it.
    final gids = <String, double>{};
    final store = SplitsStore.of(db);
    await db.transaction(() async {
      for (final (id, change, factor) in p.entries) {
        await (db.update(db.entries)..where((e) => e.id.equals(id))).write(change);
        if (factor != 1) {
          final gid = await store.entryGid(id);
          if (gid != null) gids[gid] = factor;
        }
      }
      for (final (id, cents) in p.balances) {
        await (db.update(
          db.accounts,
        )..where((a) => a.id.equals(id))).write(AccountsCompanion(balanceCents: Value(cents)));
      }
      for (final (id, price) in p.prices) {
        await (db.update(db.holdings)..where((h) => h.id.equals(id))).write(HoldingsCompanion(price: Value(price)));
      }
      if (save) await db.writeSetting('currency', to);
      await db.writeSetting(walletConvertedKey, to);
      if (gids.isNotEmpty) await store.update((b) => b.scaled(gids, (cents) => wholeCoins(cents, to)));
    });
    return true;
  }

  Future<_Plan?> _plan(String to) async {
    final raw = await db.readSettings();
    final marked = raw[walletConvertedKey] ?? '';
    final from = marked.isEmpty ? 'EUR' : marked;
    final out = _Plan();
    for (final e in await _outside()) {
      final original = e.originalCents ?? e.amountCents;
      if (e.currency == to) {
        if (e.originalCents == null) continue;
        out.entries.add((
          e.id,
          EntriesCompanion(amountCents: Value(original), originalCents: const Value(null)),
          e.amountCents == 0 ? 1.0 : original / e.amountCents,
        ));
        continue;
      }
      // Before the rule a file that did not say its currency was taken for euro, and shown with the sign of the wallet.
      if (marked.isEmpty && e.originalCents == null && (e.importKey ?? '').startsWith('csv:')) {
        out.entries.add((e.id, EntriesCompanion(currency: Value(to)), 1.0));
        continue;
      }
      // The ECB has no rate for some currencies. Then it goes by what the wallet took it for.
      final cents =
          await fx.convert(original, e.currency, to, e.date) ?? await fx.convert(e.amountCents, from, to, e.date);
      if (cents == null) return null;
      if (cents == e.amountCents && e.originalCents != null) continue;
      out.entries.add((
        e.id,
        EntriesCompanion(amountCents: Value(cents), originalCents: Value(original)),
        e.amountCents == 0 ? 1.0 : cents / e.amountCents,
      ));
    }
    final snaps = await (db.select(db.balanceSnapshots)..orderBy([(s) => OrderingTerm.asc(s.day)])).get();
    for (final a in await db.select(db.accounts).get()) {
      if (a.balanceAt == null) continue;
      final last = snaps.where((s) => s.account.trim().toLowerCase() == a.name.trim().toLowerCase()).lastOrNull;
      // A balance that was typed keeps its number. One of a bank that was disconnected is still what the bank said.
      if (a.provider.isEmpty && last?.day != dayKey(a.balanceAt!)) continue;
      final cents = last == null
          ? await fx.convert(a.balanceCents, from, to, a.balanceAt!)
          : await fx.convert(last.cents, last.currency, to, DateTime.tryParse(last.day) ?? a.balanceAt!) ??
                await fx.convert(a.balanceCents, from, to, a.balanceAt!);
      if (cents == null) return null;
      if (cents != a.balanceCents) out.balances.add((a.id, cents));
    }
    if (from != to) {
      // A price that was looked up is in the currency of then; the next look-up brings the exact one.
      for (final h in await db.select(db.holdings).get()) {
        if (h.symbol.trim().isEmpty || h.priceAt == null) continue;
        final rate = await fx.rateBetween(from, to, h.priceAt!);
        if (rate == null) return null;
        out.prices.add((h.id, h.price * rate));
      }
    }
    return out;
  }
}

class _Plan {
  /// The entry, what changes, and how much its amount grows by.
  final entries = <(int, EntriesCompanion, double)>[];
  final balances = <(int, int)>[];
  final prices = <(int, double)>[];
}

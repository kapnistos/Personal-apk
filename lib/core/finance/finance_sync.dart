import 'dart:async';
import 'dart:convert';
import 'dart:io' show IOException;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' show ClientException;

import '../db/database.dart';
import '../format.dart';
import 'bank_consent.dart';
import 'bank_provider.dart';
import 'booked_match.dart';
import 'categorize.dart';
import 'enable_banking.dart';
import 'fx.dart';
import 'money_alerts.dart';
import 'own_transfers.dart';
import 'secrets.dart';
import 'trading212.dart';
import 'currency_change.dart';
import 'wallet_currency.dart';

export 'bank_consent.dart' show consentDaysLeft;

/// Fetches finance data on the device that holds the keys, writes it to the database (from where
/// sync carries it to the other devices) and logs every run in sync_runs.
///
/// Runs when the app opens (if the last run is over an hour old), every 6 hours while the app
/// stays open (the laptop server), and when the person taps Sync now.
class FinanceSync {
  FinanceSync(
    this.db, {
    FinanceSecrets? secrets,
    this.trading212Factory,
    this.bankFactory,
    EcbRates? fx,
    DateTime Function()? now,
  }) : secrets = secrets ?? FinanceSecrets(),
       fx = fx ?? EcbRates(db),
       _now = now ?? DateTime.now;

  final AppDatabase db;
  final FinanceSecrets secrets;
  final EcbRates fx;
  final DateTime Function() _now;

  /// Overridable for tests.
  final Trading212Client Function(String key, String secret, bool demo)? trading212Factory;
  final BankProvider Function(String appId, String pem)? bankFactory;

  static const t212Account = 'Trading 212';
  static const autoEvery = Duration(hours: 6);
  static const onOpenAfter = Duration(hours: 1);

  /// True while a run is going; screens show a spinner from it.
  static final running = ValueNotifier<bool>(false);
  static Future<FinanceSyncResult>? _current;
  static Timer? _timer;

  /// Starts the on-open check and the 6-hour timer. Safe to call more than once.
  static void start(AppDatabase db) {
    final s = FinanceSync(db);
    unawaited(s.runIfDue(onOpenAfter));
    _timer ??= Timer.periodic(const Duration(minutes: 30), (_) => unawaited(s.runIfDue(autoEvery)));
  }

  /// Runs when this device holds keys and the last run started more than [after] ago.
  Future<FinanceSyncResult?> runIfDue(Duration after) async {
    try {
      if (!await secrets.isSyncDevice()) return null;
      final last =
          await (db.select(db.syncRuns)
                ..orderBy([(r) => OrderingTerm.desc(r.startedAt)])
                ..limit(1))
              .getSingleOrNull();
      if (last != null) {
        final ago = _now().difference(last.startedAt);
        // A run dated in the future comes from a clock that was wrong; waiting for that day would stop syncing.
        if (!ago.isNegative && ago < after) return null;
      }
      return await run();
    } catch (e) {
      debugPrint('finance sync: $e');
      return null;
    }
  }

  /// One full run. Concurrent calls share the same run.
  Future<FinanceSyncResult> run() {
    final c = _current;
    if (c != null) return c;
    running.value = true;
    final f = _run().whenComplete(() {
      _current = null;
      running.value = false;
    });
    _current = f;
    return f;
  }

  Future<FinanceSyncResult> _run() async {
    final result = FinanceSyncResult();
    await _step('fx', result, () async {
      final newest = await fx.newestDay();
      final yesterday = dayKey(_now().subtract(const Duration(days: 1)));
      if (newest != null && newest.compareTo(yesterday) >= 0) return 0;
      return fx.refresh(
        daily: newest != null && newest.compareTo(dayKey(_now().subtract(const Duration(days: 7)))) >= 0,
      );
    }, quietFailure: true);

    // Before anything new comes in: what is there may still be in the currency from before.
    try {
      if (!await WalletCurrency(db, fx: fx).settle()) {
        result.errors.add('fx: There are no exchange rates yet. Your amounts will be converted later.');
      }
    } catch (e) {
      debugPrint('wallet currency: $e');
    }

    final t212 = await secrets.trading212();
    if (t212 != null) {
      final client = (trading212Factory ?? _defaultT212)(t212.$1, t212.$2, t212.$3);
      await _step('trading212', result, () => syncTrading212(client));
    }

    final eb = await secrets.enableBanking();
    if (eb != null) {
      final conns = await (db.select(
        db.finConnections,
      )..where((c) => c.provider.equals('enablebanking') & c.status.isIn(['active', 'error']))).get();
      if (conns.isNotEmpty) {
        final provider = (bankFactory ?? defaultBank)(eb.$1, eb.$2);
        for (final c in conns) {
          await _step('enablebanking:${c.institution}', result, () => syncBank(provider, c));
        }
      }
    }
    if (_waiting && await walletCurrency(db) != 'EUR') {
      result.errors.add('fx: Some payments wait for an exchange rate. They will be added when there is one.');
    }
    await _trimLog();
    try {
      await checkMoneyAlerts(db, now: _now());
    } catch (e) {
      debugPrint('money alerts: $e');
    }
    return result;
  }

  static Trading212Client _defaultT212(String k, String s, bool demo) =>
      Trading212Client(apiKey: k, apiSecret: s, demo: demo);
  static BankProvider defaultBank(String id, String pem) => EnableBanking(appId: id, privateKeyPem: pem);

  Future<void> _step(
    String source,
    FinanceSyncResult r,
    Future<int> Function() body, {
    bool quietFailure = false,
  }) async {
    final started = _now();
    final id = await db.into(db.syncRuns).insert(SyncRunsCompanion.insert(source: source, startedAt: started));
    try {
      final added = await body();
      r.added += added;
      await (db.update(db.syncRuns)..where((x) => x.id.equals(id))).write(
        SyncRunsCompanion(finishedAt: Value(_now()), ok: const Value(true), added: Value(added)),
      );
    } catch (e) {
      final msg = switch (e) {
        BankException() || Trading212Exception() => '$e',
        TimeoutException() => 'No answer in time. It will be tried again later.',
        ClientException() || IOException() => 'No connection. It will be tried again later.',
        _ => 'Failed: $e',
      };
      if (!quietFailure) r.errors.add('$source: $msg');
      await (db.update(db.syncRuns)..where((x) => x.id.equals(id))).write(
        SyncRunsCompanion(finishedAt: Value(_now()), ok: const Value(false), message: Value(_short(msg))),
      );
    }
  }

  static String _short(String s) => s.length > 300 ? '${s.substring(0, 300)}…' : s;

  /// Keeps the newest 200 log lines.
  Future<void> _trimLog() => db.customStatement(
    'DELETE FROM sync_runs WHERE id NOT IN (SELECT id FROM sync_runs ORDER BY started_at DESC LIMIT 200)',
  );

  // ---------------------------------------------------------------- Trading 212

  /// Positions, cash, totals and new history. Returns how many history items were new.
  Future<int> syncTrading212(Trading212Client client) async {
    final now = _now();
    final summary = await client.summary();
    final positions = await client.positions();

    final known = {
      for (final r in await (db.select(db.investActivity)..where((a) => a.provider.equals('trading212'))).get())
        r.externalId,
    };
    final fresh = <T212Activity>[];
    final orders = await client.orders(
      stop: (j) => known.contains('t212:fill:${(j['fill'] as Map?)?['id'] ?? (j['order'] as Map?)?['id']}'),
    );
    for (final o in orders) {
      final a = T212Activity.fromOrder(o);
      if (a != null) fresh.add(a);
    }
    for (final d in await client.dividends(stop: (j) => known.contains(T212Activity.fromDividend(j).externalId))) {
      fresh.add(T212Activity.fromDividend(d));
    }
    for (final t in await client.transactions(
      stop: (j) => known.contains(T212Activity.fromTransaction(j).externalId),
    )) {
      fresh.add(T212Activity.fromTransaction(t));
    }

    var added = 0;
    final eur = await _inWallet(summary.totalCents, summary.currency, now);
    await db.transaction(() async {
      final conn = await _connection('trading212', 'Trading 212');
      await (db.update(db.finConnections)..where((c) => c.id.equals(conn))).write(
        FinConnectionsCompanion(status: const Value('active'), lastSyncAt: Value(now), lastError: const Value('')),
      );

      // The broker shows up as an account so net worth and the account list include it.
      // Found by what it is, not by its name: the person can call the card something else.
      final cards = await db.select(db.accounts).get();
      final existing =
          cards.where((a) => a.provider == 'trading212' && a.connectionId == conn).firstOrNull ??
          cards.where((a) => a.provider == 'trading212').firstOrNull ??
          cards.where((a) => a.provider.isEmpty && a.name == t212Account).firstOrNull;
      final name = existing?.name ?? t212Account;
      final acc = AccountsCompanion(
        name: Value(name),
        // Without an exchange rate the last balance stays.
        balanceCents: Value.absentIfNull(eur),
        balanceAt: eur == null ? const Value.absent() : Value(now),
        provider: const Value('trading212'),
        currency: Value(summary.currency),
        kind: const Value('broker'),
        connectionId: Value(conn),
        syncedAt: Value(now),
      );
      if (existing == null) {
        await db.into(db.accounts).insert(acc.copyWith(color: const Value(0xFF2B6CB0), position: Value(cards.length)));
      } else {
        await (db.update(db.accounts)..where((a) => a.id.equals(existing.id))).write(acc);
      }

      final today = dayKey(now);
      await db
          .into(db.balanceSnapshots)
          .insert(
            BalanceSnapshotsCompanion.insert(
              account: name,
              day: today,
              cents: summary.totalCents,
              currency: Value(summary.currency),
            ),
            onConflict: DoUpdate(
              (_) => BalanceSnapshotsCompanion(cents: Value(summary.totalCents)),
              target: [db.balanceSnapshots.account, db.balanceSnapshots.day],
            ),
          );
      final snap = PortfolioSnapshotsCompanion.insert(
        provider: 'trading212',
        day: today,
        currency: Value(summary.currency),
        cashCents: summary.cashCents,
        investedValueCents: summary.investedValueCents,
        costCents: summary.costCents,
        unrealisedCents: summary.unrealisedCents,
        realisedCents: summary.realisedCents,
      );
      await db
          .into(db.portfolioSnapshots)
          .insert(
            snap,
            onConflict: DoUpdate((_) => snap, target: [db.portfolioSnapshots.provider, db.portfolioSnapshots.day]),
          );

      final tickers = {for (final p in positions) p.ticker};
      await (db.delete(
        db.brokerPositions,
      )..where((p) => p.provider.equals('trading212') & p.ticker.isNotIn(tickers))).go();
      for (final p in positions) {
        final row = BrokerPositionsCompanion.insert(
          provider: 'trading212',
          ticker: p.ticker,
          isin: Value(p.isin),
          name: Value(p.name),
          currency: Value(p.currency),
          quantity: p.quantity,
          averagePrice: p.averagePrice,
          currentPrice: p.currentPrice,
          valueCents: p.valueCents,
          costCents: p.costCents,
          unrealisedCents: p.unrealisedCents,
          fxImpactCents: Value(p.fxImpactCents),
          openedAt: Value(p.openedAt),
          updatedAt: now,
        );
        await db
            .into(db.brokerPositions)
            .insert(
              row,
              onConflict: DoUpdate((_) => row, target: [db.brokerPositions.provider, db.brokerPositions.ticker]),
            );
      }

      for (final a in fresh) {
        final n = await db
            .into(db.investActivity)
            .insert(
              InvestActivityCompanion.insert(
                provider: 'trading212',
                externalId: a.externalId,
                kind: a.kind,
                date: a.date,
                ticker: Value(a.ticker),
                name: Value(a.name),
                quantity: Value(a.quantity),
                price: Value(a.price),
                amountCents: a.amountCents,
                currency: Value(a.currency),
                realisedCents: Value(a.realisedCents),
                feeCents: Value(a.feeCents),
              ),
              mode: InsertMode.insertOrIgnore,
            );
        if (n > 0) added++;
      }
    });
    return added;
  }

  Future<int> _connection(String provider, String institution, {String externalId = ''}) async {
    final c = await (db.select(
      db.finConnections,
    )..where((c) => c.provider.equals(provider) & c.institution.equals(institution))).getSingleOrNull();
    if (c != null) return c.id;
    return db
        .into(db.finConnections)
        .insert(
          FinConnectionsCompanion.insert(provider: provider, institution: institution, externalId: Value(externalId)),
        );
  }

  // ---------------------------------------------------------------- Banks

  /// Balances and booked transactions of every account under [conn]. Returns new transactions.
  Future<int> syncBank(BankProvider provider, FinConnection conn) async {
    final now = _now();
    final accounts = await (db.select(db.accounts)..where((a) => a.connectionId.equals(conn.id))).get();
    var added = 0;
    try {
      final categorizer = await Categorizer.load(db);
      BankException? failed;
      for (final acc in accounts) {
        final ext = acc.externalId;
        if (ext == null) continue;
        try {
          added += await _syncAccount(provider, acc, ext, categorizer, now);
        } on BankException catch (e) {
          // One account the bank won't show (a closed card) must not keep the others from syncing.
          if (e.consentGone || e.rateLimited) rethrow;
          failed ??= e;
        }
      }
      if (failed != null) throw failed;
      await (db.update(db.finConnections)..where((c) => c.id.equals(conn.id))).write(
        FinConnectionsCompanion(status: const Value('active'), lastSyncAt: Value(now), lastError: const Value('')),
      );
    } on BankException catch (e) {
      await (db.update(db.finConnections)..where((c) => c.id.equals(conn.id))).write(
        FinConnectionsCompanion(
          status: Value(e.consentGone ? 'expired' : (e.rateLimited ? 'active' : 'error')),
          lastError: Value(e.message),
        ),
      );
      rethrow;
    }
    return added;
  }

  /// One account's balance and booked transactions. Returns new transactions.
  Future<int> _syncAccount(
    BankProvider provider,
    Account acc,
    String ext,
    Categorizer categorizer,
    DateTime now,
  ) async {
    final bal = pickBalance(await provider.balances(ext));
    final from = acc.syncedAt == null
        ? now.subtract(const Duration(days: 365))
        : acc.syncedAt!.subtract(const Duration(days: 7));
    final recent = now.subtract(const Duration(days: 89));
    List<BankTransaction> txs;
    try {
      txs = await provider.transactions(ext, from: from);
    } on BankException catch (e) {
      // Many banks give only 90 days after the first hour; ask again for less. That also goes for an account
      // linked again after months without: it would otherwise fail at every sync from then on.
      if (!from.isBefore(recent) || e.consentGone || e.rateLimited) rethrow;
      txs = await provider.transactions(ext, from: recent);
    }
    final stored = await _storeTransactions(acc, txs, categorizer);
    if (stored.held > 0) _waiting = true;
    // Payments still waiting for an exchange rate have to come by again, so the next sync asks from the same day.
    final syncedAt = stored.held > 0 ? const Value<DateTime?>.absent() : Value<DateTime?>(now);
    final eur = bal == null ? null : await _inWallet(bal.cents, bal.currency, now);
    await db.transaction(() async {
      if (bal != null) {
        await (db.update(db.accounts)..where((a) => a.id.equals(acc.id))).write(
          eur == null
              ? AccountsCompanion(syncedAt: syncedAt)
              : AccountsCompanion(balanceCents: Value(eur), balanceAt: Value(now), syncedAt: syncedAt),
        );
        await db
            .into(db.balanceSnapshots)
            .insert(
              BalanceSnapshotsCompanion.insert(
                account: acc.name,
                day: dayKey(now),
                cents: bal.cents,
                currency: Value(bal.currency),
              ),
              onConflict: DoUpdate(
                (_) => BalanceSnapshotsCompanion(cents: Value(bal.cents)),
                target: [db.balanceSnapshots.account, db.balanceSnapshots.day],
              ),
            );
      } else {
        await (db.update(db.accounts)..where((a) => a.id.equals(acc.id))).write(AccountsCompanion(syncedAt: syncedAt));
      }
    });
    return stored.added;
  }

  /// Saves new booked transactions as wallet entries, skipping ones already there: synced earlier (same import key,
  /// or the same payment under the account's number from before a reconnect), deleted by the person, booked by a
  /// recurring payment, or imported from a CSV file or typed in by hand (same account, day, amount and direction).
  ///
  /// [held] is how many had to wait for an exchange rate.
  Future<({int added, int held})> _storeTransactions(
    Account acc,
    List<BankTransaction> txs,
    Categorizer categorizer,
  ) async {
    var added = 0;
    var held = 0;
    final todo = txs.where((t) => t.booked && t.cents != 0).toList();
    // Before the transaction: it can need the internet.
    final inEur = [for (final t in todo) await _inWallet(t.cents, t.currency, t.date)];
    final wallet = await walletCurrency(db);
    // What the bank said goes beside an entry that was typed, as it does with one the bank brings. A wallet in euro
    // never did that.
    EntriesCompanion said(BankTransaction t) => wallet == 'EUR'
        ? const EntriesCompanion()
        : EntriesCompanion(
            currency: Value(t.currency),
            originalCents: Value(t.currency == wallet ? null : t.cents.abs()),
          );
    await db.transaction(() async {
      final accounts = await db.select(db.accounts).get();
      // The last four digits of the person's other accounts: money to or from one of those IBANs is
      // a transfer between their own accounts.
      final ownLast4 = {
        for (final a in accounts)
          if (a.id != acc.id && RegExp(r'^\d{4}$').hasMatch(a.number.trim())) a.number.trim(),
      };
      final known = await _known(acc, accounts);
      final claimed = <int>{};
      for (final (i, t) in todo.indexed) {
        final key = 'eb:${acc.externalId}:${t.id}';
        final eur = inEur[i];
        if (known.has(key, t, eur)) continue;
        if (eur == null) {
          held++;
          continue;
        }
        final booked = await _bookedFor(acc, t, eur, claimed);
        if (booked != null) {
          claimed.add(booked.id);
          final who = t.counterparty.trim().isEmpty ? t.description : t.counterparty;
          if (booked.counterparty.isEmpty) {
            // It keeps its own key: another device that books the same payment has to find it.
            await (db.update(db.entries)..where((e) => e.id.equals(booked.id))).write(
              said(t).copyWith(amountCents: Value(eur.abs()), date: Value(t.date), counterparty: Value(who)),
            );
          }
          continue;
        }
        if (known.deletedBooked(t, eur)) continue;
        final (kind, category) = categorizer.classify(
          description: t.description,
          counterparty: t.counterparty,
          signedCents: t.cents,
          iban: t.counterpartyIban,
        );
        final own = isOwnIban(t.counterpartyIban, ownLast4);
        final dayStart = dateOnly(t.date);
        final twins =
            await (db.select(db.entries)..where(
                  (e) =>
                      e.account.equals(acc.name) &
                      e.amountCents.equals(eur.abs()) &
                      e.date.isBiggerOrEqualValue(dayStart) &
                      e.date.isSmallerThanValue(addDays(dayStart, 1)) &
                      e.source.isIn(['manual', 'csv']) &
                      (e.importKey.isNull() | e.importKey.like('sub:%').not()),
                ))
                .get();
        final twin = twins
            .where((e) => sameWay(e.kind, t.cents, ownTransfer: own || kind == EntryKind.transfer))
            .firstOrNull;
        if (twin != null) {
          // Same payment already there: let the bank's version mark it, keep the person's category.
          await (db.update(db.entries)..where((e) => e.id.equals(twin.id))).write(
            said(t).copyWith(
              importKey: Value(key),
              source: const Value('enablebanking'),
              counterparty: Value(t.counterparty),
              categoryLocked: const Value(true),
            ),
          );
          continue;
        }
        await db
            .into(db.entries)
            .insert(
              EntriesCompanion.insert(
                amountCents: eur.abs(),
                kind: kind,
                category: category,
                note: Value(t.description),
                account: Value(acc.name),
                date: t.date,
                importKey: Value(key),
                currency: Value(t.currency),
                originalCents: Value(t.currency == wallet ? null : t.cents.abs()),
                counterparty: Value(t.counterparty),
                source: const Value('enablebanking'),
                transferMark: Value(own ? TransferMark.iban : null),
              ),
            );
        added++;
      }
    });
    return (added: added, held: held);
  }

  /// The entry Ember booked itself (importKey `sub:…`) for the bank's payment [t]: one still waiting for the bank, or
  /// the one that took over its day and amount before.
  Future<Entry?> _bookedFor(Account acc, BankTransaction t, int eur, Set<int> claimed) async {
    final day = dateOnly(t.date);
    final near =
        await (db.select(db.entries)..where(
              (e) =>
                  e.importKey.like('sub:%') &
                  e.account.equals(acc.name) &
                  e.date.isBiggerOrEqualValue(addDays(day, -bookedDaysApart)) &
                  e.date.isSmallerThanValue(addDays(day, bookedDaysApart + 1)),
            ))
            .get();
    near.removeWhere((e) => claimed.contains(e.id) || !_bookedLike(e, t, eur));
    int off(Entry e) =>
        (e.counterparty.isEmpty ? 0 : -1000000) +
        daysBetween(day, e.date).abs() * 1000 +
        (e.amountCents - eur.abs()).abs();
    near.sort((a, b) => off(a).compareTo(off(b)));
    return near.firstOrNull;
  }

  static bool _bookedLike(Entry e, BankTransaction t, int eur) {
    // The bank's side is filled in: only that very payment.
    if (e.counterparty.isNotEmpty) {
      final who = t.counterparty.trim().isEmpty ? t.description : t.counterparty;
      return e.counterparty == who &&
          e.amountCents == eur.abs() &&
          daysBetween(dateOnly(e.date), dateOnly(t.date)) == 0 &&
          sameWay(e.kind, t.cents);
    }
    return isBookedPayment(
      name: e.note,
      kind: e.kind,
      cents: e.amountCents,
      day: e.date,
      bankText: '${t.counterparty} ${t.description}',
      bankCents: eur,
      bankDay: t.date,
    );
  }

  Future<_Known> _known(Account acc, List<Account> accounts) async {
    final here = await (db.select(db.entries)..where((e) => e.importKey.like('eb:%'))).get();
    final gone = <Entry>[];
    for (final d in await (db.select(db.deletedItems)..where((d) => d.tbl.equals('entries'))).get()) {
      try {
        final row = (jsonDecode(d.data) as Map).cast<String, dynamic>();
        if (row['import_key'] == null) continue;
        gone.add(db.entries.map({...row, 'category_locked': row['category_locked'] ?? 0}));
      } catch (_) {
        // Unreadable: it can't be compared, so it hides nothing.
      }
    }
    return _Known(
      acc,
      {
        for (final a in accounts)
          if (a.id != acc.id && a.externalId != null) a.externalId!,
      },
      here,
      gone,
    );
  }

  /// [cents] in the wallet's currency (see wallet_currency.dart), null while no exchange rate can be had. In a wallet in
  /// euro a currency the ECB has no rate for counts one to one, as it always did; the entry shows the currency.
  Future<int?> _inWallet(int cents, String currency, DateTime day) async {
    final wallet = await walletCurrency(db);
    final known = await fx.convert(cents, currency, wallet, day);
    if (known != null) return known;
    if (!_askedRates) {
      _askedRates = true;
      try {
        await fx.refresh();
      } catch (_) {
        // No internet for it; the next sync tries again.
      }
    }
    return await fx.convert(cents, currency, wallet, day) ??
        (wallet != 'EUR' || await fx.newestDay() == null ? null : cents);
  }

  bool _askedRates = false;

  /// Whether payments wait for a rate.
  bool _waiting = false;
}

/// The bank payments an account already has, or had until the person deleted them.
class _Known {
  _Known(this.account, this.otherIds, List<Entry> here, this.gone) {
    for (final e in here.followedBy(gone)) {
      final m = RegExp(r'^eb:([^:]*):(.*)$', dotAll: true).firstMatch(e.importKey!);
      if (m == null) continue;
      keys.add(e.importKey!);
      (byRef[m[2]!] ??= []).add((uid: m[1]!, entry: e));
    }
  }

  final Account account;

  /// The bank's numbers for the person's other accounts.
  final Set<String> otherIds;
  final List<Entry> gone;
  final keys = <String>{};
  final byRef = <String, List<({String uid, Entry entry})>>{};

  /// A bank gives an account another number after every reconnect, so the same payment comes with another key. Then
  /// its own reference and what it was tell.
  bool has(String key, BankTransaction t, int? eur) {
    if (keys.contains(key)) return true;
    return (byRef[t.id] ?? const []).any((k) {
      if (k.uid == account.externalId || otherIds.contains(k.uid)) return false;
      final e = k.entry;
      final day = daysBetween(dateOnly(e.date), dateOnly(t.date)) == 0;
      final amount = e.originalCents == t.cents.abs() || e.amountCents == eur?.abs();
      if (e.account == account.name) return day || amount;
      return day && amount && e.kind != EntryKind.transfer && sameWay(e.kind, t.cents);
    });
  }

  /// Whether [t] is a recurring payment that the bank confirmed and the person then deleted.
  bool deletedBooked(BankTransaction t, int eur) {
    final i = gone.indexWhere(
      (e) =>
          e.importKey!.startsWith('sub:') &&
          e.counterparty.isNotEmpty &&
          e.account == account.name &&
          FinanceSync._bookedLike(e, t, eur),
    );
    if (i < 0) return false;
    gone.removeAt(i);
    return true;
  }
}

class FinanceSyncResult {
  int added = 0;
  final errors = <String>[];
  bool get ok => errors.isEmpty;
}

/// Connections that need the person: consent ending within [consentWarnDays], ended, or failing.
List<FinConnection> needsAttention(List<FinConnection> all, DateTime now) => [
  for (final c in all)
    if (c.status == 'error' || consentLevel(c, now) == ConsentLevel.warn || consentLevel(c, now) == ConsentLevel.ended)
      c,
];

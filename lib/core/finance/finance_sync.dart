import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../db/database.dart';
import 'bank_provider.dart';
import 'categorize.dart';
import 'enable_banking.dart';
import 'fx.dart';
import 'money_alerts.dart';
import 'own_transfers.dart';
import 'secrets.dart';
import 'trading212.dart';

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
      if (last != null && _now().difference(last.startedAt) < after) return null;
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
      final msg = e is BankException || e is Trading212Exception ? e.toString() : 'Failed: $e';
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
    await db.transaction(() async {
      final conn = await _connection('trading212', 'Trading 212');
      await (db.update(db.finConnections)..where((c) => c.id.equals(conn))).write(
        FinConnectionsCompanion(status: const Value('active'), lastSyncAt: Value(now), lastError: const Value('')),
      );

      // The broker shows up as an account so net worth and the account list include it.
      final eur = summary.currency == 'EUR'
          ? summary.totalCents
          : await fx.toEur(summary.totalCents, summary.currency, now) ?? summary.totalCents;
      final existing = await (db.select(db.accounts)..where((a) => a.name.equals(t212Account))).getSingleOrNull();
      final acc = AccountsCompanion(
        name: const Value(t212Account),
        balanceCents: Value(eur),
        balanceAt: Value(now),
        provider: const Value('trading212'),
        currency: Value(summary.currency),
        kind: const Value('broker'),
        connectionId: Value(conn),
        syncedAt: Value(now),
      );
      if (existing == null) {
        final count = (await db.select(db.accounts).get()).length;
        await db.into(db.accounts).insert(acc.copyWith(color: const Value(0xFF2B6CB0), position: Value(count)));
      } else {
        await (db.update(db.accounts)..where((a) => a.id.equals(existing.id))).write(acc);
      }

      final today = dayKey(now);
      await db
          .into(db.balanceSnapshots)
          .insert(
            BalanceSnapshotsCompanion.insert(
              account: t212Account,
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
      for (final acc in accounts) {
        final ext = acc.externalId;
        if (ext == null) continue;
        final bal = pickBalance(await provider.balances(ext));
        final from = acc.syncedAt == null
            ? now.subtract(const Duration(days: 365))
            : acc.syncedAt!.subtract(const Duration(days: 7));
        List<BankTransaction> txs;
        try {
          txs = await provider.transactions(ext, from: from);
        } on BankException catch (e) {
          // Many banks give only 90 days after the first hour; ask again for less.
          if (acc.syncedAt != null || e.consentGone || e.rateLimited) rethrow;
          txs = await provider.transactions(ext, from: now.subtract(const Duration(days: 89)));
        }
        added += await _storeTransactions(acc, txs, categorizer);
        await db.transaction(() async {
          if (bal != null) {
            final eur = bal.currency == 'EUR' ? bal.cents : await fx.toEur(bal.cents, bal.currency, now) ?? bal.cents;
            await (db.update(db.accounts)..where((a) => a.id.equals(acc.id))).write(
              AccountsCompanion(balanceCents: Value(eur), balanceAt: Value(now), syncedAt: Value(now)),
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
            await (db.update(
              db.accounts,
            )..where((a) => a.id.equals(acc.id))).write(AccountsCompanion(syncedAt: Value(now)));
          }
        });
      }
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

  /// Saves new booked transactions as wallet entries, skipping ones already there: synced earlier
  /// (same import key), or imported from a CSV file or typed in by hand (same account, day and amount).
  Future<int> _storeTransactions(Account acc, List<BankTransaction> txs, Categorizer categorizer) async {
    var added = 0;
    // The last four digits of the person's other accounts: money to or from one of those IBANs is
    // a transfer between their own accounts.
    final ownLast4 = {
      for (final a in await db.select(db.accounts).get())
        if (a.id != acc.id && RegExp(r'^\d{4}$').hasMatch(a.number.trim())) a.number.trim(),
    };
    await db.transaction(() async {
      for (final t in txs) {
        if (!t.booked || t.cents == 0) continue;
        final key = 'eb:${acc.externalId}:${t.id}';
        final exists = await (db.select(db.entries)..where((e) => e.importKey.equals(key))).getSingleOrNull();
        if (exists != null) continue;
        final eur = t.currency == 'EUR' ? t.cents : await fx.toEur(t.cents, t.currency, t.date) ?? t.cents;
        final dayStart = DateTime(t.date.year, t.date.month, t.date.day);
        final twin =
            await (db.select(db.entries)
                  ..where(
                    (e) =>
                        e.account.equals(acc.name) &
                        e.amountCents.equals(eur.abs()) &
                        e.date.isBiggerOrEqualValue(dayStart) &
                        e.date.isSmallerThanValue(dayStart.add(const Duration(days: 1))) &
                        e.source.isIn(['manual', 'csv']),
                  )
                  ..limit(1))
                .getSingleOrNull();
        if (twin != null) {
          // Same payment already there: let the bank's version mark it, keep the person's category.
          await (db.update(db.entries)..where((e) => e.id.equals(twin.id))).write(
            EntriesCompanion(
              importKey: Value(key),
              source: const Value('enablebanking'),
              counterparty: Value(t.counterparty),
              categoryLocked: const Value(true),
            ),
          );
          continue;
        }
        final (kind, category) = categorizer.classify(
          description: t.description,
          counterparty: t.counterparty,
          signedCents: t.cents,
          iban: t.counterpartyIban,
        );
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
                originalCents: Value(t.currency == 'EUR' ? null : t.cents.abs()),
                counterparty: Value(t.counterparty),
                source: const Value('enablebanking'),
                transferMark: Value(isOwnIban(t.counterpartyIban, ownLast4) ? TransferMark.iban : null),
              ),
            );
        added++;
      }
    });
    return added;
  }
}

class FinanceSyncResult {
  int added = 0;
  final errors = <String>[];
  bool get ok => errors.isEmpty;
}

/// Days until a bank consent runs out (negative once it has).
int consentDaysLeft(FinConnection c, DateTime now) =>
    c.validUntil == null ? 9999 : c.validUntil!.difference(now).inHours ~/ 24;

/// Connections that need the person: consent ending within 14 days, ended, or failing.
List<FinConnection> needsAttention(List<FinConnection> all, DateTime now) => [
  for (final c in all)
    if (c.status == 'expired' || c.status == 'error' || (c.validUntil != null && consentDaysLeft(c, now) <= 14)) c,
];

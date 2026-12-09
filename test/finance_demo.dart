import 'package:drift/drift.dart' show Value;
import 'package:hub/core/db/database.dart';

/// Made-up Trading 212 and bank-link data for screenshots and widget tests.
Future<void> seedFinanceDemo(AppDatabase db, {DateTime? now}) async {
  final t = now ?? DateTime.now();
  final day =
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
  final broker = await db
      .into(db.finConnections)
      .insert(
        FinConnectionsCompanion.insert(
          provider: 'trading212',
          institution: 'Trading 212',
          lastSyncAt: Value(t.subtract(const Duration(minutes: 40))),
        ),
      );
  await db
      .into(db.finConnections)
      .insert(
        FinConnectionsCompanion.insert(
          provider: 'enablebanking',
          institution: 'Demo Bank',
          country: const Value('NL'),
          validUntil: Value(t.add(const Duration(days: 9))),
          lastSyncAt: Value(t.subtract(const Duration(hours: 2))),
        ),
      );
  await db
      .into(db.accounts)
      .insert(
        AccountsCompanion.insert(
          name: 'Trading 212',
          color: 0xFF2B6CB0,
          balanceCents: const Value(1284230),
          balanceAt: Value(t),
          provider: const Value('trading212'),
          kind: const Value('broker'),
          connectionId: Value(broker),
          syncedAt: Value(t),
          position: const Value(9),
        ),
      );
  await db
      .into(db.portfolioSnapshots)
      .insert(
        PortfolioSnapshotsCompanion.insert(
          provider: 'trading212',
          day: day,
          cashCents: 34230,
          investedValueCents: 1250000,
          costCents: 1102000,
          unrealisedCents: 148000,
          realisedCents: 21540,
        ),
      );
  for (final (ticker, name, qty, price, value, cost) in [
    ('VWCE_EQ', 'Vanguard FTSE All-World', 52.0, 131.20, 682240, 590000),
    ('IWDA_EQ', 'iShares Core MSCI World', 40.0, 101.15, 404600, 362000),
    ('ASML_EQ', 'ASML Holding', 0.25, 652.64, 16316, 15000),
    ('EUNA_EQ', 'iShares Core Euro Govt Bond', 31.0, 47.38, 146844, 135000),
  ]) {
    await db
        .into(db.brokerPositions)
        .insert(
          BrokerPositionsCompanion.insert(
            provider: 'trading212',
            ticker: ticker,
            name: Value(name),
            quantity: qty,
            averagePrice: cost / 100 / qty,
            currentPrice: price,
            valueCents: value,
            costCents: cost,
            unrealisedCents: value - cost,
            updatedAt: t,
          ),
        );
  }
  var n = 0;
  Future<void> act(String kind, int cents, int daysAgo, [String ticker = '']) => db
      .into(db.investActivity)
      .insert(
        InvestActivityCompanion.insert(
          provider: 'trading212',
          externalId: 'demo-${n++}',
          kind: kind,
          date: t.subtract(Duration(days: daysAgo)),
          ticker: Value(ticker),
          amountCents: cents,
        ),
      );
  Future<void> trade(
    String kind,
    String ticker,
    String name,
    double qty,
    double price,
    int cents,
    int daysAgo, [
    int? realised,
  ]) => db
      .into(db.investActivity)
      .insert(
        InvestActivityCompanion.insert(
          provider: 'trading212',
          externalId: 'demo-${n++}',
          kind: kind,
          date: t.subtract(Duration(days: daysAgo)),
          ticker: Value(ticker),
          name: Value(name),
          quantity: Value(qty),
          price: Value(price),
          amountCents: cents,
          realisedCents: Value(realised),
        ),
      );
  // Adds up: cash left is the snapshot's, and growth is unrealised plus realised plus dividends.
  await act('deposit', 1000000, 200);
  await trade('buy', 'IWDA_EQ', 'iShares Core MSCI World', 40, 90.50, -362000, 185);
  await trade('buy', 'VWCE_EQ', 'Vanguard FTSE All-World', 30, 108.00, -324000, 180);
  await trade('buy', 'AAPL_US_EQ', 'Apple', 5, 172.40, -80000, 150);
  await trade('buy', 'EUNA_EQ', 'iShares Core Euro Govt Bond', 31, 43.55, -135000, 120);
  await act('dividend', 3650, 120, 'VWCE_EQ');
  await act('dividend', 1790, 100, 'EUNA_EQ');
  await trade('sell', 'AAPL_US_EQ', 'Apple', 5, 219.10, 101540, 70, 21540);
  await act('deposit', 150000, 40);
  await trade('buy', 'VWCE_EQ', 'Vanguard FTSE All-World', 22, 120.91, -266000, 38);
  await trade('buy', 'ASML_EQ', 'ASML Holding', 0.25, 600.00, -15000, 35);
  await act('dividend', 4212, 30, 'VWCE_EQ');
  await act('withdrawal', -46792, 15);
  await act('dividend', 1830, 10, 'EUNA_EQ');
  final runs = [('fx', true, 0, ''), ('trading212', true, 3, ''), ('enablebanking:Demo Bank', true, 12, '')];
  for (final (i, (source, ok, added, msg)) in runs.indexed) {
    await db
        .into(db.syncRuns)
        .insert(
          SyncRunsCompanion.insert(
            source: source,
            startedAt: t.subtract(Duration(minutes: 40 + i)),
            finishedAt: Value(t.subtract(Duration(minutes: 39 + i))),
            ok: Value(ok),
            added: Value(added),
            message: Value(msg),
          ),
        );
  }
}

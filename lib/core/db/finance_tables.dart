import 'package:drift/drift.dart';

/// Tables for the finance hub (schema 9): bank and broker links, synced balances,
/// broker positions and activity, category rules, exchange rates and the sync log.
///
/// Bank transactions are stored in `entries` (with `source` = the provider), so every
/// wallet screen, chart and insight works on them without knowing where they came from.
/// Secrets (keys, tokens) are never stored here; they live in the device's secure storage.

/// One link to an outside source: a bank consent through an aggregator, or a broker API key.
class FinConnections extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// enablebanking, trading212 (later: gocardless, saltedge)
  TextColumn get provider => text()();

  /// The bank or broker as shown to the person: "ABN AMRO", "Trading 212".
  TextColumn get institution => text()();

  /// ISO country of the bank (NL, GR, LT), empty for brokers.
  TextColumn get country => text().withDefault(const Constant(''))();

  /// The provider's id for this link (Enable Banking session id). Not a secret.
  TextColumn get externalId => text().withDefault(const Constant(''))();

  /// When the bank consent runs out; null for API keys that do not expire.
  DateTimeColumn get validUntil => dateTime().nullable()();

  /// active, expired, revoked, error
  TextColumn get status => text().withDefault(const Constant('active'))();
  DateTimeColumn get lastSyncAt => dateTime().nullable()();
  TextColumn get lastError => text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

/// The balance of an account at the end of a day, as the bank or broker reported it.
class BalanceSnapshots extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Account name, as on `accounts` and `entries`.
  TextColumn get account => text()();

  /// yyyy-mm-dd
  TextColumn get day => text()();

  /// In the account's own currency.
  IntColumn get cents => integer()();
  TextColumn get currency => text().withDefault(const Constant('EUR'))();

  @override
  List<Set<Column>> get uniqueKeys => [
    {account, day},
  ];
}

/// "If a transaction matches this, it belongs in that category." Edited by the person;
/// a manual change of category adds one with [fromOverride] set.
class CategoryRules extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// any (description or counterparty), counterparty, iban
  TextColumn get field => text().withDefault(const Constant('any'))();

  /// Case-insensitive text to look for.
  TextColumn get pattern => text()();
  TextColumn get category => text()();

  /// Optional kind to set as well (expense, income, subscription, tax, transfer).
  TextColumn get kind => text().nullable()();

  /// Higher wins when several rules match.
  IntColumn get priority => integer().withDefault(const Constant(0))();
  BoolColumn get fromOverride => boolean().withDefault(const Constant(false))();
}

/// A position held at a broker, as of the last sync.
class BrokerPositions extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get provider => text()();
  TextColumn get ticker => text()();
  TextColumn get isin => text().withDefault(const Constant(''))();
  TextColumn get name => text().withDefault(const Constant(''))();

  /// The instrument's trading currency.
  TextColumn get currency => text().withDefault(const Constant('EUR'))();
  RealColumn get quantity => real()();
  RealColumn get averagePrice => real()();
  RealColumn get currentPrice => real()();

  /// The next four are in the broker account's currency (walletImpact).
  IntColumn get valueCents => integer()();
  IntColumn get costCents => integer()();
  IntColumn get unrealisedCents => integer()();
  IntColumn get fxImpactCents => integer().withDefault(const Constant(0))();
  DateTimeColumn get openedAt => dateTime().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {provider, ticker},
  ];
}

/// What happened in a broker account: buys, sells, dividends, deposits, withdrawals, fees, interest.
class InvestActivity extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get provider => text()();

  /// Stable id from the broker so a sync never adds the same thing twice.
  TextColumn get externalId => text().unique()();

  /// buy, sell, dividend, deposit, withdrawal, fee, interest, transfer, other
  TextColumn get kind => text()();
  DateTimeColumn get date => dateTime()();
  TextColumn get ticker => text().withDefault(const Constant(''))();
  TextColumn get name => text().withDefault(const Constant(''))();
  RealColumn get quantity => real().withDefault(const Constant(0))();
  RealColumn get price => real().withDefault(const Constant(0))();

  /// Signed, in the account currency: money into the account is positive.
  IntColumn get amountCents => integer()();
  TextColumn get currency => text().withDefault(const Constant('EUR'))();
  IntColumn get realisedCents => integer().nullable()();
  IntColumn get feeCents => integer().withDefault(const Constant(0))();
}

/// The broker account's totals at the end of a day; the history behind value-over-time charts.
class PortfolioSnapshots extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get provider => text()();

  /// yyyy-mm-dd
  TextColumn get day => text()();
  TextColumn get currency => text().withDefault(const Constant('EUR'))();
  IntColumn get cashCents => integer()();
  IntColumn get investedValueCents => integer()();
  IntColumn get costCents => integer()();
  IntColumn get unrealisedCents => integer()();
  IntColumn get realisedCents => integer()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {provider, day},
  ];
}

/// ECB reference rates: 1 EUR = [rate] units of [currency]. Each device fetches its own.
class FxRates extends Table {
  /// yyyy-mm-dd
  TextColumn get day => text()();
  TextColumn get currency => text()();
  RealColumn get rate => real()();

  @override
  Set<Column> get primaryKey => {day, currency};
}

/// One run of a finance sync, kept so errors are visible in the app.
class SyncRuns extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// trading212, enablebanking:ABN AMRO, fx, ...
  TextColumn get source => text()();
  DateTimeColumn get startedAt => dateTime()();
  DateTimeColumn get finishedAt => dateTime().nullable()();
  BoolColumn get ok => boolean().withDefault(const Constant(false))();
  IntColumn get added => integer().withDefault(const Constant(0))();
  TextColumn get message => text().withDefault(const Constant(''))();
}

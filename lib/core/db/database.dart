import 'package:drift/drift.dart';

import 'open_db_cli.dart' if (dart.library.ui) 'open_db_flutter.dart';

import '../ai_access.dart' show aiNewInstallKey;
import '../format.dart';
import '../sync/sync_schema.dart';
import '../edition.dart';
import '../finance/booked_match.dart';
import 'my_recurring.dart';
import 'research_tables.dart';

export 'research_tables.dart';
import 'made_tables.dart';

export 'made_tables.dart';
import 'finance_tables.dart';

export 'finance_tables.dart';
import 'deleted_tables.dart';

export 'deleted_tables.dart' show DeletedItems;

export 'my_recurring.dart';

part 'database.g.dart';

class Notes extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get body => text().withDefault(const Constant(''))();
  BoolColumn get pinned => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  /// Card colour as an index into noteColors; 0 is plain.
  IntColumn get color => integer().withDefault(const Constant(0))();

  /// Put away out of the Notes list without deleting it (schema 15). Search still finds it.
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
}

class Todos extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get title => text()();
  TextColumn get details => text().withDefault(const Constant(''))();
  DateTimeColumn get due => dateTime().nullable()();
  BoolColumn get done => boolean().withDefault(const Constant(false))();
  BoolColumn get important => boolean().withDefault(const Constant(false))();
  DateTimeColumn get remindAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get completedAt => dateTime().nullable()();

  /// none, daily, weekdays, weekly, monthly, yearly. Completing a repeating task adds the next one.
  TextColumn get repeat => text().withDefault(const Constant('none'))();

  /// The space (Job, Lab research, University) this task belongs to, if any.
  IntColumn get spaceId => integer().nullable()();

  /// For monthly and yearly repeats: the day of the month the series aims for, so a task on the 31st comes
  /// back on the 31st after a short month instead of staying on the 28th. Null means "the due day".
  IntColumn get repeatDay => integer().nullable()();
}

/// A part of life with its own schedule and saved things: Job, Lab research, University.
class Spaces extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();

  /// Key into spaceIcons.
  TextColumn get icon => text().withDefault(const Constant('folder'))();
  IntColumn get color => integer()();

  /// The calendar that holds this space's schedule.
  IntColumn get calendarId => integer().nullable()();
  IntColumn get position => integer().withDefault(const Constant(0))();
}

/// A daily habit to keep, like reading or the gym.
class Habits extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();

  /// Key into habitIcons.
  TextColumn get icon => text().withDefault(const Constant('check'))();
  IntColumn get color => integer()();

  /// Days it applies to, Monday first: "1111100" is weekdays.
  TextColumn get days => text().withDefault(const Constant('1111111'))();

  /// Reminder time "HH:MM", or empty for none.
  TextColumn get remindAt => text().withDefault(const Constant(''))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  IntColumn get position => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

/// A day a habit was done.
class HabitChecks extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get habitId => integer()();

  /// yyyy-mm-dd
  TextColumn get day => text()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {habitId, day},
  ];
}

/// Something to buy, and the shop it is cheapest at.
class ShoppingItems extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  TextColumn get quantity => text().withDefault(const Constant(''))();

  /// Where to buy it; empty until sorted.
  TextColumn get store => text().withDefault(const Constant(''))();
  TextColumn get category => text().withDefault(const Constant(''))();
  BoolColumn get done => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

/// A bank account or card whose balance Hub keeps track of.
class Accounts extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Matches the account name on entries and recurring payments.
  TextColumn get name => text()();
  IntColumn get color => integer()();

  /// The balance as it stood on [balanceAt]; later entries move it.
  IntColumn get balanceCents => integer().withDefault(const Constant(0))();
  DateTimeColumn get balanceAt => dateTime().nullable()();
  TextColumn get number => text().withDefault(const Constant(''))();
  IntColumn get position => integer().withDefault(const Constant(0))();

  /// Empty for accounts kept by hand; otherwise the provider that syncs this account.
  TextColumn get provider => text().withDefault(const Constant(''))();

  /// The provider's account id (Enable Banking account uid).
  TextColumn get externalId => text().nullable()();
  TextColumn get currency => text().withDefault(const Constant('EUR'))();

  /// current, savings, card, broker
  TextColumn get kind => text().withDefault(const Constant('current'))();
  IntColumn get connectionId => integer().nullable()();
  DateTimeColumn get syncedAt => dateTime().nullable()();
}

/// Something worth keeping in a space: a note, a link or a file on this device.
class SpaceItems extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get spaceId => integer()();

  /// note, link or file
  TextColumn get kind => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get body => text().withDefault(const Constant(''))();
  TextColumn get url => text().withDefault(const Constant(''))();
  BoolColumn get pinned => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

/// One day in the work log: worked, off, holiday, sick or remote.
class WorkDays extends Table {
  /// yyyy-mm-dd
  TextColumn get day => text()();
  TextColumn get status => text()();
  RealColumn get hours => real().nullable()();
  TextColumn get note => text().withDefault(const Constant(''))();

  @override
  Set<Column> get primaryKey => {day};
}

/// An internship (or job) to apply for, and how far it got.
class Applications extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get company => text()();
  TextColumn get role => text().withDefault(const Constant(''))();
  TextColumn get location => text().withDefault(const Constant(''))();
  TextColumn get url => text().withDefault(const Constant(''))();

  /// wishlist, preparing, applied, interview, offer, rejected
  TextColumn get status => text().withDefault(const Constant('wishlist'))();
  DateTimeColumn get deadline => dateTime().nullable()();
  DateTimeColumn get remindAt => dateTime().nullable()();
  DateTimeColumn get appliedAt => dateTime().nullable()();
  TextColumn get notes => text().withDefault(const Constant(''))();
  BoolColumn get favourite => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class SavingsGoals extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  IntColumn get targetCents => integer()();
  DateTimeColumn get deadline => dateTime().nullable()();
  IntColumn get color => integer()();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  /// 'savings' for money kept aside, 'purchase' for something to buy (Wallet > Goals).
  TextColumn get purpose => text().withDefault(const Constant('savings'))();

  /// A key from the purchase icon set, or empty.
  TextColumn get icon => text().withDefault(const Constant(''))();

  /// Where to buy it, or empty.
  TextColumn get link => text().withDefault(const Constant(''))();
  TextColumn get note => text().withDefault(const Constant(''))();

  /// When a purchase goal was bought; the money put aside is then spent.
  DateTimeColumn get doneAt => dateTime().nullable()();
}

/// Money put into (positive) or taken out of (negative) a savings goal.
class SavingsMoves extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get goalId => integer()();
  IntColumn get amountCents => integer()();
  DateTimeColumn get date => dateTime()();
  TextColumn get note => text().withDefault(const Constant(''))();
}

/// One investment position. Prices are per unit in the app currency.
class Holdings extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();

  /// Ticker as Yahoo Finance knows it (VWRL.AS, AAPL, BTC-EUR), or empty.
  TextColumn get symbol => text().withDefault(const Constant(''))();

  /// stock, etf, fund, crypto, bond, other
  TextColumn get kind => text().withDefault(const Constant('etf'))();
  RealColumn get units => real()();
  IntColumn get investedCents => integer()();
  RealColumn get price => real()();
  DateTimeColumn get priceAt => dateTime().nullable()();
  TextColumn get account => text().withDefault(const Constant(''))();
}

class Cities extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  TextColumn get region => text().withDefault(const Constant(''))();
  RealColumn get latitude => real()();
  RealColumn get longitude => real()();
  IntColumn get position => integer().withDefault(const Constant(0))();
}

/// What a wallet entry is. Stored by name.
enum EntryKind { expense, income, subscription, tax, transfer }

/// Money is stored in cents so sums never drift. Amounts are always positive;
/// the kind decides whether money comes in or goes out.
class Entries extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get amountCents => integer()();
  TextColumn get kind => textEnum<EntryKind>()();
  TextColumn get category => text()();
  TextColumn get note => text().withDefault(const Constant(''))();
  TextColumn get account => text().withDefault(const Constant(''))();
  DateTimeColumn get date => dateTime()();
  IntColumn get subscriptionId => integer().nullable()();
  TextColumn get importKey => text().nullable().unique()();

  /// Currency the bank booked it in; [amountCents] is in the wallet's (converted with ECB rates, wallet_currency.dart).
  TextColumn get currency => text().withDefault(const Constant('EUR'))();

  /// The amount in [currency] when that is not the wallet's.
  IntColumn get originalCents => integer().nullable()();

  /// Who paid or was paid, as the bank reports it.
  TextColumn get counterparty => text().withDefault(const Constant(''))();

  /// manual, csv, or the provider that synced it (enablebanking, trading212).
  TextColumn get source => text().withDefault(const Constant('manual'))();

  /// Set when the person picked the category by hand; rules then leave it alone.
  BoolColumn get categoryLocked => boolean().withDefault(const Constant(false))();

  /// Whether this is money moving between the person's own accounts: null lets Ember decide,
  /// 'own' and 'not' are the person's own choice, 'iban' means the bank named one of their own
  /// accounts as the other side. See lib/core/finance/own_transfers.dart.
  TextColumn get transferMark => text().nullable()();
}

/// Recurring payments (Netflix, rent, insurance) and recurring income.
class Subscriptions extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  IntColumn get amountCents => integer()();
  TextColumn get kind => textEnum<EntryKind>()();
  TextColumn get category => text()();
  TextColumn get account => text().withDefault(const Constant(''))();

  /// Billing period in months: 1 monthly, 3 quarterly, 12 yearly.
  IntColumn get periodMonths => integer().withDefault(const Constant(1))();
  DateTimeColumn get nextDate => dateTime()();
  BoolColumn get active => boolean().withDefault(const Constant(true))();
}

class Calendars extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  IntColumn get color => integer()();
  BoolColumn get visible => boolean().withDefault(const Constant(true))();

  /// Set for read-only calendars subscribed from an .ics link.
  TextColumn get icsUrl => text().nullable()();
  DateTimeColumn get syncedAt => dateTime().nullable()();

  /// Set for a calendar of this phone (Google, Outlook): which one it is. See phone_calendars.dart.
  TextColumn get phone => text().nullable()();

  /// Its events that were on the phone the last time, so one that is missing here is known to be deleted.
  TextColumn get phoneKnown => text().nullable()();
}

class Events extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get calendarId => integer().references(Calendars, #id)();
  TextColumn get title => text()();
  TextColumn get location => text().withDefault(const Constant(''))();
  TextColumn get notes => text().withDefault(const Constant(''))();
  DateTimeColumn get start => dateTime()();
  DateTimeColumn get end => dateTime()();
  BoolColumn get allDay => boolean().withDefault(const Constant(false))();

  /// none, daily, weekly, biweekly, monthly, yearly, or custom, which [rule] then describes.
  TextColumn get repeat => text().withDefault(const Constant('none'))();

  /// An RRULE for a custom repeat; for the others only when they end (UNTIL or COUNT).
  TextColumn get rule => text().nullable()();

  /// Dates taken out of the series, because they were deleted or became an event of their own.
  TextColumn get skips => text().nullable()();

  /// Minutes before start; null means no reminder.
  IntColumn get remindMinutes => integer().nullable()();

  /// A second reminder.
  IntColumn get remindAgain => integer().nullable()();

  /// Its own colour instead of its calendar's.
  IntColumn get color => integer().nullable()();

  /// UID from the feed for subscribed events, or "phone:…" for events that are also in a calendar of this phone.
  TextColumn get uid => text().nullable()();

  /// What it looked like here and on the phone when they last agreed.
  TextColumn get phoneBase => text().nullable()();
}

/// Whether an event can only be looked at: it comes from a link, or the phone says it belongs to someone else.
extension EventSource on Event {
  bool get fixed => uid != null && (!uid!.startsWith('phone:') || uid!.endsWith('!'));
}

extension CalendarSource on Calendar {
  bool get onPhone => phone != null;

  /// Can only be looked at: subscribed by a link, or one like holidays on the phone.
  bool get fixed => icsUrl != null || (phone?.contains('"write":false') ?? false);
}

class Budgets extends Table {
  TextColumn get category => text()();
  IntColumn get monthlyCents => integer()();

  @override
  Set<Column> get primaryKey => {category};
}

/// A mail account. The password lives in the OS keystore, not here.
class MailboxAccounts extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// gmail, proton, outlook or imap
  TextColumn get provider => text()();
  TextColumn get name => text()();
  TextColumn get email => text()();
  TextColumn get imapHost => text()();
  IntColumn get imapPort => integer()();

  /// ssl or starttls
  TextColumn get imapSecurity => text()();
  TextColumn get smtpHost => text()();
  IntColumn get smtpPort => integer()();
  TextColumn get smtpSecurity => text()();
  IntColumn get color => integer()();

  /// Proton Bridge uses a self-signed certificate on the local machine.
  BoolColumn get allowSelfSigned => boolean().withDefault(const Constant(false))();
}

class Settings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(
  tables: [
    Notes,
    Todos,
    Cities,
    Entries,
    Subscriptions,
    Budgets,
    Calendars,
    Events,
    MailboxAccounts,
    Settings,
    Spaces,
    SpaceItems,
    SavingsGoals,
    SavingsMoves,
    Holdings,
    WorkDays,
    Applications,
    Accounts,
    ShoppingItems,
    Habits,
    HabitChecks,
    ResearchItems,
    ResearchMeta,
    FinConnections,
    BalanceSnapshots,
    CategoryRules,
    BrokerPositions,
    InvestActivity,
    PortfolioSnapshots,
    FxRates,
    SyncRuns,
    MadeApps,
    MadeVersions,
    MadeData,
    DeletedItems,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? openDefaultDb('hub'));

  /// Optional hook invoked right before [onUpgrade] alters the schema so the Flutter app can
  /// snapshot the database before any migration runs (without coupling database.dart to Flutter plugins).
  static Future<void> Function(AppDatabase db, int from, int to)? onBeforeUpgrade;

  /// Off in the background sync: only the opened app, which keeps a safety copy first, changes an older database.
  static bool mayUpgrade = true;

  /// Whether a new database is marked as a new install, where the AI may read nothing until the owner chose. Tests
  /// switch it off to stand for the devices that had Ember before.
  static bool marksNewInstall = true;

  /// Whether a new database begins with what installs before the launch began with: Amsterdam, three calendars, Job
  /// and University, and three bank cards. A new install now begins with one calendar, and the first start adds what
  /// the person picked (first_start.dart). Tests that need rows to work with turn it on; the app never does.
  static bool oldStarterRows = false;

  @override
  int get schemaVersion => 16;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      // First of all, so a start that breaks off here can't make a new install look like an old one.
      if (marksNewInstall) await writeSetting(aiNewInstallKey, 'on');
      if (oldStarterRows) {
        await into(cities).insert(
          CitiesCompanion.insert(
            name: 'Amsterdam',
            region: const Value('North Holland, Netherlands'),
            latitude: 52.37403,
            longitude: 4.88969,
          ),
        );
      }
      await batch(
        (b) => b.insertAll(calendars, [
          CalendarsCompanion.insert(name: 'Personal', color: 0xFF3A78C9),
          if (oldStarterRows) ...[
            CalendarsCompanion.insert(name: 'Work', color: 0xFF1F7A5A),
            CalendarsCompanion.insert(name: 'Study', color: 0xFFC0563F),
          ],
        ]),
      );
      if (oldStarterRows) {
        await _seedSpaces();
        await _seedAccounts();
      }
      await restoreRecurring();
      await restoreTasks();
      await _installSync();
      await _fixSpaceGids();
      await _keepDeleted();
    },
    onUpgrade: (m, from, to) async {
      if (!AppDatabase.mayUpgrade) throw StateError('Ember has to be opened once after an update');
      final hook = AppDatabase.onBeforeUpgrade;
      if (hook != null) {
        try {
          await hook(this, from, to);
        } catch (_) {}
      }
      if (from < 2) await m.createTable(mailboxAccounts);
      if (from < 3) {
        await m.addColumn(calendars, calendars.icsUrl);
        await m.addColumn(calendars, calendars.syncedAt);
        await m.addColumn(events, events.uid);
      }
      if (from < 4) {
        await _installSync(
          only: syncedTables
              .where(
                (t) =>
                    !spaceTables.contains(t) &&
                    !researchTables.contains(t) &&
                    !financeTables.contains(t) &&
                    !madeTables.contains(t),
              )
              .toList(),
        );
      }
      if (from < 5) {
        await m.addColumn(todos, todos.repeat);
        await m.addColumn(todos, todos.spaceId);
        await m.addColumn(notes, notes.color);
        for (final TableInfo t in [
          spaces,
          spaceItems,
          savingsGoals,
          savingsMoves,
          holdings,
          workDays,
          applications,
          accounts,
          shoppingItems,
        ]) {
          await m.createTable(t);
        }
        await _seedSpaces();
        await _seedAccounts();
        await restoreRecurring();
        for (final sql in syncInstallStatements(only: spaceTables)) {
          await customStatement(sql);
        }
        await _fixSpaceGids();
      }
      if (from < 6) {
        await m.createTable(habits);
        await m.createTable(habitChecks);
        for (final sql in syncInstallStatements(only: habitTables)) {
          await customStatement(sql);
        }
      }
      if (from < 7) {
        // A database older than 5 made savings_goals above with these columns already.
        await _addMissingColumns(m, savingsGoals, [
          savingsGoals.purpose,
          savingsGoals.icon,
          savingsGoals.link,
          savingsGoals.note,
          savingsGoals.doneAt,
        ]);
      }
      if (from < 8) await _addMissingColumns(m, todos, [todos.repeatDay]);
      if (from < 9) {
        await _addMissingColumns(m, entries, [
          entries.currency,
          entries.originalCents,
          entries.counterparty,
          entries.source,
          entries.categoryLocked,
        ]);
        await _addMissingColumns(m, accounts, [
          accounts.provider,
          accounts.externalId,
          accounts.currency,
          accounts.kind,
          accounts.connectionId,
          accounts.syncedAt,
        ]);
        for (final TableInfo t in [
          finConnections,
          balanceSnapshots,
          categoryRules,
          brokerPositions,
          investActivity,
          portfolioSnapshots,
          fxRates,
          syncRuns,
        ]) {
          await m.createTable(t);
        }
        for (final sql in syncInstallStatements(only: financeTables)) {
          await customStatement(sql);
        }
      }
      if (from < 10) await _ensureTables(m, [researchItems, researchMeta]);
      if (from < 11) await _addMissingColumns(m, entries, [entries.transferMark]);
      if (from < 12) await _ensureTables(m, [madeApps, madeVersions, madeData]);
      if (from < 13) {
        await _addMissingColumns(m, events, [events.rule, events.skips, events.remindAgain, events.color]);
      }
      if (from < 14) {
        await _addMissingColumns(m, calendars, [calendars.phone, calendars.phoneKnown]);
        await _addMissingColumns(m, events, [events.phoneBase]);
      }
      if (from < 15) await _addMissingColumns(m, notes, [notes.archived]);
      if (from < 16) await m.createTable(deletedItems);
      // Last, and after every upgrade: these name the columns of each table as they are now.
      await _keepDeleted();
    },
    beforeOpen: (details) async {
      // Sync triggers assume this stays off (it is SQLite's default).
      await customStatement('PRAGMA recursive_triggers = OFF');
      // Lookups the app makes all the time: a month of money, a calendar's events, a week of events. Indexes
      // change no table, so they need no new schema version and an older build still opens the file.
      for (final sql in speedIndexes) {
        await customStatement(sql);
      }
      await _renewSyncTriggers();
    },
  );

  /// Gives a database from an older build today's sync triggers (sync_schema.dart). They are no part of the schema
  /// and no row changes, so an older build still opens the file and nothing counts as edited.
  Future<void> _renewSyncTriggers() async {
    try {
      final have = {
        for (final r in await customSelect("SELECT name, sql FROM sqlite_master WHERE type = 'trigger'").get())
          r.read<String>('name'): r.read<String>('sql'),
      };
      final renew = {
        for (final t in syncedTables)
          for (final MapEntry(key: name, value: sql) in syncTriggers(t).entries)
            if (have.containsKey(name) && have[name] != sql) name: sql,
      };
      if (renew.isEmpty) return;
      await transaction(() async {
        for (final MapEntry(key: name, value: sql) in renew.entries) {
          await customStatement('DROP TRIGGER $name');
          await customStatement(sql);
        }
      });
    } catch (_) {
      // The old ones still work; the next start tries again.
    }
  }

  /// Makes every delete leave a copy in [deletedItems] (see deleted_tables.dart).
  Future<void> _keepDeleted() async {
    final columns = {
      for (final t in deletedLabels.keys)
        t: [for (final c in await customSelect('PRAGMA table_info("$t")').get()) c.read<String>('name')],
    };
    for (final sql in deletedItemsTriggers(columns)) {
      await customStatement(sql);
    }
  }

  /// Adds synced tables (research in schema 10, made apps in 12). Safe to run twice, so it works whichever
  /// order this and other schema steps were merged in.
  Future<void> _ensureTables(Migrator m, List<TableInfo> tables) async {
    final have = {
      for (final r in await customSelect("SELECT name FROM sqlite_master WHERE type = 'table'").get())
        r.read<String>('name'),
    };
    final added = <String>[];
    for (final t in tables) {
      if (have.contains(t.actualTableName)) continue;
      await m.createTable(t);
      added.add(t.actualTableName);
    }
    if (added.isEmpty) return;
    for (final sql in syncInstallStatements(only: added)) {
      await customStatement(sql);
    }
  }

  Future<void> _addMissingColumns(Migrator m, TableInfo table, List<GeneratedColumn> columns) async {
    final have = {
      for (final c in await customSelect('PRAGMA table_info("${table.actualTableName}")').get()) c.read<String>('name'),
    };
    for (final c in columns) {
      if (!have.contains(c.name)) await m.addColumn(table, c);
    }
  }

  static const speedIndexes = [
    'CREATE INDEX IF NOT EXISTS entries_date ON entries (date)',
    'CREATE INDEX IF NOT EXISTS events_calendar ON events (calendar_id)',
    'CREATE INDEX IF NOT EXISTS events_start ON events (start)',
  ];

  /// Tables added in version 9 that sync (fx_rates stays per device).
  static const financeTables = [
    'fin_connections',
    'balance_snapshots',
    'category_rules',
    'broker_positions',
    'invest_activity',
    'portfolio_snapshots',
    'sync_runs',
  ];

  /// Tables added in version 6 that sync.
  static const habitTables = ['habits', 'habit_checks'];

  /// Tables added in version 5 that sync.
  static const spaceTables = [
    'spaces',
    'space_items',
    'savings_goals',
    'savings_moves',
    'holdings',
    'work_days',
    'applications',
    'accounts',
    'shopping_items',
  ];

  /// Job, Lab research and University, each tied to its own calendar.
  Future<void> _seedSpaces() async {
    Future<int> calendarNamed(String name, int color) async {
      final existing = await (select(
        calendars,
      )..where((c) => c.name.equals(name) & c.icsUrl.isNull())).getSingleOrNull();
      return existing?.id ?? into(calendars).insert(CalendarsCompanion.insert(name: name, color: color));
    }

    final work = await calendarNamed('Work', 0xFF1F7A5A);
    // The public build has no Lab.
    final lab = personalEdition ? await calendarNamed('Lab', 0xFF7A5BC0) : null;
    final study = await calendarNamed('Study', 0xFFC0563F);
    await batch(
      (b) => b.insertAll(spaces, [
        SpacesCompanion.insert(
          name: 'Job',
          icon: const Value('work'),
          color: 0xFF1F7A5A,
          calendarId: Value(work),
          position: const Value(0),
        ),
        if (lab != null)
          SpacesCompanion.insert(
            name: 'Lab research',
            icon: const Value('science'),
            color: 0xFF7A5BC0,
            calendarId: Value(lab),
            position: const Value(1),
          ),
        SpacesCompanion.insert(
          name: 'University',
          icon: const Value('school'),
          color: 0xFFC0563F,
          calendarId: Value(study),
          position: const Value(2),
        ),
      ]),
    );
  }

  /// The ready-made spaces someone picked at the first start, or set up again later: Job with a Work calendar and
  /// University with a Study one. One that is there already is left alone.
  ///
  /// They get the ids every install shares, so two devices merge them. An id that was deleted before is not used
  /// again: the space would then be taken for the deleted one on another device.
  Future<void> addReadySpaces({bool job = false, bool university = false}) => transaction(() async {
    for (final (on, name, icon, color, gid, calName, calGid) in [
      (job, 'Job', 'work', 0xFF1F7A5A, 'seed-job', 'Work', 'seed-work'),
      (university, 'University', 'school', 0xFFC0563F, 'seed-uni', 'Study', 'seed-study'),
    ]) {
      if (!on) continue;
      final all = await select(spaces).get();
      final has = await customSelect('SELECT 1 FROM spaces WHERE gid = ?', variables: [Variable.withString(gid)]).get();
      if (has.isNotEmpty || all.any((s) => s.name == name)) continue;
      final cal = await (select(
        calendars,
      )..where((c) => c.name.equals(calName) & c.icsUrl.isNull() & c.phone.isNull())).get();
      final calId =
          cal.firstOrNull?.id ?? await into(calendars).insert(CalendarsCompanion.insert(name: calName, color: color));
      if (cal.isEmpty) await _shareId('calendars', calId, calGid);
      final id = await into(spaces).insert(
        SpacesCompanion.insert(
          name: name,
          icon: Value(icon),
          color: color,
          calendarId: Value(calId),
          position: Value(all.length),
        ),
      );
      await _shareId('spaces', id, gid);
    }
  });

  Future<void> _shareId(String table, int id, String gid) async {
    final taken = await customSelect(
      'SELECT gid FROM sync_tombstones WHERE gid = ?1 UNION ALL SELECT gid FROM "$table" WHERE gid = ?1',
      variables: [Variable.withString(gid)],
    ).get();
    if (taken.isNotEmpty) return;
    // As old as what every install began with, so a rename on another device wins (see [_asOld]).
    await _asOld(() => customStatement('UPDATE "$table" SET gid = ?, modified = 1 WHERE id = ?', [gid, id]));
  }

  /// The three cards: ABN AMRO, Revolut and Eurobank.
  Future<void> _seedAccounts() async {
    if ((await select(accounts).get()).isNotEmpty) return;
    await batch(
      (b) => b.insertAll(accounts, [
        AccountsCompanion.insert(name: 'ABN AMRO', color: 0xFF00716B, position: const Value(0)),
        AccountsCompanion.insert(name: 'Revolut', color: 0xFF2F55D4, position: const Value(1)),
        AccountsCompanion.insert(name: 'Eurobank', color: 0xFFB3122E, position: const Value(2)),
      ]),
    );
  }

  /// The owner's usual monthly payments and income (my_recurring.dart). Adds the ones missing (by name)
  /// and leaves any that are already there alone. Returns how many it added.
  Future<int> restoreRecurring({DateTime? now}) async {
    final today = dateOnly(now ?? DateTime.now());
    final have = {for (final s in await select(subscriptions).get()) s.name.trim().toLowerCase()};
    var added = 0;
    for (final r in myRecurring) {
      if (have.contains(r.name.toLowerCase())) continue;
      // Move the first date on to the next one still ahead.
      var next = r.next;
      while (next.isBefore(today)) {
        next = addMonths(next, 1);
      }
      await into(subscriptions).insert(
        SubscriptionsCompanion.insert(
          name: r.name,
          amountCents: r.cents,
          kind: r.kind,
          category: r.category,
          nextDate: next,
        ),
      );
      added++;
    }
    return added;
  }

  /// The owner's open tasks (my_recurring.dart). Adds the ones missing (by title). Returns how many it added.
  Future<int> restoreTasks() async {
    final have = {for (final t in await select(todos).get()) t.title.trim().toLowerCase()};
    var added = 0;
    for (final title in myTasks) {
      if (have.contains(title.toLowerCase())) continue;
      await into(todos).insert(TodosCompanion.insert(title: title));
      added++;
    }
    return added;
  }

  /// Runs [job] without the sync triggers taking its writes for the person's own. What a new install starts with has
  /// to count as older than anything on another device: joining one would otherwise put the balance of every account
  /// back to 0 there, and calendars renamed or deleted long ago back to how they came.
  Future<void> _asOld(Future<void> Function() job) => transaction(() async {
    await customStatement('UPDATE sync_state SET applying = 1 WHERE id = 1');
    await job();
    await customStatement('UPDATE sync_state SET applying = 0 WHERE id = 1');
  });

  /// Starter spaces and the Lab calendar get fixed ids so devices merge them.
  Future<void> _fixSpaceGids() => _asOld(() async {
    for (final (name, gid) in [('Job', 'seed-job'), ('Lab research', 'seed-lab'), ('University', 'seed-uni')]) {
      await customStatement('UPDATE spaces SET gid = ?, modified = 1 WHERE name = ? AND id <= 3', [gid, name]);
    }
    for (final (name, gid) in [('ABN AMRO', 'seed-abn'), ('Revolut', 'seed-revolut'), ('Eurobank', 'seed-eurobank')]) {
      await customStatement('UPDATE accounts SET gid = ?, modified = 1 WHERE name = ? AND id <= 3', [gid, name]);
    }
    await customStatement(
      "UPDATE calendars SET gid = 'seed-lab-cal', modified = 1 WHERE name = 'Lab' AND ics_url IS NULL "
      "AND id = (SELECT min(id) FROM calendars WHERE name = 'Lab' AND ics_url IS NULL)",
    );
  });

  Future<void> _installSync({List<String>? only}) async {
    for (final sql in syncInstallStatements(only: only)) {
      await customStatement(sql);
    }
    // The rows every install starts with get fixed ids, so two devices merge
    // them instead of each showing the other's copy.
    await _asOld(() async {
      await customStatement(
        "UPDATE cities SET gid = 'seed-amsterdam', modified = 1 WHERE id = 1 AND name = 'Amsterdam'",
      );
      for (final (id, name) in [(1, 'Personal'), (2, 'Work'), (3, 'Study')]) {
        await customStatement(
          "UPDATE calendars SET gid = 'seed-${name.toLowerCase()}', modified = 1 WHERE id = ? AND name = ?",
          [id, name],
        );
      }
    });
  }

  /// Puts [row] back for Undo as the same thing it was, whether it was deleted or is still there. It keeps its sync id:
  /// under a new one, another device would show it twice, or not know it as the one a split or a file belongs to.
  Future<void> _putBack<T extends Table, D>(TableInfo<T, D> table, int id, Insertable<D> row) => transaction(() async {
    final t = table.actualTableName;
    final known = await customSelect(
      'SELECT gid FROM (SELECT gid, 1 AS here, 0 AS n FROM "$t" WHERE id = ?1 UNION ALL '
      'SELECT gid, 0, id FROM deleted_items WHERE tbl = ?2 AND row_number = ?1) ORDER BY here DESC, n DESC LIMIT 1',
      variables: [Variable.withInt(id), Variable.withString(t)],
    ).getSingleOrNull();
    await into(table).insert(row, mode: InsertMode.insertOrReplace);
    final gid = known?.read<String?>('gid');
    if (gid == null) return;
    // In this order: coming back then counts as newer than the deletion, whatever clock that was written with.
    await customStatement('UPDATE OR IGNORE "$t" SET gid = ? WHERE id = ?', [gid, id]);
    await customStatement('DELETE FROM sync_tombstones WHERE gid = ?', [gid]);
    await customStatement('DELETE FROM deleted_items WHERE tbl = ? AND gid = ?', [t, gid]);
  });

  // Notes

  /// Notes in the list ([archived] false, the default), only archived ones (true), or all of them (null).
  Stream<List<Note>> watchNotes({String query = '', bool? archived = false}) {
    final q = select(notes)..orderBy([(n) => OrderingTerm.desc(n.pinned), (n) => OrderingTerm.desc(n.updatedAt)]);
    if (archived != null) q.where((n) => n.archived.equals(archived));
    final trimmed = query.trim();
    if (trimmed.isNotEmpty) {
      final pattern = '%$trimmed%';
      q.where((n) => n.title.like(pattern) | n.body.like(pattern));
    }
    return q.watch();
  }

  Future<void> setNoteColor(int id, int color) =>
      (update(notes)..where((n) => n.id.equals(id))).write(NotesCompanion(color: Value(color)));

  Future<int> saveNote({int? id, required String title, required String body}) {
    final now = DateTime.now();
    if (id == null) {
      return into(notes).insert(
        NotesCompanion.insert(title: Value(title), body: Value(body), createdAt: Value(now), updatedAt: Value(now)),
      );
    }
    return (update(notes)..where((n) => n.id.equals(id)))
        .write(NotesCompanion(title: Value(title), body: Value(body), updatedAt: Value(now)))
        .then((_) => id);
  }

  Future<void> setNotePinned(int id, bool pinned) =>
      (update(notes)..where((n) => n.id.equals(id))).write(NotesCompanion(pinned: Value(pinned)));

  /// Archiving is not an edit: the note keeps its "edited" time and its place when it comes back.
  Future<void> setNoteArchived(int id, bool archived) =>
      (update(notes)..where((n) => n.id.equals(id))).write(NotesCompanion(archived: Value(archived)));

  Future<void> deleteNote(int id) => (delete(notes)..where((n) => n.id.equals(id))).go();

  Future<void> restoreNote(Note note) => _putBack(notes, note.id, note);

  // To-do

  /// Open tasks due in [from, to).
  Stream<List<Todo>> watchTodosDue(DateTime from, DateTime to) =>
      (select(todos)
            ..where((t) => t.done.equals(false) & t.due.isBiggerOrEqualValue(from) & t.due.isSmallerThanValue(to))
            ..orderBy([
              (t) => OrderingTerm(expression: t.remindAt, nulls: NullsOrder.last),
              (t) => OrderingTerm.asc(t.id),
            ]))
          .watch();

  Stream<List<Todo>> watchTodos() =>
      (select(todos)..orderBy([
            (t) => OrderingTerm.asc(t.done),
            (t) => OrderingTerm(expression: t.due, nulls: NullsOrder.last),
            (t) => OrderingTerm.desc(t.important),
            (t) => OrderingTerm.desc(t.createdAt),
          ]))
          .watch();

  Future<int> addTodo(
    String title, {
    DateTime? due,
    DateTime? remindAt,
    bool important = false,
    String repeat = 'none',
    int? spaceId,
    String details = '',
  }) => into(todos).insert(
    TodosCompanion.insert(
      title: title,
      details: Value(details),
      due: Value(due),
      remindAt: Value(remindAt),
      important: Value(important),
      repeat: Value(repeat),
      spaceId: Value(spaceId),
    ),
  );

  Future<Todo?> todoById(int id) => (select(todos)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> updateTodo(Todo todo) => update(todos).replace(todo);

  /// Ticks a task off. A repeating task gets its next copy, moved on by one period.
  /// Its steps ("- [x] milk" in the details, see apps/todo/todo_steps.dart) are all open again in that copy.
  /// Unticking it again takes that copy away, so ticking twice never leaves two.
  Future<void> setTodoDone(int id, bool done) => transaction(() async {
    final t = await todoById(id);
    if (t == null || t.done == done) return;
    await (update(todos)..where((t) => t.id.equals(id))).write(
      TodosCompanion(done: Value(done), completedAt: Value(done ? DateTime.now() : null)),
    );
    if (t.repeat == 'none') return;
    // The copy a tick makes, or made. It has to match to the minute: "Gym" on Mondays and "Gym" on Thursdays, or
    // pills at 8:00 and at 20:00, are tasks of their own that only share a title.
    final (due, remindAt, anchor) = _nextCopy(t, dateOnly(done ? DateTime.now() : t.completedAt ?? DateTime.now()));
    final made =
        (await (select(todos)..where(
                  (x) =>
                      x.id.isNotValue(id) &
                      x.done.equals(false) &
                      x.title.equals(t.title) &
                      x.repeat.equals(t.repeat) &
                      (t.spaceId == null ? x.spaceId.isNull() : x.spaceId.equals(t.spaceId!)),
                ))
                .get())
            .where((x) => x.due == due && x.remindAt == remindAt)
            .firstOrNull;
    if (!done) {
      if (made != null) await deleteTodo(made.id);
      return;
    }
    if (made != null) return;
    await into(todos).insert(
      TodosCompanion.insert(
        title: t.title,
        details: Value(t.details.replaceAllMapped(RegExp(r'^(\s*[-*] \[)[xX]\]', multiLine: true), (m) => '${m[1]} ]')),
        important: Value(t.important),
        repeat: Value(t.repeat),
        spaceId: Value(t.spaceId),
        repeatDay: Value(t.repeat == 'monthly' || t.repeat == 'yearly' ? anchor : null),
        due: Value(due),
        remindAt: Value(remindAt),
      ),
    );
  });

  /// When a repeating task comes back after it is ticked off on [today]: its date, its reminder, and the day of the
  /// month the series aims for.
  static (DateTime?, DateTime?, int) _nextCopy(Todo t, DateTime today) {
    final base = t.due ?? t.remindAt ?? dateOnly(t.createdAt);
    // Kept from the first copy, so short months don't pull it back.
    final anchor = t.repeatDay ?? base.day;
    var next = nextRepeat(base, t.repeat, anchorDay: anchor);
    // Catch up if the task was finished late, so the next one is not already overdue.
    while (dateOnly(next).isBefore(today)) {
      next = nextRepeat(next, t.repeat, anchorDay: anchor);
    }
    // Whole days, so a reminder keeps its clock time across a summer time change.
    final shift = daysBetween(base, next);
    return (
      t.due == null && t.remindAt != null ? null : dateOnly(next),
      t.remindAt == null ? null : addDays(t.remindAt!, shift),
      anchor,
    );
  }

  Future<void> deleteTodo(int id) => (delete(todos)..where((t) => t.id.equals(id))).go();

  Future<void> restoreTodo(Todo todo) => _putBack(todos, todo.id, todo);

  Future<int> clearCompletedTodos() => (delete(todos)..where((t) => t.done.equals(true))).go();

  // Weather cities

  Stream<List<City>> watchCities() =>
      (select(cities)..orderBy([(c) => OrderingTerm.asc(c.position), (c) => OrderingTerm.asc(c.id)])).watch();

  Future<void> addCity(String name, String region, double lat, double lon) async {
    final count = await cities.count().getSingle();
    await into(cities).insert(
      CitiesCompanion.insert(name: name, region: Value(region), latitude: lat, longitude: lon, position: Value(count)),
    );
  }

  Future<void> updateCity(City c) => update(cities).replace(c);

  Future<void> deleteCity(int id) => (delete(cities)..where((c) => c.id.equals(id))).go();

  /// Puts a removed city back where it was, for Undo.
  Future<void> restoreCity(City c) => _putBack(cities, c.id, c);

  Future<void> reorderCities(List<City> ordered) => batch((b) {
    for (var i = 0; i < ordered.length; i++) {
      b.update(cities, CitiesCompanion(position: Value(i)), where: (c) => c.id.equals(ordered[i].id));
    }
  });

  // Finance

  Stream<List<Entry>> watchEntries(DateTime from, DateTime to) =>
      (select(entries)
            ..where((e) => e.date.isBiggerOrEqualValue(from) & e.date.isSmallerThanValue(to))
            ..orderBy([(e) => OrderingTerm.desc(e.date), (e) => OrderingTerm.desc(e.id)]))
          .watch();

  Stream<List<Entry>> watchAllEntries() =>
      (select(entries)..orderBy([(e) => OrderingTerm.desc(e.date), (e) => OrderingTerm.desc(e.id)])).watch();

  Future<List<Entry>> entriesFrom(DateTime from) =>
      (select(entries)..where((e) => e.date.isBiggerOrEqualValue(from))).get();

  Future<int> addEntry(EntriesCompanion entry) => into(entries).insert(entry);

  Future<void> updateEntry(Entry entry) => update(entries).replace(entry);

  Future<void> deleteEntry(int id) => (delete(entries)..where((e) => e.id.equals(id))).go();

  Future<void> restoreEntry(Entry entry) => _putBack(entries, entry.id, entry);

  /// Adds [rows], leaving out any whose import key is already there. Returns how many were added.
  Future<int> insertEntries(List<EntriesCompanion> rows) => transaction(() async {
    Future<int> count() async => (await customSelect('SELECT COUNT(*) AS n FROM entries').getSingle()).read<int>('n');
    final before = await count();
    await batch((b) => b.insertAll(entries, rows, mode: InsertMode.insertOrIgnore));
    return await count() - before;
  });

  Stream<List<Budget>> watchBudgets() => select(budgets).watch();

  Future<void> setBudget(String category, int? monthlyCents) {
    if (monthlyCents == null || monthlyCents <= 0) {
      return (delete(budgets)..where((b) => b.category.equals(category))).go();
    }
    return into(budgets)
        .insertOnConflictUpdate(BudgetsCompanion.insert(category: category, monthlyCents: monthlyCents));
  }

  Stream<List<Subscription>> watchSubscriptions() => (select(
    subscriptions,
  )..orderBy([(s) => OrderingTerm.desc(s.active), (s) => OrderingTerm.asc(s.nextDate)])).watch();

  Future<int> saveSubscription(SubscriptionsCompanion s) => into(subscriptions).insertOnConflictUpdate(s);

  Future<void> deleteSubscription(int id) => (delete(subscriptions)..where((s) => s.id.equals(id))).go();

  /// Books every subscription payment that has come due, then moves its next
  /// date forward. Safe to call on every app start.
  Future<int> bookDueSubscriptions({DateTime? now}) async {
    final today = now ?? DateTime.now();
    var booked = 0;
    await transaction(() async {
      final due = await (select(
        subscriptions,
      )..where((s) => s.active.equals(true) & s.nextDate.isSmallerOrEqualValue(today))).get();
      for (final s in due) {
        // Keyed by the subscription's global id so two synced devices book a payment once.
        final gidRow = await customSelect(
          'SELECT gid FROM subscriptions WHERE id = ?',
          variables: [Variable.withInt(s.id)],
        ).getSingleOrNull();
        final key = gidRow?.read<String?>('gid') ?? '${s.id}';
        var next = s.nextDate;
        final anchor = await _anchorDay('sub:$key:', next, s.periodMonths);
        // Cap catch-up so a years-old start date can't flood the wallet.
        for (var i = 0; i < 36 && !next.isAfter(today); i++) {
          if (await _bankHasIt(s, next)) {
            next = _nextBooking(next, s.periodMonths, anchor);
            continue;
          }
          await into(entries).insert(
            EntriesCompanion.insert(
              amountCents: s.amountCents,
              kind: s.kind,
              category: s.category,
              note: Value(s.name),
              account: Value(s.account),
              date: next,
              subscriptionId: Value(s.id),
              // The day, not the clock time, so a date picked again in the editor cannot book it twice.
              importKey: Value('sub:$key:${dateOnly(next).toIso8601String()}'),
            ),
            mode: InsertMode.insertOrIgnore,
          );
          booked++;
          next = _nextBooking(next, s.periodMonths, anchor);
        }
        await (update(
          subscriptions,
        )..where((x) => x.id.equals(s.id))).write(SubscriptionsCompanion(nextDate: Value(next)));
      }
    });
    return booked;
  }

  static DateTime _nextBooking(DateTime d, int months, int anchor) {
    final n = addMonths(d, months);
    final last = DateTime(n.year, n.month + 1, 0).day;
    return DateTime(n.year, n.month, anchor > last ? last : anchor, n.hour, n.minute);
  }

  /// The day of the month a recurring payment really belongs on. A payment on the 31st sits on the 28th in February;
  /// the ones booked before (their import keys start with [prefix]) tell that it goes back to the 31st.
  Future<int> _anchorDay(String prefix, DateTime next, int months) async {
    bool isLast(DateTime d) => d.day == DateTime(d.year, d.month + 1, 0).day;
    if (!isLast(next)) return next.day;
    final rows = await customSelect(
      'SELECT import_key AS k FROM entries WHERE substr(import_key, 1, ?1) = ?2 ORDER BY import_key DESC LIMIT 24',
      variables: [Variable.withInt(prefix.length), Variable.withString(prefix)],
    ).get();
    var anchor = next.day;
    var at = next;
    for (final r in rows) {
      final day = DateTime.tryParse(r.read<String>('k').substring(prefix.length));
      if (day == null || !day.isBefore(dateOnly(at))) continue;
      final due = addMonths(day, months);
      if (due.year != at.year || due.month != at.month || !isLast(day) && due.day != at.day) break;
      if (day.day > anchor) anchor = day.day;
      if (!isLast(day)) break;
      at = day;
    }
    return anchor;
  }

  /// Whether the bank already brought the payment of [s] planned for [day]; then it is marked as belonging to [s]
  /// instead of being booked a second time.
  Future<bool> _bankHasIt(Subscription s, DateTime day) async {
    if (s.account.isEmpty) return false;
    final from = dateOnly(day);
    final near =
        await (select(entries)..where(
              (e) =>
                  e.source.equals('enablebanking') &
                  e.account.equals(s.account) &
                  (e.subscriptionId.isNull() | e.subscriptionId.equals(s.id)) &
                  e.date.isBiggerOrEqualValue(addDays(from, -bookedDaysApart)) &
                  e.date.isSmallerThanValue(addDays(from, bookedDaysApart + 1)),
            ))
            .get();
    for (final e in near) {
      if ((e.kind == EntryKind.income) != (s.kind == EntryKind.income)) continue;
      if (!isBookedPayment(
        name: s.name,
        kind: s.kind,
        cents: s.amountCents,
        day: day,
        bankText: '${e.counterparty} ${e.note}',
        bankCents: e.kind == EntryKind.income ? e.amountCents : -e.amountCents,
        bankDay: e.date,
      )) {
        continue;
      }
      if (e.subscriptionId == null) {
        await (update(entries)..where((x) => x.id.equals(e.id))).write(EntriesCompanion(subscriptionId: Value(s.id)));
      }
      return true;
    }
    return false;
  }

  // Calendar

  Selectable<Calendar> allCalendars() => select(calendars)..orderBy([(c) => OrderingTerm.asc(c.id)]);

  Stream<List<Calendar>> watchCalendars() => allCalendars().watch();

  Future<int> saveCalendar(CalendarsCompanion c) => into(calendars).insertOnConflictUpdate(c);

  /// The calendar a new event goes to: [preferred] when it is one of your own, else the first visible own one.
  ///
  /// When no own calendar is left (all deleted, or removed by a sync or an import), "Personal" comes back with
  /// the id every install shares, so an event can always be saved and devices merge it. Events that were left
  /// pointing at a calendar that no longer exists move into it, so they show again instead of staying hidden.
  Future<Calendar> ownCalendar([int? preferred]) async {
    Future<List<Calendar>> own() async => [
      for (final c in await allCalendars().get())
        if (!c.fixed) c,
    ];
    var list = await own();
    if (list.isEmpty) {
      // Plain steps rather than one transaction: each one is safe to run again if the app stops halfway.
      {
        final id = await into(calendars).insert(CalendarsCompanion.insert(name: 'Personal', color: 0xFF3A78C9));
        final taken = await customSelect("SELECT 1 FROM calendars WHERE gid = 'seed-personal'")
            .getSingleOrNull()
            .catchError((_) => null);
        if (taken == null) {
          try {
            // In this order: it then counts as newer than its deletion, whatever clock that was written with.
            await customStatement("UPDATE calendars SET gid = 'seed-personal' WHERE id = ?", [id]);
            await customStatement("DELETE FROM sync_tombstones WHERE gid = 'seed-personal'");
          } catch (_) {
            // A database without sync columns keeps the plain row.
          }
        }
        await customStatement(
          'UPDATE events SET calendar_id = ? WHERE uid IS NULL AND calendar_id NOT IN (SELECT id FROM calendars)',
          [id],
        );
      }
      notifyUpdates({TableUpdate.onTable(calendars), TableUpdate.onTable(events)});
      list = await own();
    }
    return list.where((c) => c.id == preferred).firstOrNull ?? list.where((c) => c.visible).firstOrNull ?? list.first;
  }

  Future<void> deleteCalendar(int id) => transaction(() async {
    await (delete(events)..where((e) => e.calendarId.equals(id))).go();
    // A space that used it has no calendar now, here and on the other devices.
    await (update(spaces)..where((s) => s.calendarId.equals(id))).write(const SpacesCompanion(calendarId: Value(null)));
    await (delete(calendars)..where((c) => c.id.equals(id))).go();
  });

  /// Events of visible calendars that could touch [from, to), including
  /// repeating events; expand them with [expandEvents].
  Stream<List<Event>> watchEventsBetween(DateTime from, DateTime to) => eventsBetween(from, to).watch();

  Selectable<Event> eventsBetween(DateTime from, DateTime to) {
    final q = select(events).join([innerJoin(calendars, calendars.id.equalsExp(events.calendarId))])
      ..where(
        calendars.visible.equals(true) &
            events.start.isSmallerThanValue(to) &
            (events.end.isBiggerOrEqualValue(from) | events.repeat.equals('none').not()),
      );
    return q.map((r) => r.readTable(events));
  }

  /// Replaces all events of a subscribed calendar with a fresh copy of its feed.
  Future<void> replaceFeedEvents(int calendarId, List<EventsCompanion> rows) => transaction(() async {
    await (delete(events)..where((e) => e.calendarId.equals(calendarId))).go();
    await batch((b) => b.insertAll(events, rows));
    await (update(
      calendars,
    )..where((c) => c.id.equals(calendarId))).write(CalendarsCompanion(syncedAt: Value(DateTime.now())));
  });

  Future<List<Calendar>> feedCalendars() => (select(calendars)..where((c) => c.icsUrl.isNotNull())).get();

  Future<void> updateCalendar(Calendar c) => update(calendars).replace(c);

  Future<List<Event>> eventsOf(int calendarId) => (select(events)..where((e) => e.calendarId.equals(calendarId))).get();

  Future<Event?> eventById(int id) => (select(events)..where((e) => e.id.equals(id))).getSingleOrNull();

  /// Every event that is also on the phone.
  Future<List<Event>> phoneEvents() => (select(events)..where((e) => e.uid.like('phone:%'))).get();

  /// Events that ring, leaving out any whose calendar is gone (it would ring for an event you can't see).
  /// For a calendar of this phone the phone rings itself; only the alerts it does not know are left to Ember.
  Future<List<Event>> eventsWithReminders() {
    final q = select(events).join([innerJoin(calendars, calendars.id.equalsExp(events.calendarId))])
      ..where(
        (events.remindMinutes.isNotNull() | events.remindAgain.isNotNull()) &
            (calendars.phone.isNull() |
                events.remindMinutes.isSmallerThanValue(0) |
                events.remindAgain.isSmallerThanValue(0)),
      );
    int? own(int? minutes) => minutes != null && minutes < 0 ? minutes : null;
    return q.map((r) {
      final e = r.readTable(events);
      return r.readTable(calendars).onPhone
          ? e.copyWith(remindMinutes: Value(own(e.remindMinutes)), remindAgain: Value(own(e.remindAgain)))
          : e;
    }).get();
  }

  /// Saves [e], but not where it came from: an Undo writes an older copy back, which knows less about the phone than
  /// the stored one.
  Future<void> updateEvent(Event e) => (update(events)..where((x) => x.id.equals(e.id))).write(
    e.toCompanion(false).copyWith(uid: const Value.absent(), phoneBase: const Value.absent()),
  );

  /// Everything, for phone_calendars.dart.
  Future<void> replaceEvent(Event e) => update(events).replace(e);

  Future<int> saveEvent(EventsCompanion e) => into(events).insertOnConflictUpdate(e);

  Future<void> deleteEvent(int id) => (delete(events)..where((e) => e.id.equals(id))).go();

  Future<void> restoreEvent(Event e) => _putBack(events, e.id, e);

  Future<List<Todo>> todosWithReminders() =>
      (select(todos)..where((t) => t.remindAt.isNotNull() & t.done.equals(false))).get();

  // Spaces

  Selectable<Space> allSpaces() => select(spaces)..orderBy([(s) => OrderingTerm.asc(s.position)]);

  Stream<List<Space>> watchSpaces() => allSpaces().watch();

  Future<int> saveSpace(SpacesCompanion s) => into(spaces).insertOnConflictUpdate(s);

  Future<void> deleteSpace(int id) => transaction(() async {
    await (delete(spaceItems)..where((i) => i.spaceId.equals(id))).go();
    await (update(todos)..where((t) => t.spaceId.equals(id))).write(const TodosCompanion(spaceId: Value(null)));
    await (delete(spaces)..where((s) => s.id.equals(id))).go();
  });

  Stream<List<SpaceItem>> watchSpaceItems(int spaceId) => itemsOfSpace(spaceId).watch();

  Selectable<SpaceItem> itemsOfSpace(int spaceId) => select(spaceItems)
    ..where((i) => i.spaceId.equals(spaceId))
    ..orderBy([(i) => OrderingTerm.desc(i.pinned), (i) => OrderingTerm.desc(i.updatedAt)]);

  Future<int> saveSpaceItem(SpaceItemsCompanion i) =>
      into(spaceItems).insertOnConflictUpdate(i.copyWith(updatedAt: Value(DateTime.now())));

  Future<void> deleteSpaceItem(int id) => (delete(spaceItems)..where((i) => i.id.equals(id))).go();

  Future<void> restoreSpaceItem(SpaceItem i) => _putBack(spaceItems, i.id, i);

  Stream<List<Todo>> watchSpaceTodos(int spaceId) => todosOfSpace(spaceId).watch();

  Selectable<Todo> todosOfSpace(int spaceId) => select(todos)
    ..where((t) => t.spaceId.equals(spaceId))
    ..orderBy([
      (t) => OrderingTerm.asc(t.done),
      (t) => OrderingTerm(expression: t.due, nulls: NullsOrder.last),
      (t) => OrderingTerm.desc(t.createdAt),
    ]);

  // Internships

  Stream<List<Application>> watchApplications() =>
      (select(applications)..orderBy([
            (a) => OrderingTerm(expression: a.deadline, nulls: NullsOrder.last),
            (a) => OrderingTerm.desc(a.updatedAt),
          ]))
          .watch();

  Future<int> saveApplication(ApplicationsCompanion a) =>
      into(applications).insertOnConflictUpdate(a.copyWith(updatedAt: Value(DateTime.now())));

  Future<void> deleteApplication(int id) => (delete(applications)..where((a) => a.id.equals(id))).go();

  Future<void> restoreApplication(Application a) => _putBack(applications, a.id, a);

  Future<List<Application>> applicationsWithReminders() =>
      (select(applications)..where((a) => a.remindAt.isNotNull() | a.deadline.isNotNull())).get();

  // Work log

  static String dayKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Stream<List<WorkDay>> watchWorkDays(DateTime from, DateTime to) => (select(
    workDays,
  )..where((w) => w.day.isBiggerOrEqualValue(dayKey(from)) & w.day.isSmallerThanValue(dayKey(to)))).watch();

  Future<void> setWorkDay(DateTime d, String? status, {double? hours, String note = ''}) async {
    if (status == null) {
      await (delete(workDays)..where((w) => w.day.equals(dayKey(d)))).go();
    } else {
      await into(workDays).insertOnConflictUpdate(
        WorkDaysCompanion.insert(day: dayKey(d), status: status, hours: Value(hours), note: Value(note)),
      );
    }
  }

  // Habits

  Stream<List<Habit>> watchHabits() =>
      (select(habits)
            ..where((h) => h.archived.equals(false))
            ..orderBy([(h) => OrderingTerm.asc(h.position), (h) => OrderingTerm.asc(h.id)]))
          .watch();

  Future<int> saveHabit(HabitsCompanion h) => into(habits).insertOnConflictUpdate(h);

  Future<void> deleteHabit(int id) => transaction(() async {
    await (delete(habitChecks)..where((c) => c.habitId.equals(id))).go();
    await (delete(habits)..where((h) => h.id.equals(id))).go();
  });

  /// Checks from [from] on, for streaks and the week view.
  Stream<List<HabitCheck>> watchHabitChecks(DateTime from) =>
      (select(habitChecks)..where((c) => c.day.isBiggerOrEqualValue(dayKey(from)))).watch();

  Future<List<HabitCheck>> habitChecksSince(DateTime from) =>
      (select(habitChecks)..where((c) => c.day.isBiggerOrEqualValue(dayKey(from)))).get();

  Future<void> setHabitDone(int habitId, DateTime day, bool done) async {
    final key = dayKey(day);
    if (done) {
      await into(habitChecks).insert(
        HabitChecksCompanion.insert(habitId: habitId, day: key),
        mode: InsertMode.insertOrIgnore,
      );
    } else {
      await (delete(habitChecks)..where((c) => c.habitId.equals(habitId) & c.day.equals(key))).go();
    }
  }

  // Shopping

  Stream<List<ShoppingItem>> watchShopping() =>
      (select(shoppingItems)..orderBy([
            (i) => OrderingTerm.asc(i.done),
            (i) => OrderingTerm.asc(i.store),
            (i) => OrderingTerm.asc(i.id),
          ]))
          .watch();

  Future<int> addShoppingItem(String name, {String quantity = '', String store = '', String category = ''}) =>
      into(shoppingItems).insert(
        ShoppingItemsCompanion.insert(
          name: name,
          quantity: Value(quantity),
          store: Value(store),
          category: Value(category),
        ),
      );

  Future<void> updateShoppingItem(
    int id, {
    String? name,
    String? quantity,
    String? store,
    String? category,
    bool? done,
  }) => (update(shoppingItems)..where((i) => i.id.equals(id))).write(
    ShoppingItemsCompanion(
      name: name == null ? const Value.absent() : Value(name),
      quantity: quantity == null ? const Value.absent() : Value(quantity),
      store: store == null ? const Value.absent() : Value(store),
      category: category == null ? const Value.absent() : Value(category),
      done: done == null ? const Value.absent() : Value(done),
    ),
  );

  Future<void> deleteShoppingItem(int id) => (delete(shoppingItems)..where((i) => i.id.equals(id))).go();

  Future<void> restoreShoppingItem(ShoppingItem i) => _putBack(shoppingItems, i.id, i);

  Future<int> clearBoughtShopping() => (delete(shoppingItems)..where((i) => i.done.equals(true))).go();

  // Accounts

  Stream<List<Account>> watchAccounts() =>
      (select(accounts)..orderBy([(a) => OrderingTerm.asc(a.position), (a) => OrderingTerm.asc(a.id)])).watch();

  Future<int> saveAccount(AccountsCompanion a) => into(accounts).insertOnConflictUpdate(a);

  Future<void> deleteAccount(int id) => (delete(accounts)..where((a) => a.id.equals(id))).go();

  /// Sets what the account holds right now; entries after this moment move it.
  Future<void> setAccountBalance(int id, int cents, {DateTime? at}) => (update(accounts)..where((a) => a.id.equals(id)))
      .write(AccountsCompanion(balanceCents: Value(cents), balanceAt: Value(at ?? DateTime.now())));

  /// Every entry booked to [name], newest first, or only those from [from] on.
  Stream<List<Entry>> watchAccountEntries(String name, {DateTime? from}) =>
      (select(entries)
            ..where((e) {
              final mine = e.account.lower().equals(name.toLowerCase());
              return from == null ? mine : mine & e.date.isBiggerOrEqualValue(from);
            })
            ..orderBy([(e) => OrderingTerm.desc(e.date), (e) => OrderingTerm.desc(e.id)]))
          .watch();

  /// Points a recurring payment at an account (empty for none).
  Future<void> setSubscriptionAccount(int id, String account) =>
      (update(subscriptions)..where((s) => s.id.equals(id))).write(SubscriptionsCompanion(account: Value(account)));

  // Savings

  Stream<List<SavingsGoal>> watchGoals() => (select(
    savingsGoals,
  )..orderBy([(g) => OrderingTerm.asc(g.archived), (g) => OrderingTerm.asc(g.createdAt)])).watch();

  Future<int> saveGoal(SavingsGoalsCompanion g) => into(savingsGoals).insertOnConflictUpdate(g);

  Future<void> deleteGoal(int id) => transaction(() async {
    await (delete(savingsMoves)..where((m) => m.goalId.equals(id))).go();
    await (delete(savingsGoals)..where((g) => g.id.equals(id))).go();
  });

  Stream<List<SavingsMove>> watchMoves() =>
      (select(savingsMoves)..orderBy([(m) => OrderingTerm.desc(m.date), (m) => OrderingTerm.desc(m.id)])).watch();

  Future<int> addMove(int goalId, int cents, {String note = '', DateTime? date}) => into(savingsMoves).insert(
    SavingsMovesCompanion.insert(goalId: goalId, amountCents: cents, date: date ?? DateTime.now(), note: Value(note)),
  );

  Future<void> deleteMove(int id) => (delete(savingsMoves)..where((m) => m.id.equals(id))).go();

  /// Puts a removed move back, for Undo.
  Future<void> restoreMove(SavingsMove m) => _putBack(savingsMoves, m.id, m);

  /// Marks a purchase goal bought (archived, with the day) or puts it back on the list.
  Future<void> setGoalBought(int id, bool bought, {DateTime? at}) =>
      (update(savingsGoals)..where((g) => g.id.equals(id))).write(
        SavingsGoalsCompanion(archived: Value(bought), doneAt: Value(bought ? (at ?? DateTime.now()) : null)),
      );

  /// Puts a deleted goal back with its history, for Undo.
  Future<void> restoreGoal(SavingsGoal goal, List<SavingsMove> moves) => transaction(() async {
    await _putBack(savingsGoals, goal.id, goal);
    for (final m in moves) {
      await restoreMove(m);
    }
  });

  // Investing

  Stream<List<Holding>> watchHoldings() => (select(holdings)..orderBy([(h) => OrderingTerm.asc(h.name)])).watch();

  Future<int> saveHolding(HoldingsCompanion h) => into(holdings).insertOnConflictUpdate(h);

  Future<void> deleteHolding(int id) => (delete(holdings)..where((h) => h.id.equals(id))).go();

  Future<void> restoreHolding(Holding h) => _putBack(holdings, h.id, h);

  Future<void> setHoldingPrice(int id, double price) => (update(
    holdings,
  )..where((h) => h.id.equals(id))).write(HoldingsCompanion(price: Value(price), priceAt: Value(DateTime.now())));

  // Mail

  Stream<List<MailboxAccount>> watchMailAccounts() =>
      (select(mailboxAccounts)..orderBy([(a) => OrderingTerm.asc(a.id)])).watch();

  Future<int> saveMailAccount(MailboxAccountsCompanion a) => into(mailboxAccounts).insertOnConflictUpdate(a);

  Future<void> deleteMailAccount(int id) => (delete(mailboxAccounts)..where((a) => a.id.equals(id))).go();

  // Settings

  Future<Map<String, String>> readSettings() async {
    final rows = await select(settings).get();
    return {for (final r in rows) r.key: r.value};
  }

  Future<void> writeSetting(String key, String value) =>
      into(settings).insertOnConflictUpdate(SettingsCompanion.insert(key: key, value: value));
}

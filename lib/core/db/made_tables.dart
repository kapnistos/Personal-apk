import 'package:drift/drift.dart';

/// An app Ember made for the owner: one self-contained page, run in a sandbox (lib/apps/made).
///
/// These three tables are keyed by text, so the same row has the same key on every device and sync needs no
/// links between ids.
class MadeApps extends Table {
  TextColumn get uid => text()();
  TextColumn get name => text()();
  TextColumn get description => text().withDefault(const Constant(''))();

  /// Key into madeIcons.
  TextColumn get icon => text().withDefault(const Constant('apps'))();
  IntColumn get color => integer()();

  /// What the owner asked for, kept so a build that was cut short can start again.
  TextColumn get brief => text().withDefault(const Constant(''))();

  /// The page. Empty until the first build is done.
  TextColumn get html => text().withDefault(const Constant(''))();
  IntColumn get version => integer().withDefault(const Constant(0))();

  /// What the app wants to use, comma separated: calendar, money, web:api.example.com, ai…
  TextColumn get needs => text().withDefault(const Constant(''))();

  /// What the owner allowed, and what they said no to, in the same form.
  TextColumn get granted => text().withDefault(const Constant(''))();
  TextColumn get denied => text().withDefault(const Constant(''))();

  /// Minutes between background updates; 0 for never.
  IntColumn get refreshMinutes => integer().withDefault(const Constant(0))();

  /// When Home shows it, as "1111100 08:00-17:30"; empty for always.
  TextColumn get showWhen => text().withDefault(const Constant(''))();
  IntColumn get position => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {uid};
}

/// Earlier pages of an app, so a change can be taken back.
class MadeVersions extends Table {
  /// "v:APP/NUMBER"
  TextColumn get path => text()();
  TextColumn get app => text()();
  IntColumn get number => integer()();
  TextColumn get html => text()();
  TextColumn get needs => text().withDefault(const Constant(''))();

  /// What was asked for, in the owner's words.
  TextColumn get note => text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {path};
}

/// What an app saved: one JSON value per key, so two devices can each add a record and keep both.
class MadeData extends Table {
  /// "d:APP/KEY"
  TextColumn get path => text()();
  TextColumn get app => text()();
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {path};
}

/// Made-app tables, which all sync.
const madeTables = ['made_apps', 'made_versions', 'made_data'];

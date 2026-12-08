import 'package:drift/drift.dart';

/// One row in a research section (plan, testing plan, results, annealing, papers,
/// notes, discussions, next steps), ported from Research Organizer.
///
/// The section's own fields live in [data] as JSON, exactly as Research Organizer
/// keeps them, so nothing is dropped on import and the old backup format can be
/// written back out. The form for each section is described in
/// lib/apps/research/research_schema.dart.
class ResearchItems extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// plan, testplan, results, anneal, papers, notes, talks or next
  TextColumn get section => text()();
  TextColumn get title => text().withDefault(const Constant(''))();

  /// Every other field, as a JSON object of strings and numbers.
  TextColumn get data => text().withDefault(const Constant('{}'))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get doneAt => dateTime().nullable()();
}

/// Research settings that are one JSON value each: profile, specimen types,
/// machines, and Research Organizer's deletion records.
class ResearchMeta extends Table {
  TextColumn get key => text()();
  TextColumn get value => text().withDefault(const Constant(''))();

  @override
  Set<Column> get primaryKey => {key};
}

/// Research tables that sync, parents first.
const researchTables = ['research_items', 'research_meta'];

import 'package:drift/drift.dart';

import 'db/database.dart';

extension OpenTodos on AppDatabase {
  /// The tasks still to do, in the order of [AppDatabase.watchTodos]. For screens that do not show ticked ones: most
  /// tasks are ticked after a while, and reading years of them for "2 due today" is wasted work.
  Stream<List<Todo>> watchOpenTodos() =>
      (select(todos)
            ..where((t) => t.done.equals(false))
            ..orderBy([
              (t) => OrderingTerm(expression: t.due, nulls: NullsOrder.last),
              (t) => OrderingTerm.desc(t.important),
              (t) => OrderingTerm.desc(t.createdAt),
            ]))
          .watch();
}

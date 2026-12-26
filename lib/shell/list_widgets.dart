import 'package:flutter/foundation.dart';

import '../core/db/database.dart';

/// What the "Shopping" and "Habits" home screen widgets show. It travels with the lines of the Today widget
/// (today_widget.dart), which leaves it out while the app lock is on; EmberWidgets.kt draws it.
///
/// Everything goes by sync id, so what is ticked there ([doTick]) is found again here.
Future<Map<String, Object?>> buildListWidgets(AppDatabase db, DateTime now) async {
  Future<Map<int, String>> gids(String table) async => {
    for (final r in await db.customSelect('SELECT id, gid FROM $table WHERE gid IS NOT NULL').get())
      r.read<int>('id'): r.read<String>('gid'),
  };

  final open = (await db.watchShopping().first).where((i) => !i.done).toList();
  final habits = await db.watchHabits().first;
  final shoppingIds = open.isEmpty ? const <int, String>{} : await gids('shopping_items');
  final habitIds = habits.isEmpty ? const <int, String>{} : await gids('habits');
  final today = AppDatabase.dayKey(now);
  final done = habits.isEmpty
      ? const <int>{}
      : {
          for (final c in await db.habitChecksSince(now))
            if (c.day == today) c.habitId,
        };
  return {
    'date': today,
    'shoppingCount': open.length,
    'shopping': [
      for (final i in open.take(maxShown))
        if (shoppingIds[i.id] case final gid?) {'id': gid, 't': i.name, 's': i.quantity},
    ],
    // All of them with their days, so the widget is right tomorrow too when Ember stays closed.
    'habit': [
      for (final h in habits.take(maxShown))
        if (habitIds[h.id] case final gid?)
          {'id': gid, 'n': h.id, 't': h.name, 'w': h.days, 'done': done.contains(h.id)},
    ],
  };
}

/// More than fits on a home screen, so there is a next one for everything that is ticked while Ember stays closed.
@visibleForTesting
const maxShown = 60;

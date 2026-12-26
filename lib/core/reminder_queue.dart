import 'dart:io' show Platform;

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../apps/shopping/shopping_model.dart' show shoppingKey;
import 'db/database.dart';
import 'notification_ids.dart';
import 'snoozes.dart';

/// Done and Snooze on a reminder while Ember is closed (Android).
///
/// The phone's side (ReminderActions.kt) never touches the database: it closes the notification, rings a snooze again
/// by itself, and puts what was tapped in the same queue as the home screen widget's ticks. Ember takes that queue
/// when it runs (`TodayWidget.takeTicks`) and does each with [doTick].
const reminderChannel = MethodChannel('app.hub.personal/widget');

/// How long Snooze on a task or habit reminder waits.
const reminderSnooze = Duration(minutes: 10);

const habitReminderText = 'Keep your streak going';

/// What a tap on a habit's reminder is about: the habit and the day it was for.
String habitPayload(int habit, DateTime day) => 'habit:$habit:${AppDatabase.dayKey(day)}';

/// Reads [habitPayload]; null for anything else.
({int habit, DateTime day})? readHabitPayload(String payload) {
  final p = payload.split(':');
  if (p.length != 3 || p.first != 'habit') return null;
  final habit = int.tryParse(p[1]), day = DateTime.tryParse(p[2]);
  return habit == null || day == null ? null : (habit: habit, day: day);
}

/// Whether the phone can answer Done and Snooze without opening Ember. Otherwise the buttons open it, as before.
Future<bool> answersWhileClosed() async {
  if (kIsWeb || !Platform.isAndroid) return false;
  try {
    return await reminderChannel.invokeMethod<bool>('answersReminders') ?? false;
  } catch (_) {
    return false;
  }
}

Future<void> _tell(String what) async {
  if (kIsWeb || !Platform.isAndroid) return;
  try {
    await reminderChannel.invokeMethod<void>(what);
  } catch (_) {}
}

/// Tells the phone that a schedule is made now, so it knows in which time zone (PlanKeeper.kt).
Future<void> planStarts() => _tell('planStarts');

/// Tells the phone the schedule is up to date: it drops the snoozes it was going to ring itself, but for those Ember
/// has not taken from the queue yet, and keeps the times of the alarms for a restart in the night.
Future<void> planMade() => _tell('planMade');

/// Does one thing from the queue: a task ("gid" or "todo") or habit ("habit" and "day") that is "done" or not, or to
/// ring again at "snooze" (ms). From the Shopping and Habits widgets, "of" says what the "gid" is. What is gone since, or a snooze that already rang, is left alone.
Future<void> doTick(AppDatabase db, Map<String, Object?> t, {DateTime? now}) async {
  final n = now ?? DateTime.now();
  final until = switch (t['snooze']) {
    final num ms => DateTime.fromMillisecondsSinceEpoch(ms.toInt()),
    _ => null,
  };
  if (until != null && !until.isAfter(n)) return;

  if (t['gid'] case final String gid when t['of'] != null) {
    Future<int?> find(String table) async =>
        (await db.customSelect('SELECT id FROM $table WHERE gid = ?', variables: [Variable(gid)]).getSingleOrNull())
            ?.read<int>('id');
    switch (t['of']) {
      case 'shopping':
        final id = await find('shopping_items'), done = t['done'] == true;
        if (id == null) return;
        final all = await db.select(db.shoppingItems).get();
        final key = shoppingKey(all.firstWhere((i) => i.id == id).name);
        // Ticked is the whole line, which can be the same thing from two devices. Taken back is only this one: what else
        // is in the basket under that name may be from last week.
        for (final i in all) {
          if (i.id == id || done && !i.done && shoppingKey(i.name) == key) {
            await db.updateShoppingItem(i.id, done: done);
          }
        }
      case 'habit':
        final id = await find('habits'), day = DateTime.tryParse('${t['day']}');
        if (id != null && day != null) await db.setHabitDone(id, day, t['done'] == true);
    }
    return;
  }

  if (t['habit'] case final num habit) {
    final day = DateTime.tryParse('${t['day']}');
    final h = await (db.select(db.habits)..where((h) => h.id.equals(habit.toInt()))).getSingleOrNull();
    if (h == null || day == null) return;
    if (until == null) return db.setHabitDone(h.id, day, t['done'] == true);
    return holdAlert(db, (
      id: habitNotificationId(h.id, day.weekday),
      at: until,
      title: h.name,
      body: habitReminderText,
      payload: habitPayload(h.id, day),
    ), now: n);
  }

  var id = (t['todo'] as num?)?.toInt();
  if (t['gid'] case final String gid) {
    final row = await db
        .customSelect('SELECT id FROM todos WHERE gid = ?', variables: [Variable(gid)])
        .getSingleOrNull();
    id = row?.read<int>('id');
  }
  if (id == null) return;
  if (until != null) return snoozeTodo(db, id, until);
  await db.setTodoDone(id, t['done'] == true);
}

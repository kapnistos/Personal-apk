/// What waits outside the database tables: snoozed task reminders, alerts held until quiet hours end, and the alert
/// of each subscribed calendar. All kept in this device's settings ("clock." keys never come from another device).
library;

import 'dart:convert';

import 'db/database.dart';

/// Raw key: the snoozed task reminders, as {task id: [rings at, the reminder it was snoozed from]}, in ms.
const todoSnoozeKey = 'clock.todoSnooze';

/// Raw key: alerts that came up during quiet hours and still have to show.
const heldAlertsKey = 'clock.heldAlerts';

/// Raw key: minutes before each event, per subscribed calendar ([feedKey] of its link).
const feedAlertsKey = 'clock.feedAlerts';

Object? _json(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    return jsonDecode(raw);
  } catch (_) {
    return null;
  }
}

/// A number that stays the same for the same text, on every device and every start (hashCode does not promise that).
int stableHash(String text) {
  var h = 0x811c9dc5;
  for (final c in text.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0xffffffff;
  }
  return h;
}

// Snoozed tasks

Map<int, (DateTime at, DateTime of)> _snoozes(String? raw) {
  final j = _json(raw);
  return {
    if (j is Map)
      for (final MapEntry(:key, :value) in j.entries)
        if ((int.tryParse('$key'), value) case (final int id, [final int at, final int of]))
          id: (DateTime.fromMillisecondsSinceEpoch(at), DateTime.fromMillisecondsSinceEpoch(of)),
  };
}

/// When [t] rings: its own reminder, or later when it was snoozed. A reminder that was changed since wins.
DateTime? ringsAt(Todo t, Map<String, String> settings) {
  final s = _snoozes(settings[todoSnoozeKey])[t.id];
  return s != null && t.remindAt != null && s.$2.isAtSameMomentAs(t.remindAt!) ? s.$1 : t.remindAt;
}

/// Lets the reminder of a task ring again at [at]. The task keeps its own time, so a repeating one does not drift.
Future<void> snoozeTodo(AppDatabase db, int id, DateTime at) async {
  final t = await db.todoById(id);
  if (t?.remindAt == null || t!.done) return;
  final now = DateTime.now();
  final all = _snoozes((await db.readSettings())[todoSnoozeKey])..removeWhere((_, s) => s.$1.isBefore(now));
  all[id] = (at, t.remindAt!);
  await db.writeSetting(
    todoSnoozeKey,
    jsonEncode({
      for (final MapEntry(:key, :value) in all.entries)
        '$key': [value.$1.millisecondsSinceEpoch, value.$2.millisecondsSinceEpoch],
    }),
  );
}

/// The choices behind "Later" on a task's notification.
List<(String, DateTime)> snoozeChoices(DateTime now) {
  final evening = DateTime(now.year, now.month, now.day, 18);
  return [
    ('In 1 hour', now.add(const Duration(hours: 1))),
    if (evening.difference(now) > const Duration(minutes: 90)) ('This evening', evening),
    ('Tomorrow morning', DateTime(now.year, now.month, now.day + 1, 9)),
  ];
}

// Held alerts

typedef HeldAlert = ({int id, DateTime at, String title, String body, String payload});

List<HeldAlert> readHeldAlerts(String? raw) => [
  if (_json(raw) case final List<Object?> list)
    for (final a in list)
      if (a case {
        'id': final int id,
        'at': final int at,
        't': final String title,
        'b': final String body,
        'p': final String payload,
      })
        (id: id, at: DateTime.fromMillisecondsSinceEpoch(at), title: title, body: body, payload: payload),
];

/// Keeps [alert] until its time. One with the same id takes its place.
Future<void> holdAlert(AppDatabase db, HeldAlert alert, {required DateTime now}) => db.transaction(() async {
  final kept = [
    for (final a in readHeldAlerts((await db.readSettings())[heldAlertsKey]))
      if (a.at.isAfter(now) && a.id != alert.id) a,
    alert,
  ];
  await db.writeSetting(
    heldAlertsKey,
    jsonEncode([
      for (final a in kept) {'id': a.id, 'at': a.at.millisecondsSinceEpoch, 't': a.title, 'b': a.body, 'p': a.payload},
    ]),
  );
});

// Subscribed calendars

/// The link itself can be a secret, so only its hash is written down.
String feedKey(String icsUrl) => stableHash(icsUrl.trim()).toRadixString(16);

Map<String, int> readFeedAlerts(String? raw) => {
  if (_json(raw) case final Map<Object?, Object?> m)
    for (final MapEntry(:key, :value) in m.entries)
      if (value is int) '$key': value,
};

/// [raw] with the alert of the calendar at [icsUrl] set to [minutes] before, or taken away when null.
String withFeedAlert(String? raw, String icsUrl, int? minutes) {
  final all = readFeedAlerts(raw)..remove(feedKey(icsUrl));
  return jsonEncode({...all, feedKey(icsUrl): ?minutes});
}

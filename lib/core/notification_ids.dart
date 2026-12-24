/// Every notification id Ember uses, in one place.
///
/// Two notifications with the same id replace each other, so the ranges below must never overlap (a test checks
/// this). Each kind gets the ids from its base up to, not including, its end. When adding a kind, give it a new
/// range here instead of picking a number in its own file.
///
/// The whole schedule is rebuilt with `cancelAll` the first time Ember runs (see `Reminders.resync`), so moving a
/// range never leaves an old notification behind on a phone: whatever was scheduled under the old ids is
/// cancelled before the new plan is handed to the system.
///
/// Before December 2026 alarms used 500000 + alarm id × 20 (up to 580019), on top of the automations
/// (500000-560006); they moved to [alarmIds].
library;

/// How many ids each of the four kinds below has. A row's number is folded into it, so even a database that has counted
/// past a hundred thousand never reaches into the next kind.
const rowIds = 100000;

/// A to-do's own reminder: base + to-do id.
const todoIds = 100000;

/// Calendar event reminders: base + (hash of the event, its start and the alert % 100000).
const eventIds = 200000;

/// An internship application's reminder: base + application id.
const applicationIds = 300000;

/// Two days before an application deadline: base + application id.
const deadlineIds = 400000;

/// The morning briefing for the next seven days: base + day.
const briefingIds = 500000;

/// The evening before a recurring payment: base + a running number.
const billIds = 510000;

/// A card that may run low: base + a running number.
const lowBalanceIds = 520000;

/// Sunday's week ahead.
const weekAheadId = 530000;

/// The 20:00 nudge about overdue tasks for the next [overdueDays] days: base + day.
const overdueId = 540000;
const overdueDays = 7;

/// Habit reminders: base + habit × 7 + the day of the week.
const habitIds = 550000;
int habitNotificationId(int habit, int weekday) => habitIds + (habit % 1428) * 7 + weekday - 1;

/// The end of day summary for the next seven days: base + day.
const eveningIds = 560000;

/// Snoozed alarms: base + alarm id; 0 is the timer, or one snoozed before December 2026.
const snoozeIds = 592000;

/// The kitchen timer.
const timerNotificationId = 590002;

/// An app Ember made finished building: base + (hash of the app % 1000).
const madeIds = 591000;

/// "Wake me before my first event": base + the day's number % [wakeSlots]. More than the two weeks it plans ahead.
const wakeIds = 597000;
const wakeSlots = 20;

/// Asks to open Ember before the alarms it has set run out.
const keepAlarmsId = 570000;

/// The morning brief for the next seven days: base + day.
const briefIds = 600000;

/// The weekly review (only the next one is planned).
const weeklyReviewId = 610000;

/// Money alerts: base + (hash of the alert % 90000).
const moneyAlertIds = 700000;

/// Alarms: base + alarm id × [alarmSlots] + ring number. Alarm ids run from 1 to [maxAlarmId].
const alarmIds = 800000;
const alarmSlots = 20;
const maxAlarmId = 4000;

/// What a snooze of the first-event alarm is kept under. No alarm of your own gets this number.
const wakeAlarmId = maxAlarmId;

/// Every range as (name, first id, end): the end is not part of the range.
const notificationRanges = <(String, int, int)>[
  ('to-dos', todoIds, todoIds + rowIds),
  ('events', eventIds, eventIds + rowIds),
  ('applications', applicationIds, applicationIds + rowIds),
  ('deadlines', deadlineIds, deadlineIds + rowIds),
  ('briefing', briefingIds, briefingIds + 7),
  ('bills', billIds, billIds + 10000),
  ('low balance', lowBalanceIds, lowBalanceIds + 10000),
  ('week ahead', weekAheadId, weekAheadId + 1),
  ('overdue', overdueId, overdueId + overdueDays),
  ('habits', habitIds, habitIds + 10000),
  ('end of day', eveningIds, eveningIds + 7),
  ('timer', timerNotificationId, timerNotificationId + 1),
  ('made apps', madeIds, madeIds + 1000),
  ('snoozes', snoozeIds, snoozeIds + maxAlarmId + 1),
  ('first event', wakeIds, wakeIds + wakeSlots),
  ('keep alarms', keepAlarmsId, keepAlarmsId + 1),
  ('morning brief', briefIds, briefIds + 7),
  ('weekly review', weeklyReviewId, weeklyReviewId + 1),
  ('money alerts', moneyAlertIds, moneyAlertIds + 90000),
  ('alarms', alarmIds, alarmIds + (maxAlarmId + 1) * alarmSlots),
];

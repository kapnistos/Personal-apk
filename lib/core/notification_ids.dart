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

/// A to-do's own reminder: base + to-do id.
const todoIds = 100000;

/// Calendar event reminders: base + a running number (the planner stops at about 400).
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

/// The 20:00 nudge about overdue tasks.
const overdueId = 540000;

/// Habit reminders: base + a running number (habits × 7 days).
const habitIds = 550000;

/// The end of day summary for the next seven days: base + day.
const eveningIds = 560000;

/// A snoozed alarm.
const snoozeNotificationId = 590001;

/// The kitchen timer.
const timerNotificationId = 590002;

/// An app Ember made finished building: base + (hash of the app % 1000).
const madeIds = 591000;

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

/// Every range as (name, first id, end): the end is not part of the range.
const notificationRanges = <(String, int, int)>[
  ('to-dos', todoIds, todoIds + 100000),
  ('events', eventIds, eventIds + 100000),
  ('applications', applicationIds, applicationIds + 100000),
  ('deadlines', deadlineIds, deadlineIds + 100000),
  ('briefing', briefingIds, briefingIds + 7),
  ('bills', billIds, billIds + 10000),
  ('low balance', lowBalanceIds, lowBalanceIds + 10000),
  ('week ahead', weekAheadId, weekAheadId + 1),
  ('overdue', overdueId, overdueId + 7),
  ('habits', habitIds, habitIds + 10000),
  ('end of day', eveningIds, eveningIds + 7),
  ('snooze', snoozeNotificationId, snoozeNotificationId + 1),
  ('timer', timerNotificationId, timerNotificationId + 1),
  ('made apps', madeIds, madeIds + 1000),
  ('morning brief', briefIds, briefIds + 7),
  ('weekly review', weeklyReviewId, weeklyReviewId + 1),
  ('money alerts', moneyAlertIds, moneyAlertIds + 90000),
  ('alarms', alarmIds, alarmIds + (maxAlarmId + 1) * alarmSlots),
];

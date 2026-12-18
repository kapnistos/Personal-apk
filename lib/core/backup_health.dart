import 'package:flutter/foundation.dart';

import 'format.dart';
import 'settings.dart';

/// When this device last made a backup that leaves it (an exported file or Google Drive), as `ISO time|how`.
/// `device.` keys stay on this device: imports never bring them in (see `deviceSetting` in backup.dart).
const lastBackupKey = 'device.backup.last';

/// The reminder stays away until this day after "Not now".
const backupSnoozeKey = 'device.backup.snoozedUntil';

/// When this device first checked for a backup, so a brand-new install isn't nagged on day one.
const backupSinceKey = 'device.backup.since';

/// Days without a backup before the reminder shows, and how long "Not now" quiets it.
const backupReminderDays = 14;
const backupSnoozeDays = 7;

/// Ticks when a backup is made or the reminder is snoozed, so the reminder card hides at once.
final backupHealthChanged = ValueNotifier<int>(0);

/// The clock backup health is judged by; tests swap it.
DateTime Function() backupClock = DateTime.now;

/// Notes a backup that worked. [how] is `export` or `drive`.
Future<void> markBackedUp(AppSettings settings, String how) async {
  await settings.setRaw(lastBackupKey, '${backupClock().toIso8601String()}|$how', quiet: true);
  backupHealthChanged.value++;
}

/// When this device last backed up, and how; null when it never did.
(DateTime, String)? lastBackup(AppSettings settings) {
  final raw = settings.raw(lastBackupKey);
  if (raw == null) return null;
  final [at, ...how] = raw.split('|');
  final when = DateTime.tryParse(at);
  return when == null ? null : (when, how.firstOrNull ?? '');
}

/// "today", "yesterday", "3 days ago" or "Never", to follow "Last backup: ".
String lastBackupLabel(AppSettings settings) {
  final last = lastBackup(settings);
  if (last == null) return 'Never';
  final days = daysBetween(last.$1, backupClock());
  return switch (days) {
    <= 0 => 'today',
    1 => 'yesterday',
    _ => '$days days ago',
  };
}

/// Where the last backup went, in a few words.
String lastBackupWhere(AppSettings settings) => switch (lastBackup(settings)?.$2) {
  'drive' => 'To Google Drive',
  'export' => 'Exported to a file',
  _ => '',
};

/// Remembers the first day this device looked, once.
Future<void> noteBackupSince(AppSettings settings) async {
  if (settings.raw(backupSinceKey) != null) return;
  await settings.setRaw(backupSinceKey, backupClock().toIso8601String(), quiet: true);
}

/// Whether to show the reminder: no backup for [backupReminderDays] (or none at all once the app has been in use that
/// long), and not snoozed.
bool backupReminderDue(AppSettings settings) {
  final now = backupClock();
  final snoozed = DateTime.tryParse(settings.raw(backupSnoozeKey) ?? '');
  if (snoozed != null && now.isBefore(snoozed)) return false;
  final last = lastBackup(settings)?.$1 ?? DateTime.tryParse(settings.raw(backupSinceKey) ?? '');
  if (last == null) return false;
  return daysBetween(last, now) >= backupReminderDays;
}

/// "Not now": quiet for [backupSnoozeDays].
Future<void> snoozeBackupReminder(AppSettings settings) async {
  await settings.setRaw(backupSnoozeKey, addDays(backupClock(), backupSnoozeDays).toIso8601String(), quiet: true);
  backupHealthChanged.value++;
}

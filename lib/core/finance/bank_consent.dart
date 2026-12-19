import '../db/database.dart';
import '../format.dart';

/// How long is left on a bank consent, and how loudly to say so.
///
/// Enable Banking consents last up to 180 days per bank. The end date is stored on the connection
/// (`fin_connections.valid_until`, synced to every device), so the phone can warn too; only the
/// device holding the bank key (the computer) can renew it.

/// From this many days left the notice turns into a warning with Reconnect.
const consentWarnDays = 7;

/// Calendar days until a bank consent runs out: 0 on the last day, negative once it has.
/// A connection without an end date (an API key) never runs out.
int consentDaysLeft(FinConnection c, DateTime now) =>
    c.validUntil == null ? 9999 : daysBetween(dateOnly(now), dateOnly(c.validUntil!.toLocal()));

enum ConsentLevel {
  /// No end date, or a sync error (shown elsewhere).
  none,

  /// More than [consentWarnDays] left: a quiet line.
  info,

  /// [consentWarnDays] or fewer left: warning colour and Reconnect.
  warn,

  /// Already over.
  ended,
}

ConsentLevel consentLevel(FinConnection c, DateTime now) {
  if (c.status == 'expired') return ConsentLevel.ended;
  if (c.validUntil == null) return ConsentLevel.none;
  final d = consentDaysLeft(c, now);
  if (d < 0) return ConsentLevel.ended;
  return d <= consentWarnDays ? ConsentLevel.warn : ConsentLevel.info;
}

/// "Access ends in 12 days", "Access ends tomorrow", "Access ends today".
String accessEndsText(int days) => switch (days) {
  <= 0 => 'Access ends today',
  1 => 'Access ends tomorrow',
  _ => 'Access ends in $days days',
};

/// The same with the bank's name in front: "ABN AMRO access ends in 5 days".
String bankAccessEndsText(String bank, int days) {
  final t = accessEndsText(days);
  return bank.trim().isEmpty ? t : '${bank.trim()} ${t[0].toLowerCase()}${t.substring(1)}';
}

/// What to do about it on this device: the bank key lives only on the computer.
String reconnectHint({required bool keyHere}) => keyHere ? 'Reconnect' : 'Reconnect on your computer';

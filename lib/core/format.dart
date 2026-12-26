import 'package:intl/intl.dart';

DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// [dateOnly] for a long list. Working out when a day starts here is slow, and years of transactions share a few
/// hundred days, so each day is worked out once. Make a new one for each list: a phone can change its time zone.
DateTime Function(DateTime) daysOf() {
  final known = <int, DateTime>{};
  return (d) => known[(d.year * 16 + d.month) * 32 + d.day] ??= dateOnly(d);
}

/// Adds calendar days. Unlike `add(Duration(days: n))` it keeps the clock time
/// when summer time starts or ends in between.
DateTime addDays(DateTime d, int days) =>
    DateTime(d.year, d.month, d.day + days, d.hour, d.minute, d.second, d.millisecond);

/// Whole calendar days from [a] to [b], ignoring the time of day and summer time.
int daysBetween(DateTime a, DateTime b) =>
    DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

/// [d] moved inside [first]..[last] (by date), so a date picker opened on an old or far-off date
/// does not throw.
DateTime clampDay(DateTime d, DateTime first, DateTime last) {
  final day = dateOnly(d);
  if (day.isBefore(dateOnly(first))) return dateOnly(first);
  if (day.isAfter(dateOnly(last))) return dateOnly(last);
  return day;
}

/// Adds calendar months, clamping to the last day (31 Jan + 1 month = 28/29 Feb).
DateTime addMonths(DateTime d, int months) {
  final total = d.year * 12 + (d.month - 1) + months;
  final year = total ~/ 12;
  final month = total % 12 + 1;
  final lastDay = DateTime.utc(year, month + 1, 0).day;
  return DateTime(year, month, d.day > lastDay ? lastDay : d.day, d.hour, d.minute);
}

/// "Today", "Tomorrow", "Yesterday", a weekday within the week, otherwise "12 Mar".
String friendlyDay(DateTime d, {DateTime? now}) {
  final today = dateOnly(now ?? DateTime.now());
  final diff = daysBetween(today, d);
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Tomorrow';
  if (diff == -1) return 'Yesterday';
  if (diff > 1 && diff < 7) return DateFormat.EEEE().format(d);
  if (d.year == today.year) return DateFormat('d MMM').format(d);
  return DateFormat('d MMM y').format(d);
}

/// [friendlyDay] inside a sentence: "Moved to tomorrow", but "Moved to Friday" and "Next 1 Jan 2027".
String dayInSentence(DateTime d, {DateTime? now}) {
  final day = friendlyDay(d, now: now);
  return const {'Today', 'Tomorrow', 'Yesterday'}.contains(day) ? day.toLowerCase() : day;
}

/// The shortest "how long ago", for the corner of a card: now, 5m, 1h, 3d, 6 Nov.
String shortAge(DateTime d, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final diff = n.difference(d);
  if (diff.inMinutes < 1) return 'now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m';
  if (diff.inHours < 24) return '${diff.inHours}h';
  if (diff.inDays < 7) return '${diff.inDays}d';
  return friendlyDay(d, now: n);
}

/// Short relative time for "edited" labels.
String relativeTime(DateTime d, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final diff = n.difference(d);
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
  if (diff.inHours < 24 && dateOnly(d) == dateOnly(n)) return DateFormat.Hm().format(d);
  return friendlyDay(d, now: n);
}

/// Currency formats are slow to build and money is shown on every row of a list, so each one is made once.
/// The locale is part of the key, so a change of language still shows.
final _moneyFormats = <(String, String), NumberFormat>{};

NumberFormat _moneyFormat(String currency) =>
    _moneyFormats[(Intl.getCurrentLocale(), currency)] ??= NumberFormat.simpleCurrency(name: currency);

/// Global privacy flag synced by [AppSettings.hideAmounts]. When true, [money]
/// masks all formatted amounts as `••••` unless `forceShow: true` is passed.
bool hideMoneyAmounts = false;

String money(int cents, String currency, {bool signed = false, bool forceShow = false}) {
  if (hideMoneyAmounts && !forceShow) return '••••';
  final f = _moneyFormat(currency);
  final text = f.format(cents.abs() / 100);
  if (!signed || cents == 0) return cents < 0 ? '-$text' : text;
  return cents > 0 ? '+$text' : '-$text';
}

/// The smallest amount in cents that [currency] has a coin for: 100 for yen, which has no cents.
int coinStep(String currency) => _moneyFormat(currency).maximumFractionDigits == 0 ? 100 : 1;

String currencySymbol(String currency) => _moneyFormat(currency).currencySymbol;

/// One group of three behind a single comma or dot: "1.500" is fifteen hundred, as no price has three decimals.
final _oneThousands = RegExp(r'^-?[1-9]\d{0,2}[.,]\d{3}$');

/// Parses "12", "12.5", "12,50", "1.500" or "1.234,56" into cents. Returns null if invalid.
int? parseMoney(String input) {
  var s = input.trim().replaceAll(' ', '').replaceAll(RegExp(r'[^\d.,-]'), '');
  if (s.isEmpty) return null;
  final lastComma = s.lastIndexOf(',');
  final lastDot = s.lastIndexOf('.');
  if (_oneThousands.hasMatch(s)) {
    s = s.replaceAll(RegExp('[.,]'), '');
  } else if (','.allMatches(s).length > 1 && lastDot < 0) {
    // "1,234,567": commas only group thousands.
    s = s.replaceAll(',', '');
  } else if ('.'.allMatches(s).length > 1 && lastComma < 0) {
    // "1.234.567": dots only group thousands.
    s = s.replaceAll('.', '');
  } else if (lastComma > lastDot) {
    s = s.replaceAll('.', '').replaceAll(',', '.');
  } else {
    s = s.replaceAll(',', '');
  }
  final v = double.tryParse(s);
  if (v == null) return null;
  return (v * 100).round();
}

/// Cents as text for an input field: "1500" for whole amounts, "12.50" otherwise, so editing keeps the cents.
String moneyInput(int cents) => cents % 100 == 0 ? '${cents ~/ 100}' : (cents / 100).toStringAsFixed(2);

String greeting(DateTime now) {
  final h = now.hour;
  if (h < 5) return 'Good night';
  if (h < 12) return 'Good morning';
  if (h < 18) return 'Good afternoon';
  return 'Good evening';
}

/// The next date of something that repeats: daily, weekdays, weekly, every two weeks, monthly or yearly.
/// [anchorDay] is the day of the month a monthly or yearly series aims for: after the 28th of February comes the
/// 31st of March again, not the 28th.
DateTime nextRepeat(DateTime d, String repeat, {int? anchorDay}) {
  DateTime anchored(DateTime x) {
    if (anchorDay == null || anchorDay == x.day) return x;
    final last = DateTime(x.year, x.month + 1, 0).day;
    return DateTime(x.year, x.month, anchorDay > last ? last : anchorDay, x.hour, x.minute);
  }

  DateTime plusDays(int n) => DateTime(d.year, d.month, d.day + n, d.hour, d.minute);
  return switch (repeat) {
    'daily' => plusDays(1),
    'weekdays' => plusDays(
      d.weekday == DateTime.friday
          ? 3
          : d.weekday == DateTime.saturday
          ? 2
          : 1,
    ),
    'weekly' => plusDays(7),
    'biweekly' => plusDays(14),
    'monthly' => anchored(addMonths(d, 1)),
    'yearly' => anchored(addMonths(d, 12)),
    _ => d,
  };
}

const todoRepeatLabels = {
  'none': 'Does not repeat',
  'daily': 'Every day',
  'weekdays': 'Every weekday',
  'weekly': 'Every week',
  'biweekly': 'Every two weeks',
  'monthly': 'Every month',
  'yearly': 'Every year',
};

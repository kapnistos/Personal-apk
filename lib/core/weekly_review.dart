import 'package:intl/intl.dart';

import '../apps/calendar/calendar_model.dart' show Occurrence, expand, weekStart;
import 'automations.dart' show afterQuietHours;
import '../apps/wallet/wallet_model.dart' show EntryKindX;
import 'db/database.dart';
import 'finance/own_transfers.dart' show ownTransferIds, ownTransfersReady;
import 'finance/your_share.dart' show countedCents;
import 'format.dart';

/// The weekly review: one calm notification on the day and at the time you pick, for example
/// "14 tasks done · €212 spent (usual €260) · Gym 3 of 4 · 5 events next week", and the "Your week" page it opens.
///
/// Like the morning brief it is worked out whenever the reminder schedule is rebuilt (the app opens, goes to the
/// background, or data changes) and handed to the system to show later. Tasks, habits and the calendar only
/// change inside Ember, so they stay right; spending also changes with card payments the app has not seen yet, so
/// the notification only names it when the review comes within a day.

/// Raw key: "off" (the default) or the time, "19:00".
const reviewKey = 'auto.review';

/// Raw key for the day, 1 (Monday) to 7 (Sunday); Sunday by default.
const reviewDayKey = 'auto.review.day';

/// The time offered when the review is switched on.
const reviewSuggestedTime = '19:00';

/// How many earlier weeks make up the usual spending.
const usualWeeks = 4;

class ReviewSettings {
  ReviewSettings(Map<String, String> raw)
    : time = _time(raw[reviewKey] ?? 'off'),
      day = switch (int.tryParse(raw[reviewDayKey] ?? '')) {
        final d? when d >= 1 && d <= 7 => d,
        _ => DateTime.sunday,
      };

  /// (hour, minute), or null when the review is off.
  final (int, int)? time;

  /// The weekday it comes on.
  final int day;

  static (int, int)? _time(String v) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(v.trim());
    if (m == null) return null;
    final h = int.parse(m[1]!), min = int.parse(m[2]!);
    return h > 23 || min > 59 ? null : (h, min);
  }
}

/// The next review after [now]: [time] on the next [weekday], moved to the end of [quiet] hours when it falls
/// inside them. Built from calendar days, so summer time keeps the wall-clock time.
DateTime nextReviewTime(DateTime now, int weekday, (int, int) time, ((int, int), (int, int))? quiet) {
  final today = dateOnly(now);
  for (var i = 0; i <= 7; i++) {
    final day = addDays(today, i);
    if (day.weekday != weekday) continue;
    final at = afterQuietHours(DateTime(day.year, day.month, day.day, time.$1, time.$2), quiet);
    if (at.isAfter(now)) return at;
  }
  final day = addDays(today, 7 + (weekday - today.weekday + 7) % 7);
  return afterQuietHours(DateTime(day.year, day.month, day.day, time.$1, time.$2), quiet);
}

/// The week a review on [day] looks back at, as (first day, the day after the last), with weeks starting on
/// [firstDay] as in the calendar. A review on the first day of a week looks back at the week that just ended,
/// so a Monday review with Monday weeks covers last Monday to Sunday.
(DateTime, DateTime) reviewWeek(DateTime day, {int firstDay = DateTime.monday}) {
  final start = weekStart(addDays(dateOnly(day), -1), firstDay: firstDay);
  return (start, addDays(start, 7));
}

/// One habit over the week: how many of its days were done.
typedef HabitWeek = ({String name, int done, int target});

/// Everything the review shows.
class WeekReview {
  const WeekReview({
    required this.start,
    required this.end,
    this.done = const [],
    this.spentCents = 0,
    this.usualCents,
    this.hasMoney = false,
    this.habits = const [],
    this.nextEvents = const [],
    this.nextTasks = const [],
  });

  /// The first day of the week and the day after its last.
  final DateTime start;
  final DateTime end;

  /// Tasks finished this week, latest first.
  final List<Todo> done;

  /// Booked spending this week (nothing dated later than now), own transfers left out.
  final int spentCents;

  /// The average of the [usualWeeks] weeks before, counting only weeks with anything recorded; null when none.
  final int? usualCents;

  /// Whether any money was recorded this week or in the weeks compared with.
  final bool hasMoney;
  final List<HabitWeek> habits;

  /// What next week holds.
  final List<Occurrence> nextEvents;
  final List<Todo> nextTasks;
}

/// Works out the review of the week a review at [at] looks back at, from what is in the database.
Future<WeekReview> loadWeekReview(AppDatabase db, {required DateTime at, DateTime? now, int? firstDay}) async {
  final n = now ?? DateTime.now();
  final raw = await db.readSettings();
  final first = firstDay ?? int.tryParse(raw['calendar.firstDay'] ?? '') ?? DateTime.monday;
  final (start, end) = reviewWeek(at, firstDay: first);
  final nextEnd = addDays(end, 7);

  final todos = await db.watchTodos().first;
  final done =
      todos
          .where((t) => t.done && t.completedAt != null)
          .where((t) => !t.completedAt!.isBefore(start) && t.completedAt!.isBefore(end))
          .toList()
        ..sort((a, b) => b.completedAt!.compareTo(a.completedAt!));
  final nextTasks =
      todos.where((t) => !t.done && t.due != null && !t.due!.isBefore(end) && t.due!.isBefore(nextEnd)).toList()
        ..sort((a, b) => a.due!.compareTo(b.due!));

  // Money: only what is booked, never a payment dated later than now.
  final from = addDays(start, -7 * usualWeeks);
  final entries = (await db.entriesFrom(from)).where((e) => e.date.isBefore(end) && !e.date.isAfter(n)).toList();
  await ownTransfersReady();
  final skip = ownTransferIds(entries);
  int spentIn(DateTime a, DateTime b) => entries
      .where((e) => !skip.contains(e.id) && e.kind.sign < 0 && !e.date.isBefore(a) && e.date.isBefore(b))
      .fold(0, (t, e) => t + countedCents(e));
  final earlier = <int>[];
  for (var w = 1; w <= usualWeeks; w++) {
    final a = addDays(start, -7 * w), b = addDays(start, -7 * (w - 1));
    if (entries.any((e) => !e.date.isBefore(a) && e.date.isBefore(b))) earlier.add(spentIn(a, b));
  }

  final habits = await db.watchHabits().first;
  final checks = await db.habitChecksSince(start);
  final keys = {for (var i = 0; i < 7; i++) AppDatabase.dayKey(addDays(start, i))};
  final habitWeeks = <HabitWeek>[
    for (final h in habits)
      if (h.days.length == 7)
        (
          name: h.name,
          done: checks.where((c) => c.habitId == h.id && keys.contains(c.day)).length,
          target: [for (var i = 0; i < 7; i++) addDays(start, i)].where((d) => h.days[d.weekday - 1] == '1').length,
        ),
  ].where((h) => h.target > 0).toList();

  final cals = {for (final c in await db.watchCalendars().first) c.id: c};
  final events = await db.watchEventsBetween(end, nextEnd).first;
  final nextEvents = expand(events, cals, end, nextEnd)..sort((a, b) => a.start.compareTo(b.start));

  return WeekReview(
    start: start,
    end: end,
    done: done,
    spentCents: spentIn(start, end),
    usualCents: earlier.isEmpty ? null : (earlier.reduce((a, b) => a + b) / earlier.length).round(),
    hasMoney: entries.isNotEmpty,
    habits: habitWeeks,
    nextEvents: nextEvents,
    nextTasks: nextTasks,
  );
}

String _plural(int n, String one) => '$n ${n == 1 ? one : '${one}s'}';

/// The review's title.
const reviewTitle = 'Your week';

/// The review's one line. [spentCents] is null to leave money out (it may be stale by then, or nothing was ever
/// recorded); hidden amounts leave it out too.
String reviewText({
  int done = 0,
  int? spentCents,
  int? usualCents,
  List<HabitWeek> habits = const [],
  int nextEvents = 0,
  int nextTasks = 0,
  bool hideAmounts = false,
  String currency = 'EUR',
}) {
  final f = NumberFormat.simpleCurrency(name: currency, decimalDigits: 0);
  String amount(int cents) => f.format((cents / 100).round());
  final parts = <String>[
    if (done > 0) '${_plural(done, 'task')} done',
    if (spentCents != null && !hideAmounts)
      '${spentCents > 0 ? '${amount(spentCents)} spent' : 'nothing spent'}'
          '${usualCents == null ? '' : ' (usual ${amount(usualCents)})'}',
    if (habits.length <= 2)
      for (final h in habits) '${h.name.trim()} ${h.done} of ${h.target}'
    else
      'habits ${habits.fold(0, (t, h) => t + h.done)} of ${habits.fold(0, (t, h) => t + h.target)}',
    if (nextEvents > 0) '${_plural(nextEvents, 'event')} next week',
    if (nextTasks > 0) '${_plural(nextTasks, 'task')} due next week',
  ];
  if (parts.isEmpty) return 'A quiet week';
  final s = parts.join(' · ');
  return '${s[0].toUpperCase()}${s.substring(1)}';
}

/// The line for [r]; [money] false leaves the spending out.
String reviewLine(WeekReview r, {bool money = true, bool hideAmounts = false, String currency = 'EUR'}) => reviewText(
  done: r.done.length,
  spentCents: money && r.hasMoney ? r.spentCents : null,
  usualCents: r.usualCents,
  habits: r.habits,
  nextEvents: r.nextEvents.length,
  nextTasks: r.nextTasks.length,
  hideAmounts: hideAmounts,
  currency: currency,
);

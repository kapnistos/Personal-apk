import 'package:drift/drift.dart' show Value;

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/repeat.dart';

/// Which dates of a repeating event a change is for.
enum SeriesPart { one, following, all }

/// Puts things back as they were.
typedef Undo = Future<void> Function();

/// Changes the occurrence of [e] that started at [at] to [to], for the dates [part] says. [to] has every field the
/// owner can edit, with the new start and end of that one occurrence.
Future<Undo> changeOccurrence(
  AppDatabase db,
  Event e,
  DateTime at,
  EventsCompanion to, {
  SeriesPart part = SeriesPart.all,
}) async {
  e = atHome(e);
  // A repeat taken away from one date on ends the series there.
  if (e.repeat == 'none' || part == SeriesPart.following && at == e.start) part = SeriesPart.all;
  switch (part) {
    case SeriesPart.one:
      final made = await db.saveEvent(
        to.copyWith(
          id: const Value.absent(),
          uid: const Value.absent(),
          phoneBase: const Value.absent(),
          repeat: const Value('none'),
          rule: const Value(null),
          skips: const Value(null),
        ),
      );
      await _skip(db, e, at);
      return () async {
        await db.deleteEvent(made);
        await db.updateEvent(e);
      };
    case SeriesPart.following:
      final days = daysBetween(at, to.start.value);
      final moved = _rule(
        to.repeat.value,
        to.rule.value,
        e.repeat == to.repeat.value && e.rule == to.rule.value ? days : 0,
        at,
      );
      final made = await db.saveEvent(
        to.copyWith(
          id: const Value.absent(),
          uid: const Value.absent(),
          phoneBase: const Value.absent(),
          rule: Value(ruleReaching(_rest(e, at, moved), to.start.value)),
          skips: Value(
            _shifted(
              [
                for (final s in skipsOf(e))
                  if (s.compareTo(skipKey(at)) > 0) s,
              ],
              at,
              to.start.value,
            ),
          ),
        ),
      );
      await _endBefore(db, e, at);
      return () async {
        await db.deleteEvent(made);
        await db.updateEvent(e);
      };
    case SeriesPart.all:
      // The series moves as far as this one date did.
      final start = to.start.value, end = to.end.value;
      final days = daysBetween(at, start);
      final first = DateTime(e.start.year, e.start.month, e.start.day + days, start.hour, start.minute);
      final sameRule = e.repeat == to.repeat.value && e.rule == to.rule.value;
      final allDay = to.allDay.value;
      await db.updateEvent(
        e.copyWith(
          calendarId: to.calendarId.value,
          title: to.title.value,
          location: to.location.value,
          notes: to.notes.value,
          start: first,
          end: allDay ? addDays(first, daysBetween(start, end)) : first.add(end.difference(start)),
          allDay: allDay,
          repeat: to.repeat.value,
          rule: Value(ruleReaching(_rule(to.repeat.value, to.rule.value, sameRule ? days : 0, at), first)),
          skips: Value(sameRule ? _shifted(skipsOf(e), at, start) : null),
          remindMinutes: Value(to.remindMinutes.value),
          remindAgain: Value(to.remindAgain.value),
          color: Value(to.color.value),
        ),
      );
      return () => db.updateEvent(e);
  }
}

/// Takes the occurrence of [e] at [at] away, or it and the ones after it, or all.
Future<Undo> removeOccurrence(AppDatabase db, Event e, DateTime at, {SeriesPart part = SeriesPart.all}) async {
  e = atHome(e);
  if (e.repeat == 'none' || part == SeriesPart.following && at == e.start) part = SeriesPart.all;
  switch (part) {
    case SeriesPart.one:
      await _skip(db, e, at);
    case SeriesPart.following:
      await _endBefore(db, e, at);
    case SeriesPart.all:
      await db.deleteEvent(e.id);
      return () => db.restoreEvent(e);
  }
  return () => db.updateEvent(e);
}

/// Moves one occurrence to [start] and [end], as dragging does.
EventsCompanion movedTo(Event e, DateTime start, DateTime end) =>
    e.toCompanion(false).copyWith(start: Value(start), end: Value(end));

Future<void> _skip(AppDatabase db, Event e, DateTime at) =>
    db.updateEvent(e.copyWith(skips: Value((skipsOf(e)..add(skipKey(at))).join(','))));

Future<void> _endBefore(AppDatabase db, Event e, DateTime at) {
  final rule = RepeatRule.parse(e.rule) ?? const RepeatRule();
  final ended = rule.ending(until: DateTime(at.year, at.month, at.day, 0, 0, -1));
  return db.updateEvent(e.copyWith(rule: Value(e.repeat == 'custom' ? '$ended' : ended.endPart)));
}

String? _rule(String repeat, String? rule, int days, DateTime at) {
  if (repeat == 'none') return null;
  final r = RepeatRule.parse(rule);
  if (r == null || days == 0) return rule;
  final moved = r.movedBy(days, at);
  // A plain repeat keeps only its end.
  return repeat == 'custom' ? '$moved' : moved.endPart;
}

/// [rule], ending no earlier than the day of [start]: a series that is over before it begins shows nowhere, so the event
/// would be lost.
String? ruleReaching(String? rule, DateTime start) {
  final r = RepeatRule.parse(rule);
  if (r?.until == null || !r!.until!.isBefore(start)) return rule;
  final ended = r.ending(until: DateTime(start.year, start.month, start.day, 23, 59, 59));
  return rule!.contains('FREQ=') ? '$ended' : ended.endPart;
}

/// What is left of a series that ends after a number of times, counted from [at].
String? _rest(Event e, DateTime at, String? rule) {
  final r = RepeatRule.parse(rule);
  if (r?.count == null || RepeatRule.parse(e.rule)?.count != r!.count) return rule;
  final plain = e.copyWith(skips: const Value(null));
  final before = occurrences(plain, e.start, at).where((s) => s.isBefore(at)).length;
  final rest = r.ending(count: (r.count! - before).clamp(1, r.count!));
  return rule!.contains('FREQ=') ? '$rest' : rest.endPart;
}

/// Dates taken out of a series stay out when the series moves.
String? _shifted(Iterable<String> skips, DateTime from, DateTime to) {
  if (skips.isEmpty) return null;
  final days = daysBetween(from, to);
  return [
    for (final s in skips)
      if (DateTime.tryParse('${s}00') case final d?)
        skipKey(DateTime(d.year, d.month, d.day + days, to.hour, to.minute)),
  ].join(',');
}

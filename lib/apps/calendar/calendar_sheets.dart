import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/format.dart';
import '../../core/motion.dart';
import '../../core/press.dart';
import '../../core/repeat.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/snack.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'calendar_model.dart';
import 'event_series.dart';

/// A sheet with a title and its contents, as tall as they are and scrolling when they do not fit.
class CalendarSheet extends StatelessWidget {
  const CalendarSheet({super.key, required this.title, required this.children, this.done});
  final String title;
  final List<Widget> children;

  /// Shows a Done button next to the title.
  final VoidCallback? done;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
    child: AnimatedSize(
      // Grows when more choices appear.
      duration: Motion.reduced(context) ? Duration.zero : Motion.move,
      curve: Motion.out,
      alignment: Alignment.topCenter,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 20, 12),
            child: Row(
              children: [
                Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
                if (done != null) FilledButton(onPressed: done, child: const Text('Done')),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                16,
                0,
                16,
                16 + MediaQuery.paddingOf(context).bottom + MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
            ),
          ),
        ],
      ),
    ),
  );
}

/// A row to pick, with a check on the one that is chosen.
class ChoiceRow extends StatelessWidget {
  const ChoiceRow({super.key, required this.title, required this.selected, required this.onTap, this.leading});
  final String title;
  final bool selected;
  final VoidCallback onTap;
  final Widget? leading;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    child: InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 50),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              if (leading != null) ...[leading!, const SizedBox(width: 14)],
              Expanded(child: Text(title, style: const TextStyle(fontSize: 16))),
              if (selected) Icon(Icons.check_rounded, size: 20, color: Palette.of(context).accent),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Keeps the words in a grid of days or hours small enough for their boxes: a day that shows as "2" instead of "25" is
/// worse than one a little smaller than the text around it.
class GridText extends StatelessWidget {
  const GridText({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(maxScaleFactor: 1.25, child: child);
}

class Dot extends StatelessWidget {
  const Dot(this.color, {super.key, this.size = 12});
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// What was picked, so that picking "none" differs from closing the sheet.
class Picked<T> {
  const Picked(this.value);
  final T value;
}

Future<Picked<T>?> choose<T>(
  BuildContext context, {
  required String title,
  required List<(T, String)> options,
  required T value,
  Widget Function(T)? leading,
}) => showSheet<Picked<T>>(
  context: context,
  isScrollControlled: true,
  builder: (sheet) => CalendarSheet(
    title: title,
    children: [
      GroupCard(
        children: [
          for (final (v, label) in options)
            ChoiceRow(
              title: label,
              leading: leading?.call(v),
              selected: v == value,
              onTap: () => Navigator.pop(sheet, Picked(v)),
            ),
        ],
      ),
    ],
  ),
);

/// Asks which dates of a repeating event a change is for. Null when the owner backs out.
Future<SeriesPart?> askPart(BuildContext context, {required String title, bool one = true, bool danger = false}) =>
    showSheet<SeriesPart>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) {
        Widget row(SeriesPart part, String label) => Press(
          child: InkWell(
            onTap: () => Navigator.pop(sheet, part),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                  color: danger ? Palette.of(sheet).danger : Palette.of(sheet).ink,
                ),
              ),
            ),
          ),
        );
        return CalendarSheet(
          title: title,
          children: [
            GroupCard(
              children: [
                if (one) row(SeriesPart.one, 'Only this one'),
                row(SeriesPart.following, 'This and the ones after'),
                row(SeriesPart.all, 'All of them'),
              ],
            ),
          ],
        );
      },
    );

/// Moves [o] to new times, asking which dates when it repeats. False when nothing changed.
Future<bool> moveEvent(BuildContext context, Occurrence o, DateTime start, DateTime end) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.of(context);
  var part = SeriesPart.all;
  if (o.event.repeat != 'none') {
    final p = await askPart(context, title: 'Move which ones?');
    if (p == null) return false;
    part = p;
  }
  final undo = await changeOccurrence(db, o.event, o.start, movedTo(o.event, start, end), part: part);
  HapticFeedback.lightImpact();
  final day = dateOnly(start) == dateOnly(o.start) ? '' : '${DateFormat('EEE d MMM').format(start)}, ';
  messenger.showOnly(
    SnackBar(
      persist: false,
      content: Text('$day${DateFormat.Hm().format(start)} – ${DateFormat.Hm().format(end)}'),
      action: SnackBarAction(label: 'Undo', onPressed: undo),
    ),
  );
  return true;
}

/// Deletes [o], asking which dates when it repeats. False when the owner backs out.
Future<bool> deleteOccurrence(BuildContext context, Occurrence o) async {
  final db = context.db;
  final messenger = ScaffoldMessenger.of(context);
  var part = SeriesPart.all;
  if (o.event.repeat != 'none') {
    final p = await askPart(context, title: 'Delete which ones?', danger: true);
    if (p == null) return false;
    part = p;
  }
  final undo = await removeOccurrence(db, o.event, o.start, part: part);
  messenger
    ..removeCurrentSnackBar()
    ..showOnly(
      SnackBar(
        persist: false,
        content: const Text('Event deleted'),
        action: SnackBarAction(label: 'Undo', onPressed: undo),
      ),
    );
  return true;
}

/// Picks how [start]'s event repeats. The answer is the repeat and its rule, as [Event] keeps them.
Future<(String, String?)?> pickRepeat(BuildContext context, DateTime start, String repeat, String? rule) =>
    showSheet<(String, String?)>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _RepeatSheet(start: start, repeat: repeat, rule: rule),
    );

class _RepeatSheet extends StatefulWidget {
  const _RepeatSheet({required this.start, required this.repeat, required this.rule});
  final DateTime start;
  final String repeat;
  final String? rule;

  @override
  State<_RepeatSheet> createState() => _RepeatSheetState();
}

class _RepeatSheetState extends State<_RepeatSheet> {
  late String _repeat = widget.repeat;
  late final RepeatRule? _old = RepeatRule.parse(widget.rule);
  late String _freq = widget.repeat == 'custom' ? _old!.freq : 'WEEKLY';
  late int _every = widget.repeat == 'custom' ? _old!.interval : 1;
  late final Set<int> _days = {
    if (widget.repeat == 'custom' && _old!.freq == 'WEEKLY')
      for (final d in _old.days) d.$2,
  };

  /// Monthly and yearly: on the same date, the same weekday ("second Tuesday") or the last day.
  late String _on = switch (_old) {
    _ when widget.repeat != 'custom' => 'date',
    RepeatRule(:final days) when days.isNotEmpty => 'weekday',
    RepeatRule(:final monthDays) when monthDays.contains(-1) => 'last',
    _ => 'date',
  };
  late int? _count = _old?.count;
  late DateTime? _until = _old?.until;

  @override
  void initState() {
    super.initState();
    if (_days.isEmpty) _days.add(widget.start.weekday);
  }

  void _done() {
    if (_repeat == 'none') return Navigator.pop(context, ('none', null));
    if (_repeat != 'custom') {
      final end = const RepeatRule().ending(count: _count, until: _until).endPart;
      return Navigator.pop(context, (_repeat, end.isEmpty ? null : end));
    }
    final s = widget.start;
    final rule = RepeatRule(
      freq: _freq,
      interval: _every,
      count: _count,
      until: _until,
      days: switch (_freq) {
        'WEEKLY' => [for (final d in _days.toList()..sort()) (0, d)],
        'MONTHLY' || 'YEARLY' when _on == 'weekday' => [RepeatRule.nthWeekday(s)],
        _ => const [],
      },
      monthDays: (_freq == 'MONTHLY' || _freq == 'YEARLY') && _on == 'last' ? const [-1] : const [],
      months: _freq == 'YEARLY' && _on != 'date' ? [s.month] : const [],
    );
    Navigator.pop(context, ('custom', '$rule'));
  }

  Future<void> _pickEnd(String v) async {
    if (v == 'never') {
      setState(() => _count = _until = null);
    } else if (v == 'count') {
      setState(() {
        _count = 10;
        _until = null;
      });
    } else {
      final d = await showDatePicker(
        context: context,
        // The event may have been moved past the end it had.
        initialDate: clampDay(_until ?? addMonths(widget.start, 3), widget.start, DateTime(widget.start.year + 50)),
        firstDate: dateOnly(widget.start),
        lastDate: DateTime(widget.start.year + 50),
      );
      if (d == null || !mounted) return;
      setState(() {
        _until = DateTime(d.year, d.month, d.day, 23, 59, 59);
        _count = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = widget.start;
    final (nth, wd) = RepeatRule.nthWeekday(s);
    final weekday = RepeatRule(freq: 'MONTHLY', days: [(nth, wd)]).describe().replaceFirst('Every month on', 'On');
    return CalendarSheet(
      title: 'Repeat',
      done: _done,
      children: [
        GroupCard(
          children: [
            for (final e in repeatLabels.entries)
              ChoiceRow(title: e.value, selected: _repeat == e.key, onTap: () => setState(() => _repeat = e.key)),
            ChoiceRow(title: 'Custom', selected: _repeat == 'custom', onTap: () => setState(() => _repeat = 'custom')),
          ],
        ),
        if (_repeat == 'custom') ...[
          const SizedBox(height: 14),
          GroupCard(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
                child: Row(
                  children: [
                    const Expanded(child: Text('Every', style: TextStyle(fontSize: 16))),
                    _Stepper(value: _every, min: 1, max: 99, onChanged: (v) => setState(() => _every = v)),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(10),
                child: SizedBox(
                  width: double.infinity,
                  child: PillToggle<String>(
                    dense: true,
                    options: [
                      for (final (f, one) in const [
                        ('DAILY', 'Day'),
                        ('WEEKLY', 'Week'),
                        ('MONTHLY', 'Month'),
                        ('YEARLY', 'Year'),
                      ])
                        (f, _every == 1 ? one : '${one}s'),
                    ],
                    value: _freq,
                    onChanged: (v) => setState(() => _freq = v),
                  ),
                ),
              ),
              if (_freq == 'WEEKLY')
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Row(
                    children: [
                      for (var d = 1; d <= 7; d++)
                        Expanded(
                          child: _DayToggle(
                            day: d,
                            on: _days.contains(d),
                            // At least one day stays.
                            onTap: () =>
                                setState(() => _days.contains(d) && _days.length > 1 ? _days.remove(d) : _days.add(d)),
                          ),
                        ),
                    ],
                  ),
                ),
              if (_freq == 'MONTHLY' || _freq == 'YEARLY') ...[
                ChoiceRow(
                  title: _freq == 'YEARLY' ? 'On ${DateFormat('d MMMM').format(s)}' : 'On day ${s.day}',
                  selected: _on == 'date',
                  onTap: () => setState(() => _on = 'date'),
                ),
                ChoiceRow(
                  title: _freq == 'YEARLY' ? '$weekday of ${DateFormat.MMMM().format(s)}' : weekday,
                  selected: _on == 'weekday',
                  onTap: () => setState(() => _on = 'weekday'),
                ),
                ChoiceRow(
                  title: _freq == 'YEARLY' ? 'On the last day of ${DateFormat.MMMM().format(s)}' : 'On the last day',
                  selected: _on == 'last',
                  onTap: () => setState(() => _on = 'last'),
                ),
              ],
            ],
          ),
        ],
        if (_repeat != 'none') ...[
          const GroupLabel('Ends'),
          GroupCard(
            children: [
              ChoiceRow(title: 'Never', selected: _count == null && _until == null, onTap: () => _pickEnd('never')),
              ChoiceRow(
                title: _until == null ? 'On a date' : 'On ${DateFormat('d MMMM y').format(_until!)}',
                selected: _until != null,
                onTap: () => _pickEnd('until'),
              ),
              if (_count == null)
                ChoiceRow(title: 'After a number of times', selected: false, onTap: () => _pickEnd('count'))
              else
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'After $_count ${_count == 1 ? 'time' : 'times'}',
                          style: const TextStyle(fontSize: 16),
                        ),
                      ),
                      _Stepper(value: _count!, min: 1, max: 999, onChanged: (v) => setState(() => _count = v)),
                      Padding(
                        padding: const EdgeInsets.only(left: 8, right: 8),
                        child: Icon(Icons.check_rounded, size: 20, color: p.accent),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _DayToggle extends StatelessWidget {
  const _DayToggle({required this.day, required this.on, required this.onTap});
  final int day;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // The first of January 2024 was a Monday.
    final date = DateTime(2024, 1, day);
    return Semantics(
      selected: on,
      button: true,
      label: DateFormat.EEEE().format(date),
      excludeSemantics: true,
      child: Press(
        child: Center(
          child: Material(
            color: on ? p.accent : p.raised,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: SizedBox(
                width: 40,
                height: 40,
                child: Center(
                  child: Text(
                    DateFormat.E().format(date).substring(0, 1),
                    style: TextStyle(fontWeight: FontWeight.w600, color: on ? p.onAccent : p.ink),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Stepper extends StatelessWidget {
  const _Stepper({required this.value, required this.min, required this.max, required this.onChanged});
  final int value, min, max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton(
        tooltip: 'Less',
        onPressed: value > min ? () => onChanged(value - 1) : null,
        icon: const Icon(Icons.remove_rounded, size: 20),
      ),
      SizedBox(
        width: 34,
        child: Text(
          '$value',
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ),
      IconButton(
        tooltip: 'More',
        onPressed: value < max ? () => onChanged(value + 1) : null,
        icon: const Icon(Icons.add_rounded, size: 20),
      ),
    ],
  );
}

/// The owner's choices for the whole calendar, kept in the settings.
extension CalendarPrefs on AppSettings {
  /// Monday, Saturday or Sunday.
  int get firstWeekday => int.tryParse(raw('calendar.firstDay') ?? '') ?? DateTime.monday;
  bool get weekNumbers => raw('calendar.weekNumbers') == 'on';
  bool get tasksInCalendar => raw('calendar.tasks') != 'off';
  int get eventMinutes => int.tryParse(raw('calendar.length') ?? '') ?? 60;

  /// What a new event gets. Null is no notification.
  int? get eventReminder => switch (raw('calendar.remind')) {
    null || '' => 15,
    'none' => null,
    final s => int.tryParse(s),
  };
}

Future<void> showCalendarOptions(BuildContext context) =>
    showSheet<void>(context: context, isScrollControlled: true, builder: (sheet) => const _Options());

class _Options extends StatelessWidget {
  const _Options();

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    const days = [(DateTime.monday, 'Monday'), (DateTime.saturday, 'Saturday'), (DateTime.sunday, 'Sunday')];
    const lengths = [
      (15, '15 min'),
      (30, '30 min'),
      (45, '45 min'),
      (60, '1 hour'),
      (90, '1.5 hours'),
      (120, '2 hours'),
    ];
    final reminders = reminderChoices(allDay: false);
    Future<void> set(String key, String value) => s.setRaw(key, value);
    return CalendarSheet(
      title: 'Calendar settings',
      children: [
        GroupCard(
          children: [
            SwitchListTile(
              title: const Text('Show tasks'),
              value: s.tasksInCalendar,
              onChanged: (v) => set('calendar.tasks', v ? 'on' : 'off'),
            ),
            SwitchListTile(
              title: const Text('Week numbers'),
              value: s.weekNumbers,
              onChanged: (v) => set('calendar.weekNumbers', v ? 'on' : 'off'),
            ),
            ValueRow(
              title: 'Week starts on',
              value: days.firstWhere((d) => d.$1 == s.firstWeekday, orElse: () => days.first).$2,
              onTap: () async {
                final v = await choose(context, title: 'Week starts on', options: days, value: s.firstWeekday);
                if (v != null) await set('calendar.firstDay', '${v.value}');
              },
            ),
          ],
        ),
        const GroupLabel('New events'),
        GroupCard(
          children: [
            ValueRow(
              title: 'Length',
              value: lengths.where((l) => l.$1 == s.eventMinutes).firstOrNull?.$2 ?? '${s.eventMinutes} min',
              onTap: () async {
                final v = await choose(context, title: 'Length', options: lengths, value: s.eventMinutes);
                if (v != null) await set('calendar.length', '${v.value}');
              },
            ),
            ValueRow(
              title: 'Alert',
              value: reminderOptions[s.eventReminder] ?? '${s.eventReminder} min before',
              onTap: () async {
                final v = await choose<int?>(
                  context,
                  title: 'Alert',
                  options: [for (final r in reminders.entries) (r.key, r.value)],
                  value: s.eventReminder,
                );
                if (v != null) await set('calendar.remind', '${v.value ?? 'none'}');
              },
            ),
          ],
        ),
      ],
    );
  }
}

/// A row that says what is chosen and opens the choices.
class ValueRow extends StatelessWidget {
  const ValueRow({super.key, required this.title, required this.value, required this.onTap, this.leading});
  final String title;
  final String value;
  final VoidCallback? onTap;

  /// Stands before the value, such as a calendar's colour.
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final below = crampedText(context);
    final name = Text(title, style: const TextStyle(fontSize: 16));
    final now = Row(
      mainAxisAlignment: below ? MainAxisAlignment.start : MainAxisAlignment.end,
      children: [
        if (leading != null) ...[leading!, const SizedBox(width: 8)],
        Flexible(
          child: Text(
            value,
            textAlign: below ? TextAlign.left : TextAlign.right,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 15.5, color: p.muted),
          ),
        ),
      ],
    );
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
          child: Row(
            children: [
              if (below)
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [name, now]),
                )
              else ...[
                name,
                const SizedBox(width: 16),
                Expanded(child: now),
              ],
              const SizedBox(width: 2),
              Icon(Icons.chevron_right_rounded, size: 20, color: p.muted),
            ],
          ),
        ),
      ),
    );
  }
}

/// A calendar's or an event's colour.
Future<Picked<int?>?> pickColor(BuildContext context, {required int? value, required int ownColor}) => choose<int?>(
  context,
  title: 'Colour',
  value: value,
  options: [(null, 'Same as the calendar'), for (final (i, c) in calendarColors.indexed) (c, calendarColorNames[i])],
  leading: (c) => Dot(Color(c ?? ownColor), size: 18),
);

extension EventCopy on EventsCompanion {
  /// As a new event.
  EventsCompanion get fresh =>
      copyWith(id: const Value.absent(), uid: const Value.absent(), phoneBase: const Value.absent());
}

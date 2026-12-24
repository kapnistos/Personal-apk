import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/drafts.dart';
import '../../core/format.dart';
import '../../core/motion.dart';
import '../../core/press.dart';
import '../../core/reminders.dart';
import '../../core/repeat.dart' show occurrenceEnd;
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/snoozes.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../todo/todo_page.dart' show parseQuickTask;
import 'calendar_model.dart';
import 'calendar_sheets.dart';
import 'event_series.dart';
import 'feed_sync.dart';
import 'phone_calendar_sheet.dart';
import 'phone_calendars.dart';

import 'package:hub/core/snack.dart';
import 'package:url_launcher/url_launcher.dart';

Future<void> openEventEditor(
  BuildContext context, {
  Event? event,
  Event? copyOf,
  DateTime? at,
  DateTime? start,
  DateTime? end,
  int? calendarId,
  bool allDay = false,
  int? remindMinutes,
  String title = '',
}) {
  final hub = Hub.of(context);
  return Navigator.of(context).push(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => Hub(
        db: hub.db,
        settings: hub.settings,
        child: _EventEditor(
          event: event,
          copyOf: copyOf,
          at: at,
          start: start,
          end: end,
          calendarId: calendarId,
          allDay: allDay,
          remindMinutes: remindMinutes,
          title: title,
        ),
      ),
    ),
  );
}

class _EventEditor extends StatefulWidget {
  const _EventEditor({
    this.event,
    this.copyOf,
    this.at,
    this.start,
    this.end,
    this.calendarId,
    this.allDay = false,
    this.remindMinutes,
    this.title = '',
  });
  final Event? event;

  /// An event to start a new one from, for Duplicate. It is saved as a new event.
  final Event? copyOf;

  /// For a repeating event: the date that was opened. The editor shows that one, and asks on Save which ones to change.
  final DateTime? at;
  final DateTime? start;
  final DateTime? end;
  final int? calendarId;
  final bool allDay;
  final int? remindMinutes;
  final String title;

  @override
  State<_EventEditor> createState() => _EventEditorState();
}

class _EventEditorState extends State<_EventEditor> with WidgetsBindingObserver {
  late final Event? _source = widget.event ?? widget.copyOf;
  late final _title = TextEditingController(text: _source?.title ?? widget.title);
  late final _location = TextEditingController(text: _source?.location ?? '');
  late final _notes = TextEditingController(text: _source?.notes ?? '');
  late final DateTime? _at = widget.event == null ? null : widget.at ?? widget.event!.start;
  late DateTime _start = _at ?? _source?.start ?? widget.start ?? DateTime.now();
  late DateTime _end = widget.event != null
      ? occurrenceEnd(widget.event!, _at!)
      : _source?.end ?? widget.end ?? _start.add(const Duration(hours: 1));
  late bool _allDay = _source?.allDay ?? widget.allDay;
  late String _repeat = _source?.repeat ?? 'none';
  late String? _rule = _source?.rule;
  late int? _color = _source?.color;
  late int? _again = _source?.remindAgain;
  late int? _remind = _source == null ? (widget.remindMinutes ?? (widget.allDay ? -540 : 15)) : _source.remindMinutes;
  int? _calendarId;

  /// What the editor opened with, to tell whether closing it would lose anything.
  late final String _initial;
  bool _saved = false;

  String _snapshot() => [
    _title.text.trim(),
    _location.text.trim(),
    _notes.text.trim(),
    _start,
    _end,
    _allDay,
    _repeat,
    _rule,
    _remind,
    _again,
    _color,
    _calendarId,
  ].join('|');

  bool get _dirty => !_saved && _snapshot() != _initial;

  late AppDatabase _db;
  late AppSettings _settings;

  /// An existing event as it is in the database now: as opened, or as last kept when the app went away.
  late String _stored = _initial;

  @override
  void initState() {
    super.initState();
    _calendarId = _source?.calendarId ?? widget.calendarId;
    // All-day events store an exclusive end; the editor shows the last day.
    if (_source?.allDay == true) _end = addDays(_end, -1);
    if (_source == null) {
      // What the owner set for new events (Calendar settings).
      final prefs = context.getInheritedWidgetOfExactType<Hub>()!.settings;
      if (widget.end == null && !_allDay) _end = _start.add(Duration(minutes: prefs.eventMinutes));
      if (widget.remindMinutes == null && !_allDay) _remind = prefs.eventReminder;
    }
    _initial = _snapshot();
    // Typing changes whether back has to ask first.
    for (final c in [_title, _location, _notes]) {
      c.addListener(_typed);
    }
    WidgetsBinding.instance.addObserver(this);
    // A plain "New event" offers back one that was typed earlier and never saved.
    if (widget.event == null && widget.copyOf == null && widget.title.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _offerDraft());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _db = context.db;
    _settings = context.settings;
  }

  /// The phone may close the app while it is in the background, so what was typed is kept as it leaves.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) _keep();
  }

  static const _draft = Draft('draft.event');

  /// An existing event saves what was changed; a new one is only kept as a draft, so a half-finished event
  /// never turns up in the calendar on its own.
  void _keep() {
    if (_saved) return;
    if (widget.event != null) {
      // Which dates of a series to change is asked on Save, so nothing can be kept before that.
      if (_series) return;
      final now = _snapshot();
      if (now == _stored) return;
      _stored = now;
      _db.saveEvent(_companion(_calendarId ?? widget.event!.calendarId));
    } else if (_dirty && (_title.text.trim().isNotEmpty || _notes.text.trim().isNotEmpty)) {
      _draft.write(_settings, {
        'title': _title.text,
        'location': _location.text,
        'notes': _notes.text,
        'start': _start.toIso8601String(),
        'end': _end.toIso8601String(),
        'allDay': _allDay,
        'repeat': _repeat,
        'rule': _rule,
        'remind': _remind,
        'again': _again,
        'color': _color,
        'calendarId': _calendarId,
      });
    }
  }

  Future<void> _offerDraft() async {
    final d = _draft.read(_settings);
    if (d == null || !mounted) return;
    final restore = await askRestoreDraft(context, 'event');
    if (restore == null) return;
    // Either way it is answered: a restored draft lives in the editor now and is kept again if it is left.
    _draft.clear(_settings);
    if (!restore || !mounted) return;
    setState(() {
      _title.text = d['title'] as String? ?? '';
      _location.text = d['location'] as String? ?? '';
      _notes.text = d['notes'] as String? ?? '';
      _start = DateTime.tryParse(d['start'] as String? ?? '') ?? _start;
      _end = DateTime.tryParse(d['end'] as String? ?? '') ?? _end;
      _allDay = d['allDay'] as bool? ?? _allDay;
      _repeat = d['repeat'] as String? ?? _repeat;
      _rule = d['rule'] as String?;
      _remind = d['remind'] as int?;
      _again = d['again'] as int?;
      _color = d['color'] as int?;
      _calendarId = d['calendarId'] as int? ?? _calendarId;
    });
  }

  bool _wasDirty = false;
  bool get _series => widget.event != null && widget.event!.repeat != 'none';

  /// The day and time found in the title of a new event: "Lunch with Sam friday 13:00-14:00".
  ({String title, DateTime start, DateTime? end, bool allDay, String repeat})? _found;

  void _typed() {
    final found = widget.event == null ? whenInTitle(_title.text, on: _start) : null;
    if (_dirty != _wasDirty || found != _found) {
      setState(() {
        _wasDirty = _dirty;
        _found = found;
      });
    }
  }

  void _useFound() {
    final f = _found!;
    HapticFeedback.selectionClick();
    setState(() {
      final length = _end.difference(_start);
      _found = null;
      _allDay = f.allDay;
      _remind = reminderAfterAllDayToggle(_remind, allDay: f.allDay);
      _start = f.start;
      _end = f.allDay ? f.start : f.end ?? f.start.add(length > Duration.zero ? length : const Duration(hours: 1));
      if (f.repeat == 'weekdays') {
        _repeat = 'custom';
        _rule = 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR';
      } else if (f.repeat != 'none') {
        _repeat = f.repeat;
        _rule = null;
      }
      _title.value = TextEditingValue(
        text: f.title,
        selection: TextSelection.collapsed(offset: f.title.length),
      );
    });
  }

  /// Asks before throwing away changes; true when it is fine to close.
  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Discard changes?'),
        content: const Text('What you changed in this event is not saved yet.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Keep editing')),
          TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Discard')),
        ],
      ),
    );
    return discard == true;
  }

  Future<void> _close() async {
    if (await _confirmDiscard() && mounted) {
      // Discard means the event as it was opened, even if a change was kept when the app went away.
      if (widget.event != null && _stored != _initial) _db.saveEvent(widget.event!.toCompanion(false));
      if (widget.event == null) _draft.clear(_settings);
      _saved = true;
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Closed by back or a swipe: keep what was typed rather than losing it.
    _keep();
    _title.dispose();
    _location.dispose();
    _notes.dispose();
    super.dispose();
  }

  /// Choosing something means the title is done, so the keyboard does not come back after it.
  void _doneTyping() => FocusManager.instance.primaryFocus?.unfocus();

  Future<void> _pickDate(bool isStart) async {
    _doneTyping();
    final current = isStart ? _start : _end;
    final d = await showDatePicker(
      context: context,
      // A birthday that repeats from 1990 must still open the picker.
      initialDate: current,
      firstDate: current.year < 2000 ? DateTime(current.year) : DateTime(2000),
      lastDate: current.year > 2100 ? DateTime(current.year + 1) : DateTime(2100),
    );
    if (d == null || !mounted) return;
    setState(() {
      if (isStart) {
        // Move the end by whole days so it keeps its clock time across a summer time change.
        final days = daysBetween(_start, _end);
        _start = DateTime(d.year, d.month, d.day, _start.hour, _start.minute);
        _end = DateTime(d.year, d.month, d.day + days, _end.hour, _end.minute);
      } else {
        _end = DateTime(d.year, d.month, d.day, _end.hour, _end.minute);
        if (_end.isBefore(_start)) {
          // An all-day event then starts on the chosen day too, not at 23:00 the evening before.
          _start = _allDay
              ? DateTime(d.year, d.month, d.day, _start.hour, _start.minute)
              : _end.subtract(const Duration(hours: 1));
          if (_end.isBefore(_start)) _end = _start;
        }
      }
    });
  }

  Future<void> _pickTime(bool isStart) async {
    _doneTyping();
    final current = isStart ? _start : _end;
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(current),
      builder: (context, child) =>
          MediaQuery(data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true), child: child!),
    );
    if (t == null || !mounted) return;
    setState(() {
      final length = _end.difference(_start);
      if (isStart) {
        _start = DateTime(_start.year, _start.month, _start.day, t.hour, t.minute);
        _end = _start.add(length);
      } else {
        _end = DateTime(_end.year, _end.month, _end.day, t.hour, t.minute);
        if (!_end.isAfter(_start)) _end = addDays(_end, 1);
      }
    });
  }

  EventsCompanion _companion(int calendarId) {
    final title = _title.text.trim().isEmpty ? '(No title)' : _title.text.trim();
    var start = _start;
    var end = _end;
    if (_allDay) {
      start = dateOnly(_start);
      end = addDays(dateOnly(_end), 1);
    }
    return EventsCompanion(
      id: widget.event == null ? const Value.absent() : Value(widget.event!.id),
      calendarId: Value(calendarId),
      title: Value(title),
      location: Value(_location.text.trim()),
      notes: Value(_notes.text.trim()),
      start: Value(start),
      end: Value(end),
      allDay: Value(_allDay),
      repeat: Value(_repeat),
      rule: Value(widget.event == null ? ruleReaching(_rule, start) : _rule),
      remindMinutes: Value(_remind),
      remindAgain: Value(_remind == null ? null : _again),
      color: Value(_color),
    );
  }

  bool _saving = false;

  /// Saves into the picked calendar, or the first of your own. Save never waits on the calendar list: if no
  /// calendar of your own is left, "Personal" is made again rather than the button staying grey.
  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final cal = await _db.ownCalendar(_calendarId ?? widget.event?.calendarId);
      final event = widget.event;
      if (event == null) {
        await _db.saveEvent(_companion(cal.id));
      } else {
        var part = SeriesPart.all;
        if (_series && _dirty) {
          if (!mounted) return;
          // A new way to repeat can't be for one date alone.
          final one = _repeat == event.repeat && _rule == event.rule;
          final p = await askPart(context, title: 'Change which ones?', one: one);
          if (p == null) {
            if (mounted) setState(() => _saving = false);
            return;
          }
          part = p;
        }
        await changeOccurrence(_db, event, _at!, _companion(cal.id), part: part);
      }
      _saved = true;
      if (widget.event == null) _draft.clear(_settings);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showOnly(SnackBar(content: Text('Could not save the event: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return WatchBuilder<List<Calendar>>(
      watch: () => context.db.watchCalendars(),
      builder: (context, snap) {
        final cals = (snap.data ?? const <Calendar>[]).where((c) => !c.fixed).toList();
        final cal = cals.where((c) => c.id == _calendarId).firstOrNull ?? cals.firstOrNull;
        // The ones that fit this kind of event, plus whatever an older event already has.
        final reminders = {
          ...reminderChoices(allDay: _allDay),
          if (_remind != null) _remind: reminderOptions[_remind] ?? '$_remind minutes before',
        };
        return PopScope(
          // An existing event saves on back. A new one asks first when something was typed, so it is never lost
          // by accident; the close button always asks.
          canPop: (widget.event != null && !_series) || !_dirty,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) _series ? _save() : _close();
          },
          child: Scaffold(
            appBar: HubBar(
              leading: IconButton(tooltip: 'Close', icon: const Icon(Icons.close_rounded), onPressed: _close),
              title: Text(widget.event == null ? 'New event' : 'Edit event'),
              actions: [
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: FilledButton(onPressed: _saving ? null : _save, child: const Text('Save')),
                ),
              ],
            ),
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                  children: [
                    TextField(
                      controller: _title,
                      autofocus: widget.event == null,
                      textCapitalization: TextCapitalization.sentences,
                      style: Theme.of(context).textTheme.titleLarge,
                      decoration: const InputDecoration(hintText: 'Add title'),
                    ),
                    AnimatedSize(
                      duration: Motion.reduced(context) ? Duration.zero : Motion.swap,
                      curve: Motion.out,
                      alignment: Alignment.topLeft,
                      child: _found == null
                          ? const SizedBox(width: double.infinity)
                          : Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Press(
                                  child: ActionChip(
                                    avatar: Icon(Icons.event_available_rounded, size: 18, color: p.accent),
                                    label: Text(
                                      [
                                        DateFormat(_found!.allDay ? 'EEE d MMM' : 'EEE d MMM, HH:mm')
                                            .format(_found!.start),
                                        if (_found!.end != null) DateFormat.Hm().format(_found!.end!),
                                      ].join(' – '),
                                    ),
                                    tooltip: 'Use this time',
                                    onPressed: _useFound,
                                  ),
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(height: 16),
                    GroupCard(
                      children: [
                        SwitchListTile(
                          contentPadding: const EdgeInsets.only(left: 16, right: 10),
                          title: const Text('All day'),
                          value: _allDay,
                          onChanged: (v) => setState(() {
                            _allDay = v;
                            _remind = reminderAfterAllDayToggle(_remind, allDay: v);
                            _again = reminderAfterAllDayToggle(_again, allDay: v);
                            // An all-day event turned into a timed one gets real times, not 00:00 – 00:00.
                            if (!v) {
                              final (s, e) = timesAfterAllDayOff(_start, _end, DateTime.now());
                              _start = s;
                              _end = e;
                            }
                          }),
                        ),
                        _DateTimeLine(
                          label: 'Starts',
                          date: _start,
                          showTime: !_allDay,
                          onDate: () => _pickDate(true),
                          onTime: () => _pickTime(true),
                        ),
                        _DateTimeLine(
                          label: 'Ends',
                          date: _end,
                          showTime: !_allDay,
                          onDate: () => _pickDate(false),
                          onTime: () => _pickTime(false),
                        ),
                        if (!_allDay)
                          _DurationPresets(
                            duration: _end.difference(_start),
                            onSelect: (d) {
                              _doneTyping();
                              HapticFeedback.selectionClick();
                              setState(() => _end = _start.add(d));
                            },
                          ),
                      ],
                    ),
                    if (!_allDay && _end.isAfter(_start))
                      _Clash(
                        start: _start,
                        end: _end,
                        except: widget.event?.id,
                        onMove: (to) {
                          _doneTyping();
                          HapticFeedback.selectionClick();
                          setState(() {
                            _end = to.add(_end.difference(_start));
                            _start = to;
                          });
                        },
                        calendars: {for (final c in snap.data ?? const <Calendar>[]) c.id: c},
                      ),
                    const SizedBox(height: 14),
                    GroupCard(
                      children: [
                        ValueRow(
                          title: 'Repeat',
                          value: describeRepeat(_repeat, _rule),
                          onTap: () async {
                            _doneTyping();
                            final v = await pickRepeat(context, _start, _repeat, _rule);
                            if (v == null || !mounted) return;
                            setState(() {
                              _repeat = v.$1;
                              _rule = v.$2;
                            });
                          },
                        ),
                        ValueRow(
                          title: 'Alert',
                          value: reminders[_remind] ?? '$_remind minutes before',
                          onTap: () async {
                            _doneTyping();
                            final v = await choose<int?>(
                              context,
                              title: 'Alert',
                              options: [for (final r in reminders.entries) (r.key, r.value)],
                              value: _remind,
                            );
                            if (v != null && mounted) setState(() => _remind = v.value);
                          },
                        ),
                        if (_remind != null)
                          ValueRow(
                            title: 'Second alert',
                            value: _again == null ? 'None' : reminderOptions[_again] ?? '$_again minutes before',
                            onTap: () async {
                              _doneTyping();
                              final v = await choose<int?>(
                                context,
                                title: 'Second alert',
                                options: [
                                  (null, 'None'),
                                  for (final r in reminders.entries)
                                    if (r.key != null && r.key != _remind) (r.key, r.value),
                                ],
                                value: _again,
                              );
                              if (v != null && mounted) setState(() => _again = v.value);
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    GroupCard(
                      children: [
                        if (cal != null)
                          ValueRow(
                            title: 'Calendar',
                            value: cal.name,
                            leading: Dot(Color(cal.color)),
                            onTap: () async {
                              _doneTyping();
                              final v = await choose<int>(
                                context,
                                title: 'Calendar',
                                options: [for (final c in cals) (c.id, c.name)],
                                value: cal.id,
                                leading: (id) => Dot(Color(cals.firstWhere((c) => c.id == id).color), size: 18),
                              );
                              if (v != null && mounted) setState(() => _calendarId = v.value);
                            },
                          ),
                        ValueRow(
                          title: 'Colour',
                          value: _color == null ? 'Same as the calendar' : '',
                          leading: _color == null ? null : Dot(Color(_color!), size: 18),
                          onTap: () async {
                            _doneTyping();
                            final v = await pickColor(
                              context,
                              value: _color,
                              ownColor: cal?.color ?? calendarColors.first,
                            );
                            if (v != null && mounted) setState(() => _color = v.value);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _location,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(hintText: 'Place or meeting link'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _notes,
                      minLines: 3,
                      maxLines: 8,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(hintText: 'Notes'),
                    ),
                    if (widget.event != null) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          style: TextButton.styleFrom(foregroundColor: p.danger),
                          onPressed: () async {
                            final e = widget.event!;
                            final gone = await deleteOccurrence(
                              context,
                              Occurrence(e, _at!, occurrenceEnd(e, _at), Color(e.color ?? cal?.color ?? 0)),
                            );
                            if (!gone) return;
                            _saved = true;
                            if (context.mounted) Navigator.of(context).pop();
                          },
                          icon: const Icon(Icons.delete_outline_rounded),
                          label: const Text('Delete event'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Finds a day and a time in what was typed as a title. Null when there is none, so nothing is ever changed unasked.
/// A time without a day is on the day [on]; on today it is the next time the clock says so.
({String title, DateTime start, DateTime? end, bool allDay, String repeat})? whenInTitle(
  String text, {
  DateTime? now,
  DateTime? on,
}) {
  final time = r'\d{1,2}(?:[:.]\d{2})?\s?(?:am|pm)?';
  // "13:00-14:00" or "from 1pm to 3pm": the first time is read with the rest, the second is the end.
  final range = RegExp('\\b($time)\\s?(?:-|–|to|until)\\s?($time)\\b', caseSensitive: false).firstMatch(text);
  var line = text;
  String? until;
  if (range != null && RegExp('[:.]|[ap]m', caseSensitive: false).hasMatch(range[0]!)) {
    var from = range[1]!.trim();
    until = range[2]!.trim();
    // "1 to 3pm" means both in the afternoon.
    final half = RegExp(r'[ap]m$', caseSensitive: false).firstMatch(until)?[0];
    if (half != null && RegExp(r'^\d{1,2}$').hasMatch(from)) from = '$from$half';
    // In a range it is a time, also when written with a dot.
    from = from.replaceAll('.', ':');
    until = until.replaceAll('.', ':');
    if (RegExp(r'^\d{1,2}$').hasMatch(from)) from = '$from:00';
    if (RegExp(r'^\d{1,2}$').hasMatch(until)) until = '$until:00';
    final before = text.substring(0, range.start).replaceFirst(RegExp(r'\bfrom\s*$', caseSensitive: false), '');
    line = '$before${from.replaceAll(' ', '')}${text.substring(range.end)}';
  }
  final q = parseQuickTask(
    line,
    now: now,
    on: on == null || dateOnly(on) == dateOnly(now ?? DateTime.now()) ? null : on,
  );
  if (q.due == null) return null;
  final at = q.remindAt;
  DateTime? end;
  if (at != null && until != null) {
    final e = parseQuickTask('x today ${until.replaceAll(' ', '')}', now: DateTime(at.year, at.month, at.day)).remindAt;
    if (e != null) {
      end = DateTime(
        at.year,
        at.month,
        at.day + (e.hour * 60 + e.minute > at.hour * 60 + at.minute ? 0 : 1),
        e.hour,
        e.minute,
      );
    }
  }
  return (title: q.title, start: at ?? q.due!, end: end, allDay: at == null, repeat: q.repeat);
}

/// Says what else is planned at that time, and when there is room that day. It never stops anyone from saving.
class _Clash extends StatelessWidget {
  const _Clash({
    required this.start,
    required this.end,
    required this.except,
    required this.calendars,
    required this.onMove,
  });

  /// Takes the free time it offers.
  final ValueChanged<DateTime> onMove;
  final DateTime start, end;
  final int? except;
  final Map<int, Calendar> calendars;

  /// Far enough to see whether it still fits late that day.
  DateTime get _until => addDays(dateOnly(start), 1).add(end.difference(start));

  @override
  Widget build(BuildContext context) => WatchBuilder<List<Event>>(
    watch: () => context.db.watchEventsBetween(start, _until),
    args: (start, _until),
    builder: (context, snap) {
      final day = expand(
        snap.data ?? const [],
        calendars,
        start,
        _until,
      ).where((o) => !o.allDay && o.event.id != except).toList();
      final others = day.where((o) => o.start.isBefore(end) && o.end.isAfter(start)).toList();
      if (others.isEmpty) return const SizedBox.shrink();
      final o = others.first;
      final free = nextFree(day, start, end.difference(start));
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'At the same time as ${o.event.title}, ${DateFormat.Hm().format(o.start)} – ${DateFormat.Hm().format(o.end)}'
              '${others.length > 1 ? ', and ${others.length - 1} more' : ''}',
              style: TextStyle(color: Palette.of(context).muted, fontSize: 13.5, height: 1.4),
            ),
            if (free != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Press(
                  child: ActionChip(
                    avatar: Icon(Icons.update_rounded, size: 18, color: Palette.of(context).accent),
                    label: Text('Free at ${DateFormat.Hm().format(free)}'),
                    tooltip: 'Move it there',
                    onPressed: () => onMove(free),
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
}

class _DateTimeLine extends StatelessWidget {
  const _DateTimeLine({
    required this.label,
    required this.date,
    required this.showTime,
    required this.onDate,
    required this.onTime,
  });
  final String label;
  final DateTime date;
  final bool showTime;
  final VoidCallback onDate;
  final VoidCallback onTime;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget pill(String text, VoidCallback onTap) => Press(
      child: Material(
        color: p.raised,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Text(
              text,
              maxLines: 1,
              style: const TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w500,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 7, 10, 7),
      child: Row(
        children: [
          Text(label, style: const TextStyle(fontSize: 16)),
          const SizedBox(width: 12),
          // Large text wraps the time under the date rather than cutting it off.
          Expanded(
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 6,
              runSpacing: 6,
              children: [
                pill(DateFormat(date.year == DateTime.now().year ? 'EEE d MMM' : 'EEE d MMM y').format(date), onDate),
                if (showTime) pill(DateFormat.Hm().format(date), onTime),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DurationPresets extends StatelessWidget {
  const _DurationPresets({required this.duration, required this.onSelect});
  final Duration duration;
  final ValueChanged<Duration> onSelect;

  static const _options = [
    (Duration(minutes: 30), '30m'),
    (Duration(hours: 1), '1h'),
    (Duration(minutes: 90), '1.5h'),
    (Duration(hours: 2), '2h'),
  ];

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (d, label) in _options)
            _DurationChip(label: label, selected: duration == d, palette: p, onTap: () => onSelect(d)),
        ],
      ),
    );
  }
}

class _DurationChip extends StatelessWidget {
  const _DurationChip({required this.label, required this.selected, required this.palette, required this.onTap});
  final String label;
  final bool selected;
  final Palette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final bg = selected ? Color.alphaBlend(p.accent.withValues(alpha: 0.14), p.surface) : p.surface;
    final border = selected ? p.accent : p.line;
    final fg = selected ? p.ink : p.muted;
    return Semantics(
      button: true,
      selected: selected,
      child: Press(
        child: Material(
          color: bg,
          shape: StadiumBorder(side: BorderSide(color: border)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text(
                label,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: fg,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A link to an online meeting in an event, if it has one: the place first, then the notes.
Uri? meetingLink(Event e) {
  final links = RegExp(r'https?://[^\s<>"\)\]]+')
      .allMatches('${e.location} ${e.notes}')
      .map((m) => Uri.tryParse(m[0]!));
  const hosts = [
    'zoom.us',
    'meet.google.com',
    'teams.microsoft.com',
    'teams.live.com',
    'webex.com',
    'whereby.com',
    'meet.jit.si',
  ];
  return links.whereType<Uri>().where((u) => hosts.any((h) => u.host == h || u.host.endsWith('.$h'))).firstOrNull;
}

Uri _mapOf(String place) => Uri.https('www.google.com', '/maps/search/', {'api': '1', 'query': place});

/// "Friday 6 November" with "10:00 – 11:00" under it, or the range for longer events.
(String, String?) eventWhen(Occurrence o) {
  final e = o.event;
  final sameDay = dateOnly(o.start) == dateOnly(o.end.subtract(const Duration(seconds: 1)));
  String day(DateTime d) => DateFormat(d.year == DateTime.now().year ? 'EEEE d MMMM' : 'EEEE d MMMM y').format(d);
  if (e.allDay) {
    if (sameDay || !o.end.isAfter(o.start)) return (day(o.start), 'All day');
    final last = addDays(o.end, -1);
    return (
      '${DateFormat('EEE d MMM').format(o.start)} – ${DateFormat('EEE d MMM').format(last)}',
      'All day · ${daysBetween(dateOnly(o.start), dateOnly(last)) + 1} days',
    );
  }
  if (sameDay || !o.end.isAfter(o.start)) {
    final mins = o.end.difference(o.start).inMinutes;
    final length = mins <= 0
        ? ''
        : mins < 60
        ? ' · $mins min'
        : mins % 60 == 0
        ? ' · ${mins ~/ 60} h'
        : ' · ${mins ~/ 60} h ${mins % 60} min';
    final range = mins <= 0
        ? DateFormat.Hm().format(o.start)
        : '${DateFormat.Hm().format(o.start)} – ${DateFormat.Hm().format(o.end)}';
    return (day(o.start), '$range$length');
  }
  return ('${DateFormat('EEE d MMM, HH:mm').format(o.start)} –', DateFormat('EEE d MMM, HH:mm').format(o.end));
}

/// [o] as a message to send someone: what, when and where, and the link when it is online. Notes stay out of it.
String eventText(Occurrence o) {
  final (day, times) = eventWhen(o);
  final link = meetingLink(o.event)?.toString();
  return [
    o.event.title,
    [day, ?times].join(day.endsWith('–') ? ' ' : ', '),
    if (o.event.location.isNotEmpty) o.event.location,
    if (link != null && !o.event.location.contains(link)) link,
  ].join('\n');
}

Future<void> showEventDetails(BuildContext context, Occurrence o) {
  final db = context.db;
  return showSheet(
    context: context,
    isScrollControlled: true,
    builder: (sheet) {
      final p = Palette.of(sheet);
      final e = o.event;
      final (whenDay, whenSub) = eventWhen(o);
      final soon = startsIn(o, DateTime.now());
      Widget line(IconData icon, Widget child) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 24, child: Icon(icon, size: 20, color: p.muted)),
            const SizedBox(width: 16),
            Expanded(child: child),
          ],
        ),
      );
      Text plain(String text) => Text(text, style: const TextStyle(fontSize: 15.5, height: 1.4));
      final readOnly = e.fixed;
      // Long notes scroll inside the sheet instead of running off the bottom.
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.85),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(24, 0, 24, 20 + MediaQuery.paddingOf(sheet).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      width: 4,
                      decoration: BoxDecoration(color: o.color, borderRadius: BorderRadius.circular(2)),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(e.title, style: Theme.of(sheet).textTheme.titleLarge),
                          StreamBuilder<List<Calendar>>(
                            stream: db.watchCalendars(),
                            builder: (context, snap) {
                              final name = snap.data?.where((c) => c.id == e.calendarId).firstOrNull?.name;
                              return Text([?name, ?soon].join(' · '), style: TextStyle(color: p.muted, fontSize: 14));
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              line(
                Icons.schedule_rounded,
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    plain(whenDay),
                    if (whenSub != null) Text(whenSub, style: TextStyle(color: p.muted, fontSize: 14, height: 1.4)),
                  ],
                ),
              ),
              if (e.repeat != 'none') line(Icons.repeat_rounded, plain(describeRepeat(e.repeat, e.rule))),
              if (e.remindMinutes != null)
                line(
                  Icons.notifications_none_rounded,
                  plain(
                    [
                      for (final m in {e.remindMinutes, ?e.remindAgain}) reminderOptions[m] ?? '$m minutes before',
                    ].join('\n'),
                  ),
                ),
              if (e.location.isNotEmpty)
                line(
                  Icons.place_outlined,
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: SelectableText(e.location, style: const TextStyle(fontSize: 15.5, height: 1.4))),
                      if (!e.location.contains('://'))
                        TextButton(
                          onPressed: () => launchUrl(_mapOf(e.location), mode: LaunchMode.externalApplication),
                          child: const Text('Map'),
                        ),
                    ],
                  ),
                ),
              if (e.notes.isNotEmpty)
                line(Icons.notes_rounded, SelectableText(e.notes, style: const TextStyle(fontSize: 15.5, height: 1.4))),
              if (readOnly)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    'From a subscribed calendar. Edit it in the original app, or copy it to one of yours.',
                    style: TextStyle(color: p.muted, fontSize: 13.5, height: 1.4),
                  ),
                ),
              if (meetingLink(e) case final link?)
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: () => launchUrl(link, mode: LaunchMode.externalApplication),
                      icon: const Icon(Icons.videocam_outlined, size: 20),
                      label: const Text('Join'),
                    ),
                  ),
                ),
              const SizedBox(height: 4),
              Row(
                children: [
                  if (!readOnly)
                    IconButton(
                      tooltip: 'Delete',
                      style: IconButton.styleFrom(foregroundColor: p.danger),
                      onPressed: () {
                        Navigator.pop(sheet);
                        deleteOccurrence(context, o);
                      },
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  IconButton(
                    tooltip: 'Copy details',
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      Navigator.pop(sheet);
                      await Clipboard.setData(ClipboardData(text: eventText(o)));
                      messenger.showOnly(const SnackBar(persist: false, content: Text('Event details copied')));
                    },
                    icon: const Icon(Icons.copy_rounded, size: 21),
                  ),
                  const SizedBox(width: 8),
                  // Wraps to a second line rather than overflow with large text.
                  Expanded(
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton(
                          onPressed: () {
                            Navigator.pop(sheet);
                            openEventEditor(
                              context,
                              // A subscribed event lands in one of your own calendars.
                              copyOf: e.copyWith(
                                start: o.start,
                                end: o.end,
                                calendarId: readOnly ? -1 : e.calendarId,
                                skips: const Value(null),
                              ),
                            );
                          },
                          child: Text(readOnly ? 'Copy to my calendar' : 'Duplicate'),
                        ),
                        if (!readOnly)
                          FilledButton(
                            onPressed: () {
                              Navigator.pop(sheet);
                              openEventEditor(context, event: e, at: o.start);
                            },
                            child: const Text('Edit'),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

Future<void> editCalendar(BuildContext context, Calendar? cal) {
  final db = context.db;
  final name = TextEditingController(text: cal?.name ?? '');
  var color = cal?.color ?? calendarColors.first;
  final settings = context.settingsOnce;
  final link = cal?.icsUrl;
  final alertWas = link == null ? null : readFeedAlerts(settings.raw(feedAlertsKey))[feedKey(link)];
  var alert = alertWas;
  return showDialog(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (dialog, setState) => AlertDialog(
        // With the keyboard up a small phone has no room for all of it.
        scrollable: true,
        title: Text(cal == null ? 'New calendar' : 'Edit calendar'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              autofocus: true,
              decoration: const InputDecoration(hintText: 'Name'),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final (i, c) in calendarColors.indexed)
                  Semantics(
                    button: true,
                    selected: c == color,
                    label: calendarColorNames[i],
                    child: GestureDetector(
                      onTap: () => setState(() => color = c),
                      child: Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: Color(c),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: c == color ? Palette.of(dialog).ink : Colors.transparent,
                            width: 2.5,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            // Its events cannot be edited one by one, so they get one alert together.
            if (link != null) ...[
              const SizedBox(height: 18),
              DropdownButtonFormField<int?>(
                initialValue: alert,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Alert on this device'),
                items: [
                  for (final MapEntry(:key, :value) in reminderChoices(allDay: false).entries)
                    DropdownMenuItem(value: key, child: Text(value)),
                ],
                onChanged: (v) => setState(() => alert = v),
              ),
            ],
          ],
        ),
        actions: [
          if (cal != null)
            TextButton(
              style: TextButton.styleFrom(foregroundColor: Palette.of(dialog).danger),
              onPressed: () async {
                // New events need somewhere to go, so the last calendar of your own stays.
                final own = (await db.watchCalendars().first).where((c) => c.icsUrl == null && !c.onPhone);
                if (cal.icsUrl == null && !cal.onPhone && own.length <= 1) {
                  if (!dialog.mounted) return;
                  await showDialog<void>(
                    context: dialog,
                    builder: (c) => AlertDialog(
                      title: const Text('Keep one calendar'),
                      content: const Text(
                        'This is your only calendar, so new events have nowhere else to go. '
                        'Make another one first, or rename this one.',
                      ),
                      actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
                    ),
                  );
                  return;
                }
                if (!dialog.mounted) return;
                final ok = await showDialog<bool>(
                  context: dialog,
                  builder: (c) => AlertDialog(
                    title: Text(cal.onPhone ? 'Take it out of Ember?' : 'Delete calendar?'),
                    content: Text(
                      cal.onPhone
                          ? '"${cal.name}" and its events stay on your phone.'
                          : 'This deletes "${cal.name}" and all its events.',
                    ),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                      FilledButton(
                        onPressed: () => Navigator.pop(c, true),
                        child: Text(cal.onPhone ? 'Remove' : 'Delete'),
                      ),
                    ],
                  ),
                );
                if (ok == true) {
                  await db.deleteCalendar(cal.id);
                  if (dialog.mounted) Navigator.pop(dialog);
                }
              },
              child: Text(cal.onPhone ? 'Remove' : 'Delete'),
            ),
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              if (name.text.trim().isEmpty) return;
              await db.saveCalendar(
                CalendarsCompanion(
                  id: cal == null ? const Value.absent() : Value(cal.id),
                  name: Value(name.text.trim()),
                  color: Value(color),
                  visible: Value(cal?.visible ?? true),
                ),
              );
              if (link != null && alert != alertWas) {
                await settings.setRaw(feedAlertsKey, withFeedAlert(settings.raw(feedAlertsKey), link, alert));
                if (alert != null) await Reminders.instance.ensurePermission();
                await Reminders.instance.resync(db);
              }
              if (dialog.mounted) Navigator.pop(dialog);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
}

/// Subscribe to a calendar by its .ics link (Proton, Google, Outlook).
Future<void> subscribeCalendar(BuildContext context) {
  final db = context.db;
  final name = TextEditingController();
  final url = TextEditingController();
  var color = calendarColors[3];
  String? error;
  var busy = false;
  return showDialog(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (dialog, setState) {
        final p = Palette.of(dialog);
        return AlertDialog(
          title: const Text('Subscribe by link'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: name,
                    decoration: const InputDecoration(hintText: 'Name, e.g. Proton'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: url,
                    decoration: const InputDecoration(hintText: 'https://… .ics link'),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    children: [
                      for (final (i, c) in calendarColors.indexed)
                        Semantics(
                          button: true,
                          selected: c == color,
                          label: calendarColorNames[i],
                          child: GestureDetector(
                            onTap: () => setState(() => color = c),
                            child: Container(
                              width: 26,
                              height: 26,
                              decoration: BoxDecoration(
                                color: Color(c),
                                shape: BoxShape.circle,
                                border: Border.all(color: c == color ? p.ink : Colors.transparent, width: 2.5),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Proton: Settings → Calendars → your calendar → Share → Create link (full view).\n'
                    'Google: Calendar settings → Integrate calendar → Secret address in iCal format.\n'
                    'Outlook: Settings → Calendar → Shared calendars → Publish → ICS link.\n'
                    'Subscribed calendars are read-only and refresh every hour.',
                    style: TextStyle(color: p.muted, fontSize: 13.5, height: 1.5),
                  ),
                  if (error != null) ...[const SizedBox(height: 10), Text(error!, style: TextStyle(color: p.danger))],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      if (!url.text.trim().contains('://')) {
                        setState(() => error = 'Paste the full link, starting with https:// or webcal://');
                        return;
                      }
                      setState(() {
                        busy = true;
                        error = null;
                      });
                      final id = await db.saveCalendar(
                        CalendarsCompanion.insert(
                          name: name.text.trim().isEmpty ? 'Subscribed' : name.text.trim(),
                          color: color,
                          icsUrl: Value(url.text.trim()),
                        ),
                      );
                      final cal = (await db.watchCalendars().first).firstWhere((c) => c.id == id);
                      try {
                        await FeedSync.instance.sync(db, cal);
                        // Cancelled while it loaded: then it is not wanted.
                        if (!dialog.mounted) return await db.deleteCalendar(id);
                        Navigator.pop(dialog);
                      } catch (e) {
                        await db.deleteCalendar(id);
                        if (!dialog.mounted) return;
                        setState(() {
                          busy = false;
                          error = '$e';
                        });
                      }
                    },
              child: Text(busy ? 'Loading…' : 'Subscribe'),
            ),
          ],
        );
      },
    ),
  );
}

/// Calendar list for phones: show/hide, edit, add, subscribe, refresh.
Future<void> showCalendarsSheet(BuildContext context) {
  final db = context.db;
  return showSheet(
    context: context,
    isScrollControlled: true,
    builder: (sheet) => WatchBuilder<List<Calendar>>(
      watch: () => db.watchCalendars(),
      builder: (sheet, snap) {
        final p = Palette.of(sheet);
        final cals = snap.data ?? const <Calendar>[];
        Widget action(IconData icon, String title, VoidCallback onTap) => Press(
          child: ListTile(leading: Icon(icon), title: Text(title), onTap: onTap),
        );
        return CalendarSheet(
          title: 'Calendars',
          children: [
            GroupCard(
              children: [
                for (final c in cals)
                  ListTile(
                    contentPadding: const EdgeInsets.only(left: 8, right: 4),
                    horizontalTitleGap: 6,
                    onTap: () => db.saveCalendar(c.toCompanion(false).copyWith(visible: Value(!c.visible))),
                    leading: Checkbox(
                      value: c.visible,
                      activeColor: Color(c.color),
                      side: BorderSide(color: Color(c.color), width: 2),
                      onChanged: (v) => db.saveCalendar(c.toCompanion(false).copyWith(visible: Value(v ?? true))),
                    ),
                    title: Text(c.name),
                    subtitle: c.onPhone
                        ? Text(
                            PhoneCalendar.read(c.phone)!.account,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: p.muted, fontSize: 13),
                          )
                        : c.icsUrl == null
                        ? null
                        : Text(
                            c.syncedAt == null ? 'Subscribed' : 'Updated ${relativeTime(c.syncedAt!)}',
                            style: TextStyle(color: p.muted, fontSize: 13),
                          ),
                    trailing: IconButton(
                      tooltip: 'Edit ${c.name}',
                      icon: const Icon(Icons.more_horiz_rounded),
                      onPressed: () => editCalendar(context, c),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            GroupCard(
              indent: 56,
              children: [
                action(Icons.add_rounded, 'New calendar', () => editCalendar(context, null)),
                if (PhoneCalendars.instance != null)
                  action(Icons.smartphone_rounded, 'Calendars on this phone', () => showPhoneCalendars(context)),
                action(Icons.link_rounded, 'Subscribe by link', () => subscribeCalendar(context)),
                if (cals.any((c) => c.icsUrl != null))
                  action(Icons.sync_rounded, 'Update subscribed calendars', () async {
                    final messenger = ScaffoldMessenger.of(context);
                    for (final c in cals.where((c) => c.icsUrl != null)) {
                      try {
                        await FeedSync.instance.sync(db, c);
                      } catch (e) {
                        messenger.showOnly(SnackBar(persist: false, content: Text('$e')));
                      }
                    }
                  }),
                action(Icons.tune_rounded, 'Calendar settings', () => showCalendarOptions(context)),
              ],
            ),
          ],
        );
      },
    ),
  );
}

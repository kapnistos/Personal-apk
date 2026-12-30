import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/db/database.dart';
import '../../core/live_column.dart';
import '../../core/motion.dart';
import '../../core/press.dart';
import '../../core/reminders.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import '../../core/widgets.dart';
import '../../shell/reminder_trouble_card.dart';
import '../../shell/shell.dart' show aboveBar;
import 'alarms.dart';
import 'wake_card.dart';

import 'package:hub/core/snack.dart';

const clockColor = Color(0xFF3E6A9A);

enum ClockView { alarms, timer, stopwatch }

/// Alarms, a timer (with focus presets) and a stopwatch.
class ClockPage extends StatefulWidget {
  const ClockPage({super.key, this.initial = ClockView.alarms});
  final ClockView initial;

  @override
  State<ClockPage> createState() => _ClockPageState();
}

class _ClockPageState extends State<ClockPage> {
  late ClockView _view = widget.initial;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: HubBar(title: const Text('Clock')),
      floatingActionButton: _view == ClockView.alarms
          ? aboveBar(
              FloatingActionButton.extended(
                onPressed: () => editAlarm(context),
                icon: const Icon(Icons.add_alarm_rounded),
                label: const Text('New alarm'),
              ),
            )
          : null,
      body: ContentWidth(
        maxWidth: 960,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PillTabs<ClockView>(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              options: const [
                (ClockView.alarms, 'Alarms'),
                (ClockView.timer, 'Timer'),
                (ClockView.stopwatch, 'Stopwatch'),
              ],
              value: _view,
              onChanged: (v) => setState(() => _view = v),
            ),
            if (_view != ClockView.stopwatch)
              const ReminderTroubleCard(alarms: true, padding: EdgeInsets.fromLTRB(16, 12, 16, 0)),
            Expanded(
              child: SwapFade(
                scale: 1,
                child: switch (_view) {
                  ClockView.alarms => const _AlarmsView(key: ValueKey('alarms')),
                  ClockView.timer => const _TimerView(key: ValueKey('timer')),
                  ClockView.stopwatch => const _StopwatchView(key: ValueKey('stopwatch')),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Saves [alarms] and rebuilds the ring schedule, asking for notification permission the first time.
Future<void> saveAlarms(AppSettings s, List<Alarm> alarms) async {
  await s.setRaw(alarmsKey, writeAlarms(alarms));
  await rescheduleRings(s);
}

/// Makes the ring schedule again, asking for notification permission the first time.
Future<void> rescheduleRings(AppSettings s) async {
  final r = Reminders.instance;
  await r.ensurePermission();
  await r.resync(s.database);
}

class _AlarmsView extends StatelessWidget {
  const _AlarmsView({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final alarms = readAlarms(s.raw(alarmsKey));
    return ClockBuilder(
      builder: (context, now) {
        if (alarms.isEmpty) {
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    NextRing(now: now),
                    _Snoozed(now),
                    WakeCard(now: now),
                  ],
                ),
              ),
              const Expanded(
                child: EmptyState(
                  icon: Icons.alarm_rounded,
                  title: 'No alarms',
                  message: 'Set one for the morning with New alarm, or ask Ember: "wake me at 7".',
                ),
              ),
            ],
          );
        }
        return LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= 760;
            return ListView(
              primary: true,
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 140),
              children: [
                NextRing(now: now),
                _Snoozed(now),
                WakeCard(now: now),
                const SizedBox(height: 14),
                if (wide)
                  for (var i = 0; i < alarms.length; i += 2)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _AlarmTile(alarm: alarms[i], all: alarms, now: now),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: i + 1 < alarms.length
                                ? _AlarmTile(alarm: alarms[i + 1], all: alarms, now: now)
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ),
                    )
                else
                  LiveColumn(
                    children: [
                      for (final a in alarms)
                        Padding(
                          key: ValueKey(a.id),
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _AlarmTile(alarm: a, all: alarms, now: now),
                        ),
                    ],
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

/// The alarms that ring again in a few minutes, each with a way to stop that.
class _Snoozed extends StatelessWidget {
  const _Snoozed(this.now);
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    // Snooze is tapped on the notification, which writes to the database behind the settings' back.
    return WatchBuilder<List<Setting>>(
      watch: () => (db.select(db.settings)..where((s) => s.key.isIn(const [snoozeKey, alarmsKey]))).watch(),
      builder: (context, snap) {
        final raw = {for (final s in snap.data ?? const <Setting>[]) s.key: s.value};
        return Column(
          children: [
            for (final z in activeSnoozes(raw, now))
              Card(
                child: ListTile(
                  leading: const Icon(Icons.snooze_rounded),
                  title: Text('${z.label} rings again at ${DateFormat.Hm().format(z.at)}'),
                  trailing: TextButton(
                    onPressed: () async {
                      final left = readSnoozes(raw[snoozeKey]).where((x) => x.alarm != z.alarm).toList();
                      await db.writeSetting(snoozeKey, writeSnoozes(left));
                      await Reminders.instance.resync(db);
                    },
                    child: const Text('Cancel'),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _AlarmTile extends StatelessWidget {
  const _AlarmTile({required this.alarm, required this.all, required this.now});
  final Alarm alarm;
  final List<Alarm> all;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final p = Palette.of(context);
    final active = alarm.activeAt(now);
    final next = active ? alarm.nextAfter(now) : null;
    final skipped = alarm.repeats && alarm.skipUntil != null && alarm.skipUntil! > now.millisecondsSinceEpoch && active;
    final sub = [
      if (alarm.label.isNotEmpty) alarm.label,
      alarm.daysLabel,
      if (next != null) ringsIn(next, now),
      if (skipped) 'next one skipped',
    ].join(' · ');
    void replace(Alarm a) => saveAlarms(s, [for (final x in all) x.id == a.id ? a : x]);
    return Dismissible(
      key: ValueKey('alarm-${alarm.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        decoration: BoxDecoration(color: p.danger, borderRadius: BorderRadius.circular(14)),
        child: Icon(Icons.delete_outline_rounded, color: textOn(p.danger)),
      ),
      onDismissed: (_) {
        deleteAlarm(context, s, alarm);
      },
      child: Press(
        child: Material(
          color: p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: p.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => editAlarm(context, alarm: alarm),
            onLongPress: alarm.repeats && active
                ? () {
                    HapticFeedback.mediumImpact();
                    final ring = alarm.nextAfter(now, honourSkip: false);
                    if (ring == null) return;
                    replace(
                      skipped
                          ? alarm.copyWith(clearSkip: true)
                          : alarm.copyWith(skipUntil: ring.add(const Duration(minutes: 1)).millisecondsSinceEpoch),
                    );
                    ScaffoldMessenger.of(context)
                      ..removeCurrentSnackBar()
                      ..showOnly(
                        SnackBar(persist: false, content: Text(skipped ? 'Next alarm back on' : 'Next alarm skipped')),
                      );
                  }
                : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(alarm.time, style: numeralStyle(38, color: active ? p.ink : p.muted)),
                        const SizedBox(height: 4),
                        Text(
                          sub,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.muted, fontSize: 13.5),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    value: active,
                    onChanged: (v) {
                      HapticFeedback.selectionClick();
                      replace(v ? armed(alarm, DateTime.now()) : alarm.copyWith(on: false, clearSkip: true));
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Takes [alarm] away, with an Undo that puts back only this one: what was changed since stays changed.
void deleteAlarm(BuildContext context, AppSettings s, Alarm alarm) {
  removeAlarm(s, alarm.id);
  showUndo(context, 'Alarm deleted', () {
    final now = readAlarms(s.raw(alarmsKey));
    saveAlarms(s, withAlarmBack(now, alarm));
  });
}

/// Adds or edits an alarm in a sheet.
Future<void> editAlarm(BuildContext context, {Alarm? alarm}) async {
  final s = context.settings;
  var minutes = alarm?.minutes ?? 7 * 60;
  var days = alarm?.days ?? 0;
  final label = TextEditingController(text: alarm?.label ?? '');
  final answer = await showSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final p = Palette.of(ctx);
        final preview = Alarm(id: 0, minutes: minutes, days: days);
        final at = armed(preview, DateTime.now()).nextAfter(DateTime.now());
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
          child: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Press(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () async {
                          final t = await showTimePicker(
                            context: ctx,
                            initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60),
                            builder: (c, child) =>
                                MediaQuery(data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true), child: child!),
                          );
                          if (t != null) setSheet(() => minutes = t.hour * 60 + t.minute);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(preview.time, style: numeralStyle(64)),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (at != null)
                    Center(
                      child: Text(
                        'Rings ${ringsIn(at, DateTime.now())}',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: p.muted),
                      ),
                    ),
                  const SizedBox(height: 14),
                  Center(
                    child: DayDots(
                      children: [
                        for (var d = 1; d <= 7; d++)
                          DayDot(
                            letter: weekdayLetters[d - 1],
                            tooltip: weekdayShort[d - 1],
                            on: days & (1 << (d - 1)) != 0,
                            onTap: () => setSheet(() => days ^= 1 << (d - 1)),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    children: [
                      for (final (v, l) in const [
                        (0, 'Once'),
                        (0x1f, 'Weekdays'),
                        (0x60, 'Weekends'),
                        (0x7f, 'Every day'),
                      ])
                        ChoiceChip(label: Text(l), selected: days == v, onSelected: (_) => setSheet(() => days = v)),
                    ],
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: label,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(labelText: 'Label (optional)', hintText: 'Gym, lecture, pills…'),
                  ),
                  const SizedBox(height: 18),
                  FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Save')),
                  if (alarm != null)
                    TextButton(
                      style: TextButton.styleFrom(foregroundColor: p.danger),
                      onPressed: () => Navigator.pop(ctx, 'delete'),
                      child: const Text('Delete alarm'),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
  final text = label.text.trim();
  label.dispose();
  if (answer == 'delete' && alarm != null) {
    if (context.mounted) deleteAlarm(context, s, alarm);
    return;
  }
  if (answer != 'save') return;
  final all = readAlarms(s.raw(alarmsKey));
  final base = alarm ?? Alarm(id: freeAlarmId(all), minutes: minutes);
  final next = armed(base.copyWith(minutes: minutes, days: days, label: text), DateTime.now());
  await saveAlarms(s, [
    for (final x in all)
      if (x.id != next.id) x,
    next,
  ]);
  if (context.mounted) {
    final at = next.nextAfter(DateTime.now());
    if (at != null) {
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showOnly(SnackBar(persist: false, content: Text('Alarm rings ${ringsIn(at, DateTime.now())}')));
    }
  }
}

/// One weekday to switch on or off.
class DayDot extends StatelessWidget {
  const DayDot({super.key, required this.letter, required this.tooltip, required this.on, required this.onTap});
  final String letter;
  final String tooltip;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Tooltip(
      message: tooltip,
      child: Press(
        child: Semantics(
          button: true,
          selected: on,
          label: tooltip,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            child: LayoutBuilder(
              builder: (context, box) {
                final side = box.maxWidth.isFinite ? math.min(40.0, math.max(0.0, box.maxWidth - 4)) : 40.0;
                return Padding(
                  padding: EdgeInsets.symmetric(horizontal: 2, vertical: math.max(4.0, (48 - side) / 2)),
                  child: Center(
                    child: AnimatedContainer(
                      duration: Motion.press,
                      curve: Motion.out,
                      width: side,
                      height: side,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: on ? p.accent : Colors.transparent,
                        border: Border.all(color: on ? p.accent : p.line),
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          letter,
                          // As large as the circle takes.
                          textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
                          style: TextStyle(fontWeight: FontWeight.w600, color: on ? p.onAccent : p.ink),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// The seven [DayDot]s of a week on one line, however narrow the screen.
class DayDots extends StatelessWidget {
  const DayDots({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 336),
    child: Row(children: [for (final d in children) Expanded(child: d)]),
  );
}

/// Starts the timer for [length] and schedules its ring. Used by the Timer tab and the assistant.
Future<void> startClockTimer(AppSettings s, Duration length, {String label = ''}) async {
  final ms = length.inMilliseconds;
  final t = ClockTimer(endsAt: DateTime.now().millisecondsSinceEpoch + ms, total: ms, label: label);
  await s.setRaw(timerKey, jsonEncode(t.toJson()));
  await rescheduleRings(s);
}

/// Stops the timer (the assistant's Undo).
Future<void> stopClockTimer(AppSettings s) async {
  await s.setRaw(timerKey, '');
  await rescheduleRings(s);
}

/// Sets an alarm at [minutes] after midnight; used by the assistant. Returns the alarm.
Future<Alarm> addAlarm(AppSettings s, int minutes, {String label = '', int days = 0}) async {
  final all = readAlarms(s.raw(alarmsKey));
  final a = armed(Alarm(id: freeAlarmId(all), minutes: minutes, label: label, days: days), DateTime.now());
  await saveAlarms(s, [...all, a]);
  return a;
}

/// Removes an alarm again (the assistant's Undo).
Future<void> removeAlarm(AppSettings s, int id) => saveAlarms(s, [
  for (final a in readAlarms(s.raw(alarmsKey)))
    if (a.id != id) a,
]);

class _TimerView extends StatefulWidget {
  const _TimerView({super.key});

  @override
  State<_TimerView> createState() => _TimerViewState();
}

class _TimerViewState extends State<_TimerView> {
  Timer? _tick;

  /// Whether the last build showed a timer.
  var _shown = false;
  var _pick = const Duration(minutes: 5);
  static const _presets = [
    (Duration(minutes: 1), '1 min', ''),
    (Duration(minutes: 5), '5 min', ''),
    (Duration(minutes: 10), '10 min', ''),
    (Duration(minutes: 25), 'Focus 25', 'Focus done, take 5'),
    (Duration(minutes: 50), 'Focus 50', 'Focus done, take 10'),
    (Duration(minutes: 5), 'Break 5', 'Break over'),
  ];

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted) return;
      final now = _running != null;
      // Once more when it ends, or "Done" would stay up for good.
      if (now || _shown) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  ClockTimer? get _running {
    final t = ClockTimer.parse(context.settings.raw(timerKey));
    if (t == null) return null;
    if (!t.paused && t.endsAt <= DateTime.now().millisecondsSinceEpoch - 60000) return null;
    return t;
  }

  Future<void> _save(ClockTimer? t) async {
    final s = context.settingsOnce;
    await s.setRaw(timerKey, t == null ? '' : jsonEncode(t.toJson()));
    await rescheduleRings(s);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = context.settings;
    final t = _running;
    _shown = t != null;
    final now = DateTime.now();
    if (t == null) {
      return ListView(
        primary: true,
        padding: const EdgeInsets.fromLTRB(20, 28, 20, 140),
        children: [
          Center(
            child: Press(
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () async {
                  final d = await _pickDuration(context, _pick);
                  if (d != null && d > Duration.zero && mounted) setState(() => _pick = d);
                },
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(clockText(_pick), style: numeralStyle(68)),
                  ),
                ),
              ),
            ),
          ),
          Center(
            child: Text(
              'Tap the time to change it',
              textAlign: TextAlign.center,
              style: TextStyle(color: p.muted),
            ),
          ),
          const SizedBox(height: 22),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (d, l, label) in _presets)
                ActionChip(
                  label: Text(l),
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    startClockTimer(s, d, label: label).then((_) => mounted ? setState(() {}) : null);
                  },
                ),
            ],
          ),
          const SizedBox(height: 28),
          Center(
            child: FilledButton.icon(
              onPressed: () => startClockTimer(s, _pick).then((_) => mounted ? setState(() {}) : null),
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('Start'),
            ),
          ),
        ],
      );
    }
    final left = t.left(now);
    final done = !t.paused && left == Duration.zero;
    final progress = t.total == 0 ? 0.0 : 1 - left.inMilliseconds / t.total;
    return ListView(
      primary: true,
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 140),
      children: [
        Center(
          child: SizedBox(
            width: 240,
            height: 240,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox.expand(
                  child: CircularProgressIndicator(
                    value: progress.clamp(0.0, 1.0),
                    strokeWidth: 6,
                    backgroundColor: p.raised,
                    strokeCap: StrokeCap.round,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(done ? 'Done' : clockText(left), style: numeralStyle(52)),
                      ),
                      if (t.label.isNotEmpty || t.paused)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            t.paused ? 'Paused' : t.label,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: p.muted),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 28),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 10,
          children: [
            OutlinedButton(
              onPressed: () {
                final settings = context.settingsOnce;
                _save(null);
                if (done) return;
                // It counts on from where it was: a running timer by the clock, a paused one where it stood.
                showUndo(context, 'Timer cancelled', () {
                  // Works after leaving the page too, but never takes the place of a timer started since.
                  if (ClockTimer.parse(settings.raw(timerKey)) != null) return;
                  settings.setRaw(timerKey, jsonEncode(t.toJson())).then((_) => rescheduleRings(settings));
                });
              },
              child: Text(done ? 'Clear' : 'Cancel'),
            ),
            if (!done)
              FilledButton.icon(
                onPressed: () {
                  HapticFeedback.selectionClick();
                  _save(
                    t.paused
                        ? ClockTimer(
                            endsAt: DateTime.now().millisecondsSinceEpoch + t.pausedLeft!,
                            total: t.total,
                            label: t.label,
                          )
                        : ClockTimer(endsAt: t.endsAt, total: t.total, label: t.label, pausedLeft: left.inMilliseconds),
                  );
                },
                icon: Icon(t.paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
                label: Text(t.paused ? 'Resume' : 'Pause'),
              ),
            if (!done && !t.paused) ...[
              OutlinedButton(
                onPressed: () => _save(ClockTimer(endsAt: t.endsAt + 60000, total: t.total + 60000, label: t.label)),
                child: const Text('+1 min'),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

Future<Duration?> _pickDuration(BuildContext context, Duration start) async {
  var h = start.inHours, m = start.inMinutes % 60, sec = start.inSeconds % 60;
  return showSheet<Duration>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final itemExtent = math.max(40.0, MediaQuery.textScalerOf(ctx).scale(26) * 1.45);
        Widget wheel(int count, int value, String unit, ValueChanged<int> on) => Expanded(
          child: Column(
            children: [
              SizedBox(
                height: 150,
                child: ListWheelScrollView.useDelegate(
                  controller: FixedExtentScrollController(initialItem: value),
                  itemExtent: itemExtent,
                  physics: const FixedExtentScrollPhysics(),
                  onSelectedItemChanged: (v) {
                    HapticFeedback.selectionClick();
                    on(v);
                  },
                  childDelegate: ListWheelChildBuilderDelegate(
                    childCount: count,
                    builder: (_, i) => Center(child: Text(i.toString().padLeft(2, '0'), style: numeralStyle(26))),
                  ),
                ),
              ),
              Text(unit, style: TextStyle(color: Palette.of(ctx).muted)),
            ],
          ),
        );
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    wheel(24, h, 'hours', (v) => h = v),
                    wheel(60, m, 'min', (v) => m = v),
                    wheel(60, sec, 'sec', (v) => sec = v),
                  ],
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(ctx, Duration(hours: h, minutes: m, seconds: sec)),
                    child: const Text('Done'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _StopwatchView extends StatefulWidget {
  const _StopwatchView({super.key});

  @override
  State<_StopwatchView> createState() => _StopwatchViewState();
}

/// Kept in settings (quietly) so it keeps running while the app is closed.
class _StopwatchViewState extends State<_StopwatchView> {
  // Ten redraws a second is all tenths need; a per-frame ticker would redraw 60 to 120 times.
  Timer? _ticker;

  void _startTicking() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (mounted) setState(() {});
    });
  }

  int? _startedAt;
  int _before = 0;
  List<int> _laps = [];

  @override
  void initState() {
    super.initState();
    try {
      final j = jsonDecode(context.settingsOnce.raw(stopwatchKey) ?? '{}');
      if (j is Map) {
        _startedAt = j['start'] is int ? j['start'] as int : null;
        _before = j['before'] is int ? j['before'] as int : 0;
        _laps = [
          for (final l in (j['laps'] is List ? j['laps'] as List : const []))
            if (l is int) l,
        ];
      }
    } catch (_) {}
    if (_startedAt != null) _startTicking();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  // Never below what was counted before, also when the phone's clock is set back.
  int get _elapsed =>
      _before + (_startedAt == null ? 0 : math.max(0, DateTime.now().millisecondsSinceEpoch - _startedAt!));

  void _persist() => context.settingsOnce.setRaw(
    stopwatchKey,
    jsonEncode({'start': ?_startedAt, 'before': _before, 'laps': _laps}),
    quiet: true,
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final running = _startedAt != null;
    final elapsed = _elapsed;
    return ListView(
      primary: true,
      padding: const EdgeInsets.fromLTRB(20, 36, 20, 140),
      children: [
        Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(clockText(Duration(milliseconds: elapsed), tenths: true), style: numeralStyle(60)),
          ),
        ),
        const SizedBox(height: 28),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 10,
          children: [
            OutlinedButton(
              // While running, Lap always works (the first frame after Start can still read 0 ms).
              onPressed: elapsed == 0 && !running
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        if (running) {
                          _laps.insert(0, _elapsed);
                        } else {
                          _before = 0;
                          _laps = [];
                        }
                      });
                      _persist();
                    },
              child: Text(running ? 'Lap' : 'Reset'),
            ),
            FilledButton(
              onPressed: () {
                HapticFeedback.selectionClick();
                setState(() {
                  if (running) {
                    // Now, not as last drawn: a lap just before must never be longer than the total.
                    _before = _elapsed;
                    _startedAt = null;
                    _ticker?.cancel();
                  } else {
                    _startedAt = DateTime.now().millisecondsSinceEpoch;
                    _startTicking();
                  }
                });
                _persist();
              },
              child: Text(running ? 'Stop' : 'Start'),
            ),
          ],
        ),
        const SizedBox(height: 24),
        for (final (i, lap) in _laps.indexed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
            child: Builder(
              builder: (context) {
                final split =
                    '+${clockText(Duration(milliseconds: lap - (i + 1 < _laps.length ? _laps[i + 1] : 0)), tenths: true)}';
                final total = clockText(Duration(milliseconds: lap), tenths: true);
                if (crampedText(context)) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Lap ${_laps.length - i}', style: TextStyle(color: p.muted)),
                      Row(
                        children: [
                          Text(
                            split,
                            style: TextStyle(color: p.muted, fontFeatures: const [FontFeature.tabularFigures()]),
                          ),
                          const Spacer(),
                          Text(total, style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
                        ],
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(
                      child: Text('Lap ${_laps.length - i}', maxLines: 1, style: TextStyle(color: p.muted)),
                    ),
                    Text(
                      split,
                      style: TextStyle(color: p.muted, fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                    const SizedBox(width: 16),
                    Text(total, style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }
}

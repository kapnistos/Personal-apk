import 'package:flutter/material.dart';

import '../../core/format.dart';
import '../../core/press.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import '../../core/watch_builder.dart';
import 'alarms.dart';
import 'clock_page.dart' show DayDot, rescheduleRings;
import 'first_event.dart';

Future<void> saveWake(AppSettings s, WakeSettings w) async {
  await s.setRaw(wakeKey, w.write());
  if (!w.on) {
    // Off is off: nor does it ring again after a snooze. From the database, where the notification wrote it.
    final db = s.database;
    final all = readSnoozes((await db.readSettings())[snoozeKey]);
    final left = [
      for (final z in all)
        if (z.alarm != wakeAlarmId) z,
    ];
    if (left.length < all.length) await db.writeSetting(snoozeKey, writeSnoozes(left));
  }
  await rescheduleRings(s);
}

/// Says when the next alarm rings, whatever kind it is, or that none will.
class NextRing extends StatelessWidget {
  const NextRing({super.key, required this.now});
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final db = context.db;
    return WatchBuilder<PlannedRing?>(
      watch: () => watchNextRing(db),
      // Again every minute, or the one that just rang would stay.
      args: (now.day, now.hour, now.minute),
      builder: (context, snap) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
        child: Text(
          snap.connectionState == ConnectionState.waiting && !snap.hasData ? '' : describeRing(snap.data, now),
          style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}

/// The alarm that follows the first event of the day: when it rings and why. A tap changes it.
class WakeCard extends StatelessWidget {
  const WakeCard({super.key, required this.now});
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final s = context.settings, db = context.db, p = Palette.of(context);
    final raw = s.raw(wakeKey);
    final w = WakeSettings.parse(raw);
    Widget card(String? title, String text) => Press(
      child: Material(
        color: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: p.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => editWake(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 10, 14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Wake me before my first event', style: TextStyle(fontWeight: FontWeight.w600)),
                      if (title != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(title, style: numeralStyle(24)),
                        ),
                      const SizedBox(height: 4),
                      Text(text, style: TextStyle(color: p.muted, fontSize: 13.5)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Semantics(
                  label: 'Wake me before my first event',
                  child: Switch(
                    value: w.on,
                    // The first time, what it would do is shown before anything is set.
                    onChanged: (v) => v && raw == null
                        ? editWake(context)
                        : saveWake(
                            s,
                            WakeSettings(
                              on: v,
                              lead: w.lead,
                              earliest: w.earliest,
                              latest: w.latest,
                              days: w.days,
                              calendars: w.calendars,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!w.on) return card(null, 'Off. An alarm that follows your calendar.');
    return WatchBuilder<List<WakeDay>>(
      watch: () => watchWakeDays(db, w),
      args: (raw, dateOnly(now)),
      builder: (context, snap) {
        final days = snap.data;
        if (days == null) return card(null, 'Looking at your calendar…');
        final d = describeWake(days, w, now);
        return card(d.title, d.why);
      },
    );
  }
}

/// Chooses how long before, between which times, on which days and for which calendars. Saving switches it on.
Future<void> editWake(BuildContext context) async {
  final s = context.settingsOnce, db = context.db;
  final old = WakeSettings.parse(s.raw(wakeKey));
  final calendars = await db.allCalendars().get();
  if (!context.mounted) return;
  var lead = old.lead, earliest = old.earliest, latest = old.latest, days = old.days;
  var picked = old.calendars;
  final saved = await showSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final p = Palette.of(ctx);
        Widget label(String text) => Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 8),
          child: Text(text, style: const TextStyle(fontWeight: FontWeight.w600)),
        );
        Widget time(String name, int minutes, ValueChanged<int> set) => Expanded(
          child: OutlinedButton(
            onPressed: () async {
              final t = await showTimePicker(
                context: ctx,
                initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60),
                builder: (c, child) =>
                    MediaQuery(data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true), child: child!),
              );
              if (t != null) setSheet(() => set(t.hour * 60 + t.minute));
            },
            child: Text('$name ${Alarm(id: 0, minutes: minutes).time}'),
          ),
        );
        final wrongWay = earliest > latest;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Wake me before my first event', style: Theme.of(ctx).textTheme.titleLarge),
                label('How long before'),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final m in {...wakeLeads, lead}.toList()..sort())
                      ChoiceChip(
                        label: Text(wakeLeadLabel(m)),
                        selected: lead == m,
                        onSelected: (_) => setSheet(() => lead = m),
                      ),
                  ],
                ),
                label('Never outside these times'),
                Row(
                  children: [
                    time('From', earliest, (m) => earliest = m),
                    const SizedBox(width: 10),
                    time('To', latest, (m) => latest = m),
                  ],
                ),
                if (wrongWay)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('The first time has to be the earlier one.', style: TextStyle(color: p.danger)),
                  ),
                label('On these days'),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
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
                label('For these calendars'),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilterChip(
                      label: const Text('All that show'),
                      selected: picked == null,
                      onSelected: (v) => setSheet(
                        () => picked = v
                            ? null
                            : {
                                for (final c in calendars)
                                  if (c.visible) c.id,
                              },
                      ),
                    ),
                    for (final c in calendars)
                      FilterChip(
                        label: Text(c.name),
                        selected: picked?.contains(c.id) ?? false,
                        onSelected: (v) => setSheet(
                          () => picked = {
                            for (final id in {...?picked, c.id})
                              if (v || id != c.id) id,
                          },
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  'All-day events do not count. When the event moves, the alarm moves with it. When it is deleted, the '
                  'alarm goes to the next event of that day, and with none left it does not ring. A change made on '
                  'another device counts once Ember on this one has synced.',
                  style: TextStyle(color: p.muted, fontSize: 13.5),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: wrongWay || days == 0 || (picked?.isEmpty ?? false)
                      ? null
                      : () => Navigator.pop(ctx, true),
                  child: Text(old.on ? 'Save' : 'Switch on'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
  if (saved != true) return;
  await saveWake(
    s,
    WakeSettings(on: true, lead: lead, earliest: earliest, latest: latest, days: days, calendars: picked),
  );
}

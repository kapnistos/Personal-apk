import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/automations.dart';
import '../core/backup.dart';
import '../core/format.dart';
import '../core/press.dart';
import '../core/reminders.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/widgets.dart';

import 'package:hub/core/snack.dart';

/// What Ember tells you by itself, and when: summaries, alerts and quiet hours.
class NotificationsPage extends StatefulWidget {
  const NotificationsPage({super.key});

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage> {
  List<PlannedNote>? _upcoming;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final list = await planAutomations(context.db);
    list.sort((a, b) => a.at.compareTo(b.at));
    if (mounted) setState(() => _upcoming = list);
  }

  Future<void> _set(String key, String value) async {
    await context.settings.setRaw(key, value);
    await Reminders.instance.ensurePermission();
    await _load();
  }

  static String _hm((int, int) t) => '${t.$1.toString().padLeft(2, '0')}:${t.$2.toString().padLeft(2, '0')}';
  static String _quietLabel(((int, int), (int, int)) q) => '${_hm(q.$1)} to ${_hm(q.$2)}';

  Future<void> _pickQuiet() async {
    final q = quietHours(context.settings.raw('auto.quiet') ?? defaultQuietHours) ?? ((22, 0), (7, 0));
    final from = await showTimePicker(
      context: context,
      helpText: 'Quiet from',
      initialTime: TimeOfDay(hour: q.$1.$1, minute: q.$1.$2),
    );
    if (from == null || !mounted) return;
    final to = await showTimePicker(
      context: context,
      helpText: 'Quiet until',
      initialTime: TimeOfDay(hour: q.$2.$1, minute: q.$2.$2),
    );
    if (to == null) return;
    final value = '${_hm((from.hour, from.minute))}-${_hm((to.hour, to.minute))}';
    if (quietHours(value) != null) await _set('auto.quiet', value);
  }

  Future<void> _pickTime(String key, String current) async {
    final parts = current.split(':');
    final t = await showTimePicker(
      context: context,
      initialTime: parts.length == 2
          ? TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1]))
          : const TimeOfDay(hour: 7, minute: 30),
    );
    if (t != null) await _set(key, '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}');
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = context.settings;
    final a = AutomationSettings({
      for (final k in [
        'auto.briefing',
        'auto.evening',
        'auto.quiet',
        'auto.bills',
        'auto.lowBalance',
        'auto.weekly',
        'auto.overdue',
        'auto.habits',
        'auto.backup',
      ])
        if (s.raw(k) != null) k: s.raw(k)!,
    });
    final briefing = s.raw('auto.briefing') ?? '07:30';
    final evening = s.raw('auto.evening') ?? 'off';
    final threshold = a.lowBalanceCents;

    Widget toggle(String key, bool on, IconData icon, String title, String subtitle, {String yes = 'on'}) =>
        SwitchListTile(
          key: ValueKey(key),
          secondary: RowIcon(icon),
          title: Text(title),
          subtitle: Text(subtitle),
          value: on,
          onChanged: (v) => _set(key, v ? yes : 'off'),
        );
    // What a switch is set to, on a row of its own below it.
    Widget detail(String key, String title, String value, VoidCallback onTap) => Press(
      key: ValueKey('$key.set'),
      child: ListTile(
        contentPadding: const EdgeInsets.only(left: 68, right: 16),
        title: Text(title),
        trailing: Text(value, style: TextStyle(fontSize: 16, color: p.accent)),
        onTap: onTap,
      ),
    );

    return Scaffold(
      appBar: HubBar(title: const Text('Notifications')),
      body: ListenableBuilder(
        listenable: s,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          children: [
            for (final (i, group) in [
              GroupSection(
                title: '',
                note: Reminders.instance.supported
                    ? 'Ember works everything here out on this device, from your own data.'
                    : 'This device cannot show notifications from Ember.',
                children: [
                  Press(
                    child: ListTile(
                      leading: const RowIcon(Icons.notifications_active_outlined),
                      title: const Text('Allow notifications'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      enabled: Reminders.instance.supported,
                      onTap: () async {
                        final db = context.db;
                        await Reminders.instance.requestPermission();
                        await Reminders.instance.resync(db);
                      },
                    ),
                  ),
                ],
              ),
              GroupSection(
                title: 'Summaries',
                live: true,
                children: [
                  toggle(
                    'auto.briefing',
                    a.briefing != null,
                    Icons.wb_twilight_rounded,
                    'Morning briefing',
                    'Events, tasks, bills and habits for the day',
                    yes: '07:30',
                  ),
                  if (a.briefing != null)
                    detail('auto.briefing', 'Time', briefing, () => _pickTime('auto.briefing', briefing)),
                  toggle(
                    'auto.evening',
                    a.evening != null,
                    Icons.nightlight_outlined,
                    'End of day',
                    'What you got done and spent, and what tomorrow holds',
                    yes: '21:00',
                  ),
                  if (a.evening != null)
                    detail('auto.evening', 'Time', evening, () => _pickTime('auto.evening', evening)),
                  toggle(
                    'auto.weekly',
                    a.weekly,
                    Icons.event_note_outlined,
                    'Weekly review',
                    'Sunday at 19:00: the week ahead and what this one cost',
                  ),
                ],
              ),
              GroupSection(
                title: 'Alerts',
                live: true,
                children: [
                  toggle(
                    'auto.bills',
                    a.bills,
                    Icons.receipt_long_outlined,
                    'Bills',
                    'The evening before a recurring payment leaves',
                  ),
                  toggle(
                    'auto.lowBalance',
                    threshold != null,
                    Icons.trending_down_rounded,
                    'Low balance',
                    'Two days before a card would drop too low',
                    yes: '10000',
                  ),
                  if (threshold != null)
                    detail(
                      'auto.lowBalance',
                      'Warn me under',
                      money(threshold, s.currency),
                      () => _editThreshold(threshold),
                    ),
                  toggle(
                    'auto.overdue',
                    a.overdue,
                    Icons.assignment_late_outlined,
                    'Overdue tasks',
                    'At 20:00, when something is past its date',
                  ),
                  toggle(
                    'auto.habits',
                    a.habits,
                    Icons.local_fire_department_outlined,
                    'Habits',
                    'At each habit\'s own time, if it is not done yet',
                  ),
                ],
              ),
              GroupSection(
                title: 'Quiet hours',
                live: true,
                note:
                    'Alerts wait until quiet hours end. Task reminders and summaries still come at the time you chose.',
                children: [
                  SwitchListTile(
                    key: const ValueKey('auto.quiet'),
                    secondary: const RowIcon(Icons.bedtime_outlined),
                    title: const Text('Quiet hours'),
                    value: a.quiet != null,
                    onChanged: (v) => _set('auto.quiet', v ? defaultQuietHours : 'off'),
                  ),
                  if (a.quiet != null) detail('auto.quiet', 'Hours', _quietLabel(a.quiet!), _pickQuiet),
                ],
              ),
              GroupSection(
                title: 'Coming up',
                indent: 16,
                children: [
                  if (_upcoming == null) const LinearProgressIndicator(minHeight: 2),
                  if (_upcoming?.isEmpty ?? false)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text('Nothing in the next week', style: TextStyle(color: p.muted)),
                    ),
                  for (final n in (_upcoming ?? const <PlannedNote>[]).take(12))
                    ListTile(
                      title: Text(n.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(n.body, maxLines: 2, overflow: TextOverflow.ellipsis),
                      trailing: Text(
                        '${friendlyDay(n.at)}\n${_hm((n.at.hour, n.at.minute))}',
                        textAlign: TextAlign.end,
                        style: TextStyle(color: p.muted, fontSize: 12.5),
                      ),
                    ),
                ],
              ),
            ].indexed)
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : 22),
                child: ContentWidth(child: group),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _editThreshold(int current) async {
    final c = TextEditingController(text: (current / 100).toStringAsFixed(0));
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Warn me under'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(prefixText: '${currencySymbol(context.settings.currency)} '),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
        ],
      ),
    );
    final v = parseMoney(c.text);
    if (ok == true && v != null) await _set('auto.lowBalance', '$v');
  }
}

/// Save everything to a file, restore it, or go back to a daily copy.
class BackupPage extends StatefulWidget {
  const BackupPage({super.key});

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  List<File> _auto = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final dir = await backupFolder();
      if (mounted) setState(() => _auto = listBackupsSync(dir));
    } catch (_) {}
  }

  Future<void> _save() async {
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final bytes = utf8.encode(await backupJson(db, withFiles: true));
      final where = await FilePicker.saveFile(
        dialogTitle: 'Export Ember data',
        fileName: backupFileName(),
        bytes: bytes,
      );
      messenger.showOnly(SnackBar(persist: false, content: Text(where == null ? 'Not saved' : 'Exported everything')));
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Could not save: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await autoBackup(db);
    await _refresh();
  }

  Future<void> _restoreText(String json) async {
    final db = context.db;
    final messenger = ScaffoldMessenger.of(context);
    final replace = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Import this file?'),
        content: const Text(
          'Merge: what\'s in the file and what\'s here are combined. Nothing is deleted on either side; '
          'when the same item was changed in both places, the newest change is kept.\n\n'
          'Replace everything: Ember ends up exactly like the file.\n\n'
          'Either way, a copy of how things are now is saved first under Daily copies.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Replace everything')),
          FilledButton(onPressed: () => Navigator.pop(context, false), child: const Text('Merge')),
        ],
      ),
    );
    if (replace == null || !mounted) return;
    setState(() => _busy = true);
    try {
      // Keep a copy of how things are now, in case the restore was a mistake.
      await autoBackup(db);
      await safetyBackup(db, replace ? 'replace' : 'merge');
      final n = replace ? await restoreBackup(db, json, replace: true) : await mergeBackup(db, json);
      // The import may have brought settings; the app must show them now, not after a restart.
      if (mounted) await context.settingsOnce.reload();
      messenger.showOnly(
        SnackBar(persist: false, content: Text(replace ? 'Imported $n items' : 'Merged: $n items added or updated')),
      );
      await _refresh();
    } catch (e) {
      messenger.showOnly(const SnackBar(persist: false, content: Text('That file is not an Ember export')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pick() async {
    final files = await FilePicker.pickFiles(type: FileType.any);
    final f = files.firstOrNull;
    if (f == null) return;
    final bytes = await f.xFile.readAsBytes();
    if (!mounted) return;
    await _restoreText(utf8.decode(bytes, allowMalformed: true));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Scaffold(
      appBar: HubBar(title: const Text('Backup and export')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: [
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          ContentWidth(
            child: GroupSection(
              title: '',
              note:
                  'One file with all your notes, tasks, events, money, spaces, habits and settings, to keep somewhere '
                  'safe or to move to another device. Keys and passwords are never in it.',
              children: [
                Press(
                  child: ListTile(
                    leading: const RowIcon(Icons.upload_rounded),
                    title: const Text('Export everything'),
                    enabled: !_busy,
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _save,
                  ),
                ),
                Press(
                  child: ListTile(
                    leading: const RowIcon(Icons.download_rounded),
                    title: const Text('Import a file'),
                    enabled: !_busy,
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _pick,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          ContentWidth(
            child: GroupSection(
              title: 'Daily copies',
              note: 'Kept on this device for two weeks.',
              children: [
                SwitchListTile(
                  secondary: const RowIcon(Icons.backup_outlined),
                  title: const Text('Copy every day'),
                  value: context.settings.raw('auto.backup') != 'off',
                  onChanged: (v) async {
                    await context.settings.setRaw('auto.backup', v ? 'on' : 'off');
                    if (mounted) setState(() {});
                  },
                ),
                if (_auto.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text('The first one is made today', style: TextStyle(color: p.muted)),
                  ),
                for (final f in _auto)
                  ListTile(
                    dense: true,
                    leading: const RowIcon(Icons.history_rounded),
                    title: Text(backupLabel(f)),
                    subtitle: Text('${(f.lengthSync() / 1024).toStringAsFixed(0)} KB'),
                    trailing: TextButton(
                      onPressed: _busy ? null : () async => _restoreText(await f.readAsString()),
                      child: const Text('Restore'),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

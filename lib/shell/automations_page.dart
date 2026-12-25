import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../apps/calendar/calendar_sheets.dart' show choose;
import '../core/automations.dart';
import '../core/backup.dart';
import '../core/backup_crypto.dart';
import '../core/backup_health.dart';
import '../core/drive_backup.dart';
import '../core/finance/currency_change.dart';
import '../core/format.dart';
import '../core/morning_brief.dart';
import '../core/press.dart';
import '../core/reminders.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/weekly_review.dart';
import '../core/widgets.dart';
import 'week_review_page.dart';

import 'package:hub/core/snack.dart';

import '../core/missing_from_backup.dart';
import 'backup_reminder.dart';
import 'missing_page.dart';
import 'reminder_trouble_card.dart';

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
    // The page may be closed while the phone still asks for permission.
    if (!mounted) return;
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

  static const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

  Future<void> _pickReviewDay() async {
    final current = ReviewSettings({reviewDayKey: context.settings.raw(reviewDayKey) ?? ''}).day;
    final v = await choose(
      context,
      title: 'Weekly review on',
      options: [for (var d = 1; d <= 7; d++) (d, _weekdays[d - 1])],
      value: current,
    );
    if (v != null) await _set(reviewDayKey, '${v.value}');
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
    final brief = BriefSettings({
      for (final k in [briefKey, for (final x in briefPieces) '$briefKey.$x'])
        if (s.raw(k) != null) k: s.raw(k)!,
    });
    final briefTime = s.raw(briefKey) ?? 'off';
    final review = ReviewSettings({
      for (final k in [reviewKey, reviewDayKey])
        if (s.raw(k) != null) k: s.raw(k)!,
    });
    final reviewTime = s.raw(reviewKey) ?? 'off';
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
        contentPadding: const EdgeInsets.only(left: 70, right: 16),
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
                  const ReminderTroubleCard(),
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
                    briefKey,
                    brief.time != null,
                    Icons.wb_sunny_outlined,
                    'Morning brief',
                    'One short line: weather, first event, tasks and money',
                    yes: briefSuggestedTime,
                  ),
                  if (brief.time != null) ...[
                    detail(briefKey, 'Time', briefTime, () => _pickTime(briefKey, briefTime)),
                    if (afterQuietHours(DateTime(2000, 1, 1, brief.time!.$1, brief.time!.$2), a.quiet) !=
                        DateTime(2000, 1, 1, brief.time!.$1, brief.time!.$2))
                      Padding(
                        key: const ValueKey('$briefKey.quiet'),
                        padding: const EdgeInsets.fromLTRB(70, 0, 16, 8),
                        child: Text(
                          'Inside quiet hours, so it comes at ${_hm(a.quiet!.$2)}',
                          style: TextStyle(fontSize: 13, color: p.muted),
                        ),
                      ),
                    for (final (key, on, title, note) in [
                      ('weather', brief.weather, 'Weather', 'Your first city, if the forecast is recent'),
                      ('event', brief.event, 'First event', null),
                      ('tasks', brief.tasks, 'Tasks due', 'Due today, and any overdue'),
                      (
                        'money',
                        brief.money,
                        'Left to spend',
                        s.hideAmounts ? 'Left out while amounts are hidden' : 'Until payday, from Plan ahead',
                      ),
                    ])
                      SwitchListTile(
                        key: ValueKey('$briefKey.$key'),
                        contentPadding: const EdgeInsets.only(left: 70, right: 16),
                        title: Text(title),
                        subtitle: note == null ? null : Text(note),
                        value: on,
                        onChanged: (v) => _set('$briefKey.$key', v ? 'on' : 'off'),
                      ),
                  ],
                  if (brief.time != null)
                    const ListTile(
                      key: ValueKey('auto.briefing.replaced'),
                      leading: RowIcon(Icons.wb_twilight_rounded),
                      title: Text('Morning briefing'),
                      subtitle: Text('Off while the morning brief is on'),
                      enabled: false,
                    )
                  else
                    toggle(
                      'auto.briefing',
                      a.briefing != null,
                      Icons.wb_twilight_rounded,
                      'Morning briefing',
                      'Events, tasks, bills and habits for the day',
                      yes: '07:30',
                    ),
                  if (brief.time == null && a.briefing != null)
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
                    reviewKey,
                    review.time != null,
                    Icons.event_available_outlined,
                    'Weekly review',
                    'Tasks done, spending against your usual week, habits kept and next week',
                    yes: reviewSuggestedTime,
                  ),
                  if (review.time != null) ...[
                    detail(reviewDayKey, 'Day', _weekdays[review.day - 1], _pickReviewDay),
                    detail(reviewKey, 'Time', reviewTime, () => _pickTime(reviewKey, reviewTime)),
                    if (afterQuietHours(DateTime(2000, 1, 1, review.time!.$1, review.time!.$2), a.quiet) !=
                        DateTime(2000, 1, 1, review.time!.$1, review.time!.$2))
                      Padding(
                        key: const ValueKey('$reviewKey.quiet'),
                        padding: const EdgeInsets.fromLTRB(70, 0, 16, 8),
                        child: Text(
                          'Inside quiet hours, so it comes at ${_hm(a.quiet!.$2)}',
                          style: TextStyle(fontSize: 13, color: p.muted),
                        ),
                      ),
                  ],
                  Press(
                    key: const ValueKey('$reviewKey.open'),
                    child: ListTile(
                      contentPadding: const EdgeInsets.only(left: 70, right: 16),
                      title: const Text("Open this week's review"),
                      trailing: Icon(Icons.chevron_right_rounded, color: p.muted),
                      onTap: () =>
                          Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WeekReviewPage())),
                    ),
                  ),
                  if (review.time != null)
                    const ListTile(
                      key: ValueKey('auto.weekly.replaced'),
                      leading: RowIcon(Icons.event_note_outlined),
                      title: Text('Week ahead'),
                      subtitle: Text('Off while the weekly review is on'),
                      enabled: false,
                    )
                  else
                    toggle(
                      'auto.weekly',
                      a.weekly,
                      Icons.event_note_outlined,
                      'Week ahead',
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
                    'Alerts, the morning brief and the weekly review wait until quiet hours end. Task reminders and '
                    'other summaries still come at the time you chose.',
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
  /// The copies with their sizes, read once: a copy can be cleared away while the page is open.
  List<(File, int)> _auto = const [];
  bool _busy = false;
  bool _hasPassword = false;
  DriveCredentials? _driveCreds;
  List<DriveBackupFile> _driveFiles = const [];
  String? _driveError;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final dir = await backupFolder();
      final pw = await BackupPasswordStore.forLocalCopy();
      final creds = await DriveBackupService.instance.credentials();
      if (mounted) {
        setState(() {
          _auto = [
            for (final f in listBackupsSync(dir))
              if (f.statSync() case final s when s.type == FileSystemEntityType.file) (f, s.size),
          ];
          _hasPassword = pw != null && pw.isNotEmpty;
          _driveCreds = creds;
        });
      }
      if (creds != null) {
        try {
          final files = await DriveBackupService.instance.listBackups();
          if (mounted) {
            setState(() {
              _driveFiles = files;
              _driveError = null;
            });
          }
        } catch (e) {
          if (mounted) setState(() => _driveError = '$e');
        }
      } else if (mounted) {
        setState(() {
          _driveFiles = const [];
          _driveError = null;
        });
      }
    } catch (_) {}
  }

  Future<String?> _promptPassword({required String title, String? hint, bool confirm = false}) async {
    final c1 = TextEditingController();
    final c2 = TextEditingController();
    String? err;
    return showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setD) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hint != null) ...[
                Text(hint, style: TextStyle(fontSize: 13.5, color: Palette.of(context).muted)),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: c1,
                obscureText: true,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Backup password'),
              ),
              if (confirm) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: c2,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Confirm password'),
                ),
              ],
              if (err != null) ...[
                const SizedBox(height: 8),
                Text(err!, style: TextStyle(fontSize: 13, color: Palette.of(context).danger)),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (c1.text.isEmpty) {
                  setD(() => err = 'Enter a password');
                  return;
                }
                if (confirm && c1.text.length < 6) {
                  setD(() => err = 'Use at least 6 characters');
                  return;
                }
                if (confirm && c1.text != c2.text) {
                  setD(() => err = 'Passwords do not match');
                  return;
                }
                Navigator.pop(context, c1.text);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _managePassword() async {
    final messenger = ScaffoldMessenger.of(context);
    if (_hasPassword) {
      final choice = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Backup encryption'),
          content: const Text(
            'New backups (local, exported, and Google Drive) are encrypted with AES-256-GCM using your password. '
            'Remember your password—restoring on another device requires it.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
            TextButton(onPressed: () => Navigator.pop(context, 'remove'), child: const Text('Turn off')),
            FilledButton(onPressed: () => Navigator.pop(context, 'change'), child: const Text('Change password')),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      if (choice == 'remove') {
        await BackupPasswordStore.instance.write(null);
        await _refresh();
        messenger.showOnly(const SnackBar(persist: false, content: Text('Backup password removed')));
        return;
      }
    }
    final pw = await _promptPassword(
      title: _hasPassword ? 'Change backup password' : 'Set backup password',
      hint: 'Encrypts your backups with AES-256-GCM. Keep this password safe—it cannot be recovered.',
      confirm: true,
    );
    if (pw == null || !mounted) return;
    await BackupPasswordStore.instance.write(pw);
    await _refresh();
    messenger.showOnly(const SnackBar(persist: false, content: Text('Backup encryption enabled (AES-256-GCM)')));
  }

  Future<void> _save() async {
    final db = context.db;
    final settings = context.settings;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final pw = await BackupPasswordStore.instance.read();
      final content = await backupJson(db, withFiles: true, password: pw);
      final bytes = utf8.encode(content);
      final where = await FilePicker.saveFile(
        dialogTitle: 'Export Ember data',
        fileName: backupFileName(),
        bytes: bytes,
      );
      if (where != null) await markBackedUp(settings, 'export');
      messenger.showOnly(
        SnackBar(
          persist: false,
          content: Text(
            where == null ? 'Not saved' : (pw != null ? 'Exported encrypted backup' : 'Exported everything'),
          ),
        ),
      );
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Could not save: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await autoBackup(db, settings: settings);
    await _refresh();
  }

  Future<String?> _decryptIfNeeded(String raw) async {
    if (!isEncryptedBackup(raw)) return raw;
    final stored = await BackupPasswordStore.forLocalCopy();
    if (stored != null && stored.isNotEmpty) {
      try {
        return await decryptBackupJson(raw, stored);
      } on BackupWrongPasswordException {
        // Fall through and ask the user for the password used when this file was created.
      }
    }
    if (!mounted) return null;
    while (mounted) {
      final pw = await _promptPassword(
        title: 'Encrypted backup',
        hint: 'Enter the password that was used to encrypt this backup.',
      );
      if (pw == null) return null;
      try {
        return await decryptBackupJson(raw, pw);
      } on BackupWrongPasswordException {
        if (!mounted) return null;
        ScaffoldMessenger.of(context)
            .showOnly(const SnackBar(persist: false, content: Text('Wrong backup password. Try again.')));
      }
    }
    return null;
  }

  Future<void> _restoreText(String raw) async {
    final db = context.db;
    final settings = context.settings;
    final messenger = ScaffoldMessenger.of(context);
    final json = await _decryptIfNeeded(raw);
    if (json == null || !mounted) return;
    final how = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Import this file?'),
        content: const Text(
          'Pick: see what is in the file but not here any more, and choose what comes back. Nothing else changes.\n\n'
          'Merge: what\'s in the file and what\'s here are combined. Nothing is deleted on either side; '
          'when the same item was changed in both places, the newest change is kept.\n\n'
          'Replace everything: Ember ends up exactly like the file.\n\n'
          'In every case, a copy of how things are now is saved first under Daily copies.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, 'replace'), child: const Text('Replace everything')),
          TextButton(onPressed: () => Navigator.pop(context, 'merge'), child: const Text('Merge')),
          FilledButton(onPressed: () => Navigator.pop(context, 'pick'), child: const Text('Pick')),
        ],
      ),
    );
    if (how == null || !mounted) return;
    if (how == 'pick') {
      final nav = Navigator.of(context);
      try {
        final compare = await BackupCompare.read(db, json);
        await nav.push(MaterialPageRoute<void>(builder: (_) => MissingPage(compare: compare)));
        if (mounted) await _refresh();
      } catch (_) {
        messenger.showOnly(const SnackBar(persist: false, content: Text('That file is not an Ember export')));
      }
      return;
    }
    final replace = how == 'replace';
    setState(() => _busy = true);
    try {
      // Keep a copy of how things are now, in case the restore was a mistake.
      await autoBackup(db, settings: settings);
      await requireSafetyBackup(db, replace ? 'replace' : 'merge');
      final n = replace ? await restoreBackup(db, json, replace: true) : await mergeBackup(db, json);
      // Amounts of a wallet in another currency came along; what is still not right is told on Wallet.
      await WalletCurrency(db).settle(imported: true).catchError((_) => false);
      // The import may have brought settings; the app must show them now, not after a restart.
      if (mounted) await context.settingsOnce.reload();
      messenger.showOnly(
        SnackBar(persist: false, content: Text(replace ? 'Imported $n items' : 'Merged: $n items added or updated')),
      );
      await _refresh();
    } on NoSafetyCopy catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('$e')));
    } catch (e) {
      messenger.showOnly(const SnackBar(persist: false, content: Text('That file is not an Ember export')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pick() async {
    try {
      final files = await FilePicker.pickFiles(type: FileType.any);
      final f = files.firstOrNull;
      if (f == null) return;
      final bytes = await f.xFile.readAsBytes();
      if (!mounted) return;
      await _restoreText(utf8.decode(bytes, allowMalformed: true));
    } catch (_) {}
  }

  Future<void> _restoreCopy(File f) async {
    final messenger = ScaffoldMessenger.of(context);
    final String raw;
    try {
      raw = await f.readAsString();
    } on FileSystemException {
      messenger.showOnly(const SnackBar(persist: false, content: Text('That copy is not there any more')));
      return _refresh();
    }
    if (mounted) await _restoreText(raw);
  }

  Future<void> _verifyLatest() async {
    final db = context.db;
    final settings = context.settings;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final pw = await BackupPasswordStore.instance.read();
      final content = _auto.isNotEmpty ? await _auto.first.$1.readAsString() : await backupJson(db, password: pw);
      final res = await verifyBackup(content, password: pw);
      await saveBackupVerification(settings, res);
      if (mounted) setState(() {});
      messenger.showOnly(
        SnackBar(
          persist: false,
          content: Text(
            res.ok
                ? 'Verified: ${res.rows} rows across ${res.tables} tables (integrity OK)'
                : 'Verification failed: ${res.error ?? 'unknown error'}',
          ),
        ),
      );
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Could not verify backup: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectDrive() async {
    final messenger = ScaffoldMessenger.of(context);
    final idCtrl = TextEditingController();
    final secretCtrl = TextEditingController();
    final credsInput = await showDialog<(String, String)>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Connect Google Drive'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '1. Open Google Cloud Console → APIs & Services → enable Google Drive API.\n'
                '2. Credentials → Create OAuth client ID → Desktop app.\n'
                '3. Paste your Client ID (and Client Secret if shown) below. Backups stay in a private app-only Drive folder.',
                style: TextStyle(fontSize: 13, height: 1.4, color: Palette.of(context).muted),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: idCtrl,
                decoration: const InputDecoration(labelText: 'Google OAuth Client ID'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: secretCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Client Secret (optional)'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(context, (idCtrl.text.trim(), secretCtrl.text.trim())),
            child: const Text('Continue in browser'),
          ),
        ],
      ),
    );
    if (credsInput == null || credsInput.$1.isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      final creds = await DriveBackupService.instance.signIn(
        clientId: credsInput.$1,
        clientSecret: credsInput.$2,
        openBrowser: (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
      );
      messenger.showOnly(
        SnackBar(
          persist: false,
          content: Text(creds.email.isEmpty ? 'Connected to Google Drive' : 'Connected as ${creds.email}'),
        ),
      );
      await _refresh();
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Google Drive sign-in failed: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _uploadToDriveNow() async {
    final db = context.db;
    final settings = context.settings;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final uploaded = await DriveBackupService.instance.syncDailyIfNeeded(db, settings, force: true);
      if (uploaded != null) {
        messenger.showOnly(
          SnackBar(
            persist: false,
            content: Text('Backed up to Google Drive (${(uploaded.size / 1024).toStringAsFixed(0)} KB)'),
          ),
        );
      }
      await _refresh();
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Drive backup failed: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreFromDrive(DriveBackupFile file) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    String? raw;
    try {
      raw = await DriveBackupService.instance.downloadBackup(file.id);
    } catch (e) {
      messenger.showOnly(SnackBar(persist: false, content: Text('Download failed: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (raw != null && mounted) await _restoreText(raw);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final settings = context.settings;
    final lastVerified = readBackupVerification(settings);
    return Scaffold(
      appBar: HubBar(title: const Text('Backup and export')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: [
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          const ContentWidth(child: LastBackupSection()),
          const SizedBox(height: 22),
          ContentWidth(
            child: GroupSection(
              title: 'Security & verification',
              note:
                  'Protect backups with AES-256-GCM encryption. Ember also snapshots the database before schema '
                  'upgrades and runs a dry-run restore test on daily backups.',
              children: [
                Press(
                  child: ListTile(
                    leading: RowIcon(_hasPassword ? Icons.lock_rounded : Icons.lock_open_rounded),
                    title: const Text('Backup password'),
                    subtitle: Text(
                      _hasPassword ? 'Encrypted with AES-256-GCM' : 'Not set · backups are unencrypted JSON',
                      style: TextStyle(color: _hasPassword ? p.positive : p.muted),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _busy ? null : _managePassword,
                  ),
                ),
                Press(
                  child: ListTile(
                    leading: RowIcon(
                      lastVerified?.ok == true ? Icons.verified_outlined : Icons.health_and_safety_outlined,
                    ),
                    title: const Text('Verify latest backup'),
                    subtitle: Text(
                      lastVerified == null
                          ? 'Not verified yet · runs a full dry-run restore test'
                          : lastVerified.ok
                          ? 'Verified ${DateFormat('d MMM, HH:mm').format(lastVerified.verifiedAt)} · ${lastVerified.rows} rows · integrity OK'
                          : 'Last check failed: ${lastVerified.error ?? 'error'}',
                      style: TextStyle(
                        color: lastVerified == null
                            ? p.muted
                            : lastVerified.ok
                            ? p.positive
                            : p.danger,
                      ),
                    ),
                    trailing: const Icon(Icons.play_arrow_rounded),
                    onTap: _busy ? null : _verifyLatest,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          ContentWidth(
            child: GroupSection(
              title: 'Google Drive',
              note: 'Stored in a private app-only Google Drive folder. Up to 14 daily backups are kept.',
              children: [
                if (_driveCreds == null)
                  Press(
                    child: ListTile(
                      leading: const RowIcon(Icons.cloud_outlined),
                      title: const Text('Connect Google Drive'),
                      subtitle: const Text('Sync encrypted backups directly to your Google account'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _busy ? null : _connectDrive,
                    ),
                  )
                else ...[
                  ListTile(
                    leading: const RowIcon(Icons.cloud_done_outlined),
                    title: Text(_driveCreds!.email.isEmpty ? 'Google Drive connected' : _driveCreds!.email),
                    subtitle: Text(
                      _driveError != null
                          ? 'Sync error: $_driveError'
                          : '${_driveFiles.length} cloud ${_driveFiles.length == 1 ? 'backup' : 'backups'} stored',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: _driveError != null ? p.danger : p.muted),
                    ),
                    trailing: TextButton(
                      onPressed: _busy
                          ? null
                          : () async {
                              await DriveBackupService.instance.signOut();
                              await _refresh();
                            },
                      child: const Text('Disconnect'),
                    ),
                  ),
                  SwitchListTile(
                    secondary: const RowIcon(Icons.cloud_sync_outlined),
                    title: const Text('Auto-backup daily to Drive'),
                    value: settings.raw(autoDriveBackupKey) != 'off',
                    onChanged: (v) async {
                      await settings.setRaw(autoDriveBackupKey, v ? 'on' : 'off');
                      if (mounted) setState(() {});
                    },
                  ),
                  Press(
                    child: ListTile(
                      leading: const RowIcon(Icons.cloud_upload_outlined),
                      title: const Text('Back up to Drive now'),
                      enabled: !_busy,
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _uploadToDriveNow,
                    ),
                  ),
                  for (final df in _driveFiles.take(10))
                    ListTile(
                      dense: true,
                      leading: const RowIcon(Icons.cloud_download_outlined),
                      title: Text(df.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        '${DateFormat('d MMM, HH:mm').format(df.modifiedTime.toLocal())} · ${(df.size / 1024).toStringAsFixed(0)} KB',
                      ),
                      trailing: TextButton(
                        onPressed: _busy ? null : () => _restoreFromDrive(df),
                        child: const Text('Restore'),
                      ),
                    ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 22),
          ContentWidth(
            child: GroupSection(
              title: 'Manual export & import',
              note:
                  'One file with all your notes, tasks, events, money, spaces, habits and settings, to keep somewhere '
                  'safe or to move to another device. API keys and sync tokens are never in it.',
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
              note: 'Kept on this device for two weeks, plus pre-upgrade and pre-restore safety copies.',
              children: [
                SwitchListTile(
                  secondary: const RowIcon(Icons.backup_outlined),
                  title: const Text('Copy every day'),
                  value: settings.raw('auto.backup') != 'off',
                  onChanged: (v) async {
                    await settings.setRaw('auto.backup', v ? 'on' : 'off');
                    if (mounted) setState(() {});
                  },
                ),
                if (_auto.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text('The first one is made today', style: TextStyle(color: p.muted)),
                  ),
                for (final (f, size) in _auto)
                  ListTile(
                    dense: true,
                    leading: const RowIcon(Icons.history_rounded),
                    title: Text(backupLabel(f)),
                    subtitle: Text('${(size / 1024).toStringAsFixed(0)} KB'),
                    trailing: TextButton(onPressed: _busy ? null : () => _restoreCopy(f), child: const Text('Restore')),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

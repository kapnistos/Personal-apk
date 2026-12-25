import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../core/format.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/snack.dart';
import '../core/sync/sync_log.dart';
import '../core/sync/sync_service.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
import 'background_sync.dart';

/// High-level health summary shown at the top of Sync details and in the copied report.
enum SyncHealth {
  inSync('In sync'),
  clockOff('Clock off'),
  paused('Sync paused'),
  notSetUp('Not set up'),
  needsAttention('Needs attention');

  const SyncHealth(this.label);
  final String label;
}

/// Computes the calm status pill state from current sync settings and recent attempts.
SyncHealth syncHealth({
  required String mode,
  bool? configured,
  Duration? clockOff,
  int failures = 0,
  List<SyncAttempt> attempts = const [],
}) {
  if (mode == 'off') {
    return (configured ?? false) ? SyncHealth.paused : SyncHealth.notSetUp;
  }
  if (mode != 'server' && mode != 'client') {
    return SyncHealth.notSetUp;
  }
  if (configured == false) {
    return SyncHealth.notSetUp;
  }
  if (mode == 'client' && clockOff != null) {
    return SyncHealth.clockOff;
  }
  if (failures >= SyncService.failuresToShow || (attempts.isNotEmpty && !attempts.first.ok)) {
    return SyncHealth.needsAttention;
  }
  return SyncHealth.inSync;
}

/// Builds a privacy-safe plain-text sync report containing only operational info
/// (role, enabled/paused state, last sync age, clock drift status, and counts/status
/// of recent sync attempts). Never includes IP addresses, hostnames, URLs, sync keys,
/// or personal data.
String buildSyncReport({
  required String mode,
  bool? configured,
  Duration? clockOff,
  int failures = 0,
  List<SyncAttempt> attempts = const [],
  DateTime? now,
}) {
  final health = syncHealth(
    mode: mode,
    configured: configured,
    clockOff: clockOff,
    failures: failures,
    attempts: attempts,
  );
  final role = switch (mode) {
    'server' => 'Computer (server)',
    'client' => 'Phone (client)',
    _ => 'Off',
  };
  final state = switch (health) {
    SyncHealth.notSetUp => 'Not set up',
    SyncHealth.paused => 'Paused',
    _ => 'Enabled',
  };
  final current = now ?? SyncLog.clock();
  final lastOk = attempts.where((a) => a.ok).firstOrNull;
  final lastSyncAge = lastOk == null ? 'None yet' : _formatSyncAge(current.difference(lastOk.at));
  final clockStatus = mode != 'client'
      ? 'Not checked'
      : clockOff == null
      ? 'OK'
      : '${_aboutDuration(clockOff)} ${clockOff.isNegative ? 'behind' : 'ahead'}';
  final total = attempts.length;
  final okCount = attempts.where((a) => a.ok).length;
  final failCount = total - okCount;
  final attemptsLine = total == 0
      ? '0'
      : '$total ($okCount ok, $failCount failed; latest: ${attempts.first.ok ? 'ok' : 'failed'})';

  return [
    'Ember sync report',
    'Status: ${health.label}',
    'Role: $role',
    'State: $state',
    'Last good sync: $lastSyncAge',
    'Clock drift: $clockStatus',
    'Recent attempts: $attemptsLine',
    if (failures > 0) 'Consecutive failures: $failures',
  ].join('\n');
}

String _aboutDuration(Duration d) {
  final m = d.inMinutes.abs();
  if (m < 90) return '$m minutes';
  final h = (m / 60).round();
  return h < 48 ? '$h hours' : '${(h / 24).round()} days';
}

String _formatSyncAge(Duration d) {
  if (d.isNegative || d.inSeconds < 60) return 'Just now';
  if (d.inMinutes < 60) return '${d.inMinutes}m ago';
  if (d.inHours < 48) return '${d.inHours}h ago';
  return '${d.inDays}d ago';
}

/// Settings → Sync → Sync details: what this device is, when it last synced, over which address, and the last few
/// tries in plain words. Only reads; nothing here changes how sync works.
class SyncDetailsPage extends StatefulWidget {
  const SyncDetailsPage({super.key, this.log});

  /// The attempts to show; the app's own by default.
  final SyncLog? log;

  @override
  State<SyncDetailsPage> createState() => _SyncDetailsPageState();
}

class _SyncDetailsPageState extends State<SyncDetailsPage> {
  bool _loaded = false;
  DateTime? _background;

  SyncLog get _log => widget.log ?? SyncService.instance.log;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _log.load(context.db);
    // From the database: a sync while Ember was closed wrote it there.
    BackgroundSync.last(context.db).then((at) {
      if (mounted) setState(() => _background = at);
    });
  }

  Future<void> _copyReport(String report) async {
    await Clipboard.setData(ClipboardData(text: report));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showOnly(const SnackBar(content: Text('Sync report copied')));
  }

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final p = Palette.of(context);
    final mode = s.syncMode;
    final configured = switch (mode) {
      'server' => s.syncToken.isNotEmpty,
      'client' => s.syncToken.isNotEmpty && s.syncUrl.isNotEmpty,
      _ => s.syncToken.isNotEmpty || s.syncUrl.isNotEmpty,
    };
    return Scaffold(
      appBar: HubBar(title: const Text('Sync details')),
      body: ListenableBuilder(
        listenable: Listenable.merge([_log.entries, SyncService.instance.clockOff, SyncService.instance.failures]),
        builder: (context, _) {
          final attempts = _log.entries.value;
          final clockOff = SyncService.instance.clockOff.value;
          final failures = SyncService.instance.failures.value;
          final health = syncHealth(
            mode: mode,
            configured: configured,
            clockOff: clockOff,
            failures: failures,
            attempts: attempts,
          );
          final lastOk = attempts.where((a) => a.ok).firstOrNull;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            children: [
              ContentWidth(
                child: Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _SyncStatusPill(health: health),
                    Tooltip(
                      message: 'Copy sync report',
                      child: OutlinedButton.icon(
                        onPressed: () => _copyReport(
                          buildSyncReport(
                            mode: mode,
                            configured: configured,
                            clockOff: clockOff,
                            failures: failures,
                            attempts: attempts,
                          ),
                        ),
                        icon: const Icon(Icons.copy_rounded, size: 17),
                        label: const Text('Copy sync report'),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 38),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          backgroundColor: p.surface,
                          foregroundColor: p.ink,
                          side: BorderSide(color: p.line),
                          textStyle: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              ContentWidth(
                child: GroupSection(
                  title: 'This device',
                  children: [
                    ListTile(
                      leading: RowIcon(mode == 'server' ? Icons.computer_rounded : Icons.smartphone_rounded),
                      title: Text(switch (mode) {
                        'server' => 'This device is the computer',
                        'client' => 'This device is the phone',
                        _ => 'Sync is off on this device',
                      }),
                      subtitle: Text(switch (mode) {
                        'server' => 'Your other devices sync through it. Keep Ember open here.',
                        'client' => 'It syncs through your computer.',
                        _ => 'Turn it on under Settings → Sync.',
                      }, style: TextStyle(color: p.muted)),
                    ),
                    if (mode != 'off')
                      ListTile(
                        leading: const RowIcon(Icons.info_outline_rounded),
                        title: const Text('Right now'),
                        subtitle: ValueListenableBuilder<String>(
                          valueListenable: SyncService.instance.status,
                          builder: (context, v, _) => Text(v, style: TextStyle(color: p.muted)),
                        ),
                      ),
                    if (mode == 'client')
                      ValueListenableBuilder(
                        valueListenable: SyncService.instance.place,
                        builder: (context, place, _) => place == null
                            ? const SizedBox.shrink()
                            : ListTile(
                                leading: const RowIcon(Icons.computer_rounded),
                                title: const Text('Your computer'),
                                subtitle: Text(place.text, style: TextStyle(color: p.muted)),
                              ),
                      ),
                    if (mode == 'client')
                      ValueListenableBuilder(
                        valueListenable: SyncService.instance.encrypted,
                        builder: (context, safe, _) => safe == null
                            ? const SizedBox.shrink()
                            : ListTile(
                                leading: RowIcon(safe ? Icons.lock_outline_rounded : Icons.lock_open_rounded),
                                title: Text(safe ? 'Encrypted' : 'Not encrypted'),
                                subtitle: Text(
                                  safe
                                      ? 'Others on the same network can\'t read what is sent.'
                                      : 'Ember on your computer is too old for that. Update it there.',
                                  style: TextStyle(color: p.muted),
                                ),
                              ),
                      ),
                    if (mode == 'client' && clockOff != null)
                      ListTile(
                        leading: const RowIcon(Icons.schedule_rounded),
                        title: Text(
                          'The computer\'s clock is ${_aboutDuration(clockOff)} ${clockOff.isNegative ? 'behind' : 'ahead'}',
                        ),
                        subtitle: Text(
                          'The newest change is kept, so both clocks need to be right. Set the time to automatic '
                          'on both devices.',
                          style: TextStyle(color: p.muted),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              ContentWidth(
                child: GroupSection(
                  title: 'Last good sync',
                  children: [
                    ListTile(
                      leading: const RowIcon(Icons.check_circle_outline_rounded),
                      title: Text(lastOk == null ? 'None yet' : _when(lastOk.at)),
                      subtitle: lastOk == null ? null : Text(_detail(lastOk), style: TextStyle(color: p.muted)),
                    ),
                    if (lastOk?.via case final via?)
                      ListTile(
                        leading: const RowIcon(Icons.lan_outlined),
                        title: Text(lastOk!.server ? 'Last device came from' : 'Worked over'),
                        subtitle: Text(via, style: TextStyle(color: p.muted)),
                      ),
                    if (mode == 'client' && BackgroundSync.on(s))
                      ListTile(
                        leading: const RowIcon(Icons.cloud_sync_outlined),
                        title: const Text('Last synced in the background'),
                        subtitle: Text(
                          _background == null ? 'Not yet' : _when(_background!),
                          style: TextStyle(color: p.muted),
                        ),
                      ),
                  ],
                ),
              ),
              if (mode == 'client') ...[
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton(onPressed: SyncService.instance.syncNow, child: const Text('Sync now')),
                ),
              ],
              const SizedBox(height: 22),
              ContentWidth(
                child: GroupSection(
                  title: 'Recent tries',
                  note: 'The last ${SyncLog.keep} tries on this device. Keys and your data are never kept here.',
                  children: [
                    if (attempts.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text('Nothing tried yet', style: TextStyle(color: p.muted)),
                      ),
                    for (final a in attempts)
                      ListTile(
                        dense: true,
                        leading: Icon(
                          a.ok ? Icons.check_rounded : Icons.close_rounded,
                          color: a.ok ? p.positive : p.danger,
                          size: 20,
                        ),
                        title: Text(a.ok ? 'Synced' : (a.reason ?? 'Failed')),
                        subtitle: Text(
                          [_when(a.at), if (a.ok) _detail(a)].where((t) => t.isNotEmpty).join(' · '),
                          style: TextStyle(color: p.muted),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _when(DateTime d) {
    final now = SyncLog.clock();
    final time = DateFormat.Hm().format(d);
    if (dateOnly(d) == dateOnly(now)) return 'Today, $time';
    if (daysBetween(d, now) == 1) return 'Yesterday, $time';
    return '${friendlyDay(d, now: now)}, $time';
  }

  static String _detail(SyncAttempt a) {
    if (a.sent == null && a.received == null) return '';
    return '${a.sent ?? 0} sent, ${a.received ?? 0} received';
  }
}

class _SyncStatusPill extends StatelessWidget {
  const _SyncStatusPill({required this.health});

  final SyncHealth health;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final dotColor = switch (health) {
      SyncHealth.inSync => p.positive,
      SyncHealth.clockOff || SyncHealth.needsAttention => p.danger,
      SyncHealth.paused || SyncHealth.notSetUp => p.muted,
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: p.line),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Text(
              health.label,
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.ink),
            ),
          ],
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/format.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/sync/sync_log.dart';
import '../core/sync/sync_service.dart';
import '../core/theme.dart';
import '../core/widgets.dart';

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

  SyncLog get _log => widget.log ?? SyncService.instance.log;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _log.load(context.db);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final p = Palette.of(context);
    final mode = s.syncMode;
    return Scaffold(
      appBar: HubBar(title: const Text('Sync details')),
      body: ValueListenableBuilder<List<SyncAttempt>>(
        valueListenable: _log.entries,
        builder: (context, attempts, _) {
          final lastOk = attempts.where((a) => a.ok).firstOrNull;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            children: [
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
                      ValueListenableBuilder<Duration?>(
                        valueListenable: SyncService.instance.clockOff,
                        builder: (context, off, _) => off == null
                            ? const SizedBox.shrink()
                            : ListTile(
                                leading: const RowIcon(Icons.schedule_rounded),
                                title: Text(
                                  'The computer\'s clock is ${_about(off)} ${off.isNegative ? 'behind' : 'ahead'}',
                                ),
                                subtitle: Text(
                                  'The newest change is kept, so both clocks need to be right. Set the time to automatic '
                                  'on both devices.',
                                  style: TextStyle(color: p.muted),
                                ),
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

  static String _about(Duration d) {
    final m = d.inMinutes.abs();
    if (m < 90) return '$m minutes';
    final h = (m / 60).round();
    return h < 48 ? '$h hours' : '${(h / 24).round()} days';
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

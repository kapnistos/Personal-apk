import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../apps/registry.dart';
import '../core/build_switches.dart';
import '../core/diagnostics.dart';
import '../core/lock/app_lock.dart';
import '../core/lock/lock_screen.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/widgets.dart';

import 'package:hub/core/snack.dart';

/// What the device calls its biometrics, as it reads mid-sentence.
String biometricsName() {
  if (kIsWeb) return 'biometrics';
  if (Platform.isWindows) return 'Windows Hello';
  if (Platform.isIOS) return 'Face ID or Touch ID';
  return 'fingerprint or face';
}

/// Settings → Privacy: the app lock and the AI switch.
class PrivacySection extends StatelessWidget {
  const PrivacySection({super.key, this.lock});
  final AppLock? lock;

  @override
  Widget build(BuildContext context) {
    final l = lock ?? AppLock.instance;
    final s = context.settings;
    final p = Palette.of(context);
    return ListenableBuilder(
      listenable: l,
      builder: (context, _) => GroupSection(
        title: 'Privacy',
        children: [
          SwitchListTile(
            secondary: const RowIcon(Icons.lock_outline_rounded),
            title: const Text('App lock'),
            subtitle: Text(
              l.enabled ? 'A ${l.pinLength}-digit PIN on this device' : 'Ask for a PIN when the app opens',
              style: TextStyle(color: p.muted),
            ),
            value: l.enabled,
            onChanged: (on) async {
              if (on) {
                await setUpPin(context, lock: l);
              } else if (await confirmOwner(context, reason: 'Turn off the app lock', lock: l)) {
                await l.remove();
              }
            },
          ),
          if (l.enabled) ...[
            if (l.biometricsAvailable)
              SwitchListTile(
                secondary: const RowIcon(Icons.fingerprint_rounded),
                title: Text('Unlock with ${biometricsName()}'),
                value: l.biometrics,
                onChanged: (on) async {
                  // Check it works before relying on it.
                  if (on && !await l.device.confirm('Unlock with ${biometricsName()}')) return;
                  await l.setBiometrics(on);
                },
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Row(
                children: [
                  const RowIcon(Icons.timer_outlined),
                  const SizedBox(width: 14),
                  const Expanded(child: Text('Lock after')),
                  PillToggle<int>(
                    dense: true,
                    options: [for (final e in lockAfterChoices.entries) (e.key, e.value)],
                    value: l.lockAfterMinutes,
                    onChanged: l.setLockAfter,
                  ),
                ],
              ),
            ),
            Press(
              child: ListTile(
                leading: const RowIcon(Icons.pin_outlined),
                title: const Text('Change PIN'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () async {
                  if (await confirmOwner(context, reason: 'Enter your current PIN', lock: l) && context.mounted) {
                    await setUpPin(context, lock: l);
                  }
                },
              ),
            ),
          ],
          SwitchListTile(
            secondary: RowIcon(s.hideAmounts ? Icons.visibility_off_outlined : Icons.visibility_outlined),
            title: const Text('Hide amounts'),
            subtitle: Text(
              s.hideAmounts ? 'Balances and payments show as ••••' : 'Show •••• in place of balances and payments',
              style: TextStyle(color: p.muted),
            ),
            value: s.hideAmounts,
            onChanged: s.setHideAmounts,
          ),
          SwitchListTile(
            secondary: const RowIcon(Icons.forum_outlined),
            title: const Text('Use AI'),
            subtitle: Text(
              s.aiEnabled
                  ? 'Ask in the chat on Home, or tell it what to add'
                  : 'Off: no chat and no AI anywhere. The bar on Home adds tasks',
              style: TextStyle(color: p.muted),
            ),
            value: s.aiEnabled,
            onChanged: (on) => s.setRaw(aiEnabledKey, on ? 'on' : 'off'),
          ),
        ],
      ),
    );
  }
}

/// A readable name for a usage key such as "app:weather" or "tab:wallet".
String placeName(String id) {
  final parts = id.split(':');
  if (parts.length == 3 && parts[1] == 'made') return 'An app Ember made';
  if (parts.length != 2) return id;
  final name = parts[1];
  if (parts[0] == 'app') {
    for (final a in miniApps) {
      if (a.id == name) return a.title;
    }
  }
  if (parts[0] == 'page') return goToPages[name]?.$1 ?? name;
  if (name == 'todo') return 'Lists';
  if (name == 'ai') return 'AI';
  return name.isEmpty ? id : '${name[0].toUpperCase()}${name.substring(1)}';
}

/// Settings pages Search can jump to, by usage key: (title, words people may type).
const goToPages = <String, (String, String)>{
  'settings': ('Settings', 'options name'),
  'appearance': ('Appearance', 'theme dark light mode colour color accent text size font'),
  'automations': (
    'Notifications',
    'notifications day ahead briefing morning evening bills low balance weekly review quiet hours',
  ),
  'privacy': ('Privacy and app lock', 'pin lock fingerprint face windows hello security hide amounts use ai help off'),
  'tabs': ('Menu and bar', 'navigation bar tabs start tab'),
  'backup': ('Backup and export', 'backup restore export import data file move'),
  'deleted': ('Recently deleted', 'trash bin undo undelete restore recover lost gone bring back removed'),
  'sync': ('Sync', 'sync server laptop phone pc computer devices find connect second'),
  'home': ('Home', 'greeting hello today'),
  'ai': ('AI', 'chat model key claude openrouter gemini voice cost usage assistant agent'),
  'aiAccess': ('What AI may use', 'read change allow permission private mail access'),
  'connections': (
    'Connections',
    hasBankLinks ? 'connect link apps bank broker mail account' : 'connect link apps mail account',
  ),
  'units': ('Units and weather', 'currency euro dollar temperature celsius fahrenheit google weather key'),
  'help': ('Help', 'support contact question how guide start'),
  'about': ('About Ember', 'version build licences privacy policy'),
  'usage': ('Usage and errors', 'diagnostics crash errors log stats analytics startup speed'),
};

/// Settings → About → Usage and errors: what the app counts and the errors it ran into, all on this device.
class DiagnosticsPage extends StatelessWidget {
  const DiagnosticsPage({super.key, this.diagnostics});
  final Diagnostics? diagnostics;

  @override
  Widget build(BuildContext context) {
    final d = diagnostics ?? Diagnostics.instance;
    final p = Palette.of(context);
    return Scaffold(
      appBar: HubBar(title: const Text('Usage and errors')),
      body: ListenableBuilder(
        listenable: d,
        builder: (context, _) {
          final top = d.topOpens();
          final most = top.isEmpty ? 1 : top.first.value;
          final typical = d.typicalStartup;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
            children: [
              ContentWidth(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
                  child: Text(
                    'Nothing here leaves this device. It isn\'t sent anywhere, it isn\'t in backups and it doesn\'t '
                    'sync. Search uses the counts to show the places you open most first.',
                    style: TextStyle(color: p.muted, fontSize: 14, height: 1.45),
                  ),
                ),
              ),
              ContentWidth(
                child: GroupSection(
                  title: 'Speed',
                  children: [
                    ListTile(
                      leading: const RowIcon(Icons.speed_rounded),
                      title: Text(typical == null ? 'Not measured yet' : 'Opens in about ${_seconds(typical)}'),
                      subtitle: Text(
                        d.startups.isEmpty
                            ? 'Measured from launch to the first screen'
                            : d.startups.length == 1
                            ? 'Measured once so far'
                            : 'Last time ${_seconds(d.startups.last)}, middle of the last ${d.startups.length} starts',
                        style: TextStyle(color: p.muted),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              ContentWidth(
                child: GroupSection(
                  title: 'What you open most',
                  children: [
                    SwitchListTile(
                      secondary: const RowIcon(Icons.bar_chart_rounded),
                      title: const Text('Count what I open'),
                      subtitle: Text('Turning it off also clears the counts', style: TextStyle(color: p.muted)),
                      value: d.countUsage,
                      onChanged: d.setCountUsage,
                    ),
                    if (d.countUsage && top.isEmpty)
                      ListTile(
                        title: Text('Nothing counted yet', style: TextStyle(color: p.muted)),
                      ),
                    if (d.countUsage)
                      for (final e in top)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                          child: Row(
                            children: [
                              SizedBox(width: 120, child: Text(placeName(e.key), overflow: TextOverflow.ellipsis)),
                              const SizedBox(width: 12),
                              Expanded(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(3),
                                  child: LinearProgressIndicator(
                                    value: e.value / most,
                                    minHeight: 6,
                                    color: p.accent,
                                    backgroundColor: p.raised,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              SizedBox(
                                width: 36,
                                child: Text(
                                  '${e.value}',
                                  textAlign: TextAlign.right,
                                  style: TextStyle(color: p.muted),
                                ),
                              ),
                            ],
                          ),
                        ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              ContentWidth(
                child: GroupSection(
                  title: d.errors.isEmpty ? 'Errors' : 'Errors (${d.errors.length})',
                  trailing: d.errors.isEmpty
                      ? null
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton(
                              onPressed: () {
                                Clipboard.setData(ClipboardData(text: d.errors.map((e) => e.report).join('\n\n')));
                                ScaffoldMessenger.of(context).showOnly(
                                  const SnackBar(
                                    persist: false,
                                    content: Text('Copied. Paste it into a chat to get it fixed.'),
                                  ),
                                );
                              },
                              child: const Text('Copy all'),
                            ),
                            TextButton(onPressed: d.clearErrors, child: const Text('Clear')),
                          ],
                        ),
                  children: [
                    if (d.errors.isEmpty)
                      ListTile(
                        leading: const RowIcon(Icons.check_rounded),
                        title: const Text('No errors'),
                        subtitle: Text('Anything that goes wrong shows up here', style: TextStyle(color: p.muted)),
                      ),
                    for (final e in d.errors.take(30))
                      ExpansionTile(
                        shape: const Border(),
                        collapsedShape: const Border(),
                        leading: RowIcon(Icons.error_outline_rounded, color: p.danger),
                        title: Text(e.message, maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          '${DateFormat('d MMM, HH:mm').format(e.at)} · ${e.where}${e.count > 1 ? ' · ${e.count} times' : ''}',
                          style: TextStyle(color: p.muted, fontSize: 13),
                        ),
                        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        expandedCrossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SelectableText(
                            e.stack.isEmpty ? e.message : '${e.message}\n\n${e.stack}',
                            style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: p.muted, height: 1.4),
                          ),
                        ],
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

  static String _seconds(int ms) => ms < 1000 ? '$ms ms' : '${(ms / 1000).toStringAsFixed(1)} s';
}

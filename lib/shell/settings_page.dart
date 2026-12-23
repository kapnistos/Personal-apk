import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../apps/ai/ai_settings_sheet.dart';
import '../core/app_info.dart';
import '../core/brand.dart';
import '../core/lock/app_lock.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
import 'automations_page.dart';
import 'backup_reminder.dart';
import 'recently_deleted_page.dart';
import 'connectors_page.dart';
import 'customize.dart';
import 'dashboard.dart' show homeGreetingKey;
import 'privacy_page.dart';
import 'sync_section.dart';

/// The first page of Settings: short groups of rows, each opening a page of its own.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final p = Palette.of(context);
    void open(Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
    return _SettingsList(
      title: 'Settings',
      top: const Column(children: [BigDeletionCard(), BackupReminderCard()]),
      children: (context) => [
        GroupCard(
          children: [
            Press(
              child: ListTile(
                contentPadding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
                leading: CircleAvatar(
                  radius: 26,
                  backgroundColor: p.accent,
                  child: s.name.isEmpty
                      ? Icon(Icons.person_rounded, color: p.onAccent)
                      : Text(
                          s.name.characters.first.toUpperCase(),
                          style: TextStyle(color: p.onAccent, fontSize: 21, fontWeight: FontWeight.w600),
                        ),
                ),
                title: Text(
                  s.name.isEmpty ? 'Add your name' : s.name,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text('What Ember calls you'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () async {
                  final v = await _prompt(context, 'Your name', s.name);
                  if (v != null) s.setName(v);
                },
              ),
            ),
          ],
        ),
        GroupCard(
          indent: 68,
          children: [
            _Go(
              Icons.palette_outlined,
              'Appearance',
              value: switch (s.themeMode) {
                ThemeMode.system => 'Automatic',
                ThemeMode.light => 'Light',
                ThemeMode.dark => 'Dark',
              },
              onTap: () => open(const AppearancePage()),
            ),
            _Go(Icons.home_outlined, 'Home', onTap: () => open(const HomeSettingsPage())),
            _Go(Icons.space_dashboard_outlined, 'Menu and bar', onTap: () => showTabsSheet(context)),
          ],
        ),
        GroupCard(
          indent: 68,
          children: [
            _Go(Icons.notifications_none_rounded, 'Notifications', onTap: () => open(const NotificationsPage())),
            if (s.aiEnabled) _Go(Icons.forum_outlined, 'AI', onTap: () => showAiSettings(context)),
            _Go(Icons.power_outlined, 'Connections', onTap: () => open(const ConnectorsPage())),
            _Go(
              Icons.sync_rounded,
              'Sync',
              value: switch (s.syncMode) {
                'server' => 'This computer',
                'client' => 'On',
                _ => 'Off',
              },
              onTap: () => open(const SyncPage()),
            ),
          ],
        ),
        GroupCard(
          indent: 68,
          children: [
            ListenableBuilder(
              listenable: AppLock.instance,
              builder: (context, _) => _Go(
                Icons.lock_outline_rounded,
                'Privacy and app lock',
                value: AppLock.instance.enabled ? 'Locked' : null,
                onTap: () => open(const PrivacyPage()),
              ),
            ),
            _Go(
              Icons.straighten_rounded,
              'Units and weather',
              value: '${s.currency}, ${s.tempUnit == TempUnit.celsius ? '°C' : '°F'}',
              onTap: () => open(const UnitsPage()),
            ),
            _Go(Icons.import_export_rounded, 'Backup and export', onTap: () => open(const BackupPage())),
            _Go(Icons.restore_from_trash_outlined, 'Recently deleted', onTap: () => open(const RecentlyDeletedPage())),
          ],
        ),
        GroupCard(
          indent: 68,
          children: [_Go(Icons.info_outline_rounded, 'About Ember', onTap: () => open(const AboutPage()))],
        ),
      ],
    );
  }
}

/// One settings page: groups under each other, with room between them, that follow every change at once.
class _SettingsList extends StatelessWidget {
  const _SettingsList({required this.title, required this.children, this.top});
  final String title;
  final List<Widget> Function(BuildContext) children;

  /// Shown above the groups when it has something to say (the backup reminder); it brings its own space below.
  final Widget? top;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: HubBar(title: Text(title)),
    body: ListenableBuilder(
      listenable: context.settings,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          if (top case final t?) ContentWidth(child: t),
          for (final (i, c) in children(context).indexed)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 22),
              child: ContentWidth(child: c),
            ),
        ],
      ),
    ),
  );
}

/// A row that opens a page, with what is set now beside the arrow.
class _Go extends StatelessWidget {
  const _Go(this.icon, this.title, {this.value, required this.onTap});
  final IconData icon;
  final String title;
  final String? value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Press(
    child: ListTile(
      leading: RowIcon(icon),
      title: Text(title),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (value case final v?) ...[
            Text(v, style: TextStyle(fontSize: 15, color: Palette.of(context).muted)),
            const SizedBox(width: 4),
          ],
          const Icon(Icons.chevron_right_rounded),
        ],
      ),
      onTap: onTap,
    ),
  );
}

/// Light or dark, the accent, the dark background and the size of text.
class AppearancePage extends StatelessWidget {
  const AppearancePage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    const inside = EdgeInsets.all(16);
    return _SettingsList(
      title: 'Appearance',
      children: (context) => [
        GroupSection(
          title: 'Light and dark',
          indent: 16,
          children: [
            Padding(
              padding: inside,
              child: PillToggle<ThemeMode>(
                options: const [(ThemeMode.system, 'Automatic'), (ThemeMode.light, 'Light'), (ThemeMode.dark, 'Dark')],
                value: s.themeMode,
                onChanged: s.setThemeMode,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('Dark background', style: TextStyle(fontSize: 16)),
                  const SizedBox(height: 10),
                  PillToggle<String>(
                    options: [for (final e in darkBackgrounds.entries) (e.key, e.value)],
                    value: s.raw(darkBackgroundKey) ?? defaultDarkBackground,
                    onChanged: (v) => s.setRaw(darkBackgroundKey, v),
                  ),
                ],
              ),
            ),
          ],
        ),
        GroupSection(
          title: 'Accent colour',
          children: [
            Padding(
              padding: inside,
              child: ColorDots(
                colors: [for (final a in accentChoices) a.forBrightness(Theme.of(context).brightness)],
                labels: [for (final a in accentChoices) a.label],
                selected: accentChoices.indexOf(accentById(s.raw(accentKey))),
                onSelected: (i) {
                  HapticFeedback.selectionClick();
                  s.setRaw(accentKey, accentChoices[i].id);
                },
              ),
            ),
          ],
        ),
        GroupSection(
          title: 'Text size',
          note: 'Comes on top of the text size your device uses.',
          children: [
            Padding(
              padding: inside,
              child: PillToggle<String>(
                options: [for (final e in textSizes.entries) (e.key, e.value.$1)],
                value: textSizes.containsKey(s.raw(textSizeKey)) ? s.raw(textSizeKey)! : 'system',
                onChanged: (v) => s.setRaw(textSizeKey, v),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// What Home shows above the chat.
class HomeSettingsPage extends StatelessWidget {
  const HomeSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    Widget row(IconData icon, String title, String subtitle, String key) => SwitchListTile(
      secondary: RowIcon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      value: s.raw(key) != 'off',
      onChanged: (v) {
        HapticFeedback.selectionClick();
        s.setRaw(key, v ? 'on' : 'off');
      },
    );
    return _SettingsList(
      title: 'Home',
      children: (context) => [
        GroupSection(
          title: 'Above the chat',
          children: [
            row(Icons.waving_hand_outlined, 'Greeting', 'A hello when you open Ember', homeGreetingKey),
            row(Icons.today_outlined, 'Today', 'Next event, tasks and money', homeTodayKey),
          ],
        ),
      ],
    );
  }
}

class SyncPage extends StatelessWidget {
  const SyncPage({super.key});

  @override
  Widget build(BuildContext context) => _SettingsList(
    title: 'Sync',
    children: (context) => const [SyncSection(title: 'Your devices')],
  );
}

class PrivacyPage extends StatelessWidget {
  const PrivacyPage({super.key});

  @override
  Widget build(BuildContext context) =>
      _SettingsList(title: 'Privacy and app lock', children: (context) => const [PrivacySection()]);
}

class UnitsPage extends StatelessWidget {
  const UnitsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    return _SettingsList(
      title: 'Units and weather',
      children: (context) => [
        GroupSection(
          title: 'Units',
          indent: 16,
          children: [
            ListTile(
              title: const Text('Currency'),
              trailing: DropdownButton<String>(
                value: s.currency,
                underline: const SizedBox.shrink(),
                items: [
                  // A currency set elsewhere (sync, a restore) is kept in the list so the menu can show it.
                  for (final c in {'EUR', 'USD', 'GBP', 'CHF', s.currency}) DropdownMenuItem(value: c, child: Text(c)),
                ],
                onChanged: (v) => s.setCurrency(v ?? 'EUR'),
              ),
            ),
            ListTile(
              title: const Text('Temperature'),
              trailing: PillToggle<TempUnit>(
                dense: true,
                options: const [(TempUnit.celsius, '°C'), (TempUnit.fahrenheit, '°F')],
                value: s.tempUnit,
                onChanged: s.setTempUnit,
              ),
            ),
          ],
        ),
        GroupSection(
          title: 'Weather',
          note: s.googleWeatherKey.isEmpty
              ? 'The forecast comes from Open-Meteo, free and without a key. With your own key it comes from Google.'
              : 'The forecast comes from Google, with your key.',
          children: [
            Press(
              child: ListTile(
                title: const Text('Google Weather key'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      s.googleWeatherKey.isEmpty ? 'None' : 'Set',
                      style: TextStyle(fontSize: 15, color: Palette.of(context).muted),
                    ),
                    const SizedBox(width: 4),
                    const Icon(Icons.chevron_right_rounded),
                  ],
                ),
                onTap: () async {
                  final v = await _prompt(
                    context,
                    'Google Weather key',
                    s.googleWeatherKey,
                    help: 'Create a key in Google Cloud with the Weather API enabled. Leave empty to use Open-Meteo.',
                  );
                  if (v != null) s.setGoogleWeatherKey(v);
                },
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) => _SettingsList(
    title: 'About',
    children: (context) => [
      Column(
        children: [
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Image.asset('assets/icon/mark.png', width: 76, height: 76),
          ),
          const SizedBox(height: 12),
          const Text(
            appName,
            style: TextStyle(fontFamily: display, fontSize: 24, fontWeight: FontWeight.w600),
          ),
        ],
      ),
      GroupSection(
        title: '',
        indent: 16,
        note: 'Ember keeps your data on this device. The assistant sends only what you ask, to the AI you picked.',
        children: [
          ListTile(
            title: const Text('Version'),
            subtitle: Text('$appVersion (build $appBuild)'),
            trailing: IconButton(
              tooltip: 'Copy version',
              icon: const Icon(Icons.copy_rounded, size: 18),
              onPressed: () => Clipboard.setData(ClipboardData(text: '$appName $appVersionLabel')),
            ),
          ),
          Press(
            child: ListTile(
              title: const Text('Usage and errors'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DiagnosticsPage())),
            ),
          ),
          Press(
            child: ListTile(
              title: const Text('Open source licences'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => showLicensePage(
                context: context,
                applicationName: appName,
                applicationVersion: appVersionLabel,
                applicationIcon: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Image.asset('assets/icon/mark.png', width: 56, height: 56),
                ),
              ),
            ),
          ),
        ],
      ),
    ],
  );
}

Future<String?> _prompt(BuildContext context, String title, String initial, {String? help}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(controller: c, autofocus: true, onSubmitted: (v) => Navigator.pop(d, v)),
          if (help != null) ...[
            const SizedBox(height: 10),
            Text(help, style: TextStyle(color: Palette.of(d).muted, fontSize: 13.5)),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('Save')),
      ],
    ),
  );
}

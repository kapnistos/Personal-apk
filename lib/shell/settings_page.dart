import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../apps/ai/ai_access_page.dart' show AiAccessRow;
import '../apps/ai/ai_settings_sheet.dart';
import '../core/app_info.dart';
import '../core/brand.dart';
import '../core/links.dart';
import '../core/first_start.dart' show startCurrencies;
import '../core/lock/app_lock.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
import 'automations_page.dart';
import 'backup_reminder.dart';
import 'recently_deleted_page.dart';
import 'connectors_page.dart';
import 'currency_choice.dart';
import 'customize.dart';
import 'dashboard.dart' show homeGreetingKey;
import 'help_page.dart';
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
          children: [
            _Go(Icons.help_outline_rounded, 'Help', onTap: () => open(const HelpPage())),
            _Go(Icons.info_outline_rounded, 'About Ember', onTap: () => open(const AboutPage())),
          ],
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
  final IconData? icon;
  final String title;
  final String? value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final below = crampedText(context);
    final now = value == null
        ? null
        : Text(value!, style: TextStyle(fontSize: 15, color: Palette.of(context).muted));
    return Press(
      child: ListTile(
        leading: icon == null ? null : RowIcon(icon!),
        title: Text(title),
        subtitle: below ? now : null,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (now != null && !below) ...[now, const SizedBox(width: 4)],
            const Icon(Icons.chevron_right_rounded),
          ],
        ),
        onTap: onTap,
      ),
    );
  }
}

/// Themes, light or dark, the accent, both backgrounds and the size of text.
class AppearancePage extends StatelessWidget {
  const AppearancePage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    const inside = EdgeInsets.all(16);
    return _SettingsList(
      title: 'Appearance',
      children: (context) {
        final accent = accentById(s.raw(accentKey)).id;
        final light = _known(lightBackgrounds, s.raw(lightBackgroundKey), defaultLightBackground);
        final dark = _known(darkBackgrounds, s.raw(darkBackgroundKey), defaultDarkBackground);
        // All three at once: each is applied before the first is saved, so no half-changed look is ever drawn.
        void choose(LookTheme t) {
          HapticFeedback.selectionClick();
          Future.wait([
            s.setRaw(accentKey, t.accent),
            s.setRaw(lightBackgroundKey, t.light),
            s.setRaw(darkBackgroundKey, t.dark),
          ]);
        }

        bool chosen(LookTheme t) => t.accent == accent && t.light == light && t.dark == dark;
        final own = !lookThemes.any(chosen);
        return [
          GroupSection(
            title: 'Theme',
            trailing: chosen(lookThemes.first)
                ? null
                : TextButton(onPressed: () => choose(lookThemes.first), child: const Text('Back to default')),
            note: 'Every theme has a light and a dark side. Change the accent or a background below to make your own.',
            children: [
              Padding(
                padding: inside,
                child: LayoutBuilder(
                  builder: (context, box) {
                    const gap = 12.0;
                    final columns = box.maxWidth < 260 || crampedText(context) ? 2 : (box.maxWidth < 520 ? 3 : 6);
                    final width = ((box.maxWidth - gap * (columns - 1)) / columns).floorToDouble();
                    return Wrap(
                      spacing: gap,
                      runSpacing: 16,
                      children: [
                        for (final t in lookThemes)
                          SizedBox(
                            width: width,
                            child: _ThemeTile(theme: t, selected: chosen(t), onTap: () => choose(t)),
                          ),
                        if (own)
                          SizedBox(
                            width: width,
                            child: _ThemeTile(
                              theme: LookTheme('Your own', light: light, dark: dark, accent: accent),
                              selected: true,
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
          GroupSection(
            title: 'Light and dark',
            children: [
              Padding(
                padding: inside,
                child: PillToggle<ThemeMode>(
                  options: const [
                    (ThemeMode.system, 'Automatic'),
                    (ThemeMode.light, 'Light'),
                    (ThemeMode.dark, 'Dark'),
                  ],
                  value: s.themeMode,
                  onChanged: s.setThemeMode,
                ),
              ),
            ],
          ),
          GroupSection(
            title: 'Colours',
            indent: 16,
            children: [
              _ColorChoice(
                title: 'Accent',
                options: {for (final a in accentChoices) a.id: a.label},
                color: (id) => accentById(id).forBrightness(Theme.of(context).brightness),
                value: accent,
                onChanged: (id) => s.setRaw(accentKey, id),
              ),
              _ColorChoice(
                title: 'Light background',
                options: lightBackgrounds,
                color: (id) => lookPalette(Brightness.light, light: id).background,
                outlined: true,
                value: light,
                onChanged: (id) => s.setRaw(lightBackgroundKey, id),
              ),
              _ColorChoice(
                title: 'Dark background',
                options: darkBackgrounds,
                color: (id) => lookPalette(Brightness.dark, dark: id).background,
                outlined: true,
                value: dark,
                onChanged: (id) => s.setRaw(darkBackgroundKey, id),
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
        ];
      },
    );
  }

  static String _known(Map<String, String> options, String? id, String fallback) =>
      options.containsKey(id) ? id! : fallback;
}

/// A name, what is chosen now, and a row of colours to choose from.
class _ColorChoice extends StatelessWidget {
  const _ColorChoice({
    required this.title,
    required this.options,
    required this.color,
    required this.value,
    required this.onChanged,
    this.outlined = false,
  });
  final String title;

  /// Names by id.
  final Map<String, String> options;
  final Color Function(String id) color;
  final String value;
  final ValueChanged<String> onChanged;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final ids = options.keys.toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: const TextStyle(fontSize: 16))),
              const SizedBox(width: 12),
              Text(options[value]!, style: TextStyle(fontSize: 15, color: Palette.of(context).muted)),
            ],
          ),
          const SizedBox(height: 10),
          ColorDots(
            colors: [for (final id in ids) color(id)],
            labels: [for (final id in ids) options[id]!],
            outlined: outlined,
            selected: ids.indexOf(value),
            onSelected: (i) {
              HapticFeedback.selectionClick();
              onChanged(ids[i]);
            },
          ),
        ],
      ),
    );
  }
}

/// A theme as a small picture of the app, its light side next to its dark side, with the name below.
class _ThemeTile extends StatelessWidget {
  const _ThemeTile({required this.theme, required this.selected, this.onTap});
  final LookTheme theme;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget side(Brightness b) => Expanded(
      child: _MiniScreen(lookPalette(b, accent: theme.accent, light: theme.light, dark: theme.dark)),
    );
    return Semantics(
      button: onTap != null,
      selected: selected,
      label: theme.label,
      excludeSemantics: true,
      onTap: onTap,
      child: Press(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Column(
            children: [
              Container(
                height: 104,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(17),
                  border: Border.all(color: selected ? p.ink : Colors.transparent, width: 2),
                ),
                child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(12)),
                  foregroundDecoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: p.line),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [side(Brightness.light), side(Brightness.dark)],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                theme.label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.25,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? p.ink : p.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A title, a card with two lines and a button, in the colours of [p].
class _MiniScreen extends StatelessWidget {
  const _MiniScreen(this.p);
  final Palette p;

  @override
  Widget build(BuildContext context) {
    Widget bar(Color color, double part, double height) => FractionallySizedBox(
      widthFactor: part,
      child: Container(
        height: height,
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(height / 2)),
      ),
    );
    return Container(
      color: p.background,
      padding: const EdgeInsets.fromLTRB(7, 11, 7, 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          bar(p.ink, 0.7, 5),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: p.raised,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: p.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [bar(p.ink, 0.9, 3), const SizedBox(height: 5), bar(p.muted, 0.6, 3)],
            ),
          ),
          const Spacer(),
          bar(p.accent, 1, 12),
        ],
      ),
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
      _SettingsList(
        title: 'Privacy and app lock',
        children: (context) => [
          const PrivacySection(),
          // Where people look for it first; it is also in the AI settings.
          if (context.settings.aiEnabled)
            const GroupSection(title: 'AI', children: [AiAccessRow(inset: 16)]),
        ],
      );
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
                  for (final c in {...startCurrencies, s.currency}) DropdownMenuItem(value: c, child: Text(c)),
                ],
                onChanged: (v) => chooseCurrency(context, v ?? 'EUR'),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  const Text('Temperature', style: TextStyle(fontSize: 16)),
                  PillToggle<TempUnit>(
                    dense: true,
                    options: const [(TempUnit.celsius, '°C'), (TempUnit.fahrenheit, '°F')],
                    value: s.tempUnit,
                    onChanged: s.setTempUnit,
                  ),
                ],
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
            _Go(
              null,
              'Google Weather key',
              value: s.googleWeatherKey.isEmpty ? 'None' : 'Set',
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
        note: 'Ember keeps your data on this device. The AI you pick gets your questions and only what you let it read.',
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
              title: const Text('Privacy policy'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => launchUrl(Uri.parse(privacyPolicyUrl), mode: LaunchMode.inAppBrowserView),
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

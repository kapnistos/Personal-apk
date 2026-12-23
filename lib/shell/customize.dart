import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/motion.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
import 'dashboard.dart' show homeDensityKey, homeGreetingKey;
import 'home_page.dart' show pickVisibleApps;
import 'menu_editor_page.dart';

/// Parts of the fixed top of Home the owner switched off: 'weather', 'today' and 'apps'.
const homeHiddenTopKey = 'home.hiddenTop';

/// 'off' leaves today's events, tasks and money out above the chat on Home.
const homeTodayKey = 'home.show.today';

/// 'off' shows the apps as one grid instead of under Plan, Life and Work and chat.
const homeAppGroupsKey = 'home.appGroups';

/// The parts of Home's top, in the order they appear.
const homeTopParts = [
  ('weather', 'Weather', 'The forecast for your city', Icons.wb_sunny_outlined),
  ('today', 'Today strip', 'Next event, tasks and money', Icons.view_week_outlined),
  ('apps', 'Apps', 'Every app as a round button', Icons.apps_rounded),
];

Set<String> _hiddenTop(AppSettings s) => {...?s.raw(homeHiddenTopKey)?.split(',').where((x) => x.isNotEmpty)};

/// Whether a part of Home's top ([homeTopParts]) is shown.
bool homeShows(AppSettings s, String part) => !_hiddenTop(s).contains(part);

Future<void> setHomeShows(AppSettings s, String part, bool show) {
  final hidden = _hiddenTop(s);
  show ? hidden.remove(part) : hidden.add(part);
  return s.setRaw(homeHiddenTopKey, (hidden.toList()..sort()).join(','));
}

/// Whether Home's apps sit under group headings.
bool homeGroupsApps(AppSettings s) => s.raw(homeAppGroupsKey) != 'off';

/// The switches for what Home shows above your widgets. Used in Settings and from Home's edit mode.
class HomeTopOptions extends StatelessWidget {
  const HomeTopOptions({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final apps = homeShows(s, 'apps');
    final line = Divider(height: 1, thickness: 0.6, indent: 68, color: Palette.of(context).line);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _switch(
          context,
          icon: Icons.waving_hand_outlined,
          title: 'Greeting',
          subtitle: 'The date and a hello',
          value: s.raw(homeGreetingKey) != 'off',
          onChanged: (v) => s.setRaw(homeGreetingKey, v ? 'on' : 'off'),
        ),
        for (final (id, title, subtitle, icon) in homeTopParts) ...[
          line,
          _switch(
            context,
            icon: icon,
            title: title,
            subtitle: subtitle,
            value: homeShows(s, id),
            onChanged: (v) => setHomeShows(s, id, v),
          ),
        ],
        MakeRoom(
          child: apps
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    line,
                    _switch(
                      context,
                      icon: Icons.segment_rounded,
                      title: 'Group apps',
                      subtitle: 'Under Plan, Life and Work and chat',
                      value: homeGroupsApps(s),
                      onChanged: (v) => s.setRaw(homeAppGroupsKey, v ? 'on' : 'off'),
                    ),
                    line,
                    Press(
                      child: ListTile(
                        leading: const RowIcon(Icons.swap_vert_rounded),
                        title: const Text('Choose and order apps'),
                        subtitle: const Text('Hide the ones you never use'),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => pickVisibleApps(context),
                      ),
                    ),
                  ],
                )
              : const SizedBox(width: double.infinity),
        ),
        line,
        _Spacing(settings: s),
      ],
    );
  }

  Widget _switch(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) => SwitchListTile(
    secondary: RowIcon(icon),
    title: Text(title),
    subtitle: Text(subtitle),
    value: value,
    onChanged: (v) {
      HapticFeedback.selectionClick();
      onChanged(v);
    },
  );
}

class _Spacing extends StatelessWidget {
  const _Spacing({required this.settings});
  final AppSettings settings;

  @override
  Widget build(BuildContext context) {
    final toggle = PillToggle<String>(
      dense: true,
      options: const [('comfortable', 'Roomy'), ('compact', 'Compact')],
      value: settings.raw(homeDensityKey) == 'compact' ? 'compact' : 'comfortable',
      onChanged: (v) => settings.setRaw(homeDensityKey, v),
    );
    // With large text the choice goes under the title, where it has the whole width.
    final big = MediaQuery.textScalerOf(context).scale(10) > 13.5;
    return ListTile(
      leading: const RowIcon(Icons.density_medium_rounded),
      title: const Text('Spacing'),
      subtitle: big
          ? Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Align(alignment: Alignment.centerLeft, child: toggle),
            )
          : null,
      trailing: big ? null : toggle,
    );
  }
}

/// What Home shows, as a sheet over Home's edit mode.
Future<void> showHomeTopSheet(BuildContext context) => showSheet<void>(
  context: context,
  isScrollControlled: true,
  builder: (ctx) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [_sheetTitle(ctx, 'Top of Home', 'What sits above your widgets'), const HomeTopOptions()],
      ),
    ),
  ),
);

Widget _sheetTitle(BuildContext context, String title, String subtitle) {
  final p = Palette.of(context);
  return Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(fontFamily: display, fontSize: 20, fontWeight: FontWeight.w600, letterSpacing: -0.4),
        ),
        const SizedBox(height: 4),
        Text(subtitle, style: TextStyle(color: p.muted, height: 1.35)),
      ],
    ),
  );
}

/// Choose the bottom tabs, put them in order and pick the one Ember opens on (the bar side of the editor).
Future<void> showTabsSheet(BuildContext context) => openMenuEditor(context, initial: MenuPlace.bar);

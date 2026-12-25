import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../apps/ai/ai_chat_page.dart' show HomeChat;
import '../apps/ai/ai_settings_sheet.dart' show showAiSettings;
import '../apps/ai/agent_activity.dart' show readAgentActivity;
import '../apps/ai/chat_memory.dart';
import '../core/build_switches.dart';
import '../core/ember_mascot.dart';
import '../core/format.dart';
import '../core/motion.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/sync/sync_service.dart';
import '../core/theme.dart';
import '../core/widgets.dart';
import 'agent_panels.dart';
import 'automations_page.dart';
import 'connectors_page.dart';
import 'settings_page.dart';
import 'sync_section.dart';
import 'privacy_page.dart';

/// Opens Ember's own page from the mascot on Home: full screen on a phone, a tall card on a laptop.
Future<void> showEmberSheet(BuildContext context) {
  HapticFeedback.selectionClick();
  if (MediaQuery.sizeOf(context).width >= 720) {
    return showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.all(32),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760),
          child: const EmberSheet(),
        ),
      ),
    );
  }
  return Navigator.of(context)
      .push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => const EmberSheet()));
}

/// Ember at a glance: the mascot, whether your devices are connected, Light or Dark, and five
/// tabs for what Ember did lately, privacy, devices, routines and the rest of the settings.
class EmberSheet extends StatefulWidget {
  const EmberSheet({super.key});

  @override
  State<EmberSheet> createState() => _EmberSheetState();
}

class _EmberSheetState extends State<EmberSheet> {
  int _tab = 0;

  static const _tabs = <(IconData, String)>[
    (Icons.format_list_bulleted_rounded, 'Recent activity'),
    (Icons.verified_user_outlined, 'Privacy and lock'),
    (Icons.desktop_windows_outlined, 'Devices and sync'),
    (Icons.schedule_rounded, 'Routines'),
    (Icons.tune_rounded, 'More settings'),
  ];

  void _push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  Future<void> _editName(AppSettings s) async {
    final c = TextEditingController(text: s.name);
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('What should Ember call you?'),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Your name'),
          onSubmitted: (t) => Navigator.pop(d, t),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('Save')),
        ],
      ),
    );
    c.dispose();
    if (v != null) s.setName(v.trim());
  }

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final p = Palette.of(context);
    return Scaffold(
      backgroundColor: p.background,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: s,
          builder: (context, _) => CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: ContentWidth(
                  maxWidth: 560,
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                        child: Row(
                          children: [
                            _RoundIcon(
                              icon: Icons.close_rounded,
                              tooltip: 'Close',
                              onTap: () => Navigator.of(context).maybePop(),
                            ),
                            const Spacer(),
                            _RoundIcon(
                              icon: Icons.ios_share_rounded,
                              tooltip: 'Import and export',
                              onTap: () => _push(const BackupPage()),
                            ),
                          ],
                        ),
                      ),
                      _avatar(context, s, p),
                      const SizedBox(height: 10),
                      Text(
                        'Ember',
                        style: TextStyle(
                          fontFamily: display,
                          fontSize: 26,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.4,
                          color: p.ink,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const _Status(),
                      const SizedBox(height: 16),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: SizedBox(
                          width: 300,
                          child: PillToggle<ThemeMode>(
                            options: const [
                              (ThemeMode.system, 'Automatic'),
                              (ThemeMode.light, 'Light'),
                              (ThemeMode.dark, 'Dark'),
                            ],
                            value: s.themeMode,
                            onChanged: (m) {
                              HapticFeedback.selectionClick();
                              s.setThemeMode(m);
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      _tabRow(p),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: ContentWidth(
                  maxWidth: 560,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                    child: SwapFade(
                      scale: 1,
                      alignment: Alignment.topCenter,
                      child: Column(
                        key: ValueKey(_tab),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // The tabs are icons only, so the open one says what it is.
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 8, 4, 10),
                            child: Text(_tabs[_tab].$2, style: Theme.of(context).textTheme.titleLarge),
                          ),
                          _body(context, s, p),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _avatar(BuildContext context, AppSettings s, Palette p) => Semantics(
    button: true,
    label: 'Change your name',
    child: GestureDetector(
      onTap: () => _editName(s),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 104,
            height: 104,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: p.surface,
              border: Border.all(color: p.line),
            ),
            alignment: Alignment.center,
            child: const EmberMascot(size: 84),
          ),
          Positioned(
            right: -2,
            bottom: 2,
            child: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: p.raised,
                shape: BoxShape.circle,
                border: Border.all(color: p.background, width: 3),
              ),
              child: Icon(Icons.edit_outlined, size: 16, color: p.ink),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _tabRow(Palette p) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: p.line),
      ),
      child: Row(
        children: [
          for (final (i, (icon, label)) in _tabs.indexed)
            Expanded(
              child: Tooltip(
                message: label,
                child: Semantics(
                  button: true,
                  selected: i == _tab,
                  label: label,
                  excludeSemantics: true,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _tab = i);
                    },
                    child: AnimatedContainer(
                      duration: Motion.press,
                      curve: Motion.out,
                      height: 42,
                      decoration: BoxDecoration(
                        color: i == _tab ? p.fill : Colors.transparent,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Icon(icon, size: 21, color: i == _tab ? p.ink : p.muted),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, AppSettings s, Palette p) => switch (_tab) {
    0 => _activity(context, s, p),
    1 => const Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [AgentPermissions(), PrivacySection()]),
    2 => const SyncSection(),
    3 => GroupSection(
      title: '',
      children: [
        _link(
          Icons.notifications_none_rounded,
          'Notifications',
          'Morning briefing, end of day, bills, low balance',
          () => _push(const NotificationsPage()),
        ),
        _link(
          Icons.import_export_rounded,
          'Backup and export',
          'All your data in one file',
          () => _push(const BackupPage()),
        ),
      ],
    ),
    _ => GroupSection(
      title: '',
      children: [
        if (s.aiEnabled)
          _link(
            Icons.forum_outlined,
            'AI settings',
            'Which AI Ember uses, usage and cost',
            () => showAiSettings(context),
          ),
        _link(
          Icons.power_outlined,
          'Connections',
          hasBankLinks ? 'Apps, banks, mail and AI' : 'Apps, mail, AI and your devices',
          () => _push(const ConnectorsPage()),
        ),
        _link(
          Icons.settings_outlined,
          'All settings',
          'Appearance, units, notifications, about',
          () => _push(const SettingsPage()),
        ),
      ],
    ),
  };

  Widget _link(IconData icon, String title, String subtitle, VoidCallback onTap) => Press(
    child: ListTile(
      leading: RowIcon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: onTap,
    ),
  );

  Widget _activity(BuildContext context, AppSettings s, Palette p) {
    final chats = ChatMemory(s).list().take(12).toList();
    if (chats.isEmpty && readAgentActivity(s).isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 32),
        child: Text(
          'What you and Ember do together shows up here.',
          textAlign: TextAlign.center,
          style: TextStyle(color: p.muted),
        ),
      );
    }
    final now = DateTime.now();
    String when(DateTime d) =>
        dateOnly(d) == dateOnly(now) ? DateFormat.Hm().format(d) : DateFormat.MMMd().add_Hm().format(d);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AgentDoneList(),
        if (chats.isNotEmpty) const GroupLabel('Chats', padding: EdgeInsets.fromLTRB(4, 4, 4, 6)),
        for (final c in chats)
          Press(
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () {
                final open = HomeChat.open;
                Navigator.of(context).maybePop();
                open?.call(c.id);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const RowIcon(Icons.chat_bubble_outline_rounded),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: p.ink),
                          ),
                          if (c.preview.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              c.preview,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 14, color: p.muted, height: 1.3),
                            ),
                          ],
                          const SizedBox(height: 2),
                          Text(when(c.updated), style: TextStyle(fontSize: 12.5, color: p.muted)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// "Connected" when your devices sync, said plainly with a coloured dot.
class _Status extends StatelessWidget {
  const _Status();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final sync = SyncService.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([sync.status, sync.failures]),
      builder: (context, _) {
        final status = sync.status.value;
        final (Color color, String label) = sync.failures.value >= SyncService.failuresToShow
            ? (p.accent, 'Can\'t reach your other device')
            : status == 'Off'
            ? (p.muted, 'On this device only')
            : status.startsWith('Waiting')
            ? (const Color(0xFFE0A100), 'Connecting…')
            : (const Color(0xFF2FB35A), 'Connected');
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              key: const ValueKey('ember-status-dot'),
              width: 18,
              height: 18,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              child: const Icon(Icons.bolt_rounded, size: 13, color: Colors.white),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: p.ink),
            ),
          ],
        );
      },
    );
  }
}

class _RoundIcon extends StatelessWidget {
  const _RoundIcon({required this.icon, required this.tooltip, required this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: p.surface,
        shape: CircleBorder(side: BorderSide(color: p.line)),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(width: 44, height: 44, child: Icon(icon, size: 20, color: p.ink)),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';

import '../core/desk_window.dart';
import '../core/settings.dart';
import '../core/snack.dart';
import '../core/theme.dart';

/// The switches for Ember as a Windows program: stay beside the clock when closed, start with Windows.
class DeskWindowRows extends StatefulWidget {
  const DeskWindowRows({super.key});

  @override
  State<DeskWindowRows> createState() => _DeskWindowRowsState();
}

class _DeskWindowRowsState extends State<DeskWindowRows> {
  /// Null until Windows has answered.
  WindowsStartup? _startup;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    final now = await DeskWindow.instance.startup();
    if (mounted) setState(() => _startup = now);
  }

  Future<void> _set(WindowsStartup to) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final done = await DeskWindow.instance.setStartup(to);
    if (!done) {
      messenger?.showOnly(const SnackBar(persist: false, content: Text('Windows did not allow this change.')));
    }
    await _read();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final startup = _startup;
    Widget row(String title, String subtitle, bool on, ValueChanged<bool>? change) => SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: Text(subtitle, style: TextStyle(color: Palette.of(context).muted)),
      value: on,
      onChanged: change,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 24),
        row(
          'Keep running when closed',
          'Ember stays beside the clock and keeps syncing. Right-click its icon to quit.',
          DeskWindow.closesToTray(s),
          (on) => s.setRaw(DeskWindow.closeKey, on ? 'on' : 'off'),
        ),
        row(
          'Start with Windows',
          'Ember opens when you sign in',
          startup != null && startup != WindowsStartup.off,
          startup == null ? null : (on) => _set(on ? WindowsStartup.hidden : WindowsStartup.off),
        ),
        if (startup != null && startup != WindowsStartup.off)
          row(
            'Start out of sight',
            'Only the icon beside the clock, no window',
            startup == WindowsStartup.hidden,
            (on) => _set(on ? WindowsStartup.hidden : WindowsStartup.shown),
          ),
      ],
    );
  }
}

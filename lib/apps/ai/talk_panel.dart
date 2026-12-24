import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/snack.dart';
import '../../core/theme.dart';
import 'ai_chat_page.dart';

/// Whether a panel is on screen.
bool _open = false;

/// The panel that opens when both volume buttons are held: the agent in the lower part of the screen, listening
/// straight away. Returns true once it was opened and closed again; false when there was nothing to open.
Future<bool> showTalkPanel(BuildContext context) async {
  // The buttons held again while it is open.
  if (_open) return false;
  if (!context.settingsOnce.aiEnabled) {
    ScaffoldMessenger.maybeOf(context)
        ?.showOnly(const SnackBar(persist: false, content: Text('Turn on AI in Settings to talk to Ember.')));
    return false;
  }
  await showSheet<void>(
    context: context,
    isScrollControlled: true,
    useRootNavigator: true,
    clipBehavior: Clip.antiAlias,
    backgroundColor: Palette.of(context).background,
    builder: (_) => const _TalkPanel(),
  );
  return true;
}

class _TalkPanel extends StatefulWidget {
  const _TalkPanel();

  @override
  State<_TalkPanel> createState() => _TalkPanelState();
}

class _TalkPanelState extends State<_TalkPanel> {
  @override
  void initState() {
    super.initState();
    _open = true;
  }

  @override
  void dispose() {
    _open = false;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return SizedBox(
      height: math.min(height * 0.62 + keyboard, height * 0.92),
      // Its own messages, so they show in the panel and not behind it.
      child: const ScaffoldMessenger(child: AiChatPage(talk: true)),
    );
  }
}

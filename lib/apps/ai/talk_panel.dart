import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/motion.dart';
import '../../core/settings.dart';
import '../../core/sheet.dart';
import '../../core/theme.dart';
import 'ai_chat_page.dart';

/// Whether a panel is on screen.
bool _open = false;

/// The panel that opens when both volume buttons are held: the agent in the lower part of the screen, to type to or
/// talk to. Done once it is closed again.
Future<void> showTalkPanel(BuildContext context) async {
  // The buttons held again while it is open.
  if (_open) return;
  await showSheet<void>(
    context: context,
    isScrollControlled: true,
    useRootNavigator: true,
    clipBehavior: Clip.antiAlias,
    backgroundColor: Palette.of(context).background,
    builder: (_) => const _TalkPanel(),
  );
}

class _TalkPanel extends StatefulWidget {
  const _TalkPanel();

  @override
  State<_TalkPanel> createState() => _TalkPanelState();
}

class _TalkPanelState extends State<_TalkPanel> {
  /// Small until something was asked, so it covers little of what is behind it.
  bool _asked = false;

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
    if (!context.settings.aiEnabled) {
      return const SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(24, 28, 24, 28),
          child: Text('Turn on AI in Settings to talk to Ember.', textAlign: TextAlign.center),
        ),
      );
    }
    final height = MediaQuery.sizeOf(context).height;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    // Room for the words at a larger text size, and for the answer with the phone on its side.
    final least = 360 * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.5);
    final own = math.max(height * (_asked ? 0.68 : 0.38), least);
    return AnimatedSize(
      duration: Motion.reduced(context) ? Duration.zero : Motion.sheetOut,
      curve: Motion.sheet,
      alignment: Alignment.bottomCenter,
      child: SizedBox(
        height: math.min(own + keyboard, height * 0.92),
        // Its own messages, so they show in the panel and not behind it.
        child: ScaffoldMessenger(
          child: AiChatPage(
            talk: true,
            onAsked: () {
              if (mounted && !_asked) setState(() => _asked = true);
            },
          ),
        ),
      ),
    );
  }
}

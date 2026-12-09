import 'package:flutter/material.dart';

import '../../core/settings.dart';
import '../../core/theme.dart';
import 'ai_service.dart';
import 'ai_widgets.dart';
import 'mastra_agent.dart';

/// How the Ember agent option works, with a button that asks it a tiny question.
/// Shown in AI settings when the agent is chosen.
class MastraAgentBox extends StatefulWidget {
  const MastraAgentBox({super.key});

  @override
  State<MastraAgentBox> createState() => _MastraAgentBoxState();
}

class _MastraAgentBoxState extends State<MastraAgentBox> {
  bool _testing = false;
  bool _ok = false;
  String? _status;

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _status = null;
    });
    try {
      final a = await MastraAgent.ask(context.settings, const [AiMessage('user', 'Say ok.')], agent: false);
      _ok = true;
      _status = 'Works. The agent said: ${a.reply.text}';
    } on AiException catch (e) {
      _ok = false;
      _status = e.message;
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final ready = MastraAgent.ready(context.settings);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Ember\'s own agent runs on the computer that keeps your data: the one running Ember in Server mode. '
          'It reads your calendar, wallet, tasks, notes, habits and spaces there, and every change it suggests '
          'comes back as a card you tap to add. On a phone, connect to that computer in Me → Sync first.',
          style: TextStyle(color: p.muted, fontSize: 13.5, height: 1.4),
        ),
        const SizedBox(height: 10),
        AiPill(label: 'Test', icon: Icons.bolt_rounded, busy: _testing, onTap: ready ? _test : null),
        if (!ready)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              MastraAgent.setupHelp,
              style: TextStyle(color: p.muted, height: 1.4),
            ),
          ),
        if (_status != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_status!, style: TextStyle(color: _ok ? p.positive : p.danger, height: 1.4)),
          ),
      ],
    );
  }
}

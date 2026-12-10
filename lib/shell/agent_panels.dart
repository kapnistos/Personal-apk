import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../apps/ai/agent_activity.dart';
import '../core/format.dart';
import '../core/press.dart';
import '../core/settings.dart';
import '../core/theme.dart';

IconData agentTypeIcon(String type) => switch (agentAreaOf(type)) {
  'money' => Icons.account_balance_wallet_outlined,
  'calendar' => Icons.event_outlined,
  'notes' => type == 'shopping' ? Icons.shopping_basket_outlined : Icons.sticky_note_2_outlined,
  'clock' => type == 'timer' ? Icons.timer_outlined : Icons.alarm_rounded,
  _ => Icons.check_circle_outline_rounded,
};

/// The last things Ember did for you (cards you confirmed), newest first.
class AgentDoneList extends StatelessWidget {
  const AgentDoneList({super.key, this.limit = 8});
  final int limit;

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    final p = Palette.of(context);
    final done = readAgentActivity(s).take(limit).toList();
    if (done.isEmpty) return const SizedBox.shrink();
    final now = DateTime.now();
    String when(DateTime d) =>
        dateOnly(d) == dateOnly(now) ? DateFormat.Hm().format(d) : DateFormat.MMMd().add_Hm().format(d);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const GroupLabel('Done for you', padding: EdgeInsets.fromLTRB(4, 4, 4, 6)),
        for (final d in done)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: p.raised),
                  child: Icon(agentTypeIcon(d.type), size: 19, color: p.ink),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        d.summary.isEmpty ? d.label : d.summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: p.ink),
                      ),
                      const SizedBox(height: 2),
                      Text('${d.label} · ${when(d.at)}', style: TextStyle(fontSize: 12.5, color: p.muted)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 10),
      ],
    );
  }
}

/// Switches for the parts of the app Ember may propose changes to. Reading always stays on.
class AgentPermissions extends StatelessWidget {
  const AgentPermissions({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.settings;
    if (!s.aiEnabled) return const SizedBox.shrink();
    final blocked = blockedAgentAreas(s);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: GroupSection(
        title: 'What Ember may change',
        children: [
          for (final (id, title, what) in agentAreas)
            SwitchListTile(
              title: Text(title),
              subtitle: Text(what),
              value: !blocked.contains(id),
              onChanged: (v) {
                HapticFeedback.selectionClick();
                setAgentArea(s, id, v);
              },
            ),
        ],
      ),
    );
  }
}

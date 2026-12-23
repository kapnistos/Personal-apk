import 'dart:convert';

import '../../core/settings.dart';
import 'hub_agent.dart';

/// What Ember did for you (every card you confirmed), and which parts of the app it may change.
/// Both stay on this device.
const agentActivityKey = 'ai.activity';
const agentBlockedKey = 'ai.blocked';

/// The parts of the app the assistant can change, as (id, title, what it covers).
const agentAreas = [
  ('money', 'Money', 'Expenses, income, recurring payments, savings, budget'),
  ('calendar', 'Calendar', 'Add, move and delete events'),
  ('tasks', 'Tasks and habits', 'To-dos, habits, job hours, important dates'),
  ('notes', 'Notes and shopping', 'Notes and the shopping list'),
  ('clock', 'Alarms and timers', 'Set alarms and start timers'),
  ('airpods', 'AirPods', 'Switch the listening mode'),
  ('apps', 'Your apps', 'Make and change apps, and add to them'),
  ('connected', 'Connected apps', 'Send and change things in apps you connected'),
];

/// Which area an action type belongs to.
String agentAreaOf(String type) => switch (type) {
  'expense' ||
  'income' ||
  'edit_entry' ||
  'delete_entry' ||
  'recurring' ||
  'edit_recurring' ||
  'saving' ||
  'purchase_goal' ||
  'budget_target' => 'money',
  'event' || 'edit_event' || 'delete_event' => 'calendar',
  'note' || 'edit_note' || 'shopping' => 'notes',
  // Each thing is checked by what it is (agentAreaOfTable).
  'bring_back' => '',
  'alarm' || 'timer' => 'clock',
  'airpods' => 'airpods',
  'app' || 'edit_app' || 'app_record' => 'apps',
  'connected_app' => 'connected',
  _ => 'tasks',
};

/// The part of the app a deleted thing belongs to, for bringing it back.
String agentAreaOfTable(String table) => switch (table) {
  'entries' || 'subscriptions' || 'savings_goals' || 'holdings' || 'accounts' => 'money',
  'events' || 'calendars' => 'calendar',
  'notes' || 'shopping_items' => 'notes',
  _ => 'tasks',
};

Set<String> blockedAgentAreas(AppSettings s) => {...?s.raw(agentBlockedKey)?.split(',').where((x) => x.isNotEmpty)};

Future<void> setAgentArea(AppSettings s, String area, bool allowed) {
  final b = blockedAgentAreas(s);
  allowed ? b.remove(area) : b.add(area);
  return s.setRaw(agentBlockedKey, (b.toList()..sort()).join(','));
}

class AgentDid {
  const AgentDid(this.at, this.type, this.label, this.summary);
  final DateTime at;
  final String type;
  final String label;
  final String summary;
}

/// Newest first.
List<AgentDid> readAgentActivity(AppSettings s) {
  try {
    final list = jsonDecode(s.raw(agentActivityKey) ?? '[]');
    if (list is! List) return [];
    return [
      for (final j in list)
        if (j is Map && j['t'] is int)
          AgentDid(
            DateTime.fromMillisecondsSinceEpoch(j['t'] as int),
            '${j['type'] ?? ''}',
            '${j['label'] ?? ''}',
            '${j['summary'] ?? ''}',
          ),
    ];
  } catch (_) {
    return [];
  }
}

/// Notes a confirmed card in the log, keeping the last 60.
Future<void> recordAgentAction(AppSettings s, AgentAction a, {DateTime? now}) {
  final old = readAgentActivity(s);
  final entries = [
    {
      't': (now ?? DateTime.now()).millisecondsSinceEpoch,
      'type': a.type,
      'label': a.label,
      'summary': a.summaryIn(s.currency),
    },
    for (final d in old.take(59))
      {'t': d.at.millisecondsSinceEpoch, 'type': d.type, 'label': d.label, 'summary': d.summary},
  ];
  // Quiet: a log entry must not redraw the whole app.
  return s.setRaw(agentActivityKey, jsonEncode(entries), quiet: true);
}

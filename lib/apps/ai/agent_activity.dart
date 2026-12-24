import 'dart:convert';

import '../../core/ai_access.dart';
import '../../core/settings.dart';
import 'hub_agent.dart';

/// What Ember did for you: every card you confirmed. Stays on this device.
const agentActivityKey = 'ai.activity';

/// Which area (see aiAreas) an action type belongs to.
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
  'note' || 'edit_note' => 'notes',
  'shopping' => 'shopping',
  'work_day' || 'space_date' => 'spaces',
  'mail_draft' => 'mail',
  // Each thing is checked by what it is (agentAreaOfTable).
  'bring_back' => '',
  'alarm' || 'timer' => 'clock',
  'airpods' => 'airpods',
  'app' || 'edit_app' || 'app_record' => 'apps',
  'connected_app' => 'connected',
  _ => 'tasks',
};

/// The part of the app a deleted thing belongs to, for listing it and bringing it back.
String agentAreaOfTable(String table) => switch (table) {
  'entries' || 'subscriptions' || 'savings_goals' || 'holdings' || 'accounts' => 'money',
  'events' || 'calendars' => 'calendar',
  'notes' => 'notes',
  'shopping_items' => 'shopping',
  'spaces' || 'space_items' || 'applications' || 'work_days' => 'spaces',
  'cities' => 'weather',
  'made_apps' || 'made_data' || 'made_versions' => 'apps',
  _ => 'tasks',
};

/// What the AI may read and change on this device.
AiAccess aiAccessOf(AppSettings s) => AiAccess.from(s.raw);

/// Whether the owner chose, or had Ember from before there was a choice. False on a new install: everything is off.
bool aiAccessChosen(AppSettings s) => (s.raw(aiAccessKey) ?? '').isNotEmpty || (s.raw(aiNewInstallKey) ?? '').isEmpty;

/// Whether the first question should offer the choice. Closed without choosing, everything stays off and it is not
/// asked again.
bool aiAccessToAsk(AppSettings s) => !aiAccessChosen(s) && s.raw(aiAccessAskedKey) != 'on';

/// Saves [next]. When it closes something for reading, what was said in chats until now is no longer sent to the AI,
/// because it may hold what was read there.
Future<void> setAiAccess(AppSettings s, AiAccess next, {DateTime? now}) async {
  final before = aiAccessOf(s);
  await Future.wait([
    if (before.closedBy(next).isNotEmpty)
      s.setRaw(aiAccessSinceKey, '${(now ?? DateTime.now()).millisecondsSinceEpoch}', quiet: true),
    s.setRaw(aiAccessKey, next.encode()),
  ]);
}

Future<void> setAiLevel(AppSettings s, String area, AiLevel level, {DateTime? now}) =>
    setAiAccess(s, aiAccessOf(s).copyWith(area, level), now: now);

/// Applies one of the three ready-made choices, for the settings page and the first start. [mail] opens mail as well,
/// and only after the owner confirmed that by itself.
Future<void> applyAiPreset(AppSettings s, AiPreset preset, {bool mail = false, DateTime? now}) =>
    setAiAccess(s, AiAccess.preset(preset, mail: mail), now: now);

/// Before this moment nothing said in a chat is sent again. Null when nothing was ever switched off.
DateTime? aiAccessSince(AppSettings s) => switch (int.tryParse(s.raw(aiAccessSinceKey) ?? '')) {
  final ms? => DateTime.fromMillisecondsSinceEpoch(ms),
  null => null,
};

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

/// Notes a confirmed card in the log, keeping the last 60. An email draft is not one: who it is to stays in the chat.
Future<void> recordAgentAction(AppSettings s, AgentAction a, {DateTime? now}) async {
  if (a.type == 'mail_draft') return;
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

import 'dart:convert';

import '../../core/ai_access.dart';
import '../../core/db/database.dart';
import 'agent_activity.dart';
import 'hub_agent.dart';
import 'hub_tools.dart';

/// Checks the cards of an answer against the data on this device before they are shown, and returns the ones that hold
/// with a plain sentence for each that does not.
///
/// Cards the model made with tools here were checked on the way ([HubTools]); this is for the others: JSON from a model
/// without tools, and the Ember agent on the computer. [elsewhere] says the answer was made with another device's data.
/// Every device numbers its rows itself, so a number from there means nothing here: such a card needs the row's gid, or
/// a title that fits exactly one thing, and is refused otherwise.
Future<(List<AgentAction>, List<String>)> settleCards(
  AppDatabase db,
  List<AgentAction> actions, {
  required AiAccess access,
  bool elsewhere = false,
  DateTime? now,
}) async {
  final kept = <AgentAction>[];
  final problems = <String>[];
  for (final a in actions) {
    if (a.type != 'bring_back' && !access.changes(agentAreaOf(a.type))) {
      problems.add('Changes to this part of Ember are switched off in AI settings.');
      continue;
    }
    var problem = await _settle(db, a, elsewhere: elsewhere, now: now);
    if (problem == null && a.type == 'bring_back') {
      // Which part it belongs to only shows once the deleted things are looked up.
      final areas = {for (final d in await a.deletedItems(db)) agentAreaOfTable(d.tbl)};
      if (!areas.every(access.changes)) problem = 'Changes to this part of Ember are switched off in AI settings.';
    }
    if (problem == null) {
      kept.add(a);
    } else {
      // The first sentence is for the owner; what follows tells a model what to do.
      problems.add('${a.label}: ${RegExp(r'^.*?[.!?](?=\s|$)').stringMatch(problem) ?? problem}');
    }
  }
  return (kept, problems.toSet().toList());
}

/// What a card says when the agent on the computer is from before cards carried gids.
const oldAgentProblem = 'The Ember agent on your computer needs an update before it can change this.';

Future<String?> _settle(AppDatabase db, AgentAction a, {required bool elsewhere, DateTime? now}) async {
  final f = a.fields;
  final gid = '${f['gid'] ?? ''}'.trim();
  final seen = f['seen'];
  f.removeWhere((k, _) => AgentAction.ownFields.contains(k));
  // Only the connected-apps tool makes these, with the app's real name and what the action really is on the card. One
  // written by hand could call itself anything.
  if (a.type == 'connected_app') return 'That can only be done by looking the app up first. Ask again.';
  final table = AgentAction.rowTables[a.type];
  if (elsewhere) {
    f.remove('goal_id');
    if (a.type == 'bring_back') return oldAgentProblem;
    if (table != null) {
      if (gid.isNotEmpty) {
        final here = await AgentAction.rowByGid(db, table, gid);
        if (here == null) return 'That is not on this device yet. Sync first, then ask again.';
        f['id'] = here;
        f['gid'] = gid;
        if (seen != null) f['seen'] = seen;
      } else if (a.id != null) {
        f.remove('id');
        // A habit is found by its name.
        if (a.type != 'habit' || a.name.isEmpty) {
          final only = await _onlyOneCalled(db, a);
          if (only == null) return oldAgentProblem;
          f['id'] = only;
        }
      }
    }
  } else if (a.type == 'edit_note' && '${f['body'] ?? ''}'.trim().isNotEmpty) {
    // A model without tools saw only the start of a long note.
    final n = await (db.select(db.notes)..where((n) => n.id.equals(a.id ?? -1))).getSingleOrNull();
    if (n != null && n.body.length > HubTools.noteChars) {
      return 'That note is too long to rewrite from here without losing part of it.';
    }
  }
  return a.resolve(db, now: now);
}

/// The one thing with exactly the title an older agent gave for what it wants ticked off or deleted. An edit's title is
/// the new one, so it says nothing about which thing is meant.
Future<int?> _onlyOneCalled(AppDatabase db, AgentAction a) async {
  final want = a.title.toLowerCase();
  if (want.isEmpty) return null;
  final ids = switch (a.type) {
    'complete' || 'delete_task' => [
      for (final t in await db.select(db.todos).get())
        if (t.title.trim().toLowerCase() == want && (a.type != 'complete' || !t.done)) t.id,
    ],
    'delete_event' => [
      for (final e in await db.select(db.events).get())
        if (e.title.trim().toLowerCase() == want) e.id,
    ],
    _ => const <int>[],
  };
  return ids.length == 1 ? ids.single : null;
}

/// [text] without links to the owner's own tasks, notes and events: their numbers are another device's.
String withoutRowRefs(String text) =>
    text.replaceAll(RegExp(r'"ref"\s*:\s*"(?:task|note|event):\d+"', caseSensitive: false), '"ref":""');

/// The same for blocks that came as JSON.
Object? blocksWithoutRowRefs(Object? ui) => ui == null ? null : jsonDecode(withoutRowRefs(jsonEncode(ui)));

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/ai/agent_activity.dart';
import 'package:hub/apps/ai/hub_agent.dart';
import 'package:hub/apps/ai/hub_tools.dart';
import 'package:hub/apps/clock/alarms.dart';
import 'package:hub/core/ai_access.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';

void main() {
  late AppDatabase db;
  late AppSettings s;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    s = AppSettings(db);
    await s.load();
  });
  tearDown(() => db.close());

  test('a switched-off area takes its tools away and refuses proposals', () async {
    await setAiLevel(s, 'money', AiLevel.read);
    final tools = HubTools(db, access: aiAccessOf(s));
    final names = tools.tools.map((t) => t.name).toSet();
    expect(names, isNot(contains('propose_expense')));
    expect(names, contains('propose_task'));
    expect(names, contains('propose_alarm'));
    expect(names, contains('get_transactions'));
    final r = jsonDecode(await tools.run('propose_expense', {'amount': 5, 'category': 'Food'}));
    expect(r['proposed'], isFalse);
    expect(tools.proposals, isEmpty);
    await setAiLevel(s, 'money', AiLevel.change);
    expect(aiAccessOf(s).changes('money'), isTrue);
  });

  test('confirmed cards are logged newest first, at most 60', () async {
    for (var i = 0; i < 65; i++) {
      await recordAgentAction(s, AgentAction('task', {'title': 'Task $i'}));
    }
    final log = readAgentActivity(s);
    expect(log.length, 60);
    expect(log.first.summary, 'Task 64');
    expect(log.first.label, 'Task');
  });

  test('the assistant sets an alarm and a timer, and Undo takes them back', () async {
    final alarm = AgentAction('alarm', {'time': '06:45', 'days': 'weekdays', 'label': 'Gym'});
    expect(alarm.valid, isTrue);
    expect(alarm.summary, '06:45, Gym');
    final undo = await alarm.apply(db, settings: s);
    final saved = readAlarms(s.raw(alarmsKey)).single;
    expect(saved.minutes, 6 * 60 + 45);
    expect(saved.daysLabel, 'Weekdays');
    await undo();
    expect(readAlarms(s.raw(alarmsKey)), isEmpty);

    final timer = AgentAction('timer', {'minutes': 10, 'label': 'Pasta'});
    final stop = await timer.apply(db, settings: s);
    expect(ClockTimer.parse(s.raw(timerKey))!.label, 'Pasta');
    await stop();
    expect(ClockTimer.parse(s.raw(timerKey)), isNull);
  });
}

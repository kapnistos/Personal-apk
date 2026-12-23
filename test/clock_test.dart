import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/clock/alarms.dart';

void main() {
  // Thursday 10 December 2026, 22:00.
  final now = DateTime(2026, 12, 10, 22);

  test('a one-off alarm rings once, tomorrow when the time has passed today', () {
    final a = armed(const Alarm(id: 1, minutes: 7 * 60), now);
    expect(a.nextAfter(now), DateTime(2026, 12, 11, 7));
    final later = armed(const Alarm(id: 2, minutes: 23 * 60), now);
    expect(later.nextAfter(now), DateTime(2026, 12, 10, 23));
    // Once it has rung it is spent.
    expect(a.activeAt(DateTime(2026, 12, 11, 7, 1)), isFalse);
  });

  test('weekday alarms skip the weekend and survive a round trip', () {
    final a = armed(const Alarm(id: 3, minutes: 6 * 60 + 30, days: 0x1f, label: 'Gym'), now);
    final back = readAlarms(writeAlarms([a])).single;
    expect(back.label, 'Gym');
    expect(back.daysLabel, 'Weekdays');
    // Friday 06:30, then Monday 06:30.
    final fri = DateTime(2026, 12, 11, 6, 30);
    expect(back.nextAfter(now), fri);
    expect(back.nextAfter(fri), DateTime(2026, 12, 14, 6, 30));
  });

  test('skip next jumps one ring', () {
    final a = armed(const Alarm(id: 4, minutes: 8 * 60, days: 0x7f), now);
    final first = a.nextAfter(now)!;
    final skipped = a.copyWith(skipUntil: first.add(const Duration(minutes: 1)).millisecondsSinceEpoch);
    expect(skipped.nextAfter(now), DateTime(2026, 12, 12, 8));
  });

  test('the plan holds two weeks of rings, the snooze and the timer, and nothing switched off', () {
    final s = {
      alarmsKey: writeAlarms([
        armed(const Alarm(id: 1, minutes: 7 * 60, days: 0x7f), now),
        const Alarm(id: 2, minutes: 9 * 60, days: 0x7f, on: false),
      ]),
      snoozeKey: writeSnoozes([Snooze(now.add(const Duration(minutes: 9)), 'Wake up', alarm: 1)]),
      timerKey: jsonEncode(
        ClockTimer(endsAt: now.add(const Duration(minutes: 5)).millisecondsSinceEpoch, total: 300000).toJson(),
      ),
    };
    final plan = planAlarms(s, now);
    expect(plan.where((r) => r.payload == 'alarm:1').length, alarmHorizonDays);
    expect(plan.where((r) => r.payload == 'alarm:2'), isEmpty);
    expect(plan.where((r) => r.payload == 'alarm:snooze:1').single.title, 'Wake up');
    expect(plan.where((r) => r.payload == 'timer').single.at, now.add(const Duration(minutes: 5)));
    // Ids never collide.
    expect(plan.map((r) => r.id).toSet().length, plan.length);
  });

  test('broken or hostile settings never crash the planner', () {
    expect(readAlarms('not json'), isEmpty);
    expect(readAlarms('[{"id":"x"},{"id":1,"m":99999}]'), isEmpty);
    expect(planAlarms({alarmsKey: '{', timerKey: '[]', snoozeKey: '5'}, now), isEmpty);
  });

  test('ringsIn and clockText read naturally', () {
    expect(ringsIn(now.add(const Duration(hours: 7, minutes: 12)), now), 'in 7 h 12 min');
    expect(ringsIn(now.add(const Duration(seconds: 20)), now), 'in under a minute');
    expect(clockText(const Duration(minutes: 5, seconds: 9)), '05:09');
    expect(clockText(const Duration(hours: 1, minutes: 5, seconds: 9)), '1:05:09');
  });
}

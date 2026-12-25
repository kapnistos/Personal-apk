// An alarm that comes due in the moment the schedule is made again.
import 'package:drift/native.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/clock/alarms.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/reminders.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

/// Takes until just after [due] to clear the schedule.
class _Plugin implements FlutterLocalNotificationsPlugin {
  _Plugin(this.due);
  final DateTime due;
  final shown = <int>[];

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #show) shown.add(i.namedArguments[#id] as int);
    if (i.memberName == #cancelAllPendingNotifications) {
      return Future<void>.delayed(due.difference(DateTime.now()) + const Duration(milliseconds: 50));
    }
    if (i.memberName == #getActiveNotifications) return Future.value(<ActiveNotification>[]);
    return Future<void>.value();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tzdata.initializeTimeZones();

  test('a timer that ends while the schedule is cleared still rings', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.readSettings();
    final due = DateTime.fromMillisecondsSinceEpoch(DateTime.now().millisecondsSinceEpoch + 2000);
    await db.writeSetting(timerKey, '{"end": ${due.millisecondsSinceEpoch}, "total": 60}');
    final plugin = _Plugin(due);
    await Reminders.test(plugin).resync(db);
    expect(plugin.shown, [timerNotificationId]);
  });
}

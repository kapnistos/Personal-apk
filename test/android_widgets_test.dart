// The Shopping and Habits widgets on the Android home screen, the bar and the tile: what they are sent, what a tick
// does, and that they ask the phone for nothing new. Ember in another window: test/window_moves_test.dart.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/shell/list_widgets.dart';
import 'package:hub/shell/today_widget.dart';

String read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 18, 12); // A Friday.
  late AppDatabase db;
  late AppSettings settings;
  late List<(String, Object?)> calls;
  var waiting = '[]';

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    settings = AppSettings(db);
    await settings.load();
    await db.addShoppingItem('Oat milk', quantity: '2 l');
    await db.addShoppingItem('Bread');
    await db.saveHabit(HabitsCompanion.insert(name: 'Read', color: 1));
    await db.saveHabit(HabitsCompanion.insert(name: 'Run', color: 1, days: const Value('1010000')));
    calls = [];
    waiting = '[]';
    TodayWidget.debugOverrideAndroid = true;
    TodayWidget.debugReset();
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(TodayWidget.channel, (call) async {
      calls.add((call.method, call.arguments));
      return call.method == 'ticks' ? waiting : null;
    });
    addTearDown(() {
      TodayWidget.debugOverrideAndroid = null;
      m.setMockMethodCallHandler(TodayWidget.channel, null);
    });
  });
  tearDown(() => db.close());

  Future<String> gid(String table, String name) async =>
      (await db
              .customSelect('SELECT gid FROM $table WHERE name = ?', variables: [Variable.withString(name)])
              .getSingle())
          .read<String>('gid');
  Future<bool> bought(String name) async =>
      (await (db.select(db.shoppingItems)..where((i) => i.name.equals(name))).getSingle()).done;
  Future<List<String>> checks() async => [
    for (final c in await db.select(db.habitChecks).get()) '${c.habitId} ${c.day}',
  ];

  Future<Map<String, Object?>> lines({bool locked = false}) async =>
      (await buildTodayWidget(db, settings: const {}, locked: locked, now: now)).toJson();

  test('they get what is still to buy, and every habit with its days and whether it was done today', () async {
    await db.updateShoppingItem(2, done: true);
    await db.setHabitDone(1, now, true);
    await db.setHabitDone(2, addDaysBack(now), true);
    final j = await lines();
    expect(j['date'], '2026-12-18');
    expect(j['shoppingCount'], 1);
    expect(j['shopping'], [
      {'id': await gid('shopping_items', 'Oat milk'), 't': 'Oat milk', 's': '2 l'},
    ]);
    expect(j['habit'], [
      {'id': await gid('habits', 'Read'), 'n': 1, 't': 'Read', 'w': '1111111', 'done': true},
      {'id': await gid('habits', 'Run'), 'n': 2, 't': 'Run', 'w': '1010000', 'done': false},
    ]);
  });

  test('a very long list is cut, but says how long it is', () async {
    for (var i = 0; i < maxShown + 5; i++) {
      await db.addShoppingItem('Thing $i');
    }
    final j = await lines();
    expect(j['shopping'], hasLength(maxShown));
    expect(j['shoppingCount'], maxShown + 7);
  });

  test('with the app lock on they get nothing at all', () async {
    final j = await lines(locked: true);
    expect(j['locked'], isTrue);
    for (final k in ['date', 'shopping', 'shoppingCount', 'habit']) {
      expect(j.containsKey(k), isFalse, reason: k);
    }
    expect(jsonEncode(j), isNot(anyOf(contains('Oat'), contains('Read'))));
  });

  test('ticks made while Ember was closed are done once each, and forgotten after the new lines went out', () async {
    waiting = jsonEncode([
      {'gid': await gid('shopping_items', 'Bread'), 'of': 'shopping', 'done': true, 'at': 100},
      {'gid': await gid('habits', 'Read'), 'of': 'habit', 'day': '2026-12-17', 'done': true, 'at': 101},
      {'gid': 'deleted-meanwhile', 'of': 'shopping', 'done': true, 'at': 102},
      {'gid': 'deleted-meanwhile', 'of': 'habit', 'day': '2026-12-17', 'done': true, 'at': 103},
    ]);
    // Ember stopped before it could say so: the same ticks come again.
    await Future.wait([TodayWidget.takeTicks(db, settings), TodayWidget.takeTicks(db, settings)]);
    expect(await bought('Bread'), isTrue);
    expect(await bought('Oat milk'), isFalse);
    expect(await checks(), ['1 2026-12-17'], reason: 'the day it was ticked for, not the day Ember opened');
    expect(calls.map((c) => c.$1).take(3), ['ticks', 'update', 'ticksDone']);
    expect(calls[2].$2, 103);
  });

  test('the same thing from two devices is one line, ticked as one; taking it back leaves last week alone', () async {
    await db.addShoppingItem('bread ', quantity: '2');
    final last = await db.addShoppingItem('Bread');
    await db.updateShoppingItem(last, done: true);
    final j = await lines();
    expect(j['shoppingCount'], 2);
    final bread = (j['shopping']! as List).cast<Map<String, Object?>>().singleWhere((l) => l['t'] == 'Bread');
    Future<List<bool>> done() async => [
      for (final i in await (db.select(db.shoppingItems)..orderBy([(i) => OrderingTerm.asc(i.id)])).get())
        if (i.name.trim().toLowerCase() == 'bread') i.done,
    ];
    expect(await done(), [false, false, true]);
    waiting = jsonEncode([
      {'gid': bread['id'], 'of': 'shopping', 'done': true, 'at': 100},
    ]);
    await TodayWidget.takeTicks(db, settings);
    expect(await done(), [true, true, true]);
    expect((await lines())['shoppingCount'], 1);
    waiting = jsonEncode([
      {'gid': bread['id'], 'of': 'shopping', 'done': false, 'at': 200},
    ]);
    await TodayWidget.takeTicks(db, settings);
    expect(await done(), [false, true, true]);
  });

  test('taken back on the widget', () async {
    await db.updateShoppingItem(2, done: true);
    await db.setHabitDone(1, now, true);
    waiting = jsonEncode([
      {'gid': await gid('shopping_items', 'Bread'), 'of': 'shopping', 'done': false, 'at': 100},
      {'gid': await gid('habits', 'Read'), 'of': 'habit', 'day': '2026-12-18', 'done': false, 'at': 101},
    ]);
    await TodayWidget.takeTicks(db, settings);
    expect(await bought('Bread'), isFalse);
    expect(await checks(), isEmpty);
  });

  test('Android: the widgets never wake the phone, and nothing asks for a permission or a service in front', () {
    for (final w in ['shopping', 'habits', 'talk']) {
      expect(read('android/app/src/main/res/xml/${w}_widget_info.xml'), contains('android:updatePeriodMillis="0"'));
    }
    final code = read('android/app/src/main/kotlin/app/hub/personal/EmberWidgets.kt');
    expect(code, isNot(contains('RTC_WAKEUP')));
    final manifest = read('android/app/src/main/AndroidManifest.xml');
    expect(RegExp('<uses-permission').allMatches(manifest), hasLength(17));
    expect(RegExp('android:foregroundServiceType').allMatches(manifest), hasLength(2));
    // Only Android itself may press the tile.
    final tile = RegExp(r'<service[^>]*TalkTileService[^>]*>').firstMatch(manifest)![0]!;
    expect(tile, contains('android.permission.BIND_QUICK_SETTINGS_TILE'));
  });
}

DateTime addDaysBack(DateTime d) => DateTime(d.year, d.month, d.day - 1);

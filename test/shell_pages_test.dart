// Home reads only what it shows, and the backup page survives a copy that is cleared away while it is open.
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/shell/automations_page.dart';
import 'package:hub/shell/today_model.dart';

import 'ai_test.dart' show settle;
import 'widget_test.dart' show pumpWithDb;

void main() {
  test('Home gets the open tasks in the order of the to-do list, without the finished ones', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.addTodo('No date');
    await db.addTodo('Later', due: DateTime(2026, 12, 30));
    await db.addTodo('Soon', due: DateTime(2026, 12, 25));
    await db.addTodo('Soon and important', due: DateTime(2026, 12, 25), important: true);
    await db.setTodoDone(await db.addTodo('Finished', due: DateTime(2026, 12, 1)), true);
    final open = [for (final t in await watchOpenTodos(db).first) t.title];
    expect(open, ['Soon and important', 'Soon', 'Later', 'No date']);
    expect(open, [
      for (final t in await db.watchTodos().first)
        if (!t.done) t.title,
    ]);
  });

  testWidgets('a daily copy that is gone does not break the backup page', (tester) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('hub_backup_page');
    addTearDown(() => dir.deleteSync(recursive: true));
    final copy = File('${dir.path}/backups/hub-2026-12-20.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('x' * 2048);
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final messenger = tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(paths, (_) async => dir.path)
      ..setMockMethodCallHandler(secure, (_) async => null);
    addTearDown(() {
      messenger
        ..setMockMethodCallHandler(paths, null)
        ..setMockMethodCallHandler(secure, null);
    });
    late AppSettings settings;
    await pumpWithDb(
      tester,
      (db, s) {
        settings = s;
        return Hub(
          db: db,
          settings: s,
          child: const MaterialApp(home: BackupPage()),
        );
      },
      (_) async {
        await settle(tester);
        await settle(tester);
        expect(find.text('2 KB'), findsOneWidget);
        copy.deleteSync();
        // Anything that redraws the page.
        await tester.runAsync(() => settings.setRaw('auto.backup', 'off'));
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Restore').last);
        await settle(tester);
        await settle(tester);
        expect(find.text('That copy is not there any more'), findsOneWidget);
      },
    );
  });
}

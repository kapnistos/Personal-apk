import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_engine.dart';

Future<void> tick() => Future.delayed(const Duration(milliseconds: 5));

void main() {
  late AppDatabase phone, pc;

  setUp(() {
    phone = AppDatabase(NativeDatabase.memory());
    pc = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await phone.close();
    await pc.close();
  });

  Future<List<String>> noteTitles(AppDatabase db) async =>
      [for (final n in await db.watchNotes().first) n.title]..sort();

  test('merging keeps both sides even when row numbers collide', () async {
    // Both devices hand out note number 1 to different notes.
    await phone.saveNote(title: 'Phone note', body: '');
    await pc.saveNote(title: 'PC note', body: '');
    await phone.addTodo('Phone task');
    await pc.addTodo('PC task');

    await mergeBackup(pc, await backupJson(phone));
    expect(await noteTitles(pc), ['PC note', 'Phone note']);
    expect((await pc.watchTodos().first).map((t) => t.title), containsAll(['PC task', 'Phone task']));

    // And the other way round, so both devices end up with everything.
    await mergeBackup(phone, await backupJson(pc));
    expect(await noteTitles(phone), ['PC note', 'Phone note']);
  });

  test('merging twice adds nothing twice, starter data stays single', () async {
    await phone.saveNote(title: 'Once', body: '');
    final json = await backupJson(phone);
    await mergeBackup(pc, json);
    await mergeBackup(pc, json);
    expect(await noteTitles(pc), ['Once']);
    expect((await pc.watchCalendars().first).length, (await phone.watchCalendars().first).length);
    expect((await pc.watchCities().first).length, 1);
  });

  test('the newest edit of a shared item wins, in either direction', () async {
    final id = await phone.saveNote(title: 'Draft', body: '');
    await tick();
    await mergeBackup(pc, await backupJson(phone));
    final onPc = (await pc.watchNotes().first).single;

    await tick();
    await pc.saveNote(id: onPc.id, title: 'Edited on PC', body: '');
    final pcJson = await backupJson(pc);
    // The phone's older copy does not undo the PC's edit...
    await mergeBackup(pc, await backupJson(phone));
    expect(await noteTitles(pc), ['Edited on PC']);
    // ...and the phone takes the PC's newer one.
    await mergeBackup(phone, pcJson);
    expect((await phone.watchNotes().first).single.title, 'Edited on PC');
    expect((await phone.watchNotes().first).single.id, id);
  });

  test('links between items survive: space notes and savings moves follow their parent', () async {
    final spaceId = await phone.saveSpace(SpacesCompanion.insert(name: 'Thesis', color: 1));
    await phone.saveSpaceItem(
      SpaceItemsCompanion.insert(spaceId: spaceId, kind: 'note', title: const Value('Outline')),
    );
    // Push the PC's numbers out of line with the phone's.
    await pc.saveSpace(SpacesCompanion.insert(name: 'Gym', color: 2));
    await pc.saveSpace(SpacesCompanion.insert(name: 'Band', color: 3));

    await mergeBackup(pc, await backupJson(phone));
    final thesis = (await pc.watchSpaces().first).firstWhere((s) => s.name == 'Thesis');
    final items = await pc.watchSpaceItems(thesis.id).first;
    expect(items.single.title, 'Outline');
  });

  test('settings already here are kept, missing ones are added', () async {
    await phone.customStatement("INSERT OR REPLACE INTO settings (key, value) VALUES ('weather.city', 'Athens')");
    await phone.customStatement("INSERT OR REPLACE INTO settings (key, value) VALUES ('wallet.target', '500')");
    await pc.customStatement("INSERT OR REPLACE INTO settings (key, value) VALUES ('weather.city', 'Eindhoven')");
    await mergeBackup(pc, await backupJson(phone));
    final rows = {
      for (final r in await pc.customSelect('SELECT key, value FROM settings').get())
        r.read<String>('key'): r.read<String>('value'),
    };
    expect(rows['weather.city'], 'Eindhoven');
    expect(rows['wallet.target'], '500');
  });

  test('a merge on a sync client is passed on to the server', () async {
    final client = SyncEngine(pc);
    await client.setRole('client');
    final before = (await client.state())['lastPush']!;
    await phone.saveNote(title: 'From the file', body: '');
    await mergeBackup(pc, await backupJson(phone));
    final out = await client.collect(before);
    final notes = (out['rows'] as Map)['notes'] as List;
    expect(notes.map((n) => (n as Map)['title']), contains('From the file'));
    final role = await pc.customSelect('SELECT role FROM sync_state WHERE id = 1').getSingle();
    expect(role.read<String>('role'), 'client');
  });

  test('items deleted here after the file was made stay deleted', () async {
    await phone.saveNote(title: 'Old', body: '');
    final json = await backupJson(phone);
    await mergeBackup(pc, json);
    await tick();
    await pc.deleteNote((await pc.watchNotes().first).single.id);
    await mergeBackup(pc, json);
    expect(await noteTitles(pc), isEmpty);
  });

  test('not a Hub file is refused', () async {
    expect(() => mergeBackup(pc, jsonEncode({'hello': 1})), throwsFormatException);
  });

  test('replacing everything from another device keeps this device\'s sync, menu, bar and alarms', () async {
    await pc.writeSetting('syncMode', 'server');
    await pc.writeSetting('syncToken', 'pc-key');
    await pc.writeSetting('shell.tabs', 'app:weather,wallet');
    await pc.writeSetting('clock.alarms', '[]');
    await phone.writeSetting('syncMode', 'client');
    await phone.writeSetting('syncUrl', 'http://192.168.1.20:8787');
    await phone.writeSetting('shell.tabs', 'calendar');
    await phone.writeSetting('weather.city', 'Eindhoven');
    await restoreBackup(pc, await backupJson(phone), replace: true);
    final s = await pc.readSettings();
    expect(s['syncMode'], 'server');
    expect(s['syncToken'], 'pc-key');
    expect(s['syncUrl'], isNull);
    expect(s['shell.tabs'], 'app:weather,wallet');
    expect(s['clock.alarms'], '[]');
    // Everything else comes across as before.
    expect(s['weather.city'], 'Eindhoven');

    // A brand-new device takes the layout too, since it has none of its own.
    final fresh = AppDatabase(NativeDatabase.memory());
    addTearDown(fresh.close);
    await restoreBackup(fresh, await backupJson(phone), replace: true);
    expect((await fresh.readSettings())['shell.tabs'], 'calendar');
  });
}

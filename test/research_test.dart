import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/research/research_schema.dart';
import 'package:hub/apps/research/research_steps.dart';
import 'package:hub/apps/research/research_store.dart';
import 'package:hub/apps/todo/todo_page.dart' show TodoFilter;
import 'package:hub/apps/research/ro_import.dart';
import 'package:hub/core/backup.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_engine.dart';

/// Made-up Research Organizer backup. Never real data.
Map<String, dynamic> sample({int planUpdated = 1000, String planTitle = 'Prepare sample specimens', Map? tomb}) => {
  'app': 'research-organizer',
  'version': 2,
  'exported': '2026-01-05T10:00:00.000Z',
  'from': 'windows',
  'types': [
    {'id': 't1', 'name': 'Sample A', 'params': 'Width, mm = 10'},
    {'id': 't2', 'name': 'Sample B'},
  ],
  'machines': [
    {'id': 'm1', 'name': 'Test rig 1'},
  ],
  'tests': [
    {'id': 'x1', 'code': 'T-001', 'files': []},
  ],
  'docs': [],
  'organizer': {
    'plan': [
      {
        'id': 'p1',
        'title': planTitle,
        'phase': 'Phase 2',
        'status': 'In progress',
        'progress': 40,
        'due': '2026-03-01',
        'created': 500,
        'updated': planUpdated,
      },
      {'id': 'p2', 'title': 'Literature review', 'phase': 'Phase 10', 'status': 'Done', 'created': 600, 'updated': 600},
    ],
    'next': [
      {'id': 'n1', 'title': 'Book the rig', 'priority': 'High', 'status': 'To do', 'created': 700, 'updated': 700},
      {
        'id': 'n2',
        'title': 'Old idea',
        'priority': 'Low',
        'status': 'Done',
        'created': 700,
        'updated': 700,
        'doneAt': 800,
      },
    ],
    'papers': [
      {
        'id': 'pa1',
        'title': 'A made-up paper',
        'importance': 'Key',
        'status': 'To read',
        'extraField': 'kept as is',
        'created': 900,
        'updated': 900,
      },
    ],
    'talks': [],
  },
  'profile': {'topic': 'Sample topic', 'focus': '80', 'updated': 5},
  'tomb': tomb ?? {},
};

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<Map<String, String>> titles() async => {
    for (final r in await db.watchResearch().first) '${r.section}/${r.title}': r.data,
  };

  test('imports every section row with its fields, and keeps unknown fields', () async {
    final r = await importRoBackup(db, sample());
    expect(r.changed, 6); // 5 organizer rows + 1 test row in sample()
    final t = await titles();
    expect(
      t.keys,
      containsAll([
        'plan/Prepare sample specimens',
        'plan/Literature review',
        'next/Book the rig',
        'papers/A made-up paper',
      ]),
    );
    final paper = (await db.watchResearch('papers').first).single;
    final f = researchFields(paper);
    expect(f['extraField'], 'kept as is');
    expect(f['importance'], 'Key');
    final done = (await db.watchResearch('next').first).firstWhere((x) => x.title == 'Old idea');
    expect(done.doneAt, isNotNull);
    expect(await db.researchTypeNames(), ['Sample A', 'Sample B']);
    expect((await db.readResearchMeta(metaProfile) as Map)['focus'], '80');
  });

  test('importing the same file twice adds nothing', () async {
    await importRoBackup(db, sample());
    final r = await importRoBackup(db, sample());
    expect(r.changed, 0);
    expect((await db.watchResearch().first).length, 6); // 5 organizer rows + 1 test row
    expect((await db.readResearchMeta(metaTypes) as List).length, 2);
  });

  test('the newer edit wins, on either side', () async {
    await importRoBackup(db, sample(planUpdated: 1000));
    // A newer file updates the row.
    await importRoBackup(db, sample(planUpdated: 2000, planTitle: 'Renamed in Research Organizer'));
    expect((await titles()).keys, contains('plan/Renamed in Research Organizer'));
    // An edit made in Ember is newer than any old file, so an older file doesn't undo it.
    final row = (await db.watchResearch('plan').first).firstWhere((r) => r.title.startsWith('Renamed'));
    await db.saveResearch('plan', {...researchFields(row), 'title': 'Edited in Ember'}, id: row.id);
    await importRoBackup(db, sample(planUpdated: 3000, planTitle: 'Old file'));
    expect((await titles()).keys, contains('plan/Edited in Ember'));
  });

  test('deletions made in Research Organizer are honoured, but not over newer edits', () async {
    await importRoBackup(db, sample());
    await importRoBackup(db, sample(tomb: {'n1': 5000, 'p2': 100}));
    final t = (await titles()).keys;
    expect(t, isNot(contains('next/Book the rig')));
    // p2 was edited (600) after its deletion record (100), so it stays.
    expect(t, contains('plan/Literature review'));
    expect((await db.readResearchMeta(metaTomb) as Map)['n1'], 5000);
    // The deleted row stays gone if an old file without the tomb is imported again.
    await importRoBackup(db, sample());
    expect((await titles()).keys, isNot(contains('next/Book the rig')));
  });

  test('a row deleted in Ember does not come back from an old file', () async {
    await importRoBackup(db, sample());
    final row = (await db.watchResearch('next').first).firstWhere((r) => r.title == 'Book the rig');
    await db.deleteResearch(row.id);
    await importRoBackup(db, sample());
    expect((await titles()).keys, isNot(contains('next/Book the rig')));
  });

  test('opens a password-locked backup made by Research Organizer', () async {
    final text = File('test/fixtures/ro_sample_locked.json').readAsStringSync();
    expect(() => openRoBackup(text), throwsA(isA<RoLockedException>()));
    expect(() => openRoBackup(text, password: 'wrong'), throwsA(isA<RoLockedException>()));
    final d = await openRoBackup(text, password: 'sample-pw');
    expect(RoPreview(d).sections['next'], 1);
    await importRoBackup(db, d);
    expect((await db.watchResearch('next').first).single.title, 'Locked sample task – ünïcode °C');
  });

  test('rejects files that are not Research Organizer backups', () async {
    expect(() => openRoBackup('{"app":"Hub"}'), throwsFormatException);
    expect(() => openRoBackup('not json'), throwsFormatException);
  });

  test('preview counts what is in the file', () {
    final p = RoPreview(sample());
    expect(p.sections['plan'], 2);
    expect(p.items, 5);
    expect(p.tests, 1);
    expect(p.types, 2);
  });

  test('research rows sync to another device and survive an Ember backup merge', () async {
    final pc = AppDatabase(NativeDatabase.memory());
    addTearDown(pc.close);
    await importRoBackup(db, sample());
    await db.saveResearch('notes', {'title': 'Phone-only note', 'category': 'Lab'});
    await SyncEngine(pc).apply(await SyncEngine(db).collect(0));
    expect((await pc.watchResearch().first).length, 7); // 5 organizer + 1 test + 1 note
    expect((await pc.readResearchMeta(metaTypes) as List).length, 2);

    // A full Ember backup merged into an empty device brings research along.
    final other = AppDatabase(NativeDatabase.memory());
    addTearDown(other.close);
    await mergeBackup(other, await backupJson(db));
    expect((await other.watchResearch().first).map((r) => r.title), contains('Phone-only note'));
  });

  test('sections sort like Research Organizer', () {
    final plan = researchSection('plan')!;
    final rows = [
      {'title': 'b', 'phase': 'Phase 10'},
      {'title': 'a', 'phase': 'Phase 2'},
    ]..sort(plan.sort);
    expect(rows.first['title'], 'a');
    final next = researchSection('next')!;
    final tasks = [
      {'title': 'done', 'priority': 'High', 'status': 'Done'},
      {'title': 'low', 'priority': 'Low', 'status': 'To do'},
      {'title': 'high', 'priority': 'High', 'status': 'To do'},
    ]..sort(next.sort);
    expect(tasks.map((t) => t['title']), ['high', 'low', 'done']);
    expect(
      jsonEncode(researchKeys),
      jsonEncode(['plan', 'testplan', 'results', 'anneal', 'papers', 'notes', 'talks', 'next']),
    );
  });

  test('an old database upgrades with research tables that sync', () async {
    final dir = Directory.systemTemp.createTempSync('hub');
    final file = File('${dir.path}/hub.db');
    File('test/fixtures/v4.db').copySync(file.path);
    final old = AppDatabase(NativeDatabase(file));
    addTearDown(old.close);
    final id = await old.saveResearch('next', {'title': 'After upgrade'});
    final row = await old
        .customSelect('SELECT gid, modified FROM research_items WHERE id = ?', variables: [Variable.withInt(id)])
        .getSingle();
    expect(row.read<String?>('gid'), isNotNull);
    expect(row.read<int>('modified'), greaterThan(0));
  });

  test('next steps show under the matching To-do filters', () async {
    await importRoBackup(db, sample());
    await db.saveResearch('next', {'title': 'Overdue step', 'priority': 'Low', 'status': 'To do', 'due': '2026-01-01'});
    final rows = await db.watchResearch('next').first;
    final now = DateTime(2026, 2, 1);
    List<String> f(TodoFilter x) => [for (final r in researchStepsFor(rows, x, now: now)) r.title];
    expect(f(TodoFilter.open), ['Book the rig', 'Overdue step']);
    expect(f(TodoFilter.today), ['Overdue step']);
    expect(f(TodoFilter.important), ['Book the rig']);
    expect(f(TodoFilter.done), ['Old idea']);
  });
}

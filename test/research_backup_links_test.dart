// Ember's own Research Organizer backups coming back, paper links and dates. Made-up data only.
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/research/research_files.dart';
import 'package:hub/apps/research/research_overview.dart';
import 'package:hub/apps/research/research_page.dart';
import 'package:hub/apps/research/research_papers_tools.dart';
import 'package:hub/apps/research/research_store.dart';
import 'package:hub/apps/research/ro_export.dart';
import 'package:hub/apps/research/ro_import.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/sync/sync_engine.dart';

import 'flows_test.dart' show done, pumpPage, settle;

void main() {
  test('importing its own backup changes nothing: no doubles, no second copy of the files', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final dir = Directory.systemTemp.createTempSync('ro_again');
    addTearDown(() => dir.deleteSync(recursive: true));
    final paper = await db.saveResearch('papers', {'title': 'Paper'});
    final gid = (await db.customSelect('SELECT gid FROM research_items WHERE id = $paper').getSingle()).read<String>(
      'gid',
    );
    final pdf = await savePdfFileBytes(fileName: 'a.pdf', bytes: Uint8List.fromList([1, 2]), baseDir: dir);
    await db.saveResearch('pdfs', {'title': 'Scan', ...pdf, 'paperId': gid});

    final backup = await openRoBackup(await exportRoBackup(db, filesBaseDir: dir));
    final r = await importRoBackup(db, backup, filesDir: dir);
    expect(r.changed, 0);
    expect(await db.watchResearch().first, hasLength(2));
    expect(Directory('${dir.path}/research_files/pdfs').listSync(), hasLength(1));

    // The paper was edited since in the file's copy: the same row changes, and the PDF stays linked to it.
    final docs = (backup['docs'] as List).cast<Map<String, dynamic>>();
    docs.single
      ..['title'] = 'Scan, renamed'
      ..['updated'] = DateTime.now().millisecondsSinceEpoch + 60000;
    expect((await importRoBackup(db, backup, filesDir: dir)).changed, 1);
    final row = (await db.watchResearch('pdfs').first).single;
    expect(row.title, 'Scan, renamed');
    expect(pdfMatchesPaper(researchFields(row), paper, gid), isTrue);
  });

  test('a backup from another device and that device itself bring the same rows, not two of each', () async {
    final a = AppDatabase(NativeDatabase.memory()), b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);
    final dir = Directory.systemTemp.createTempSync('ro_second');
    addTearDown(() => dir.deleteSync(recursive: true));
    Future<List<String>> ids(AppDatabase db) async =>
        [for (final r in await db.customSelect('SELECT gid FROM research_items ORDER BY gid').get()) r.read<String>('gid')];

    final paper = await a.saveResearch('papers', {'title': 'Paper'});
    final gid = (await a.customSelect('SELECT gid FROM research_items WHERE id = $paper').getSingle()).read<String>('gid');
    final pdf = await savePdfFileBytes(fileName: 'a.pdf', bytes: Uint8List.fromList([1, 2]), baseDir: dir);
    await a.saveResearch('pdfs', {'title': 'Scan', ...pdf, 'paperId': gid});
    await a.saveResearch('tests', {'title': 'Test'});

    // First the file, then sync.
    await importRoBackup(b, await openRoBackup(await exportRoBackup(a, filesBaseDir: dir)), filesDir: dir);
    expect(await ids(b), await ids(a));
    final scan = researchFields((await b.watchResearch('pdfs').first).single);
    expect(scan['paperId'], gid);
    await SyncEngine(b).apply({
      'rows': {
        'research_items': [
          for (final r in await a.customSelect('SELECT * FROM research_items').get()) Map.of(r.data)..remove('id')..remove('srv'),
        ],
      },
      'tombstones': const <Object>[],
    });
    expect(await ids(b), await ids(a));
  });

  test('rows an earlier version imported with a prefix are found again', () async {
    final a = AppDatabase(NativeDatabase.memory()), b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);
    final dir = Directory.systemTemp.createTempSync('ro_prefix');
    addTearDown(() => dir.deleteSync(recursive: true));
    final pdf = await savePdfFileBytes(fileName: 'a.pdf', bytes: Uint8List.fromList([1, 2]), baseDir: dir);
    await a.saveResearch('pdfs', {'title': 'Scan', ...pdf});
    final backup = await openRoBackup(await exportRoBackup(a, filesBaseDir: dir));
    await importRoBackup(b, backup, filesDir: dir);
    await b.customStatement("UPDATE research_items SET gid = 'ro-' || gid");
    (backup['docs'] as List).cast<Map<String, dynamic>>().single
      ..['title'] = 'Scan, renamed'
      ..['updated'] = DateTime.now().millisecondsSinceEpoch + 60000;
    await importRoBackup(b, backup, filesDir: dir);
    final row = (await b.watchResearch('pdfs').first).single;
    expect(row.title, 'Scan, renamed');
    expect(researchFields(row)['relPath'], startsWith('pdfs/'));
  });

  test('a DOI opens as well as a link', () {
    expect('${paperLink('10.1000/182')}', 'https://doi.org/10.1000/182');
    expect('${paperLink(' doi: 10.1000/ab(c)1 ')}', 'https://doi.org/10.1000/ab(c)1');
    expect('${paperLink('doi.org/10.1000/182')}', 'https://doi.org/10.1000/182');
    expect('${paperLink('https://example.com/a?b=1')}', 'https://example.com/a?b=1');
    expect(paperLink('page 10.5'), isNull);
    expect(paperLink('https://'), isNull);
  });

  test('a paper that does not fit is cut, and what is left out is said', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.saveResearch('papers', {'title': 'Long one', 'abstract': 'x' * 70000});
    await db.saveResearch('papers', {'title': 'Second'});
    final prompt = buildPapersContextPrompt(await db.watchResearch('papers').first);
    expect(prompt, contains('[1] Long one'));
    expect(prompt, contains('(1 more paper left out'));
    expect(prompt.length, lessThan(61000));
  });

  // Fails without the fix only where the clocks change: TZ=Europe/Amsterdam.
  test('coming up counts calendar days when the clocks change', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.saveResearch('next', {'title': 'Last day', 'due': '2026-11-01'});
    await db.saveResearch('next', {'title': 'Day after', 'due': '2026-11-02'});
    final due = comingUp(await db.watchResearch().first, now: DateTime(2026, 10, 18));
    expect(due.map((d) => d.$1.title), ['Last day']);
  });

  testWidgets('a paper added while the library is open is linked by its shared id', (t) async {
    late ResearchItem pdf;
    var papers = const <ResearchItem>[];
    final db = await pumpPage(
      t,
      (const Size(412, 915), false, 1.0),
      () => Builder(
        builder: (context) => Scaffold(
          body: TextButton(onPressed: () => openPdfEditor(context, pdf, papers: papers), child: const Text('details')),
        ),
      ),
      demo: false,
    );
    late String gid;
    await t.runAsync(() async {
      await db.saveResearch('pdfs', {'title': 'Scan'});
      final id = await db.saveResearch('papers', {'title': 'New paper'});
      pdf = (await db.watchResearch('pdfs').first).single;
      papers = await db.watchResearch('papers').first;
      gid = (await db.customSelect('SELECT gid FROM research_items WHERE id = $id').getSingle()).read<String>('gid');
    });
    await t.tap(find.text('details'));
    await settle(t);
    await t.tap(find.text('None'));
    await settle(t);
    await t.tap(find.text('New paper').last);
    await settle(t);
    await t.tap(find.text('Save'));
    await settle(t, 8);
    final after = (await t.runAsync(() => db.watchResearch('pdfs').first))!.single;
    expect(researchFields(after)['paperId'], gid);
    await done(t, db);
  });
}

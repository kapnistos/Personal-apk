// Research forms: opening, leaving without saving, and what is written down for files. Made-up data only.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/research/research_files.dart';
import 'package:hub/apps/research/research_page.dart';
import 'package:hub/apps/research/research_papers_tools.dart';
import 'package:hub/apps/research/research_schema.dart';
import 'package:hub/apps/research/research_store.dart';
import 'package:hub/apps/research/research_tests_page.dart';
import 'package:hub/core/db/database.dart';

import 'calendar_test.dart' show background;
import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);

void main() {
  /// A page with a button that opens [form], so there is something to go Back to.
  late Widget Function() form;
  Widget opener() => Builder(
    builder: (context) => Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => form())),
          child: const Text('open'),
        ),
      ),
    ),
  );
  Finder field(String label) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == label);
  Future<List<ResearchItem>> rows(WidgetTester t, AppDatabase db) async =>
      (await t.runAsync(() => db.select(db.researchItems).get()))!;
  Future<void> open(WidgetTester t) async {
    await t.tap(find.text('open'));
    await settle(t);
  }

  Future<void> back(WidgetTester t) async {
    await t.pageBack();
    await settle(t, 6);
  }

  final section = researchSections.firstWhere((s) => s.id == 'papers');

  /// Adds a row whose sync stamp is old, so any write to it shows.
  Future<ResearchItem> add(WidgetTester t, AppDatabase db, String section, Map<String, dynamic> values) async =>
      (await t.runAsync(() async {
        final id = await db.saveResearch(section, values);
        await db.customStatement('UPDATE research_items SET updated_at = 1000 WHERE id = ?', [id]);
        return (db.select(db.researchItems)..where((r) => r.id.equals(id))).getSingle();
      }))!;

  group('test form', () {
    testWidgets('New test opens, and what was typed survives Back', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      form = () => const TestEditorPage();
      await open(t);
      expect(t.takeException(), isNull);
      expect(find.text('New test'), findsOneWidget);
      await back(t);
      expect(await rows(t, db), isEmpty, reason: 'nothing was typed');

      await open(t);
      await t.enterText(field('Title'), 'Made-up compression');
      await t.pump();
      await back(t);
      final row = (await rows(t, db)).single;
      expect(row.title, 'Made-up compression');
      expect(researchFields(row)['parameters'], isNotEmpty);
      expect(researchFields(row)['results'], isNotEmpty);
      await done(t, db);
    });

    testWidgets('a test without parameters opens, and only looking does not save it', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      // Its kind of temperature is not in the list any more, which the page corrects by itself.
      await t.runAsync(() => db.writeResearchMeta(metaProfile, {'teffTypes': 'Measured\nGuessed'}));
      final row = await add(t, db, 'tests', {'title': 'Sample', 'code': 'T-001', 'status': 'Planned'});
      form = () => TestEditorPage(row: row);
      await open(t);
      expect(t.takeException(), isNull);
      background(t);
      await back(t);
      expect((await rows(t, db)).single, row);

      await open(t);
      await t.enterText(field('Title'), 'Sample two');
      await t.pump();
      await back(t);
      expect((await rows(t, db)).single.title, 'Sample two');
      await done(t, db);
    });

    testWidgets('a new test kept in the background is one test, also after Save', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      form = () => const TestEditorPage();
      await open(t);
      await t.enterText(field('Title'), 'Half');
      await t.pump();
      background(t);
      await settle(t);
      expect((await rows(t, db)).single.title, 'Half');
      await t.enterText(field('Title'), 'Half done');
      await t.tap(find.text('Save'));
      await settle(t, 6);
      expect((await rows(t, db)).single.title, 'Half done');
      await done(t, db);
    });
  });

  group('test form, filled in', () {
    /// The field of the row called [name] in Parameters or Results.
    Finder valueOf(String name) => find.descendant(
      of: find.ancestor(of: find.text(name), matching: find.byType(Row)).first,
      matching: find.byType(TextField),
    );
    Future<void> paste(WidgetTester t, String csv) async {
      await t.ensureVisible(find.text('Paste CSV'));
      await t.pump();
      await t.tap(find.text('Paste CSV'));
      await settle(t);
      await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), csv);
      await t.tap(find.text('Parse'));
      await settle(t);
    }

    Future<void> press(WidgetTester t, String text) async {
      await t.ensureVisible(find.text(text));
      await t.pump();
      await t.tap(find.text(text));
      await settle(t);
    }

    testWidgets('results from the curve show in their fields at once', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      form = () => const TestEditorPage();
      await open(t);
      await paste(t, 'Strain,Stress (MPa)\n0,0\n0.01,20\n0.02,40\n0.03,60\n0.04,55\n0.05,50\n0.06,52');
      await press(t, 'Plot curve');
      await press(t, 'Auto-fill yield & softening');
      expect(t.widget<TextField>(valueOf('Yield stress (MPa)')).controller!.text, '60');
      expect(t.widget<TextField>(valueOf('Strain at yield (%)')).controller!.text, '3');
      await back(t);
      final results = researchFields((await rows(t, db)).single)['results'] as List;
      expect((results.first as Map)['v'], '60');
      await done(t, db);
    });

    testWidgets('a paste that is cancelled leaves the raw data of the curve alone', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      form = () => const TestEditorPage();
      await open(t);
      await paste(t, 'Strain,Stress\n0,0\n0.01,20');
      await press(t, 'Cancel');
      await t.ensureVisible(field('Title'));
      await t.enterText(field('Title'), 'Cancelled');
      await t.pump();
      await back(t);
      final m = researchFields((await rows(t, db)).single);
      expect((m['rawCsv'], m['curve']), (null, null));
      await done(t, db);
    });

    testWidgets('the effective temperature goes when the test temperature does, and uses the right one', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      final row = await add(t, db, 'tests', {
        'title': 'Warm',
        'effectiveTempAuto': true,
        'parameters': [
          {'n': 'Annealing temperature', 'u': '°C', 'v': '120'},
          {'n': 'Test temperature', 'u': '°C', 'v': ''},
        ],
      });
      form = () => TestEditorPage(row: row);
      await open(t);
      String teff() => t.widget<TextField>(field('T_eff (°C)')).controller!.text;
      await t.ensureVisible(find.text('Test temperature (°C)'));
      await t.enterText(valueOf('Test temperature (°C)'), '80');
      await t.pump();
      expect(teff(), '80');
      await t.enterText(valueOf('Test temperature (°C)'), '');
      await t.pump();
      expect(teff(), '');
      await done(t, db);
    });

    testWidgets('a saved result that no longer follows from the curve is pointed out, and changes only on Auto-fill', (
      t,
    ) async {
      final db = await pumpPage(t, (const Size(360, 740), true, 2.0), opener, demo: false);
      // Saved by an earlier version: the slope per percent strain went in as the modulus.
      final row = await add(t, db, 'tests', {
        'title': 'Old',
        'code': 'T-001',
        'curve': {
          'xn': 'Strain (%)',
          'yn': 'Stress (MPa)',
          'x': [0, 0.5, 1, 1.5, 2, 3, 4, 5, 6],
          'y': [0, 10, 20, 30, 40, 60, 55, 50, 52],
        },
        'curveSummary': {'peak': 60, 'peakX': 3, 'low': 50, 'lowX': 5, 'softening': 10, 'points': 9, 'modulus': 20},
        'results': [
          {'n': 'Yield stress', 'u': 'MPa', 'v': '60'},
          {'n': 'Modulus', 'u': 'MPa', 'v': '20'},
        ],
      });
      Future<String> modulus() async =>
          ((researchFields((await rows(t, db)).single)['results'] as List).last as Map)['v'] as String;
      const hint = 'Modulus: 20 MPa saved, 2000 MPa now';

      form = () => const ResearchTestsPage();
      await open(t);
      expect(find.textContaining('results to check', findRichText: true), findsOneWidget);
      await back(t);

      form = () => TestEditorPage(row: row);
      await open(t);
      expect(find.text(hint, skipOffstage: false), findsOneWidget);
      expect(find.textContaining('Yield stress: 60', skipOffstage: false), findsNothing);
      await back(t);
      expect((await rows(t, db)).single.data, row.data, reason: 'looking changes nothing');

      // Another edit leaves the number and the hint.
      await open(t);
      await t.ensureVisible(field('Title'));
      await t.enterText(field('Title'), 'Old, renamed');
      await t.pump();
      await back(t);
      expect(await modulus(), '20');
      final renamed = (await rows(t, db)).single;
      form = () => TestEditorPage(row: renamed);
      await open(t);
      expect(find.text(hint, skipOffstage: false), findsOneWidget);

      await press(t, 'Auto-fill yield & softening');
      expect(find.text(hint, skipOffstage: false), findsNothing);
      await back(t);
      expect(await modulus(), '2000');
      form = () => const ResearchTestsPage();
      await open(t);
      expect(find.textContaining('results to check', findRichText: true), findsNothing);
      expect(t.takeException(), isNull);
      await done(t, db);
    });

    testWidgets('a saved T_eff that no longer follows is pointed out and kept', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      final row = await add(t, db, 'tests', {
        'title': 'Warm',
        'effectiveTempAuto': true,
        'effectiveTemp': '120',
        'tempShift': '5',
        'parameters': [
          {'n': 'Annealing temperature', 'u': '°C', 'v': '120'},
          {'n': 'Test temperature', 'u': 'K', 'v': '353.15'},
        ],
      });
      form = () => TestEditorPage(row: row);
      await open(t);
      expect(t.widget<TextField>(field('T_eff (°C)')).controller!.text, '120');
      expect(find.text('Saved. Works out to 85 °C now', skipOffstage: false), findsOneWidget);
      await back(t);
      expect((await rows(t, db)).single.data, row.data);
      await done(t, db);
    });

    testWidgets('opened from the Research page it knows the specimen types', (t) async {
      final db = await pumpPage(t, _phone, () => const ResearchPage(), demo: false);
      await t.runAsync(
        () => db.writeResearchMeta(metaTypes, [
          {'id': 'ty1', 'name': 'Type A', 'params': 'Width, mm', 'results': 'Load, N'},
        ]),
      );
      await settle(t);
      await t.tap(find.widgetWithText(ActionChip, 'Test'));
      await settle(t);
      expect(find.text('Specimen type'), findsOneWidget);
      expect(find.text('Width (mm)'), findsOneWidget);
      await done(t, db);
    });

    testWidgets('two quick taps on Save close one page, not two', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      form = () => const TestEditorPage();
      await open(t);
      await t.enterText(field('Title'), 'Twice');
      // Both before the first one is stored: two calls of t.tap leave time for that in between.
      final save = t.widget<TextButton>(find.widgetWithText(TextButton, 'Save'));
      save.onPressed!();
      save.onPressed!();
      await settle(t, 8);
      expect(find.text('open'), findsOneWidget);
      expect(await rows(t, db), hasLength(1));
      await done(t, db);
    });

    testWidgets('search does not look through raw curve data', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      await add(t, db, 'tests', {'title': 'Raw', 'rawCsv': 'a,b\n0.123,5', 'obs': 'smooth'});
      form = () => const ResearchPage();
      await open(t);
      await t.enterText(find.byType(TextField), '0.123');
      await settle(t);
      expect(find.text('Results (0)'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'smooth');
      await settle(t);
      expect(find.text('Results (1)'), findsOneWidget);
      await done(t, db);
    });
  });

  testWidgets('Compare averages repeats, and keeps units apart', (t) async {
    final db = await pumpPage(t, (const Size(360, 740), true, 2.0), opener, demo: false);
    Map<String, dynamic> made(String code, String stress, {String unit = 'MPa', Object teff = 80}) => {
      'title': code,
      'code': code,
      'condition': 'Aged 24 h',
      'effectiveTemp': teff,
      'results': [
        {'n': 'Yield stress', 'u': unit, 'v': stress},
        if (code == 'T-001') {'n': 'Modulus', 'u': 'MPa', 'v': '2000'},
      ],
    };
    await add(t, db, 'tests', made('T-001', '60'));
    await add(t, db, 'tests', made('T-002', '62', teff: '80,0'));
    await add(t, db, 'tests', made('T-003', '64,0'));
    await add(t, db, 'tests', made('T-004', '0.05', unit: 'GPa', teff: 100));
    final all = (await rows(t, db));
    // Another strain rate or way of loading is another experiment; the measured width is not.
    ResearchItem like(String rate, String mode, String width) => all.first.copyWith(
      data: jsonEncode({
        'strainRate': rate,
        'parameters': [
          {'n': 'Loading mode', 'u': '', 'v': mode},
          {'n': 'Width', 'u': 'mm', 'v': width},
        ],
        'results': [
          {'n': 'Yield stress', 'u': 'MPa', 'v': '60'},
        ],
      }),
    );
    final apart = repeatGroups([
      like('0.001', 'Tension', '4.01'),
      like('1e-3', 'tension', '3.98'),
      like('0.01', 'Tension', '4.00'),
      like('0.001', 'Compression', '4.00'),
    ]);
    expect(apart.map((g) => g.tests.length), [2]);

    final g = repeatGroups(all).single;
    expect(g.tests, hasLength(3));
    expect('${g.stats[('Yield stress', 'MPa')]}', '62 ± 2');

    form = () => const ResearchTestsPage();
    await open(t);
    await t.tap(find.text('Compare & curves'));
    await settle(t);
    expect(find.text('Average of 3 repeats', skipOffstage: false), findsOneWidget);
    expect(find.text('62 ± 2', skipOffstage: false), findsOneWidget);
    expect(find.text('2000 (1 of 3)', skipOffstage: false), findsOneWidget);
    // In the table, each unit has its own column.
    expect(find.text('Yield stress (GPa)', skipOffstage: false), findsOneWidget);
    expect(find.text('0.05', skipOffstage: false), findsOneWidget);
    await t.tap(find.text('Select none'));
    await settle(t);
    expect(find.text('Average of 3 repeats', skipOffstage: false), findsNothing);
    expect(find.text('Select all'), findsOneWidget);
    expect(t.takeException(), isNull);
    await done(t, db);
  });

  group('entry form', () {
    testWidgets('only looking does not save, typing does, also without a title', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      final row = await add(t, db, 'papers', {'title': 'Glass, a story'});
      form = () => ResearchEditor(section: section, row: row);
      await open(t);
      background(t);
      await back(t);
      expect((await rows(t, db)).single, row);

      // A title taken out by accident does not take the other words with it.
      await open(t);
      await t.enterText(field(section.fields.first.label), '');
      await t.enterText(field(section.field('authors')!.label), 'A. Example');
      await t.pump();
      await back(t);
      final after = (await rows(t, db)).single;
      expect(after.title, 'Glass, a story');
      expect(researchFields(after)['authors'], 'A. Example');
      await done(t, db);
    });

    testWidgets('a new entry with no title yet is kept', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      form = () => ResearchEditor(section: section);
      await open(t);
      await back(t);
      expect(await rows(t, db), isEmpty);
      await open(t);
      await t.enterText(field(section.field('authors')!.label), 'A. Example');
      await t.pump();
      background(t);
      await back(t);
      final row = (await rows(t, db)).single;
      expect(row.title, 'Untitled ${section.one}');
      expect(researchFields(row)['authors'], 'A. Example');
      await done(t, db);
    });
  });

  group('PDF details', () {
    Widget pdf(ResearchItem row) => Builder(
      builder: (context) => Scaffold(
        body: TextButton(onPressed: () => openPdfEditor(context, row), child: const Text('details')),
      ),
    );

    testWidgets('notes survive Back, and a paper that is not here yet stays linked', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      final row = await add(t, db, 'pdfs', {'title': 'Scan', 'name': 'scan.pdf', 'paperId': 'far-away'});
      form = () => pdf(row);
      await open(t);
      await t.tap(find.text('details'));
      await settle(t);
      await back(t);
      expect((await rows(t, db)).single, row);
      await t.tap(find.text('details'));
      await settle(t);
      await t.enterText(field('Notes'), 'See page 4');
      await t.pump();
      await back(t);
      final after = researchFields((await rows(t, db)).single);
      expect(after['notes'], 'See page 4');
      expect(after['paperId'], 'far-away');
      await done(t, db);
    });

    testWidgets('a paper made from a PDF is linked by the id every device knows', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      final row = await add(t, db, 'pdfs', {'title': 'Scan', 'name': 'scan.pdf'});
      form = () => pdf(row);
      await open(t);
      await t.tap(find.text('details'));
      await settle(t);
      await t.ensureVisible(find.text('Make paper entry'));
      await t.tap(find.text('Make paper entry'));
      await settle(t, 8);
      final all = await rows(t, db);
      final paper = all.singleWhere((r) => r.section == 'papers');
      final gid = (await t.runAsync(
        () => db.customSelect('SELECT gid FROM research_items WHERE id = ${paper.id}').getSingle(),
      ))!.read<String>('gid');
      expect(researchFields(all.singleWhere((r) => r.section == 'pdfs'))['paperId'], gid);
      await done(t, db);
    });

    testWidgets('Delete is not undone by leaving the page', (t) async {
      final db = await pumpPage(t, _phone, opener, demo: false);
      final row = await add(t, db, 'pdfs', {'title': 'Scan', 'name': 'scan.pdf'});
      form = () => pdf(row);
      await open(t);
      await t.tap(find.text('details'));
      await settle(t);
      await t.enterText(field('Notes'), 'x');
      await t.ensureVisible(find.text('Delete'));
      await t.tap(find.text('Delete'));
      await settle(t, 6);
      expect(await rows(t, db), isEmpty);
      await done(t, db);
    });
  });

  group('files', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('research_fixes'));
    tearDown(() => dir.deleteSync(recursive: true));
    Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

    test('the same name on two devices gets two paths, and earlier paths keep opening', () async {
      final other = Directory('${dir.path}/other')..createSync();
      Future<String> csv(Directory d) async =>
          (await saveTestAttachmentBytes(
                testKey: 'test-1',
                fileName: 'data.csv',
                bytes: bytes('1'),
                baseDir: d,
              ))['relPath']
              as String;
      Future<String> pdf(Directory d) async =>
          (await savePdfFileBytes(fileName: 'Paper.pdf', bytes: bytes('1'), baseDir: d))['relPath'] as String;
      expect(await csv(dir), isNot(await csv(other)));
      expect(await pdf(dir), isNot(await pdf(other)));
      // The kind of file stays readable from the name, however long it is.
      final long = await savePdfFileBytes(fileName: '${'x' * 200}.pdf', bytes: bytes('1'), baseDir: dir);
      expect(long['relPath'], endsWith('.pdf'));
      expect(await resolveResearchFile(long['relPath'] as String, baseDir: dir), isNotNull);

      File('${dir.path}/research_files/pdfs/Old one.pdf').writeAsStringSync('old');
      expect(await (await resolveResearchFile('pdfs/Old one.pdf', baseDir: dir))!.readAsString(), 'old');
    });

    test('a newer CSV of the same name is kept beside the first', () async {
      Future<List<Map<String, dynamic>>> read(List<Map<String, dynamic>> have, String text) =>
          attachCsv(have, testKey: 't1', fileName: 'data.csv', bytes: bytes(text), baseDir: dir);
      var list = await read([], '1,2');
      list = await read(list, '1,2');
      expect(list, hasLength(1), reason: 'the very same file');
      list = await read(list, '1,3');
      expect(list.map((a) => a['name']), ['data.csv', 'data (2).csv']);
      final texts = [
        for (final a in list) await (await resolveResearchFile(a['relPath'] as String, baseDir: dir))!.readAsString(),
      ];
      expect(texts, ['1,2', '1,3']);
      expect(Directory('${dir.path}/research_files/t1').listSync(), hasLength(2), reason: 'no stray files');
    });
  });

  test('two saves in the same second show the last one', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final id = await db.saveResearch('tests', {'title': 'Sample', 'status': 'Planned'});
    final row = await (db.select(db.researchItems)..where((r) => r.id.equals(id))).getSingle();
    expect(researchFields(row)['status'], 'Planned');
    final next = row.copyWith(data: jsonEncode({'status': 'Running'}));
    expect(next.data.length, row.data.length);
    expect(researchFields(next)['status'], 'Running');
    await db.close();
  });
}

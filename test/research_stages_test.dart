import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/research/research_csv.dart';
import 'package:hub/apps/research/research_files.dart';
import 'package:hub/apps/research/research_papers_tools.dart';
import 'package:hub/apps/research/research_store.dart';
import 'package:hub/apps/research/research_tests_page.dart';
import 'package:hub/apps/research/research_windows.dart';
import 'package:hub/apps/research/ro_export.dart';
import 'package:hub/apps/research/ro_import.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/settings.dart';
import 'package:hub/core/theme.dart';

void main() {
  late AppDatabase db;
  late Directory tempDir;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    tempDir = Directory.systemTemp.createTempSync('ember_research_stages_');
  });

  tearDown(() async {
    await db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('Stage 2: CSV parsing, curve yield/softening & effective temperature', () {
    test('parses comma, semicolon with decimal comma, and tab-delimited CSVs with preamble', () {
      const commaRaw = 'Machine export v1\nSample: S-01\nTime,Strain,Stress\n0,0.00,0\n1,0.02,30\n2,0.05,60\n';
      final pComma = parseResearchCsv(commaRaw);
      expect(pComma.names, ['Time', 'Strain', 'Stress']);
      expect(pComma.rowCount, 3);
      expect(pComma.guessXColumn(), 1);
      expect(pComma.guessYColumn(), 2);
      expect(pComma.cols[2], [0.0, 30.0, 60.0]);

      const semiRaw = 'Strain;Stress\n0,00;0,0\n0,03;45,5\n0,06;68,2\n';
      final pSemi = parseResearchCsv(semiRaw);
      expect(pSemi.delimiter, ';');
      expect(pSemi.cols[0], [0.0, 0.03, 0.06]);
      expect(pSemi.cols[1], [0.0, 45.5, 68.2]);

      const tsvRaw = 'Time\tDeflection\tForce\n0\t0.0\t0.0\n1\t0.5\t120.0\n2\t1.0\t240.0\n';
      final pTsv = parseResearchCsv(tsvRaw);
      expect(pTsv.delimiter, '\t');
      expect(pTsv.guessXColumn(), 1);
      expect(pTsv.guessYColumn(), 2);
    });

    test('computes yield peak, post-yield softening, and monotonic curves', () {
      const raw =
          'Strain,Stress\n'
          '0.00,0.0\n'
          '0.02,30.0\n'
          '0.04,55.0\n'
          '0.06,70.0\n'
          '0.08,65.0\n'
          '0.10,58.0\n'
          '0.12,60.0\n';
      final parsed = parseResearchCsv(raw);
      final curve = buildResearchCurve(parsed, 0, 1, file: 'run1.csv');
      final analysis = analyzeResearchCurve(curve);
      expect(analysis, isNotNull);
      expect(analysis!.peak, closeTo(70.0, 0.01));
      expect(analysis.peakX, closeTo(0.06, 0.001));
      expect(analysis.low, closeTo(58.0, 0.01));
      expect(analysis.softening, closeTo(12.0, 0.01));
      expect(analysis.fractionalStrain, isTrue);

      const monoCurve = ResearchCurve(
        xName: 'Strain %',
        yName: 'Stress MPa',
        x: [0, 1, 2, 3, 4, 5],
        y: [0, 10, 20, 30, 40, 50],
      );
      final monoAnalysis = analyzeResearchCurve(monoCurve)!;
      expect(monoAnalysis.peak, closeTo(50.0, 0.01));
      expect(monoAnalysis.softening, 0.0);
      expect(monoAnalysis.fractionalStrain, isFalse);
    });

    test('computes effective temperature with manual override, shift, and Arrhenius rate equivalence', () {
      expect(computeEffectiveTemp(testTempC: 80, manualTeffC: 85), 85);
      expect(computeEffectiveTemp(testTempC: 80, shiftC: 2.5), 82.5);
      final higherRate = computeEffectiveTemp(
        testTempC: 80,
        strainRate: 0.1,
        refStrainRate: 0.001,
        activationEnergyJ: 150000,
      );
      final lowerRate = computeEffectiveTemp(
        testTempC: 80,
        strainRate: 0.0001,
        refStrainRate: 0.001,
        activationEnergyJ: 150000,
      );
      expect(higherRate, lessThan(80));
      expect(lowerRate, greaterThan(80));
    });
  });

  group('Stage 2 & 3: Test records, PDF library on disk & Papers Ask AI', () {
    test('saves and watches test records and disk attachments without bloating SQLite', () async {
      final att = await saveTestAttachmentBytes(
        testKey: 't1',
        fileName: 'raw_curve.csv',
        bytes: Uint8List.fromList(utf8.encode('Strain,Stress\n0,0\n1,50\n')),
        baseDir: tempDir,
      );
      final diskFile = await resolveResearchFile(att['relPath'] as String?, baseDir: tempDir);
      expect(diskFile, isNotNull);
      expect(diskFile!.existsSync(), isTrue);

      await db.saveResearch('tests', {
        'code': 'T-001',
        'title': 'Sample compression run',
        'specimenType': 'Sample A',
        'machine': 'Rig 1',
        'status': 'Done',
        'date': '2026-04-10',
        'effectiveTemp': 80,
        'parameters': [
          {'n': 'Test temperature', 'u': '°C', 'v': '80'},
        ],
        'results': [
          {'n': 'Yield stress', 'u': 'MPa', 'v': '64.5'},
        ],
        'machineOptions': [
          {'n': 'Load cell', 'u': 'kN', 'v': '10'},
        ],
        'checklist': ['Load cell zeroed'],
        'attachments': [att],
      });

      final tests = await db.watchResearch('tests').first;
      expect(tests, hasLength(1));
      final fields = researchFields(tests.single);
      expect(fields['code'], 'T-001');
      expect(fields['effectiveTemp'], 80);
      expect((fields['attachments'] as List).single['relPath'], matches(RegExp(r'^t1/raw_curve_[0-9a-z]{10}\.csv$')));
      expect((fields['attachments'] as List).single['b64'], isNull);
    });

    test('saves PDF library rows with disk files and builds Papers-only AI prompt', () async {
      final pdfInfo = await savePdfFileBytes(
        fileName: 'sample_paper.pdf',
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4 sample')),
        baseDir: tempDir,
      );
      final paperId = await db.saveResearch('papers', {
        'title': 'Yielding in amorphous polymers',
        'authors': 'Doe, A.',
        'year': 2024,
        'status': 'Read',
        'notes': 'Useful baseline comparison',
      });
      await db.saveResearch('tests', {
        'code': 'T-SECRET',
        'title': 'Private raw test record',
        'obs': 'Should never appear in papers AI prompt',
      });
      await db.saveResearch('pdfs', {
        'title': 'Sample paper PDF',
        'name': pdfInfo['name'],
        'mime': pdfInfo['mime'],
        'size': pdfInfo['size'],
        'relPath': pdfInfo['relPath'],
        'category': 'Paper',
        'paperId': '$paperId',
      });

      final pdfs = await db.watchResearch('pdfs').first;
      expect(pdfs, hasLength(1));
      expect(pdfMatchesPaper(researchFields(pdfs.single), paperId, null), isTrue);
      expect((await resolveResearchFile(pdfInfo['relPath'] as String?, baseDir: tempDir))!.existsSync(), isTrue);

      final allItems = await db.watchResearch().first;
      final prompt = buildPapersContextPrompt(allItems, question: 'Which papers discuss yielding?');
      expect(prompt, contains('Yielding in amorphous polymers'));
      expect(prompt, contains('Doe, A.'));
      expect(prompt, isNot(contains('T-SECRET')));
      expect(prompt, isNot(contains('Private raw test record')));
    });

    testWidgets('AskAiPapersButton hides when aiEnabled is false', (tester) async {
      final settings = AppSettings(db);
      await tester.runAsync(settings.load);
      await tester.pumpWidget(
        Hub(
          db: db,
          settings: settings,
          child: MaterialApp(
            theme: buildTheme(Brightness.light),
            home: const Scaffold(
              appBar: PreferredSize(preferredSize: Size.fromHeight(56), child: AskAiPapersButton()),
            ),
          ),
        ),
      );
      expect(find.byTooltip('Ask AI about my papers'), findsOneWidget);

      await tester.runAsync(() => settings.setRaw(aiEnabledKey, 'off'));
      await tester.pump();
      expect(find.byTooltip('Ask AI about my papers'), findsNothing);
    });
  });

  group('Stage 4: Windows folder & rolling backup helpers', () {
    test('creates sanitized test folder and retains up to 7 rolling daily backups', () async {
      final att = await saveTestAttachmentBytes(
        testKey: 't-win',
        fileName: 'data.csv',
        bytes: Uint8List.fromList(utf8.encode('x,y\n0,0\n1,2\n')),
        baseDir: tempDir,
      );
      final folder = await ensureTestFolder(
        {
          'code': 'T-009',
          'title': 'Run: Sample / 80°C *Test?',
          'status': 'Done',
          'attachments': [att],
        },
        rootDir: tempDir,
        filesBaseDir: tempDir,
      );
      expect(folder.existsSync(), isTrue);
      expect(File('${folder.path}${Platform.pathSeparator}summary.md').existsSync(), isTrue);
      expect(File('${folder.path}${Platform.pathSeparator}test.json').existsSync(), isTrue);
      expect(
        File('${folder.path}${Platform.pathSeparator}files${Platform.pathSeparator}data.csv').existsSync(),
        isTrue,
      );

      for (var day = 1; day <= 9; day++) {
        await writeRollingResearchBackup(
          db,
          rootDir: tempDir,
          filesBaseDir: tempDir,
          now: DateTime(2026, 5, day),
          keep: 7,
        );
      }
      final kept = await listRollingResearchBackups(rootDir: tempDir);
      expect(kept, hasLength(7));
      expect(kept.first.path, contains('2026-05-09'));
      expect(kept.last.path, contains('2026-05-03'));
    });


    test('tests with the same title keep a folder each, also next to folders from before', () async {
      Map<String, dynamic> made(String code, String obs) => {'code': code, 'title': 'Aged 24 h', 'obs': obs};
      Map<String, dynamic> inside(Directory d) =>
          jsonDecode(File('${d.path}${Platform.pathSeparator}test.json').readAsStringSync()) as Map<String, dynamic>;
      String name(Directory d) => d.path.split(Platform.pathSeparator).last;
      // As an earlier version left it: the test itself, without saying whose it is.
      Directory('${tempDir.path}/Aged 24 h').createSync();
      File('${tempDir.path}/Aged 24 h/test.json').writeAsStringSync(jsonEncode(made('T-002', 'second')));
      File('${tempDir.path}/Aged 24 h/own notes.txt').writeAsStringSync('mine');

      final first = await ensureTestFolder(made('T-001', 'first'), testId: 'a', rootDir: tempDir);
      final second = await ensureTestFolder(made('T-002', 'second, edited'), testId: 'b', rootDir: tempDir);
      expect((name(first), name(second)), ('Aged 24 h (2)', 'Aged 24 h'));
      expect((inside(first)['obs'], inside(second)['obs']), ('first', 'second, edited'));
      expect(File('${second.path}/own notes.txt').existsSync(), isTrue);

      // Each finds its own again, also with another code.
      final again = await ensureTestFolder(made('T-009', 'first, edited'), testId: 'a', rootDir: tempDir);
      expect(name(again), 'Aged 24 h (2)');
      expect(inside(second)['obs'], 'second, edited');
      // The same title and code, but another test.
      final third = await ensureTestFolder(made('T-002', 'third'), testId: 'c', rootDir: tempDir);
      expect(name(third), 'Aged 24 h (3)');
      expect(inside(second)['obs'], 'second, edited');
    });

    test('two attachments of one name are both copied, once', () async {
      Future<Map<String, dynamic>> file(String text) => saveTestAttachmentBytes(
        testKey: 't',
        fileName: 'data.csv',
        bytes: Uint8List.fromList(utf8.encode(text)),
        baseDir: tempDir,
      );
      final fields = {
        'code': 'T-1',
        'attachments': [await file('1,2'), await file('3,4'), await file('5,6,7')],
      };
      for (var i = 0; i < 2; i++) {
        final dir = await ensureTestFolder(fields, testId: 'a', rootDir: tempDir, filesBaseDir: tempDir);
        final files = {
          for (final f in Directory('${dir.path}/files').listSync().cast<File>())
            f.path.split(Platform.pathSeparator).last: f.readAsStringSync(),
        };
        expect(files, {'data.csv': '1,2', 'data (2).csv': '3,4', 'data (3).csv': '5,6,7'});
      }
    });
  });

  group('Stage 5: RO v2 export & full import (tests + docs)', () {
    test('round-trips unencrypted and password-encrypted RO v2 backups including tests & docs', () async {
      final att = await saveTestAttachmentBytes(
        testKey: 't-exp',
        fileName: 'curve.csv',
        bytes: Uint8List.fromList(utf8.encode('Strain,Stress\n0,0\n0.05,55\n')),
        baseDir: tempDir,
      );
      final pdf = await savePdfFileBytes(
        fileName: 'reference.pdf',
        bytes: Uint8List.fromList(utf8.encode('%PDF-1.4 reference')),
        baseDir: tempDir,
      );

      await db.writeResearchMeta(metaTypes, [
        {'id': 'ty1', 'name': 'Sample A'},
      ]);
      await db.writeResearchMeta(metaMachines, [
        {'id': 'mc1', 'name': 'Test Rig 1'},
      ]);
      await db.writeResearchMeta(metaProfile, {'topic': 'Generic polymer mechanics', 'focus': '80', 'updated': 10});

      final paperId = await db.saveResearch('papers', {
        'title': 'Reference paper',
        'authors': 'Smith, J.',
        'importance': 'Key',
        'status': 'Read',
      });
      await db.saveResearch('tests', {
        'code': 'T-010',
        'title': 'Export test',
        'specimenType': 'ty1',
        'machine': 'mc1',
        'status': 'Done',
        'effectiveTemp': 80,
        'curve': const ResearchCurve(xName: 'Strain', yName: 'Stress', x: [0, 0.05], y: [0, 55]).toJson(),
        'attachments': [att],
      });
      await db.saveResearch('pdfs', {
        'title': 'Reference PDF',
        'name': pdf['name'],
        'mime': pdf['mime'],
        'size': pdf['size'],
        'relPath': pdf['relPath'],
        'category': 'Paper',
        'paperId': '$paperId',
      });

      // Unencrypted export -> openRoBackup
      final plainText = await exportRoBackup(db, filesBaseDir: tempDir);
      final plainMap = await openRoBackup(plainText);
      expect(plainMap['app'], 'research-organizer');
      expect(plainMap['version'], 2);
      final pv = RoPreview(plainMap);
      expect(pv.tests, 1);
      expect(pv.pdfs, 1);
      expect(pv.sections['papers'], 1);

      // Encrypted export -> openRoBackup with password
      final lockedText = await exportRoBackup(db, password: 'test-password-123', filesBaseDir: tempDir);
      expect(() => openRoBackup(lockedText), throwsA(isA<RoLockedException>()));
      expect(() => openRoBackup(lockedText, password: 'wrong'), throwsA(isA<RoLockedException>()));
      final unlockedMap = await openRoBackup(lockedText, password: 'test-password-123');
      expect(RoPreview(unlockedMap).tests, 1);
      expect(RoPreview(unlockedMap).pdfs, 1);

      // Import into a clean database and verify disk materialization
      final destDb = AppDatabase(NativeDatabase.memory());
      addTearDown(destDb.close);
      final destFiles = Directory('${tempDir.path}${Platform.pathSeparator}dest_docs')..createSync();
      final res = await importRoBackup(destDb, unlockedMap, filesDir: destFiles);
      expect(res.changed, 3); // 1 paper + 1 test + 1 pdf

      final importedTests = await destDb.watchResearch('tests').first;
      expect(importedTests, hasLength(1));
      final importedTestFields = researchFields(importedTests.single);
      expect(importedTestFields['code'], 'T-010');
      final importedAtts = importedTestFields['attachments'] as List;
      expect(importedAtts, hasLength(1));
      final destAttFile = await resolveResearchFile(importedAtts.single['relPath'] as String?, baseDir: destFiles);
      expect(destAttFile, isNotNull);
      expect(utf8.decode(destAttFile!.readAsBytesSync()), contains('Strain,Stress'));

      final importedPdfs = await destDb.watchResearch('pdfs').first;
      expect(importedPdfs, hasLength(1));
      final destPdfFile = await resolveResearchFile(
        researchFields(importedPdfs.single)['relPath'] as String?,
        baseDir: destFiles,
      );
      expect(destPdfFile, isNotNull);
      expect(utf8.decode(destPdfFile!.readAsBytesSync()), contains('%PDF-1.4 reference'));
    });

    testWidgets('ResearchTestsPage and ResearchCurveChart render cleanly', (tester) async {
      final wDb = AppDatabase(NativeDatabase.memory());
      final settings = AppSettings(wDb);
      await tester.runAsync(settings.load);
      await tester.runAsync(
        () => wDb.saveResearch('tests', {
          'code': 'T-001',
          'title': 'Chart smoke test',
          'status': 'Done',
          'curve': const ResearchCurve(
            xName: 'Strain',
            yName: 'Stress',
            x: [0, 0.02, 0.04, 0.06, 0.08],
            y: [0, 25, 50, 48, 46],
          ).toJson(),
        }),
      );

      await tester.pumpWidget(
        Hub(
          db: wDb,
          settings: settings,
          child: MaterialApp(theme: buildTheme(Brightness.light), home: const ResearchTestsPage()),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      expect(find.textContaining('Chart smoke test'), findsOneWidget);

      await tester.tap(find.text('Compare & curves'));
      await tester.pump();
      expect(find.byType(ResearchCurveChart), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 15));
      await tester.runAsync(wDb.close);
    });
  });
}

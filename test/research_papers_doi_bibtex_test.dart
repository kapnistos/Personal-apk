// Made-up papers only. No real internet calls (uses http MockClient).
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hub/apps/research/paper_bibtex.dart';
import 'package:hub/apps/research/paper_doi.dart';
import 'package:hub/apps/research/research_page.dart';
import 'package:hub/apps/research/research_schema.dart';
import 'package:hub/apps/research/research_store.dart';
import 'package:hub/core/db/database.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);
const _smallLargeText = (Size(320, 568), false, 2.0);

void main() {
  group('DOI normalization', () {
    test('handles bare, doi:, http/https links, trailing dot and encoding', () {
      expect(normalizeDoi('10.1234/example.56'), '10.1234/example.56');
      expect(normalizeDoi('doi:10.1234/example.56'), '10.1234/example.56');
      expect(normalizeDoi('DOI: 10.1234/example.56'), '10.1234/example.56');
      expect(normalizeDoi('http://doi.org/10.1234/example.56'), '10.1234/example.56');
      expect(normalizeDoi('https://doi.org/10.1234/example.56'), '10.1234/example.56');
      expect(normalizeDoi('https://dx.doi.org/10.1234/example.56'), '10.1234/example.56');
      expect(normalizeDoi('https://doi.org/10.1234/example.56.'), '10.1234/example.56');
      expect(normalizeDoi('10.1234/example.56.,;'), '10.1234/example.56');
      expect(normalizeDoi('https://doi.org/10.1234%2Fexample.56'), '10.1234/example.56');
      expect(normalizeDoi('<10.1234/example.56>'), '10.1234/example.56');
      expect(normalizeDoi('not a doi'), isNull);
      expect(normalizeDoi('https://example.org/paper'), isNull);
      expect(normalizeDoi(''), isNull);
    });

    test('doiKey ignores case and doi.org prefix', () {
      expect(doiKey('HTTPS://DX.DOI.ORG/10.1234/ABC.1.'), doiKey('10.1234/abc.1'));
    });
  });

  group('Crossref lookup', () {
    test('URL-encodes DOI, sends generic User-Agent Ember, cleans HTML and entities', () async {
      late http.Request captured;
      final client = MockClient((req) async {
        captured = req;
        return http.Response(
          jsonEncode({
            'message': {
              'DOI': '10.1234/sample/2024',
              'title': ['Study of <i>&#x03B1;-quartz</i> &amp; glassy &#8211; alloys'],
              'author': [
                {'given': 'Alex', 'family': 'Smith'},
                {'given': 'Maria', 'family': 'Müller'},
              ],
              'published-print': {
                'date-parts': [
                  [2024, 5, 1],
                ],
              },
              'container-title': ['Journal of <b>Sample</b> Materials'],
              'type': 'journal-article',
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final meta = await fetchCrossrefPaper('https://doi.org/10.1234/sample/2024.', client: client);
      expect(captured.url.toString(), 'https://api.crossref.org/works/10.1234%2Fsample%2F2024');
      expect(captured.headers['User-Agent'], 'Ember');
      expect(captured.headers['User-Agent'], isNot(contains('@')));
      expect(captured.url.query, isEmpty);
      expect(meta.title, 'Study of α-quartz & glassy \u2013 alloys');
      expect(meta.authors, 'Alex Smith, Maria Müller');
      expect(meta.year, '2024');
      expect(meta.venue, 'Journal of Sample Materials');
      expect(meta.link, 'https://doi.org/10.1234/sample/2024');
    });

    test('handles missing authors, organisation-only author, and missing year', () async {
      final noAuthors = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'message': {
              'DOI': '10.1234/no-auth',
              'title': ['Anonymous study'],
            },
          }),
          200,
        ),
      );
      final m1 = await fetchCrossrefPaper('10.1234/no-auth', client: noAuthors);
      expect(m1.authors, isEmpty);
      expect(m1.year, isEmpty);
      expect(m1.venue, isEmpty);

      final orgOnly = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'message': {
              'DOI': '10.1234/org',
              'title': ['Standard report'],
              'author': [
                {'name': 'Example Standards Institute'},
              ],
            },
          }),
          200,
        ),
      );
      final m2 = await fetchCrossrefPaper('10.1234/org', client: orgOnly);
      expect(m2.authors, 'Example Standards Institute');
      expect(m2.year, isEmpty);
    });

    test('returns plain messages for no connection, unknown DOI, and odd answers', () async {
      final offline = MockClient((_) async => throw const SocketException('offline'));
      await expectLater(
        fetchCrossrefPaper('10.1234/a', client: offline),
        throwsA(isA<CrossrefException>().having((e) => e.message, 'message', contains('No connection'))),
      );

      final notFound = MockClient((_) async => http.Response('Not found', 404));
      await expectLater(
        fetchCrossrefPaper('10.1234/missing', client: notFound),
        throwsA(isA<CrossrefException>().having((e) => e.message, 'message', contains('not found'))),
      );

      final badJson = MockClient((_) async => http.Response('not json{{{', 200));
      await expectLater(
        fetchCrossrefPaper('10.1234/bad', client: badJson),
        throwsA(isA<CrossrefException>().having((e) => e.message, 'message', contains('unexpected answer'))),
      );

      final oddShape = MockClient((_) async => http.Response('{"foo":"bar"}', 200));
      await expectLater(
        fetchCrossrefPaper('10.1234/odd', client: oddShape),
        throwsA(isA<CrossrefException>().having((e) => e.message, 'message', contains('unexpected answer'))),
      );
    });
  });

  group('BibTeX export & import', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('exports article, inproceedings, misc with UTF-8, escaping, and unique stable keys', () async {
      await db.saveResearch('papers', {
        'title': 'Stress & strain in α-alloys (50% test_1)',
        'authors': 'Alex Smith, Nikos Παπαδόπουλος',
        'year': 2024,
        'venue': 'Journal of Example Physics',
        'link': 'https://doi.org/10.1234/one',
      });
      await db.saveResearch('papers', {
        'title': 'Stress in glass #2',
        'authors': 'Alex Smith',
        'year': 2024,
        'venue': 'Proceedings of the Annual Sample Conference',
        'link': 'https://doi.org/10.1234/two',
      });
      await db.saveResearch('papers', {
        'title': 'Unpublished lab notes',
        'authors': 'René Müller',
        'year': 2023,
        'link': 'https://example.org/preprint?a=1&b=2',
      });

      final papers = await db.watchResearch('papers').first;
      final bib = exportPapersToBibtex(papers);

      expect(bib, contains('@article{smith2024stress,'));
      expect(bib, contains('@inproceedings{smith2024stress2,'));
      expect(bib, contains('@misc{muller2023unpublished,'));
      // UTF-8 preserved.
      expect(bib, contains('α-alloys'));
      expect(bib, contains('Παπαδόπουλος'));
      expect(bib, contains('René Müller'));
      // Special characters escaped.
      expect(bib, contains(r'Stress \& strain'));
      expect(bib, contains(r'50\% test\_1'));
      expect(bib, contains(r'\#2'));
      // URL & DOI left unescaped.
      expect(bib, contains('doi = {10.1234/one}'));
      expect(bib, contains('url = {https://example.org/preprint?a=1&b=2}'));

      // Round trip out-then-in gives no new papers.
      final preview = previewBibtexImport(bib, papers);
      expect(preview.newEntries, isEmpty);
      expect(preview.duplicateCount, 3);
      expect(preview.skippedCount, 0);
    });

    test('parses nested braces, quotes, LaTeX accents, ignores @string/@comment, handles broken input', () {
      const bib = r'''
@string{jex = "Journal of Example"}
@preamble{"\newcommand{\foo}{bar}"}
@comment{This should be ignored entirely}

@article{doe2025nested,
  title = {{DNA} and {Thermodynamics of {Amorphous}} Metals},
  author = "Ren{\'e}e Doe and Hans M\"{u}ller",
  year = 2025,
  journal = {Materials \c{C}hemistry \& Physics},
  doi = {10.1234/nested.2025}
}

@article{broken_entry
  title = {Missing closing brace
''';
      final parsed = parseBibtex(bib);
      expect(parsed.entries, hasLength(1));
      expect(parsed.skipped, 1);
      final e = parsed.entries.single;
      expect(e.citeKey, 'doe2025nested');
      expect(e.title, 'DNA and Thermodynamics of Amorphous Metals');
      expect(e.fields['authors'], 'Renée Doe, Hans Müller');
      expect(e.fields['year'], 2025);
      expect(e.fields['venue'], 'Materials Çhemistry & Physics');
      expect(e.fields['link'], 'https://doi.org/10.1234/nested.2025');
    });

    test('findPaperByDoi matches ignoring case and doi.org prefix', () async {
      await db.saveResearch('papers', {'title': 'Existing paper', 'link': 'https://dx.doi.org/10.1234/AbC.99'});
      final papers = await db.watchResearch('papers').first;
      expect(findPaperByDoi(papers, 'doi:10.1234/abc.99.'), isNotNull);
      expect(findPaperByDoi(papers, '10.1234/other'), isNull);
    });
  });

  group('UI flows', () {
    final papersSection = researchSection('papers')!;
    Finder field(String label) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == label);

    testWidgets('Add by DOI fills only empty fields on tap, never automatically', (t) async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response(
          jsonEncode({
            'message': {
              'DOI': '10.1234/fill',
              'title': ['Fetched <i>title</i>'],
              'author': [
                {'given': 'Alex', 'family': 'Example'},
              ],
              'published-print': {
                'date-parts': [
                  [2026],
                ],
              },
              'container-title': ['Sample Journal'],
            },
          }),
          200,
        );
      });

      final db = await pumpPage(
        t,
        _phone,
        () => ResearchEditor(section: papersSection, crossrefClient: client),
        demo: false,
      );
      await t.enterText(field('Title'), 'My typed title');
      await t.enterText(field('DOI or doi.org link'), '10.1234/fill');
      await t.pump();
      expect(calls, 0, reason: 'must never fetch automatically');

      await t.tap(find.text('Look up'));
      await settle(t);
      expect(calls, 1);
      // Typed title is preserved.
      expect(t.widget<TextField>(field('Title')).controller!.text, 'My typed title');
      // Empty fields are filled.
      expect(t.widget<TextField>(field('Authors')).controller!.text, 'Alex Example');
      expect(t.widget<TextField>(field('Year')).controller!.text, '2026');
      expect(t.widget<TextField>(field('Journal / venue')).controller!.text, 'Sample Journal');
      expect(t.widget<TextField>(field('Link or DOI (https://…)')).controller!.text, 'https://doi.org/10.1234/fill');
      await done(t, db);
    });

    testWidgets('duplicate DOI warns and offers Open existing', (t) async {
      final db = await pumpPage(t, _phone, () => ResearchEditor(section: papersSection), demo: false);
      await t.runAsync(
        () => db.saveResearch('papers', {
          'title': 'Already saved paper',
          'authors': 'Alex Example',
          'link': 'https://doi.org/10.1234/Dup.1',
        }),
      );
      await settle(t);

      await t.enterText(field('DOI or doi.org link'), 'doi:10.1234/dup.1.');
      await t.tap(find.text('Look up'));
      await settle(t);
      expect(find.text('This paper is already in your list.'), findsOneWidget);
      expect(find.text('Open existing'), findsOneWidget);

      await t.tap(find.text('Open existing'));
      await settle(t);
      expect(t.widget<TextField>(field('Title')).controller!.text, 'Already saved paper');
      await done(t, db);
    });

    testWidgets('BibTeX import shows preview, imports new only, and one Undo removes them', (t) async {
      final db = await pumpPage(t, _phone, () => ResearchSectionPage(section: papersSection), demo: false);
      await t.runAsync(
        () =>
            db.saveResearch('papers', {'title': 'Existing One', 'year': 2024, 'link': 'https://doi.org/10.1234/exist'}),
      );
      await settle(t);

      await t.tap(find.byTooltip('Import BibTeX'));
      await settle(t);

      const sampleBib = '''
@article{ex2024,
  title = {Existing One},
  year = {2024},
  doi = {10.1234/EXIST}
}
@article{new1,
  title = {Brand New Paper One},
  author = {Alex Smith},
  year = {2025},
  doi = {10.1234/new1}
}
@misc{new2,
  title = {Brand New Paper Two},
  year = {2026}
}
''';
      await t.enterText(field('Paste BibTeX'), sampleBib);
      await t.tap(find.text('Preview'));
      await settle(t);

      expect(find.text('New papers'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('Already in your list'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);

      await t.ensureVisible(find.text('Import 2 papers'));
      await t.tap(find.text('Import 2 papers'));
      await settle(t);

      var rows = (await t.runAsync(() => db.watchResearch('papers').first))!;
      expect(rows, hasLength(3));
      expect(find.text('Undo'), findsOneWidget);

      await t.tap(find.text('Undo'));
      await settle(t);
      rows = (await t.runAsync(() => db.watchResearch('papers').first))!;
      expect(rows, hasLength(1));
      expect(rows.single.title, 'Existing One');
      await done(t, db);
    });

    testWidgets('copy one paper as BibTeX puts entry on clipboard', (t) async {
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final db = await pumpPage(t, _phone, () => ResearchSectionPage(section: papersSection), demo: false);
      await t.runAsync(
        () => db.saveResearch('papers', {
          'title': 'Clipboard Sample Paper',
          'authors': 'Alex Smith',
          'year': 2024,
          'venue': 'Journal of Tests',
          'link': 'https://doi.org/10.1234/clip',
        }),
      );
      await settle(t);
      await t.tap(find.text('Clipboard Sample Paper'));
      await settle(t);
      await t.tap(find.byTooltip('Copy BibTeX'));
      await settle(t);
      expect(copied, contains('@article{smith2024clipboard,'));
      expect(copied, contains('doi = {10.1234/clip}'));
      await done(t, db);
    });

    testWidgets('new screens fit at 2x text on 320x568 without overflow', (t) async {
      final db = await pumpPage(t, _smallLargeText, () => ResearchSectionPage(section: papersSection), demo: false);
      await t.runAsync(
        () => db.saveResearch('papers', {'title': 'Compact Screen Test Paper', 'authors': 'Alex Smith', 'year': 2024}),
      );
      await settle(t);
      expect(t.takeException(), isNull);

      await t.tap(find.byTooltip('Import BibTeX'));
      await settle(t);
      expect(t.takeException(), isNull);
      await t.scrollUntilVisible(field('Paste BibTeX'), 150, scrollable: find.byType(Scrollable).first);
      await t.enterText(field('Paste BibTeX'), '@article{k, title={Sample}, year={2025}}');
      await t.ensureVisible(find.text('Preview'));
      await t.tap(find.text('Preview'));
      await settle(t);
      expect(t.takeException(), isNull);
      expect(find.text('New papers', skipOffstage: false), findsOneWidget);

      await t.pageBack();
      await settle(t);
      await t.tap(find.text('Compact Screen Test Paper'));
      await settle(t);
      expect(t.takeException(), isNull);
      await done(t, db);
    });
  });
}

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
import 'package:hub/apps/research/paper_bibtex_ui.dart';
import 'package:hub/apps/research/paper_doi.dart';
import 'package:hub/apps/research/research_page.dart';
import 'package:hub/apps/research/research_schema.dart';
import 'package:hub/apps/research/research_store.dart';
import 'package:hub/core/db/database.dart';

import 'calendar_test.dart' show background;
import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);
const _smallLargeText = (Size(320, 568), false, 2.0);

void main() {
  group('DOI normalization', () {
    test('handles bare, doi:, links, surrounding text, query/fragment, trailing dot and encoding', () {
      expect(normalizeDoi('10.1234/example.56'), '10.1234/example.56');
      expect(normalizeDoi('doi:10.1234/example.56'), '10.1234/example.56');
      expect(normalizeDoi('DOI: 10.1234/example.56'), '10.1234/example.56');
      expect(normalizeDoi('http://doi.org/10.1234/example.56'), '10.1234/example.56');
      expect(normalizeDoi('https://doi.org/10.1234/example.56'), '10.1234/example.56');
      expect(normalizeDoi('https://dx.doi.org/10.1234/example.56'), '10.1234/example.56');
      expect(normalizeDoi('https://doi.org/10.1234/example.56.'), '10.1234/example.56');
      expect(normalizeDoi('10.1234/example.56.,;'), '10.1234/example.56');
      expect(normalizeDoi('https://doi.org/10.1234%2Fexample.56'), '10.1234/example.56');
      expect(normalizeDoi('<https://doi.org/10.1234/example.56>'), '10.1234/example.56');
      expect(normalizeDoi('See https://doi.org/10.1234/example.56?utm=1#top for details'), '10.1234/example.56');
      expect(normalizeDoi('https://doi.org/10.1234%2Fabc%3Fkeep?drop=1#frag'), '10.1234/abc?keep');
      expect(normalizeDoi('not a doi'), isNull);
      expect(normalizeDoi('https://example.org/paper'), isNull);
      expect(normalizeDoi(''), isNull);
    });

    test('preserves old SICI DOIs with balanced angle brackets and opens via paperLink', () {
      const sici = '10.1002/(SICI)1097-0258(19980815/30)17:15/16<1661::AID-SIM968>3.0.CO;2-2';
      expect(normalizeDoi(sici), sici);
      expect(normalizeDoi('<https://doi.org/$sici>'), sici);
      final uri = paperLink(doiUrl(sici));
      expect(uri, isNotNull);
      expect(uri!.host, 'doi.org');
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

  group('BibTeX escaping, maths, and LaTeX commands', () {
    test('escapes literal braces with textbraceleft/right, percent-encodes url braces, keeps balanced maths', () {
      const title = r'Sets {A} and maths $\sigma_y = 20$ plus $50 lone';
      final bib = paperFieldsToBibtex({'title': title, 'year': 2024, 'link': 'https://example.org/item/{id}'});
      expect(bib, contains(r'\textbraceleft{}A\textbraceright{}'));
      expect(bib, contains(r'$\sigma_y = 20$'));
      expect(bib, contains(r'\$50 lone'));
      expect(bib, contains('url = {https://example.org/item/%7Bid%7D}'));

      final parsed = parseBibtex(bib);
      expect(parsed.entries.single.title, title);
    });

    test('protects omega, lambda, cdot, vec, ce and sigma commands on import', () {
      const bib = r'''
@article{phys2024,
  title = {Tests of \omega, \lambda, \cdot, \vec{x}, \ce{TiO2} and $\sigma_y$},
  author = {S{\o}ren {\AA}ngstr{\"o}m and J. \v{S}imek and M. Fran\c{c}ois},
  year = 2024
}
''';
      final e = parseBibtex(bib).entries.single;
      expect(e.title, contains('ω'));
      expect(e.title, contains('λ'));
      expect(e.title, contains('·'));
      expect(e.title, isNot(contains('ømega')));
      expect(e.title, isNot(contains('łambda')));
      expect(e.title, contains('vec'));
      expect(e.title, contains('TiO2'));
      // Maths stays as it was written, so it still works in the thesis.
      expect(e.title, r'Tests of ω, λ, ·, \vec{x}, TiO2 and $\sigma_y$');
      expect(e.fields['authors'], 'Søren Ångström, J. Šimek, M. François');
    });
  });

  group('BibTeX authors round trip', () {
    test('handles 1, 2, 5 authors, Smith J., Last First, von Last Jr First, and organisations', () {
      // 1 author
      final one = paperFieldsToBibtex({'title': 'One', 'authors': 'Alex Smith', 'year': 2024});
      expect(parseBibtex(one).entries.single.fields['authors'], 'Alex Smith');

      // Hand-typed "Smith, J." stays one person
      final hand = paperFieldsToBibtex({'title': 'Hand', 'authors': 'Smith, J.', 'year': 2024});
      expect(hand, contains('author = {Smith, J.}'));
      expect(hand, isNot(contains(' and ')));

      // 2 authors
      final two = paperFieldsToBibtex({'title': 'Two', 'authors': 'Alex Smith, Maria Jones', 'year': 2024});
      expect(parseBibtex(two).entries.single.fields['authors'], 'Alex Smith, Maria Jones');

      // 5 authors
      const fiveNames = 'Alex Smith, Maria Jones, Nikos Papas, René Müller, Elena Rossi';
      final five = paperFieldsToBibtex({'title': 'Five', 'authors': fiveNames, 'year': 2024});
      expect(parseBibtex(five).entries.single.fields['authors'], fiveNames);

      // Organisation holding " and " stays wrapped in braces and intact
      const org = 'Society for Materials and Testing';
      final orgBib = paperFieldsToBibtex({'title': 'Org', 'authors': org, 'year': 2024});
      expect(orgBib, contains('author = {{Society for Materials and Testing}}'));
      expect(parseBibtex(orgBib).entries.single.fields['authors'], org);

      // Import Last, First and von Last, Jr, First
      const commaBib = '''
@article{comma2024,
  title = {Comma Names},
  author = {Smith, Alice and von Neumann, Jr, John and {Example, Inc.}},
  year = 2024
}
''';
      final parsed = parseBibtex(commaBib).entries.single.fields['authors'];
      expect(parsed, 'Alice Smith; John von Neumann, Jr; Example, Inc.');
    });
  });

  group('names and titles as people type them', () {
    String authors(String typed) =>
        RegExp(r'author = \{(.*)\},')
            .firstMatch(paperFieldsToBibtex({'title': 'T', 'authors': typed, 'year': 2024}))![1]!;

    test('every usual way to write a list of authors gives the same people', () {
      for (final (typed, bib) in const [
        ('A. Smith, B. Jones and C. Lee', 'A. Smith and B. Jones and C. Lee'),
        ('A. Smith, B. Jones, and C. Lee', 'A. Smith and B. Jones and C. Lee'),
        ('A. Smith & B. Jones', 'A. Smith and B. Jones'),
        ('Smith and Jones', 'Smith and Jones'),
        ('Smith J, Jones B', 'Smith J and Jones B'),
        ('Smith, J., Jones, B.', 'Smith, J. and Jones, B.'),
        ('Smith, J.; Jones, Bob', 'Smith, J. and Jones, Bob'),
        ('van der Berg, A.B.', 'van der Berg, A.B.'),
        ('Plato, Aristotle', 'Plato and Aristotle'),
        ('A. Smith et al.', 'A. Smith and others'),
        ('Γ. Παπαδόπουλος, Å. Ångström', 'Γ. Παπαδόπουλος and Å. Ångström'),
        ('A. Smith; Example, Inc.', 'A. Smith and {Example, Inc.}'),
        ('{CERN and Partners}, A. Smith', '{CERN and Partners} and A. Smith'),
      ]) {
        expect(authors(typed), bib, reason: typed);
      }
    });

    test('an organisation comes back as one, with others beside it', () {
      const bib = '@misc{x, title={T}, author={{CERN and Partners} and Smith, Alice and others}}';
      final read = parseBibtex(bib).entries.single.fields['authors'];
      expect(read, '{CERN and Partners}, Alice Smith, et al.');
      expect(authors('$read'), '{CERN and Partners} and Alice Smith and others');
    });

    test('the key takes the surname', () {
      String key(String a) => makeBibtexKey({'title': 'Creep', 'authors': a, 'year': 2024});
      for (final a in ['J. Smith', 'Smith J', 'Smith, J.', 'Smith, J., Jones, B.', 'Smith et al.']) {
        expect(key(a), 'smith2024creep', reason: a);
      }
    });

    test('money is not maths, and maths keeps its commands', () {
      expect(escapeBibtex(r'from $5 and $10 per kg'), r'from \$5 and \$10 per kg');
      expect(escapeBibtex(r'$5-$10'), r'\$5-\$10');
      expect(escapeBibtex(r'$\frac{a}{b}$ & more'), r'$\frac{a}{b}$ \& more');
      expect(escapeBibtex(r'$a}$'), r'\$a\textbraceright{}\$');
    });

    test('formatting goes, other commands stay readable', () {
      const bib = r'@misc{x, title={{Effect of $\lambda$ and \ce{TiO2} on \emph{creep} and \foo{bar}}}}';
      expect(parseBibtex(bib).entries.single.title, r'Effect of $\lambda$ and TiO2 on creep and \foo{bar}');
    });

    test('a link to a page or PDF of the publisher gives the DOI alone', () {
      expect(
        normalizeDoi('https://link.springer.com/content/pdf/10.1007/s11661-020-05700-1.pdf'),
        '10.1007/s11661-020-05700-1',
      );
      expect(normalizeDoi('https://example.org/doi/10.1002/adma.2020/full'), '10.1002/adma.2020');
      expect(normalizeDoi('https://doi.org/10.1000/full'), '10.1000/full');
    });
  });

  group('BibTeX stable keys and parsing robustness', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('keys stay stable across sort order, status, and importance using createdAt and gid', () async {
      final id1 = await db.saveResearch('papers', {
        'title': 'Stress in glass',
        'authors': 'Alex Smith',
        'year': 2024,
        'importance': 'Background',
        'status': 'To read',
      });
      await db.customStatement('UPDATE research_items SET created_at = 1000, gid = ? WHERE id = ?', ['gid-aaa', id1]);
      final id2 = await db.saveResearch('papers', {
        'title': 'Stress in alloys',
        'authors': 'Alex Smith',
        'year': 2024,
        'importance': 'Key',
        'status': 'Cited',
      });
      await db.customStatement('UPDATE research_items SET created_at = 2000, gid = ? WHERE id = ?', ['gid-bbb', id2]);

      final papers = await db.watchResearch('papers').first;
      final gids = await loadPaperGidsForBibtex(db);
      final keysForward = stableBibtexKeys(papers, gids: gids);
      final keysReversed = stableBibtexKeys(papers.reversed, gids: gids);

      expect(keysForward[id1], 'smith2024stress');
      expect(keysForward[id2], startsWith('smith2024stress_'));
      expect(keysReversed, keysForward);

      // Changing status/importance does not swap keys.
      final single = paperToBibtex(papers.last, allPapers: papers, gids: gids);
      expect(single, contains('@misc{${keysForward[papers.last.id]},'));
    });

    test('exports article, inproceedings, misc, round-trips to zero new papers', () async {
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
      final gids = await loadPaperGidsForBibtex(db);
      final bib = exportPapersToBibtex(papers, gids: gids);

      expect(bib, contains('@article{'));
      expect(bib, contains('@inproceedings{'));
      expect(bib, contains('@misc{'));
      expect(bib, contains('α-alloys'));
      expect(bib, contains('Παπαδόπουλος'));
      expect(bib, contains('doi = {10.1234/one}'));
      expect(bib, contains('url = {https://example.org/preprint?a=1&b=2}'));

      final preview = previewBibtexImport(bib, papers);
      expect(preview.newEntries, isEmpty);
      expect(preview.duplicateCount, 3);
      expect(preview.skippedCount, 0);
    });

    test('expands @string, strips BOM, recovers after unclosed entry, handles quotes inside braces', () {
      const bib =
          '\uFEFF'
          '@string{jex = "Journal of Example"}\n'
          '@comment{ignored}\n'
          '@article{broken_entry,\n'
          '  title = {Never closed\n'
          '@article{after_broken,\n'
          '  title = {He said "hello" in {braces}},\n'
          '  author = "Alice Doe",\n'
          '  journal = {Proc. } # jex,\n'
          '  year = 2025\n'
          '}\n';
      final parsed = parseBibtex(bib);
      expect(parsed.skipped, 1);
      expect(parsed.entries, hasLength(1));
      final e = parsed.entries.single;
      expect(e.citeKey, 'after_broken');
      expect(e.title, 'He said "hello" in braces');
      expect(e.fields['venue'], 'Proc. Journal of Example');
    });

    test('decodeBibtexBytes falls back to Latin-1 on invalid UTF-8 bytes', () {
      final bytes = Uint8List.fromList([0x4D, 0xFC, 0x6C, 0x6C, 0x65, 0x72]); // "Müller" in Latin-1
      expect(decodeBibtexBytes(bytes), 'Müller');
    });

    test('matches Cyrillic titles and DOI vs non-DOI with same title and year', () async {
      await db.saveResearch('papers', {'title': 'Механика стекла', 'year': 2024});
      final existing = await db.watchResearch('papers').first;
      const bib = '''
@article{cyr2024,
  title = {Механика стекла!},
  year = 2024,
  doi = {10.1234/cyr}
}
''';
      final preview = previewBibtexImport(bib, existing);
      expect(preview.newEntries, isEmpty);
      expect(preview.duplicateCount, 1);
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
      expect(calls, 0);

      await t.tap(find.text('Look up'));
      await settle(t);
      expect(calls, 1);
      expect(t.widget<TextField>(field('Title')).controller!.text, 'My typed title');
      expect(t.widget<TextField>(field('Authors')).controller!.text, 'Alex Example');
      expect(t.widget<TextField>(field('Year')).controller!.text, '2026');
      expect(t.widget<TextField>(field('Journal / venue')).controller!.text, 'Sample Journal');
      expect(t.widget<TextField>(field('Link or DOI (https://…)')).controller!.text, 'https://doi.org/10.1234/fill');
      await done(t, db);
    });

    testWidgets('duplicate DOI warns, asks before discarding typed new paper, and deletes background draft', (t) async {
      final db = await pumpPage(t, _phone, () => ResearchEditor(section: papersSection), demo: false);
      await t.runAsync(
        () => db.saveResearch('papers', {
          'title': 'Already saved paper',
          'authors': 'Alex Example',
          'link': 'https://doi.org/10.1234/Dup.1',
        }),
      );
      await settle(t);

      // Typing in a new paper + background save + Open existing -> Discard removes the draft.
      await t.enterText(field('Title'), 'My draft title');
      background(t);
      await settle(t);
      await t.enterText(field('DOI or doi.org link'), 'doi:10.1234/dup.1.');
      await t.tap(find.text('Look up'));
      await settle(t);
      expect(find.text('This paper is already in your list.'), findsOneWidget);

      await t.tap(find.text('Open existing'));
      await settle(t);
      expect(find.text('Leave this new paper?'), findsOneWidget);
      await t.tap(find.text('Keep editing'));
      await settle(t);
      expect(t.widget<TextField>(field('Title')).controller!.text, 'My draft title');

      await t.tap(find.text('Open existing'));
      await settle(t);
      await t.tap(find.text('Discard'));
      await settle(t);
      expect(t.widget<TextField>(field('Title')).controller!.text, 'Already saved paper');
      final all = (await t.runAsync(() => db.watchResearch('papers').first))!;
      expect(all.map((r) => r.title), ['Already saved paper']);
      await done(t, db);
    });

    testWidgets('Open existing on clean new paper leaves without dialog', (t) async {
      final db = await pumpPage(t, _phone, () => ResearchEditor(section: papersSection), demo: false);
      await t.runAsync(
        () => db.saveResearch('papers', {'title': 'Existing target', 'link': 'https://doi.org/10.1234/clean'}),
      );
      await settle(t);

      await t.enterText(field('DOI or doi.org link'), '10.1234/clean');
      await t.tap(find.text('Look up'));
      await settle(t);
      await t.tap(find.text('Open existing'));
      await settle(t);
      expect(find.text('Leave this new paper?'), findsNothing);
      expect(t.widget<TextField>(field('Title')).controller!.text, 'Existing target');
      await done(t, db);
    });

    testWidgets('background-saved self is skipped by duplicate DOI check', (t) async {
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'message': {
              'DOI': '10.1234/self-check',
              'title': ['Self Saved Paper'],
              'author': [
                {'given': 'Alex', 'family': 'Smith'},
              ],
            },
          }),
          200,
        ),
      );
      final db = await pumpPage(
        t,
        _phone,
        () => ResearchEditor(section: papersSection, crossrefClient: client),
        demo: false,
      );
      await t.enterText(field('Title'), 'Self Saved Paper');
      await t.enterText(field('Link or DOI (https://…)'), 'https://doi.org/10.1234/self-check');
      background(t);
      await settle(t);

      // The row is now in the DB, saved by the editor itself in the background.
      expect((await t.runAsync(() => db.watchResearch('papers').first))!, hasLength(1));

      await t.enterText(field('DOI or doi.org link'), '10.1234/self-check');
      await t.tap(find.text('Look up'));
      await settle(t);
      expect(find.text('This paper is already in your list.'), findsNothing);
      expect(t.widget<TextField>(field('Authors')).controller!.text, 'Alex Smith');
      await done(t, db);
    });

    testWidgets('BibTeX import preview works for files over 200 KB via Isolate.run', (t) async {
      final db = await pumpPage(t, _phone, () => const BibtexImportPage(), demo: false);
      final buf = StringBuffer();
      for (var i = 0; i < 1600; i++) {
        buf.writeln(
          '@article{big$i,\n'
          '  title = {Large sample paper number $i with extra description words to cross two hundred kilobytes},\n'
          '  author = {Alex Smith},\n'
          '  year = {2025}\n'
          '}\n',
        );
      }
      final bigBib = buf.toString();
      expect(bigBib.length, greaterThan(200 * 1024));

      await t.enterText(field('Paste BibTeX'), bigBib);
      await t.tap(find.text('Preview'));
      // Real Isolate.run executes outside fake async timer ticks.
      for (var i = 0; i < 20; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await t.pump();
        if (find.text('New papers').evaluate().isNotEmpty) break;
      }
      expect(find.text('New papers'), findsOneWidget);
      expect(find.text('1600'), findsOneWidget);
      await done(t, db);
    });

    test('parses quotes inside braces and braces inside quotes without losing following entries', () {
      const bib = '''
@article{wafer2025,
  title = {A 5" wafer study},
  year = 2025
}
@article{nestedq2025,
  title = "a {"b"} value",
  year = 2025
}
@article{after2025,
  title = {Still read after both},
  year = 2025
}
''';
      final parsed = parseBibtex(bib);
      expect(parsed.skipped, 0);
      expect(parsed.entries.map((e) => e.citeKey), ['wafer2025', 'nestedq2025', 'after2025']);
      expect(parsed.entries[0].title, 'A 5" wafer study');
      expect(parsed.entries[1].title, 'a "b" value');
    });

    test('Example, Inc. and Smith, Jr. alone stay one organisation or person', () {
      expect(splitPaperAuthors('Example, Inc.'), ['Example, Inc.']);
      expect(splitPaperAuthors('Smith, Jr.'), ['Smith, Jr.']);
      expect(authorsToBibtex('Example, Inc.'), '{Example, Inc.}');
    });

    test('a key given while the form is open is not lost when the form is saved', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final id = await db.saveResearch('papers', {'title': 'Creep', 'authors': 'J. Smith', 'year': 2024});
      final before = await db.watchResearch('papers').first;
      final form = researchFields(before.single);
      // An edit that comes in after the list was read is kept as well.
      await db.saveResearch('papers', {...form, 'notes': 'typed meanwhile'}, id: id);
      final key = (await ensureCiteKeys(db, papers: before))[id];
      expect(key, 'smith2024creep');
      expect(researchFields((await db.watchResearch('papers').first).single)['notes'], 'typed meanwhile');
      await db.saveResearch('papers', {...form, 'title': 'Fatigue'}, id: id);
      expect((await ensureCiteKeys(db))[id], key);
      await db.close();
    });

    testWidgets('persists citeKey without changing updatedAt, resolves two-device conflicts, survives edits and Undo', (
      t,
    ) async {
      final db = await pumpPage(t, _phone, () => ResearchSectionPage(section: papersSection), demo: false);
      final id1 = (await t.runAsync(
        () => db.saveResearch('papers', {
          'title': 'First Paper',
          'authors': 'Alex Smith',
          'year': 2024,
          'citeKey': 'shared2024key',
        }),
      ))!;
      final id2 = (await t.runAsync(
        () => db.saveResearch('papers', {
          'title': 'Second Paper',
          'authors': 'Alex Smith',
          'year': 2024,
          'citeKey': 'shared2024key',
        }),
      ))!;
      await t.runAsync(() async {
        await db.customStatement(
          'UPDATE research_items SET created_at = 1000, updated_at = 5000, gid = ? WHERE id = ?',
          ['g1', id1],
        );
        await db.customStatement(
          'UPDATE research_items SET created_at = 2000, updated_at = 6000, gid = ? WHERE id = ?',
          ['g2', id2],
        );
      });

      final keys = (await t.runAsync(() => ensureCiteKeys(db)))!;
      expect(keys[id1], 'shared2024key');
      expect(keys[id2], isNot('shared2024key'));

      final rowsAfter = (await t.runAsync(() => db.select(db.researchItems).get()))!;
      final r1 = rowsAfter.firstWhere((r) => r.id == id1);
      final r2 = rowsAfter.firstWhere((r) => r.id == id2);
      expect(r1.updatedAt.millisecondsSinceEpoch, 5000 * 1000);
      expect(r2.updatedAt.millisecondsSinceEpoch, 6000 * 1000);
      expect(researchFields(r2)['citeKey'], keys[id2]);

      // Undo still removes an imported row even after citeKey is stored on it.
      await settle(t);
      await t.tap(find.byTooltip('More'));
      await settle(t);
      await t.tap(find.text('Import BibTeX'));
      await settle(t);
      await t.enterText(field('Paste BibTeX'), '@article{keepme2026, title={Imported Key Paper}, year={2026}}');
      await t.tap(find.text('Preview'));
      await settle(t);
      await t.ensureVisible(find.text('Import 1 paper'));
      await t.tap(find.text('Import 1 paper'));
      await settle(t);

      // Store citeKey on the newly imported row without editing its title/content.
      await t.runAsync(() async {
        final imported = (await db.watchResearch('papers').first).firstWhere((r) => r.title == 'Imported Key Paper');
        final data = (jsonDecode(imported.data) as Map).cast<String, dynamic>()..['citeKey'] = 'keepme2026_new';
        await db.customStatement('UPDATE research_items SET data = ? WHERE id = ?', [jsonEncode(data), imported.id]);
      });
      await t.tap(find.text('Undo'));
      await settle(t);
      final titles = (await t.runAsync(() => db.watchResearch('papers').first))!.map((r) => r.title).toList();
      expect(titles, isNot(contains('Imported Key Paper')));
      await done(t, db);
    });

    test('import transaction rolls back cleanly when an insert fails halfway', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await expectLater(
        db.transaction(() async {
          await db.saveResearch('papers', {'title': 'Should Roll Back'});
          throw StateError('boom halfway');
        }),
        throwsStateError,
      );
      expect(await db.watchResearch('papers').first, isEmpty);
    });

    testWidgets('copy BibTeX on empty form says Nothing to copy yet and writes nothing', (t) async {
      var called = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') called = true;
          return null;
        },
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final db = await pumpPage(t, _phone, () => ResearchEditor(section: papersSection), demo: false);
      await t.tap(find.byTooltip('Copy BibTeX'));
      await settle(t);
      expect(called, isFalse);
      expect(find.text('Nothing to copy yet'), findsOneWidget);
      await done(t, db);
    });

    testWidgets('More menu imports BibTeX and Undo keeps rows edited since import', (t) async {
      final db = await pumpPage(t, _phone, () => ResearchSectionPage(section: papersSection), demo: false);
      await t.runAsync(
        () =>
            db.saveResearch('papers', {'title': 'Existing One', 'year': 2024, 'link': 'https://doi.org/10.1234/exist'}),
      );
      await settle(t);

      await t.tap(find.byTooltip('More'));
      await settle(t);
      await t.tap(find.text('Import BibTeX'));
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

      await t.ensureVisible(find.text('Import 2 papers'));
      await t.tap(find.text('Import 2 papers'));
      await settle(t);

      var rows = (await t.runAsync(() => db.watchResearch('papers').first))!;
      expect(rows, hasLength(3));

      // Edit one imported row before tapping Undo: Undo must keep it and say so.
      final firstNew = rows.firstWhere((r) => r.title == 'Brand New Paper One');
      await t.runAsync(
        () => db.saveResearch('papers', {...researchFields(firstNew), 'title': 'Edited New'}, id: firstNew.id),
      );
      await t.pump();

      await t.tap(find.text('Undo'));
      await settle(t);
      rows = (await t.runAsync(() => db.watchResearch('papers').first))!;
      expect(rows.map((r) => r.title), containsAll(['Existing One', 'Edited New']));
      expect(rows.map((r) => r.title), isNot(contains('Brand New Paper Two')));
      expect(find.textContaining('kept 1 edited since import'), findsOneWidget);
      await done(t, db);
    });

    testWidgets('copy BibTeX uses current unsaved form text', (t) async {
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

      final db = await pumpPage(t, _phone, () => ResearchEditor(section: papersSection), demo: false);
      await t.enterText(field('Title'), 'Unsaved Live Title');
      await t.enterText(field('Authors'), 'Alex Smith');
      await t.enterText(field('Year'), '2026');
      await t.tap(find.byTooltip('Copy BibTeX'));
      await settle(t);
      expect(copied, contains('Unsaved Live Title'));
      expect(copied, contains('@misc{smith2026unsaved,'));
      background(t);
      await done(t, db);
    });

    testWidgets('new screens fit at 2x text on 320x568 without overflow', (t) async {
      final db = await pumpPage(t, _smallLargeText, () => ResearchSectionPage(section: papersSection), demo: false);
      await t.runAsync(
        () => db.saveResearch('papers', {'title': 'Compact Screen Test Paper', 'authors': 'Alex Smith', 'year': 2024}),
      );
      await settle(t);
      expect(t.takeException(), isNull);

      await t.tap(find.byTooltip('More'));
      await settle(t);
      await t.tap(find.text('Import BibTeX'));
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

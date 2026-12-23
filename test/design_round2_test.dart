import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/clock/clock_page.dart';
import 'package:hub/apps/convert/convert_page.dart';
import 'package:hub/apps/news/news_page.dart';
import 'package:hub/apps/wallet/wallet_page.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/theme.dart';
import 'package:hub/core/widgets.dart';

import '../screenshots/screenshots_test.dart' show loadFonts;
import 'flows_test.dart' show configName, done, pumpPage, scrollThrough;

const _desktopConfigs = [(Size(1280, 800), false, 1.0), (Size(1280, 800), true, 1.0)];

void main() {
  personalEdition = false;
  setUpAll(loadFonts);

  group('wide-screen desktop smoke tests', () {
    final pages = <String, Widget Function()>{
      'wallet': () => const WalletPage(),
      'news': () => const NewsPage(),
      'convert': () => const ConvertPage(),
      'clock': () => const ClockPage(),
    };

    for (final c in _desktopConfigs) {
      for (final e in pages.entries) {
        testWidgets('${e.key} ${configName(c)}', (t) async {
          final db = await pumpPage(t, c, e.value);
          await scrollThrough(t);
          expect(t.takeException(), isNull);
          await done(t, db);
        });
      }
    }
  });

  test('lib/apps/ai/ and lib/apps/spaces/ contain no BoxShadow drop shadows', () {
    for (final dirPath in ['lib/apps/ai', 'lib/apps/spaces']) {
      final dir = Directory(dirPath);
      expect(dir.existsSync(), isTrue, reason: '$dirPath should exist');
      final files = dir.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')).toList();
      expect(files, isNotEmpty, reason: '$dirPath should contain Dart files');
      final violations = <String>[];
      for (final file in files) {
        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trim();
          if (trimmed.startsWith('//')) continue;
          if (trimmed.contains('BoxShadow(')) {
            violations.add('${file.path}:${i + 1}: $trimmed');
          }
        }
      }
      expect(
        violations,
        isEmpty,
        reason: 'Found forbidden BoxShadow( drop shadows in $dirPath:\n${violations.join('\n')}',
      );
    }
  });

  group('Skeleton', () {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      testWidgets('renders cleanly in ${brightness.name} mode', (t) async {
        await t.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            darkTheme: buildTheme(Brightness.dark),
            themeMode: brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
            home: const Scaffold(body: Column(children: [Skeleton(), Skeleton(lines: 2, leading: false)])),
          ),
        );
        await t.pump(const Duration(milliseconds: 300));
        await t.pump(const Duration(milliseconds: 600));
        expect(find.byType(Skeleton), findsNWidgets(2));
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      });
    }

    testWidgets('respects disableAnimations / reduced motion', (t) async {
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: const Scaffold(body: Skeleton()),
            ),
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 300));
      // With reduced motion, no repeating shimmer/pulse animation runs, so pumpAndSettle completes.
      await t.pumpAndSettle();
      expect(find.byType(Skeleton), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  });
}

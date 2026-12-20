// Screen readers need a name for every button that only shows an icon. This scans the app's source so a new
// icon-only button without a tooltip fails here, and checks that charts say what they show.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every icon-only button has a tooltip', () {
    final missing = <String>[];
    final call = RegExp(r'\bIconButton(?:\.\w+)?\(');
    for (final f in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final s = f.readAsStringSync();
      for (final m in call.allMatches(s)) {
        var i = m.end, depth = 1;
        while (depth > 0 && i < s.length) {
          depth += (s[i] == '(' ? 1 : 0) - (s[i] == ')' ? 1 : 0);
          i++;
        }
        final body = s.substring(m.start, i);
        // IconButton.styleFrom(...) only describes a look.
        if (m.group(0)!.contains('styleFrom')) continue;
        if (!body.contains('tooltip:')) {
          missing.add('${f.path}:${s.substring(0, m.start).split('\n').length}');
        }
      }
    }
    expect(missing, isEmpty, reason: 'Add a tooltip to: ${missing.join(', ')}');
  });

  test('every chart drawn with CustomPaint is described for screen readers', () {
    final missing = <String>[];
    // Decorative drawings that need no description.
    const decorative = {'lib/core/ember_mascot.dart'};
    for (final f in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      if (decorative.contains(f.path.replaceAll(r'\', '/'))) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (!lines[i].contains('CustomPaint(')) continue;
        final before = lines.sublist(i - 30 < 0 ? 0 : i - 30, i + 1).join('\n');
        final after = lines.sublist(i, i + 10 > lines.length ? lines.length : i + 10).join('\n');
        if (!before.contains('Semantics(') &&
            !before.contains('ExcludeSemantics(') &&
            !after.contains('semanticsBuilder')) {
          missing.add('${f.path}:${i + 1}');
        }
      }
    }
    expect(missing, isEmpty, reason: 'Describe these charts with Semantics: ${missing.join(', ')}');
  });
}

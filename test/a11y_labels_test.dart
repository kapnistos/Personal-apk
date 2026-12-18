import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The text of the call that starts at [start] (just after its opening bracket), up to its closing bracket.
String _call(String s, int start) {
  var depth = 1;
  var i = start;
  while (depth > 0 && i < s.length) {
    final c = s[i];
    if (c == '(') depth++;
    if (c == ')') depth--;
    i++;
  }
  return s.substring(start, i);
}

void main() {
  test('every icon button says what it does, for screen readers and on a long press', () {
    final missing = <String>[];
    final button = RegExp(r'\bIconButton(\.filled|\.outlined|\.filledTonal)?\(');
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final s = f.readAsStringSync();
      for (final m in button.allMatches(s)) {
        if (!_call(s, m.end).contains('tooltip')) {
          missing.add('${f.path}:${'\n'.allMatches(s.substring(0, m.start)).length + 1}');
        }
      }
    }
    expect(missing, isEmpty, reason: 'Give these IconButtons a tooltip');
  });
}

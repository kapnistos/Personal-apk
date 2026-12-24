// Finding notes, and typing in long ones.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/notes/notes_page.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);

void main() {
  testWidgets('search ignores accents and word order, and shows the line it found', (t) async {
    final db = await pumpPage(t, _phone, () => const NotesPage(), demo: false);
    final long = [for (var i = 0; i < 30; i++) 'Line $i', 'Ψώνια στο Café Zürich', 'After'].join('\n');
    await t.runAsync(() => db.saveNote(title: 'Trip', body: long));
    await settle(t);
    expect(find.text('Line 0'), findsOneWidget);
    for (final q in ['ψωνια', 'zurich cafe', 'ΚΑΦΕ']) {
      await t.enterText(find.byType(TextField), q);
      await t.pump();
      expect(find.text('Trip'), q == 'ΚΑΦΕ' ? findsNothing : findsOneWidget, reason: q);
      if (q != 'ΚΑΦΕ') expect(find.text('Ψώνια στο Café Zürich'), findsOneWidget, reason: q);
    }
    await done(t, db);
  });

  test('a note is found when every word is in it', () {
    expect(findInNote('trip\nline\npack socks', ['pack', 'trip']), 0);
    expect(findInNote('trip\nline\npack socks', ['pack', 'socks']), 1);
    expect(findInNote('trip\nline', ['trip', 'socks']), isNull);
  });

  testWidgets('a letter in a long note does not redraw the page, and the count follows', (t) async {
    final db = await pumpPage(t, _phone, () => const NoteEditor(), demo: false);
    final body = find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Start writing');
    final text = List.filled(2000, 'word').join(' ');
    await t.enterText(body, text);
    await t.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('2000 words'), findsOneWidget);
    final before = t.widget<TextField>(body);
    await t.enterText(body, '$text more');
    await t.pump();
    expect(identical(t.widget<TextField>(body), before), isTrue);
    await t.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('2001 words'), findsOneWidget);
    await settle(t);
    await done(t, db);
  });
}

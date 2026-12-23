import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/notes/note_stats.dart';
import 'package:hub/apps/notes/notes_page.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), false, 1.0);

void main() {
  group('computeNoteStats & formatNoteStats', () {
    test('empty or whitespace-only note returns zeros and empty string', () {
      expect(computeNoteStats('', ''), (words: 0, readMinutes: 0, checksDone: 0, checksTotal: 0));
      expect(formatNoteStats(computeNoteStats('', '')), '');
      expect(computeNoteStats('   ', '\n\t  \n'), (words: 0, readMinutes: 0, checksDone: 0, checksTotal: 0));
      expect(formatNoteStats(computeNoteStats('   ', '\n  ')), '');
    });

    test('singular word and 1 min read', () {
      final stats = computeNoteStats('', 'Hello');
      expect(stats, (words: 1, readMinutes: 1, checksDone: 0, checksTotal: 0));
      expect(formatNoteStats(stats), '1 word · 1 min read');
    });

    test('counts words across title and body and rounds reading time up at 200 wpm', () {
      final twoHundred = List.filled(200, 'word').join(' ');
      expect(computeNoteStats('', twoHundred).readMinutes, 1);

      final twoHundredOne = List.filled(201, 'word').join(' ');
      expect(computeNoteStats('', twoHundredOne), (words: 201, readMinutes: 2, checksDone: 0, checksTotal: 0));
      expect(formatNoteStats(computeNoteStats('', twoHundredOne)), '201 words · 2 min read');

      final withTitle = computeNoteStats('Trip plan', 'Pack passport and charger');
      expect(withTitle, (words: 6, readMinutes: 1, checksDone: 0, checksTotal: 0));
      expect(formatNoteStats(withTitle), '6 words · 1 min read');
    });

    test('counts checklist progress without counting checkbox syntax as words', () {
      const body = '- [x] Milk\n- [ ] Whole grain bread\n* [X] Coffee\n- [ ] Eggs';
      final stats = computeNoteStats('Groceries', body);
      expect(stats, (words: 7, readMinutes: 1, checksDone: 2, checksTotal: 4));
      expect(formatNoteStats(stats), '7 words · 1 min read · 2 of 4 done');
    });

    test('formats checklist-only empty item without word count', () {
      final stats = computeNoteStats('', '- [ ] ');
      expect(stats, (words: 0, readMinutes: 0, checksDone: 0, checksTotal: 1));
      expect(formatNoteStats(stats), '0 of 1 done');
    });
  });

  group('NoteEditor stats and copy action', () {
    final titleField = find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Title');
    final bodyField = find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Start writing');

    testWidgets('hides stats when new note is empty and updates live as user types', (t) async {
      final db = await pumpPage(t, _phone, () => const NoteEditor(), demo: false);

      expect(find.textContaining('word'), findsNothing);
      expect(find.textContaining('min read'), findsNothing);

      await t.enterText(titleField, 'Weekend');
      await t.pump();
      await t.enterText(bodyField, '- [x] Buy milk\n- [ ] Call Alex');
      await t.pump();

      expect(find.text('5 words · 1 min read · 1 of 2 done'), findsOneWidget);

      await t.pump(const Duration(seconds: 1));
      await settle(t);
      await done(t, db);
    });

    testWidgets('Copy note button copies title and body to clipboard and shows snackbar', (t) async {
      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      final db = await pumpPage(t, _phone, () => const NoteEditor(), demo: false);

      await t.enterText(titleField, 'Packing list');
      await t.pump();
      await t.enterText(bodyField, 'Passport and charger');
      await t.pump();

      final copyButton = find.byTooltip('Copy note');
      expect(copyButton, findsOneWidget);
      await t.tap(copyButton);
      await t.pump();

      expect(copiedText, 'Packing list\n\nPassport and charger');
      expect(find.text('Note copied'), findsOneWidget);

      await t.pump(const Duration(seconds: 1));
      await settle(t);
      await done(t, db);
    });
  });
}

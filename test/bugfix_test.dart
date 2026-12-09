// One test per bug fixed in the bug-hunt pass, so none of them comes back.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hub/apps/calendar/event_editor.dart';
import 'package:hub/apps/internships/internships_page.dart';
import 'package:hub/apps/notes/notes_page.dart';
import 'package:hub/apps/wallet/savings_page.dart';
import 'package:hub/apps/spaces/work_hours.dart';
import 'package:hub/apps/todo/todo_page.dart';
import 'package:hub/apps/wallet/insights.dart';
import 'package:hub/core/db/database.dart';
import 'package:hub/core/edition.dart';
import 'package:hub/core/format.dart';

import 'flows_test.dart' show done, pumpPage, settle;

const _phone = (Size(412, 915), true, 1.3);

void main() {
  personalEdition = false;

  testWidgets('todo editor keeps what was typed when the sheet is swiped away', (t) async {
    final db = await pumpPage(t, _phone, () => const TodoPage(), demo: false);
    await t.runAsync(() => db.addTodo('Call the bank'));
    await settle(t);
    await t.tap(find.text('Call the bank'));
    await settle(t);
    await t.enterText(find.widgetWithText(TextField, 'Details'), 'Ask about the card');
    // Tap the dimmed page above the sheet, as a swipe down would.
    await t.tapAt(const Offset(200, 40));
    await settle(t);
    final todo = (await t.runAsync(() => db.select(db.todos).getSingle()))!;
    expect(todo.details, 'Ask about the card');
    await done(t, db);
  });

  testWidgets('duplicating a task keeps its details', (t) async {
    final db = await pumpPage(t, _phone, () => const TodoPage(), demo: false);
    await t.runAsync(() => db.addTodo('Pack', details: 'Passport, charger'));
    await settle(t);
    await t.longPress(find.text('Pack'));
    await settle(t);
    await t.tap(find.text('Duplicate'));
    await settle(t);
    final all = (await t.runAsync(() => db.select(db.todos).get()))!;
    expect(all.length, 2);
    expect(all.every((x) => x.details == 'Passport, charger'), isTrue);
    await done(t, db);
  });

  testWidgets('Clear all asks before deleting completed tasks', (t) async {
    final db = await pumpPage(t, _phone, () => const TodoPage(), demo: false);
    final id = (await t.runAsync(() => db.addTodo('Old')))!;
    await settle(t);
    await t.runAsync(() => db.setTodoDone(id, true));
    await settle(t);
    await t.ensureVisible(find.text('Done'));
    await t.pump();
    await t.tap(find.text('Done'));
    await settle(t);
    await t.tap(find.text('Clear all'));
    await settle(t);
    await t.tap(find.text('Cancel'));
    await settle(t);
    expect((await t.runAsync(() => db.select(db.todos).get()))!.length, 1);
    await done(t, db);
  });

  testWidgets('event editor asks before discarding changes on back', (t) async {
    final db = await pumpPage(
      t,
      _phone,
      () => Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(onPressed: () => openEventEditor(context), child: const Text('open')),
          ),
        ),
      ),
      demo: false,
    );
    await t.tap(find.text('open'));
    await settle(t);
    await t.enterText(find.widgetWithText(TextField, 'Add title'), 'Dentist');
    await t.pump();
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    await nav.maybePop();
    await settle(t);
    expect(find.text('Discard changes?'), findsOneWidget);
    await t.tap(find.text('Keep editing'));
    await settle(t);
    expect(find.text('Dentist'), findsOneWidget);
    await t.tap(find.text('Save'));
    await settle(t);
    final events = (await t.runAsync(() => db.select(db.events).get()))!;
    expect(events.single.title, 'Dentist');
    expect(find.text('open'), findsOneWidget);
    await done(t, db);
  });

  test('Home money numbers come from the same plan as the Wallet hero', () {
    final now = DateTime(2026, 10, 10, 12);
    Entry e(int cents, DateTime d, EntryKind k) => Entry(
      currency: 'EUR',
      counterparty: '',
      source: 'manual',
      categoryLocked: false,
      id: d.day * 100 + cents % 97,
      date: d,
      amountCents: cents,
      kind: k,
      category: 'Food',
      note: '',
      account: '',
    );
    final entries = [
      e(5000, DateTime(2026, 10, 2), EntryKind.expense),
      e(95000, DateTime(2026, 10, 1), EntryKind.subscription),
      e(3000, DateTime(2026, 10, 20), EntryKind.expense), // Planned, not spent yet.
    ];
    final plan = monthSpendPlan(target: 180000, monthEntries: entries, subs: const [], now: now);
    expect(plan.spent, 100000);
    expect(plan.billsPaid, 95000);
    expect(spentSoFar(entries, now), 100000);
  });

  test('month hours for the dashboard match the Job page sums', () {
    final today = DateTime(2026, 10, 14); // A Wednesday.
    final days = [
      for (var d = 12; d <= 14; d++)
        WorkDay(day: AppDatabase.dayKey(DateTime(2026, 10, d)), status: 'work', hours: 9, note: ''),
    ];
    final s = monthHours(days, WorkSchedule.standard, today);
    expect(s.balance, 3);
    expect(hoursBalanceWords(s.balance), '+3 h overtime');
    expect(hoursBalanceWords(-2.5), '2.5 h owed');
    expect(addDays(today, 0), today);
  });

  Widget opener(void Function(BuildContext) open) => Builder(
    builder: (context) => Scaffold(
      body: Center(
        child: TextButton(onPressed: () => open(context), child: const Text('open')),
      ),
    ),
  );

  testWidgets('a savings goal whose deadline has passed opens the date picker', (t) async {
    final past = DateTime(2025, 3, 1);
    final goal = SavingsGoal(
      id: 1,
      name: 'Bike',
      targetCents: 50000,
      deadline: past,
      color: 0xFF1F7A5A,
      archived: false,
      createdAt: DateTime(2024),
      purpose: 'savings',
      icon: '',
      link: '',
      note: '',
    );
    final db = await pumpPage(t, _phone, () => opener((c) => editGoal(c, goal: goal)), demo: false);
    await t.tap(find.text('open'));
    await settle(t);
    await t.tap(find.textContaining('By 1 Mar 2025'));
    await settle(t);
    expect(t.takeException(), isNull);
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await done(t, db);
  });

  testWidgets('an application whose reminder has gone off opens the date picker', (t) async {
    final now = DateTime.now();
    final app = Application(
      id: 1,
      company: 'Acme',
      role: 'Intern',
      location: '',
      url: '',
      status: 'applied',
      deadline: DateTime(now.year - 3, 1, 5),
      remindAt: addDays(now, -10),
      appliedAt: null,
      notes: '',
      favourite: false,
      createdAt: now,
      updatedAt: now,
    );
    final db = await pumpPage(t, _phone, () => opener((c) => editApplication(c, application: app)), demo: false);
    await t.tap(find.text('open'));
    await settle(t);
    for (final chip in [find.textContaining('Deadline '), find.byIcon(Icons.notifications_none_rounded)]) {
      await t.ensureVisible(chip.first);
      await t.tap(chip.first);
      await settle(t);
      expect(t.takeException(), isNull);
      expect(find.byType(DatePickerDialog), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await settle(t);
    }
    await done(t, db);
  });

  testWidgets('swipe a task right to finish it, left to delete it, and undo brings it back', (t) async {
    final db = await pumpPage(t, (const Size(360, 740), false, 1.3), () => const TodoPage(), demo: false);
    await t.runAsync(() => db.addTodo('Swipe me'));
    await settle(t);
    await t.drag(find.text('Swipe me'), const Offset(300, 0));
    await settle(t);
    expect((await t.runAsync(() => db.select(db.todos).getSingle()))!.done, isTrue);
    await t.runAsync(() => db.addTodo('Delete me'));
    await settle(t);
    await t.drag(find.text('Delete me'), const Offset(-300, 0));
    await settle(t);
    expect((await t.runAsync(() => db.select(db.todos).get()))!.where((x) => x.title == 'Delete me'), isEmpty);
    // The Undo on screen is the delete's own straight away, not the "Done" one still fading out.
    expect(find.text('Task deleted'), findsOneWidget);
    expect(find.text('Done: Swipe me'), findsNothing);
    await t.pump(const Duration(milliseconds: 600));
    await t.tap(find.text('Undo'));
    await settle(t);
    expect((await t.runAsync(() => db.select(db.todos).get()))!.where((x) => x.title == 'Delete me').length, 1);
    await done(t, db);
  });

  testWidgets('the task editor survives its task leaving the list while it is open', (t) async {
    final db = await pumpPage(t, _phone, () => const TodoPage(), demo: false);
    final id = (await t.runAsync(() => db.addTodo('Call the bank')))!;
    await settle(t);
    await t.tap(find.text('Call the bank'));
    await settle(t);
    // Done somewhere else (a sync, the home widget): the row leaves the Open list under the sheet.
    await t.runAsync(() => db.setTodoDone(id, true));
    await settle(t);
    // Anything that builds the sheet again, as the keyboard opening does.
    t.platformDispatcher.textScaleFactorTestValue = 1.5;
    await settle(t);
    expect(t.takeException(), isNull);
    expect(find.widgetWithText(TextField, 'Details'), findsOneWidget);
    await done(t, db);
  });

  testWidgets('a reminder years ahead can still be changed', (t) async {
    final db = await pumpPage(t, _phone, () => const TodoPage(), demo: false);
    final far = DateTime(DateTime.now().year + 8, 3, 2, 9);
    await t.runAsync(() => db.addTodo('Renew passport', remindAt: far));
    await settle(t);
    await t.tap(find.text('Renew passport'));
    await settle(t);
    await t.tap(find.widgetWithIcon(InputChip, Icons.notifications_none_rounded));
    await settle(t);
    expect(t.takeException(), isNull);
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await settle(t);
    await done(t, db);
  });

  TextEditingController noteBody(WidgetTester t) => t
      .widget<TextField>(find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Start writing'))
      .controller!;

  testWidgets('the checklist button works with the cursor at the very start of a note', (t) async {
    final db = await pumpPage(t, _phone, () => const NotesPage(), demo: false);
    await t.runAsync(() => db.saveNote(title: 'Shop', body: '\nmilk'));
    await settle(t);
    await t.tap(find.text('Shop'));
    await settle(t);
    final body = noteBody(t);
    body.selection = const TextSelection.collapsed(offset: 0);
    await t.tap(find.byTooltip('Checklist item'));
    await t.pump();
    expect(t.takeException(), isNull);
    expect(body.text, '- [ ] \nmilk');
    await t.pageBack();
    await settle(t);
    await done(t, db);
  });

  testWidgets('Untick all items leaves a [x] outside the checklist alone', (t) async {
    final db = await pumpPage(t, _phone, () => const NotesPage(), demo: false);
    await t.runAsync(() => db.saveNote(title: 'Trip', body: '- [x] Tickets\nPress [x] to close the app'));
    await settle(t);
    await t.tap(find.text('Trip'));
    await settle(t);
    await t.tap(find.byType(PopupMenuButton<String>));
    await settle(t);
    await t.tap(find.text('Untick all items'));
    await settle(t);
    expect(noteBody(t).text, '- [ ] Tickets\nPress [x] to close the app');
    // The first change after opening redraws the page too, so the count is right at once.
    expect(find.textContaining('0 of 1 done'), findsOneWidget);
    await t.pageBack();
    await settle(t);
    await done(t, db);
  });

  testWidgets('an open note survives the screen edges changing, as when the phone turns', (t) async {
    final db = await pumpPage(t, _phone, () => const NotesPage(), demo: false);
    await t.runAsync(() => db.saveNote(title: 'Shop', body: 'milk'));
    await settle(t);
    await t.tap(find.text('Shop'));
    await settle(t);
    t.view.padding = const FakeViewPadding(bottom: 40);
    await settle(t);
    expect(t.takeException(), isNull);
    await t.enterText(find.widgetWithText(TextField, 'milk'), 'milk and eggs');
    await t.pageBack();
    await settle(t);
    final note = (await t.runAsync(() => db.select(db.notes).getSingle()))!;
    expect(note.body, 'milk and eggs');
    await done(t, db);
  });
}

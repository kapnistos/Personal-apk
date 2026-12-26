import 'dart:async';

import 'package:flutter/material.dart';

import '../apps/calendar/calendar_model.dart';
import '../apps/calendar/calendar_page.dart';
import '../apps/calendar/event_editor.dart';
import '../apps/clock/clock_page.dart';
import '../apps/habits/habits_page.dart';
import '../apps/internships/internships_page.dart';
import '../apps/lists/lists_page.dart';
import '../apps/made/made_page.dart';
import '../apps/todo/todo_page.dart';
import '../apps/wallet/wallet_page.dart';
import '../core/db/database.dart';
import '../core/format.dart';
import '../core/repeat.dart';
import 'shell.dart';
import 'week_review_page.dart';

/// Opens what a tapped notification or widget row is about: "todo:12" opens that task on top of the list, and "todo"
/// alone only the list. Something deleted since then opens its page only.
Future<void> openPayload(NavigatorState nav, AppDatabase db, String payload) async {
  final parts = payload.split(':');
  final id = parts.length > 1 ? int.tryParse(parts[1]) : null;
  Todo? todo;
  Event? event;
  Application? application;
  var color = 0xFF888888;
  if (id != null) {
    try {
      switch (parts.first) {
        case 'todo':
          todo = await db.todoById(id);
        case 'event':
          event = await db.eventById(id);
          if (event != null) {
            final cal = event.calendarId;
            color = (await (db.select(db.calendars)..where((c) => c.id.equals(cal))).getSingleOrNull())?.color ?? color;
          }
        case 'application':
          application = await (db.select(db.applications)..where((a) => a.id.equals(id))).getSingleOrNull();
      }
    } catch (_) {
      // The page itself still opens.
    }
  }
  if (!nav.mounted) return;

  Occurrence? occurrence;
  if (event != null) {
    // For one that repeats, the time the notification was about: the one that goes on now or comes next.
    final now = DateTime.now();
    final times = event.repeat == 'none' ? const <DateTime>[] : occurrences(event, now, addDays(now, 400));
    final start = times.firstOrNull ?? atHome(event).start;
    occurrence = Occurrence(event, start, occurrenceEnd(event, start), Color(color));
  }
  final Widget? page = switch (parts.first) {
    'todo' => const ListsPage(initial: ListsView.todo),
    'shopping' => const ListsPage(initial: ListsView.shopping),
    'event' => CalendarPage(initialDay: occurrence?.start),
    'application' => const InternshipsPage(),
    'wallet' => const WalletPage(),
    'habit' => const HabitsPage(),
    'alarm' => const ClockPage(),
    'timer' => const ClockPage(initial: ClockView.timer),
    'made' => MadeAppPage(uid: payload.substring(5)),
    'review' => const WeekReviewPage(),
    _ => null, // "today" (briefings, week ahead) opens Home.
  };
  // Start from Home so taps on several notifications don't pile pages up.
  nav.popUntil((r) => r.isFirst);
  if (payload == 'today') Shell.openHome();
  if (page != null) unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => page)));

  final context = nav.overlay?.context;
  if (context == null || !context.mounted) return;
  if (todo != null) unawaited(editTodo(context, todo));
  if (occurrence != null) unawaited(showEventDetails(context, occurrence));
  if (application != null) unawaited(editApplication(context, application: application));
}

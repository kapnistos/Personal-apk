# Roadmap

What to work on next, most valuable first. Reliability comes before new features: an app you open twenty times
a day has to be right every time. Each item says why it matters and roughly how big it is (S, M or L).

## Done in December 2026

- Notes: archive a note instead of deleting it (a new `archived` column, schema 15), with an Archive page, Undo,
  and search that still finds archived notes. Checklist lines could already be dragged into a new order.
- Saving drafts in other editors: the event editor and space sheets, then mail compose (new emails and replies)
  and the internship editor keep what you typed when you close them or the phone closes the app.
- Morning brief: one short notification at a chosen time with weather, first event, tasks due and left to spend.
- Weekly review: one notification a week and a "Your week" page with tasks done, spending against your usual week and habits kept.

- Quick capture on Android: long-press shortcuts (New task, New note, Add expense) and an "Add task" Quick
  Settings tile. A Windows jump list and iPhone shortcuts are still to do.
- Smart search: Go to apps and settings, filter chips, add a task from search, places ranked by use.
- Search opens a result where it lives: an event on its day in the Calendar, a saved item in its space, a space's
  task in that space's task list.
- Optional app lock (PIN plus biometrics), an AI on/off switch, quiet hours, and a private on-device error log
  with usage counts and start-up time.

- New name and icon: Hub is now Ember.
- A quiet dot on the profile picture when syncing with your own computer keeps failing.
- Sync details: role, last good sync, the address that worked and the last 20 tries in plain words, with Sync now.
- "Last backup: 3 days ago" in Backup and export, and a calm reminder in Settings after two weeks without one.
- The task editor saves what you typed when the app goes to the background.
- Monthly and yearly repeats keep their day of the month (a new `repeat_day` column, schema 8), plus "every two
  weeks".
- Habits, the Calendar's today marker and the Habits and Countdown widgets follow the clock over midnight.
- Undo for removing a city, shown inside the city sheet.
- Quick add understands "next friday", "next week", "next month", "in 3 days", "on the 15th" and "every other week".
- Pull to refresh for subscribed calendars.
- Shopping moved into Lists; a calmer look with Source Serif 4 titles, warm paper colours and hairline cards.
- One error style for network screens: Weather, News, Shopping prices and subscribed calendars keep the last good
  data on screen under one calm line ("Couldn't update the weather. No connection. Showing what was loaded at
  09:40."), with Try again; with nothing saved they say "Couldn't load ..." with Try again. The AI chat offers Try
  again under a failed answer.

## Done in the last quality pass

- Home's date, greeting and Today strip ("Next up", "Due today") keep up with the clock. Before, they stayed on
  the time the app was opened, so you could see "Good morning" in the evening.
- The weather on Home loads again when you come back to the app and every ten minutes. It also tries again
  after a first load that failed offline. Rain times that have passed are no longer shown ("Rain from 11:50" at
  13:00).
- Opening a note to read it, or tapping around in it, no longer counts as an edit. Before, the note jumped to
  the top as "edited just now".
- A note is saved as soon as the app goes to the background, so text typed just before switching apps is kept.
- Search results update when the data changes: a task ticked off in the results shows as done, and a deleted
  note leaves the list instead of opening a note that no longer exists.
- If the AI chat hits an error nobody planned for, you now see an error message. Before, your question was
  left with no answer.
- Smaller fixes: tasks under "Today" and "Tomorrow" no longer repeat that word, Notes shows a count for
  "Others" as it does for "Pinned", News explains an empty topic, and the Shopping toggles line up with the
  list.

## Next: reliability (do these first)

4. **One error style for network screens (M).** Weather, News, Shopping prices, calendar feeds and the AI each
   word and show errors in their own way. Use one small "couldn't load, try again" banner that keeps the last
   good data on screen and shows how old it is.
3. **Saving drafts in other editors (S).** The task editor now saves when the app goes to the background. The
   event editor and the space sheets still lose what you typed if you close them or the phone closes the app.
   Decide whether closing an unsaved new event should keep it, then use the same save-on-pause.

## Then: everyday comfort

6. **Pull to refresh everywhere it makes sense (S).** Calendar is done; Shopping (prices) and Spaces should
   refresh on pull too.
10. **Search: jump to a result's place (S).** Open the calendar on the event's day, or the space tab the item
    lives in, instead of only the item.
9. **Notes: checklist reordering and archive (M).** Drag checklist lines, and archive a note instead of
   deleting it.
10. ~~**Search: jump to a result's place (S).**~~ Done in December 2026.

## Later: bigger pieces

11. **Home screen widgets on Android (L).** The "Today" widget is done (next event, money, tasks). Still open:
    more widget sizes and kinds, ticking a task off from the widget, iPhone.
12. **Share sheet (M).** Done for text and links into a note, a task or the chat (Android). Still open: a space
    item, shared images and files, and iPhone.
13. **Accessibility pass (M).** Icon buttons, colour choices and habit ticks are labelled (a test keeps every
    IconButton labelled). Still open: charts, and checks at the largest text size on the smallest phone.
14. **Faster start on older phones (M).** Measure the time to the first frame and move more of the startup work
    after it.

## How to keep it reliable

- Every bug fix gets a test that fails without the fix (see `test/bugfix_test.dart` and
  `test/quality_pass_test.dart`).
- Date code uses `addDays`, `daysBetween` and `dateOnly` from `core/format.dart`, never `Duration(days: n)`, so
  changes to and from summer time can't shift a date.
- Network calls have a timeout and a plain-language error, and the last good data stays on screen.

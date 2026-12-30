# Changelog

Builds are numbered by the CI run. Notable changes, newest first.

## December 2026

### Live sync, a full Mail app, and references for your thesis (1.3.0)
**Update your computer and your phone.** In between, sync works as before.

- **Live sync**: while Ember is open, a change on your computer shows on your phone within about a second. Before, it could take two minutes.
- **Back sooner**: after a lost connection Ember tries again within seconds.
- **Less data**: what your phone and computer send each other is compressed, before it is encrypted.
- **Mail** has folders: Sent, Archive, Drafts, Spam and Bin. Search looks through all your mail on the server, and an email shows the whole conversation with your own answers. Archive, delete, star and mark as unread, all with Undo. Deleting moves an email to the bin; Ember never removes one for good. Large attachments load when you open them.
- **Research papers**: paste a DOI and tap Look up to fill in title, authors, year and journal. Copy one paper or all as BibTeX for LaTeX, and import a .bib file with a preview and Undo. A paper keeps its citation key for good. A paper you already have is not added twice.
- **News and subscribed calendars** download only what changed, stories show as they arrive, and a dropped connection is tried once more.
- **Large text**: the clock, planner, analysis, settings and sync pages fit small phones at the largest text size, and small buttons are easier to hit.
- **Search** finds every settings page: type "backup", "dark mode" or "temperature".
- **Plainer words** in settings, sync, AI and privacy, and the voice settings say where a recording goes.

### A short tour of Ember
- **The tour**: a few short pages say what Ember can do, with how to hold both volume buttons for a quick note or a question from any app, and a button to the setting that turns it on. It opens once on every device and can be skipped. See it again under Settings, Help.

### Five more home screen widgets
- **Android widgets**: Left to spend (this month, per day and whether you are on track), Upcoming payments (the next 30 days), Pinned note, Agenda (the next 7 days) and Quick add (task, note, expense or event). A tap opens the page it is about. They follow hidden amounts, and with the app lock on they show nothing.

### Widgets for shopping and habits, and a faster To-do (1.2.1)
- **Talk panel**: Back closes it every time, and swiping back moves the panel and not a page hidden in Ember. It no longer opens over a question that is still waiting, such as choosing a file, so nothing chosen gets lost. The fingerprint keeps working after leaving a locked panel.
- **Android widgets**: Shopping and Habits to tick things off on the home screen, and a small bar to talk, add a task or a note. With the app lock on they show nothing. There is a **Talk to Ember** tile for Quick Settings too.
- **To-do** opens about five times faster with many tasks. Hold a task and choose Select several to move, finish or delete them together, with one Undo. The Done list says when things were finished and can be searched.
- **Notes**: a note can become a task and the other way round, and a long note can be searched.
- **Shopping**: the same thing added on two devices is one line, also on the widget.
- Sync: a change made while a sync runs is always sent, also when the clock is set back.

### Your phone finds your computer, and sync is encrypted (1.2.0)
**Update your computer and your phone.** Until both are updated sync works as before, and says that it is not encrypted.

- **Find my computer**: the phone finds your computer by itself on any Wi-Fi, so its address no longer has to be typed again on every network. It only trusts a computer that proves it has your sync key. The sync page says which computer it found and where.
- **Encrypted sync**: everything between your phone and your computer is encrypted with the key both already have. Once it was, Ember never goes back to unencrypted with that key.
- Fixed: something deleted on two devices could stay behind on a third.
- **Live answers**: the chat shows an answer while it is written, and keeps it when the connection drops.
- **Talk panel**: tap the mic to talk again, choose English, Greek, Dutch or your phone's language, and find your words back when the panel closed by accident. It opens faster.
- **Faster**: Calendar opens and swipes several times faster with many events, Habits opens much faster, and To-do reacts faster.
- **Alarms and lock**: the app lock also closes after using the talk panel, and Snooze always works when an alarm rings just after it.
- **Money outside the euro**: amounts from a bank, a file or the broker are converted to the currency you chose. Nothing changes for a wallet in euro.
- New installs open on the welcome pages, and hear which AI company gets their question.
- A separate build for Google Play, without bank links and AirPods controls.

### Ready for new people, and what AI may see is your choice (1.1.0)
**Update every device.** Nothing you had set changes by itself.

- **What AI may read and change**: a switch for each part of Ember, such as mail, wallet, calendar, tasks and notes: Off, Read, or Read and change. Private, Read only and Everything set them all in one tap. Off holds everywhere, also for the agent on your computer and the apps Ember made. Mail is new here and off until you switch it on; AI can then find and open emails and prepare a draft, and only you send it. New installs start with everything off.
- **First start** for new people: a name, what to use Ember for, currency and city, and one page on privacy. Devices that already have Ember never see it. New installs start empty, and Help is in Settings.
- **Alarms and reminders** stay right after a restart, an update or in another time zone, and Ember says so when your phone would block them. Done and Snooze work without opening Ember.
- **Wake me before my first event**, and the Clock page says when the next alarm rings. Drag a task onto the calendar to give it a time.
- **Sync** asks and writes many rows at a time: setting up a new device takes about a tenth of the time. Optional, off by default: sync in the background on Wi-Fi.
- **Faster**: Notes, Home, Savings and All transactions open two to eight times faster, and typing in Notes no longer stutters. Pages out of sight no longer work in the background.
- **Safer connections**: Ember no longer opens unencrypted connections to the internet. Sync with your own computer works as before, with a warning when its address is on the internet. The error log leaves out private values.
- With AI switched off, the message bar on Home no longer passes what you type to the Claude app.

### Talk to Ember with the volume buttons
- **Android**: hold both volume buttons and a small panel opens over the app you are in, to type or say what you want. New notes, tasks, events and shopping items are added at once, with Undo; money, changes and deletions still wait for your tap. Turn it on under Android Settings > Accessibility > Talk to Ember.

### Two rounds of fixes, speed and polish across every app
**Update every device before you add or reinstall one:** older versions can reset account balances when a new device joins sync.

- **Sync and backup**: setting up a new computer or phone no longer resets account balances or brings back renamed or deleted calendars, and it gets everything your phone has. A change made during a sync goes out right after it, a slow first sync no longer gives up after 30 seconds, and Undo gives back the same item on every device. The newest safety copy is never cleared straight away. Making and checking backups no longer freezes the app.
- **Research**: yield, softening and modulus are right after a break, preload or unloading, in compression, with strain in % and in long tests. Tests whose saved results differ from their curve say so and show both; nothing changes until you tap Auto-fill. Compare shows the average and spread of repeated tests. More machine exports open correctly, and tests with the same title keep their own folders on Windows.
- **Wallet**: split bills keep your share right after Undo or a new amount, hidden amounts stay hidden in charts and alerts, and `1.500` typed as an amount means fifteen hundred. All transactions has a period filter, a new entry suggests places you know, and Analysis compares the running month with the same days of last month. Bank files that write the month first are read correctly.
- **Banks, investing and planning**: a bank that doesn't answer or one closed account no longer stops the rest, linking finishes even if Android closed Ember, and only a link you started yourself is accepted. A late deposit no longer shows as a loss. Rent is no longer counted twice, a bill that is a few days late still counts, and a salary on the 31st stays there.
- **Calendar and reminders**: all-day events, alerts and phone calendars stay right when you travel or the clock changes. Subscribed calendars follow the event's own time zone. A clash offers the next free time, and an event's details can be copied. A low-balance warning comes once, and alerts held by quiet hours are no longer lost.
- **Tasks, habits and clock**: tasks can have steps to tick off and drag into order. Quick add understands "in 30 minutes", "tonight at 8", "every other friday" and "every 1st", and leaves ordinary titles alone. Habits can be put in your own order, new habits are not marked down for days before you started, and streaks can pass 400 days.
- **Notes and shopping**: long typing is saved every few seconds, and words another device replaced wait for your choice. Search ignores accents and shows the line it found. Several lines turn into a checklist at once. Things you buy often are one tap away, items land in the right aisle, and prices compare per kilo or litre.
- **AI chat**: History finds anything said in a chat, an answer can be saved as a note, and Ask again resends a question after Stop. Cards show more of what will be saved, and never come back after you left while they ran. The assistant is told not to follow orders written inside your notes or mail, and every change to your data still waits for your tap.
- **Mail and news**: reply to all, Cc and Bcc, and older emails with Show older. If the connection drops while sending, Ember says it can't tell whether the email went out. Mail no longer keeps reconnecting in the background. Feeds in older Greek alphabets read correctly.
- **Weather, convert and AirPods**: the last forecast shows right after start, also offline, and says how old it is. Tap a day to see it hour by hour; cities elsewhere show their own time. Convert works at once with saved rates. Old AirPods battery levels say "Last seen".
- **Search**: words in any order, who you paid, research, internships and your spaces, with what you spent at a shop in the last 12 months. The calculator understands `80 + 21%`, `20% off 80` and `20 usd to eur`.
- **Apps Ember makes**: a change is also tried with what you saved in the app, cards say how old outside information is, apps update while open, and questions say which app asks.
- **Android and Windows**: the Today widget moves on soon after an event starts and at midnight, and wakes the phone less. Right-click Ember on the Windows taskbar for New task, New note and Add expense. Turning the phone while sharing a big file no longer offers it twice.
- **Safety**: Ember no longer stays unlocked if you leave with the fingerprint prompt open or change the clock, another app can't make it share its own files, and web pages can't talk to the agent on your computer. Android's Google backup no longer copies Ember's data to Google Drive: use an Ember backup or sync to move to a new phone.

### Design round 2, Search calculator, Quick Capture & everyday polish
- **Wide Windows layouts & unified look** (#85): responsive 2-column desktop layouts for Wallet, News, Convert, and Clock; unified Wallet headings and flat hairline cards; calm `Skeleton` placeholders replacing ~20 spinners; removed leftover drop shadows in Chat, Spaces, and Calendar; back-to-top scrolling across mini-apps; consistent `Palette` theme colours everywhere.
- **Instant calculator & unit converter in Search** (#86): type `42 * 1.19`, `15% of 240`, `5 km to mi`, `72 f to c`, or `2 gb to mb` in Search (`Ctrl+K`) for a copyable answer card.
- **Desktop Quick Capture & Shortcuts guide** (#86): `Ctrl+Shift+T` (New task), `Ctrl+Shift+N` (New note), `Ctrl+Shift+E` (Add expense), `Ctrl+/` keyboard shortcuts sheet, plus **New task**, **New note**, and **Add expense** right in the Windows system tray menu.
- **Today habits, Sync health, Weekly review & Event presets** (#87): one-tap **Habits today** strip below Today's timeline; Sync details health badge (`In sync`, `Clock off`, `Paused`, `Needs attention`) + privacy-safe **Copy sync report**; **Copy summary** on Weekly review (masking hidden amounts); one-tap `30m`, `1h`, `1.5h`, `2h` duration chips in Calendar Event Editor.
- **Everyday insights & one-tap copy** (#88): Wallet Year-in-Review **Savings rate** highlight & Copy summary; Shopping **Copy list** grouped by aisle; Notes live word count, reading time & **Copy note**; Weather 1-line **Today's outlook** card; Habits **30-day consistency %** & **Best streak** summary strip.

### Themes, reliability, and polish across every app
- **Themes per device** (Settings → Appearance): pick a ready-made theme with live previews (White & Blue, Warm Paper, and more), tune your own accent and background on top, or jump back to default without changing how another device looks.
- **Sync, bank, lock, and backup**: moved bank references no longer break sync; edits survive device clock differences (with a clock-drift warning in Sync details); reconnecting a bank rewrites old references without duplicating recent payments; recurring payments match bank rows by name within ~4 days; failed PIN reads stay locked with a Retry button; encrypted backups never fall back to unencrypted; "Replace everything" always makes a safety copy first.
- **Windows & Android polish**: Ember remembers its window size/position, stays in the Windows system tray (with Quit and optional start-with-Windows), opens the exact item from a notification, hides content in Android Recents when app lock is on, reopens on your last tab, fixes Greek/accented search, and fixes Ctrl+K / Ctrl+1–5 shortcuts.
- **Reminders, tasks, calendar, clock, shopping**: repeating tasks with the same title no longer cancel each other; quiet-hours alerts are kept across rebuilds; snoozing a repeating task no longer shifts its schedule; more snooze options; alerts for subscribed calendars; smarter quick-add dates; better ICS/UTF-8 feed parsing.
- **Wallet**: count only your own share of split bills; CSV import preview with duplicate handling and more bank headers/currencies; possible-duplicates screen with one-tap merge and undo; own transfers excluded from spending pace and alerts; accurate forecasts and undo for deletes and bulk recategorisation.
- **Mail & News**: emails send their full text (including Greek) and report Sent truthfully; attachments can be opened or saved to a space; links show their real destination before opening; Greek news headlines are no longer dropped as duplicates.
- **Notes, Research, and Spaces**: opening a note or research entry no longer overwrites newer synced edits; drafts no longer overwrite each other across spaces; "New test" opens cleanly; PDF paper links use cross-device IDs; work-log taps have Undo.
- **AI chat & agent**: action cards match items by cross-device ID so phone and laptop never edit the wrong row; wallet entries can be corrected or deleted by chat with a confirmation tap; Stop cancels Claude Code; long-note edits keep the full text; leaving mid-reply keeps your question; hidden amounts stay hidden in automation alerts.

### A more polished look
- **Apps is now a grid of icons**, in groups, like the app drawer on a phone. It was a long list.
- **Tap the tab you are already on to go back to the top** of its page. Changing tabs fades in softly, with a small tick
  you can feel.
- The calendar tab is called **Calendar** (it said Today).
- One look for every page: the same heading, the same card corners, slightly clearer lines around cards, round buttons
  and rounder switches. Menus lost their shadow, and the chosen option is easier to see in the dark.
- The Ember page names the tab you are on, since its tabs are only icons.
- Labels that show when the mouse rests on a button follow Ember's own look and no longer pop up in passing.
- Fixed: **the switches under Settings → Home** did nothing, apart from Greeting. There are now two, Greeting and Today,
  and both work. The rest belonged to an earlier Home.
- Loading placeholders stay still when your device asks for less motion.

### Your day on one line
- **The start screen shows today as a timeline**: what is over, Ember at the present moment, the next event on a card of
  its own, free time, and tasks with a reminder at their time. Tick a task right there; tap an event to open it.
- A busy day folds: "3 done" above and "2 more tonight" below open with a tap.
- On an empty day it names your next event and offers two open tasks with a **Do today** button (with Undo).
- Below the line: all-day events, tasks without a time, and **what is safe to spend today**, the same figure as in
  Wallet. It opens Wallet. Without a budget it shows what you spent this month.
- The eye at the top hides or shows all amounts. Tap Ember on the line for settings.

### Tick tasks from your home screen
- **Each task on the Ember · Today widget has a circle: tap it and the task is done**, without opening Ember. The next
  one takes its place, and "Undo" under it takes the tick back for half an hour.
- Make the widget taller and it shows up to four tasks.
- If Ember is closed, the tick is kept and goes into your list (and to your computer) the next time Ember opens.
  With the app lock on, the widget shows no tasks, so there is nothing to tick.

### Files and sharing
- **Share to Ember can now keep a link, a text or a file in a space** (Android): a PDF, a photo, a document, or several at
  once. Pick A space, then which one.
- Fixed on Android: **files in a space and saved papers open again** in your PDF or photo app. Tapping one did nothing.
- Fixed on Android: a file you added to a space sat in temporary storage, which the phone may clear. Ember now keeps its
  own copy, and moves the ones that are still there to safety.
- **Files you add to a space on the phone now sync**: the next sync brings them to your computer, so they open there too.
  Adding one on the computer asks whether a copy should go to your phone. A full export includes them.
- Search finds Recently deleted too ("trash", "restore", "undo").
- Fixed: a question that was too long for Claude Code on your computer showed up on the phone as a lost connection. It
  now says it is too long.

### Nothing left behind by sync
- Fixed: something added to a space, calendar, habit or goal on one device, while another device deleted it, stayed in
  the database where no screen showed it. It now goes to Recently deleted together with the space, and comes back with
  it. A task keeps existing and only loses its link to the space.
- Fixed: a space deleted on one device but changed later on another comes back, and now brings back what had been added
  to it meanwhile. Before, such an item could be missing on some devices.
- Fixed: after deleting a calendar, its space still pointed at it, differently on each device.
- Sync is now tested with random changes on three devices at once, which must always end the same everywhere.

### Recently deleted
- **What you delete can come back for 30 days** (Settings → Recently deleted): tasks, notes, events, calendars,
  shopping, spaces, habits, wallet entries, goals and more. A space or habit comes back with everything that was in it,
  and **Bring back all** returns a whole day at once. Sync takes it to your other devices too.
- It also keeps what another device deleted through sync. When that is ten things or more at once, Ember makes a safety
  copy first and tells you in Settings, with a dot on the profile picture, so nothing disappears unnoticed.
- **Or ask Ember in the chat**: "bring back the dentist task" or "I lost my shopping list" gives one card with what it
  found; nothing changes until you tap Bring back.
- Clearing the basket in Shopping and clearing finished tasks now offer Undo.
- **For something from longer ago, pick it out of a backup** (Settings → Backup and export → Restore on a daily copy, or
  Import a file → Pick): Ember shows what is in that copy but not here any more, and brings back only what you tick.
  What you changed or added since stays as it is.
- The list stays on each device and is not in backups. Hold an item to delete it for good, or tap Empty.
  A file Ember kept for it is then removed from that device too.
- Update Ember on your phone and your computer together: an older one can't open this version's data.

### Faster start
- **Ember opens a little quicker on older phones**: the daily backup, news refresh, phone calendars and made apps now
  wait about two seconds after Home is on screen, so Home can load its weather, events and lists first. Nothing
  else changes: the same things still run, just a moment later. Settings > About > Usage and errors keeps showing
  how long the last starts took.

### Easier with a screen reader
- **Every button that only shows an icon now has a name** a screen reader can read out (for example Add item,
  Previous month, Remove reminder), and it shows as a hint when you hold it.
- **Charts say what they show** (balance, rain, spending, investments and more) instead of being silent.
- A test now fails if a new icon-only button or chart is added without a name.

### Notes and drafts
- **Archive for notes**: put a note away without deleting it, from its menu or by holding it, with Undo. The archive
  button at the top of Notes shows them, and you can bring one back from there. Search still finds archived notes.
- **New emails, replies and internships are kept as a draft** when you leave the page without sending or saving, or
  when the phone closes the app, and offered back next time. The event editor and space sheets already did this.
- Update Ember on your phone and your computer together: this version's notes can't be opened by an older one.

### Calmer when the internet is gone
- **Weather, News, Shopping prices and subscribed calendars say the same thing when they can't update**: one quiet
  line on top, such as "Couldn't update the weather. No connection. Showing what was loaded at 09:40.", with Try
  again. What you saw last stays on screen instead of an error page.
- When there is nothing saved yet, the screen says it couldn't load and offers Try again.

### Search and Wallet
- **Search opens things where they live.** Tap an event and the Calendar opens on its day with the event on top;
  tap something saved in a space and the space opens scrolled to it, marked in its colour; tap a task from a space
  and that space's task list opens with the task on top. Tasks from a space also say which space they are in.
- Fixed: Wallet's In and Out for this month counted entries dated later in the month, such as rent you entered
  ahead of time. They now count only what has happened so far, and planned money out shows apart ("€900 planned").
  The monthly report's "so far" figures and the category breakdown follow the same rule.

### A weekly review
- **One quiet notification a week** (Settings → Notifications → Weekly review, off until you turn it on; Sunday at
  19:00 is offered, and you can pick another day and time): tasks done, what you spent against your usual week,
  habits kept and how many events are coming next week, for example "14 tasks done · €212 spent (usual €260) ·
  Gym 3 of 4 · 5 events next week".
- Tapping it opens **Your week**, a page with the same numbers in more detail. You can also open it any time from
  Notifications without turning the review on. Amounts stay out while amounts are hidden.
- While the weekly review is on, it takes the place of the old Sunday "week ahead" note.
- Fixed: alarms, reminders and automations could occasionally share a notification number and replace each other.
  Alarms now have a range of their own.

### A morning brief
- **One quiet notification each morning**, at a time you pick (Settings → Notifications → Morning brief, off until
  you turn it on). One line: the weather, your first event, the tasks due today and what is left to spend until
  payday, for example "12°, rain from 14:00 · Lecture at 09:00 · 3 tasks due · €42 left to spend".
- Each piece has its own switch. Money stays out while amounts are hidden, and weather stays out when there is no
  recent forecast, instead of showing an old one.
- It waits until quiet hours end, and tapping it opens Home. While it is on, the longer morning briefing is off.

### Sync
- **The same thing made on two devices is now one thing.** When phone and laptop each booked the same recurring
  payment, or you ticked a habit on both, they kept separate copies: an edit or delete on one never reached the
  other. They now settle on one shared copy with the newest edit. Pairs from before are joined by one full
  comparison at the first sync after updating both devices; a safety copy is made first.

### Quick capture
- **Long-press the Ember icon on Android for New task, New note and Add expense.** Each one opens straight into
  the right place: a small task box, an empty note, or the add-expense sheet.
- **An "Add task" tile for Quick Settings.** Add it once by editing your Quick Settings tiles; tapping it opens a
  small box where "dentist friday 10:00" becomes a task with its day and reminder.
- Both work whether Ember was closed or open, and with the app lock on they wait until you unlock.

### Bank access, before it runs out
- **Ember tells you before a bank stops syncing.** Bank access lasts about six months. Connections and the bank's
  page now say how long is left ("Access ends in 12 days"), and a week before the end it turns into a warning with
  Reconnect. You get one notification a week before and one the day before, never more, and not during quiet hours.
- On the phone it says "Reconnect on your computer", since the bank key lives there.

### Polish
- **Widget rows open their page**: tap the event for Calendar, the money for Wallet, the tasks for your to-do list.
- A message waiting for a connection gives up after a few minutes even when the network half works (a hotel or
  campus Wi-Fi that needs a login), instead of trying again and again.
- **Largest text size**: every main screen now fits a small phone at Android's largest text setting. The weather
  temperature, the chat's top row and Home's Spacing switch were cut off before.
- **Charts for screen readers**: charts in chat answers, the rain chart, the six-month In/Out chart, the planner's
  balance line, a category's twelve months and this month's spending say what they show, with their numbers.
- The widget picker's preview of Ember · Today shows what each row is for.
- Fixed, found in a review: a failed message reopened later no longer promises to send itself; the weather
  temperature no longer shrinks at normal text on narrow phones; reopening Ember from Recents no longer offers a
  shared link or a widget tap again; the widget names the same task as Home and keeps every event of a busy day;
  the online check asks your own Llama server when that is what you use; a voice round that Android ends twice
  no longer starts two new rounds (which could end a long voice message early).

### Ember on your home screen
- **A "Today" widget for Android**: your next event, money left to spend this month and tasks due today, in
  Ember's calm colours, light or dark. It updates when your data changes, skips events that have started, and
  opens Ember on a tap. Hidden amounts stay hidden, and with the app lock on it shows nothing personal.

### Messages that wait for a connection
- When a message can't go because the phone is offline (a train, a lift, switching to 5G), Ember says it will
  send it when you're back online, and does: it checks again after a few seconds, then less often, and when you
  return to the app. After a few minutes it stops and leaves Try again.

### Easier with a screen reader
- Every icon button now says what it does (Close, Add, Previous month, Remove…), read out by TalkBack and shown on
  a long press. Colour choices and a habit's tick say whether they are picked.

### Share to Ember
- **Share a link or text from any app into Ember** (Android): pick Ember in the share menu and keep it as a
  note or a task, or ask Ember about it. A shared web page uses its title, with the address kept underneath.

### Smoother chat
- Recording a voice message no longer redraws the whole conversation every second: only the message bar
  changes, so long chats stay smooth while you talk.
- Formatted answers are laid out once and kept, so scrolling through a long conversation does less work.

### A chat that feels like a messaging app
- **Try again** under a failed answer (such as "No connection") sends the same question once more, without
  typing it again.
- **Back to the newest message**: scroll up to read and a round arrow appears; tap it to jump back down.
- An answer that arrives while you are reading older messages no longer pulls you down to it.
- **Drafts**: a half-typed message in the chat is kept when you switch apps or the phone closes Ember, and is
  back in the box next time.

### Voice messages that just work
- **Hold the mic and talk as long as you like**, like a WhatsApp voice note. Android's speech service stops by
  itself after a pause or when it briefly disconnects ("Voice input stopped (11)"); Ember now quietly keeps
  listening and sends everything you said when you let go, instead of stopping halfway with a pop-up.
- No pop-up when you finish: the "didn't match" or "disconnected" message Android sends after you let go is ignored.
- When voice typing really can't work (no microphone permission, no internet and no offline pack) you get one
  short message and the words heard so far stay in the text box.
- The red recording dot grows with your voice, so you can see it hears you.
- Messages no longer queue up and keep popping up one after another: a new one replaces the old one.
- Fewer "No connection" errors: when the phone has just woken up or switched between Wi-Fi and mobile data,
  Ember tries once more before giving up.

### Sync that follows you
- **Your phone finds your computer on another network by itself.** At every sync the computer tells the phone all
  its addresses (home Wi-Fi, campus, Tailscale). When the saved one stops answering, the phone tries the others, so
  moving between home and campus needs no change in Settings. The sync status says which address it used.
- Your sync key only goes to the address you saved, or to one that first proves it has the same key: someone else
  who ends up on an old address never sees it.
- The laptop's AI and agent follow sync to the address that works.
- **Sync details** (Settings → Sync): whether this device is the computer or the phone, when it last synced and over
  which address, how many changes went each way, and the last 20 tries in plain words ("Laptop not reachable",
  "Wrong key", "Timed out"), with Sync now. Keys and your data are never in that list.

### Backups you don't forget
- Settings → Backup and export says when this device last backed up: "Last backup: 3 days ago", or "Never".
- After two weeks without a backup, a calm card at the top of Settings offers "Back up now". "Not now" hides it for a
  week. Importing a file from another device never changes this device's record.

### Quicker
- Ember looks for transfers between your own accounts once after a bank sync, not after every transaction it
  writes, and with years of transactions it does that in the background, so scrolling stays smooth.
- Faster lookups for a month of money and a calendar's events.

### Settings you can find your way in
- **Me is now Settings**: short groups, and a page for each subject, such as Appearance, Notifications and Privacy.
- **Notifications** (was Automations) holds everything Ember tells you by itself, with the time on a row of its own.
- The side menu and Apps & Spaces lost the buttons that were there twice.
- Cards from the chat say what their button does (Build, Add, Save) and describe a new app in one sentence.
- Fixed: the keyboard came back by itself after another page, and side-by-side cards in built apps did not line up.
- Fixed: an export held your sync key and Google Weather key in plain text. Keys are never in it now. If you shared an
  older export with someone, set Sync to Off and back to Server on your computer for a new key.

### Answers you can see and tap
- **The chat draws its answers** when that says more than words: key figures, bar, line and ring charts, progress to a
  target, tables, your week, lists, steps, and two or three options side by side. A simple answer stays plain text.
- **Your own things are live**: tap a task, event, note or app in an answer to open it, and tick a task off right there,
  with Undo. Tasks show how they are now, also in an older chat.
- **Answer with a tap**: a question comes with its choices, or with a small form to fill in and send.
- Tap or drag on a chart to read a value. Copy also copies what was drawn, and hidden amounts stay hidden in it.
- Works with every AI you can pick, your Claude plan included, and is saved with the chat.

### Connections
- **Connect your other apps to Ember**: Todoist, TickTick, Notion, Linear, Dropbox, Granola, Canva, flights with
  Kiwi.com and more, or any app that gives you an MCP link. You sign in on the app's own page; Ember never sees the
  password, and the key stays in this device's secure storage.
- **Then just ask**: "what is in my Notion about the trip", "flights to Athens in March", "put this in Todoist".
- **Ember looks things up by itself and asks before it changes anything**: a card shows exactly what will be sent.
  For each thing an app can do you choose Allowed, Ask first or Off.
- Connectors is now called Connections. This works when Ember runs on an AI key, not yet on your Claude plan.

### Apps Ember makes for you
- **Describe an app and Ember builds it**: a gym log, a word game, a budget view, a packing list. Ask in the chat
  ("make me an app to track my workouts"), or tap New app in Apps. It is a real app with its own screens, data and
  charts, and it appears on Home, in Apps, in Search and, if you like, in the side menu.
- **Change it by asking**, go back to an earlier version at any time, and keep what you saved in it. When something in
  it breaks, Fix it repairs it.
- **It builds in the background** (Android): leave Ember, and a notification says when the app is ready.
- **Pick who builds** (AI settings → Building apps): Muse Ember, the fastest, with your own Meta or OpenRouter key;
  Claude Sonnet or Opus on your plan; or any model on OpenRouter. The chat keeps its own model.
- Ember tries every new version out of sight first, presses its buttons and repairs what fails. A change that keeps
  failing never replaces the version you had.
- **It only sees what you allow**: each part of Ember and each website has its own switch. Adding a task, an event or an
  expense from an app always shows you a card first.
- Apps can keep outside information fresh while Ember is open, show a line of their own in the app list, and appear on
  Home only on the days and hours you choose. They sync to your other devices.
- The assistant can read what your apps saved and add to them ("log squats, 60 kg").

### Apps & Spaces, rebuilt
- **Spaces is a grid of cards** that show what is inside: today's total, a small chart, what is coming up, open tasks.
- **Pin** the ones you use most, and hold and drag to put the rest in your own order.
- A card grows into its page, and made apps load while it does.
- **Swipe back follows your finger** (Android): the page shrinks and shows what is behind it, then returns to its card.
- The tab bar floats, is as wide as its tabs, and the mark slides to the tab you pick.
- Fixed: pages that only listen for changes could stop updating when another one was open, such as Net worth behind an
  account.
- Fixed: with the other device out of reach, every sync try left a "before first sync" copy and pushed out useful ones.

### A full calendar
- **Hold an event to move it** or its lower edge to make it longer; hold an empty place and drag to draw a new one.
- **Repeats of any kind**: on chosen weekdays, every few weeks, the last Friday of the month, until a date or a number of
  times. Change or delete one date, that one and the ones after it, or all, and undo it.
- **Year view**, week numbers, weeks that start on Saturday or Sunday, and a month that pulls down to show names.
- **Type the time in the title** and tap the suggestion. A new event says what else is planned then.
- **Your Google, Outlook and other calendars** (Android): switch them on under Calendars → Calendars on this phone. What
  you change in Ember changes there, and the other way round. Your phone's calendar app keeps giving the alerts.
- Tasks with a date show on their day. Events can have their own colour, a second alert, a Join button for online
  meetings and a map link.
- The assistant can add such repeats, and change or cancel one date of a series.
- Fixed: subscribed calendars put events like "first Monday of the month" on the wrong days.

### A quicker Ember
- **Saving is faster on phones**: a change takes one write to storage instead of several.
- **Wallet opens without reading every transaction you ever had**: balances and net worth read only what they need.
- **Ember starts with less to do**: finding transfers between your own accounts waits until the first page is there, and
  takes less than half the time.
- Changing a setting redraws only the tab you are looking at. The others catch up when you open them.
- With Ember in the background, a phone no longer asks your computer for changes every two minutes. It still sends what
  changed, and syncs as soon as you come back.

### Motion
- **Slide along the bottom bar**: the mark follows your finger, and letting go opens the tab it is on. A tap and holding
  the bar work as before.
- **One motion everywhere**: pages, sheets, tabs and switches use the same few curves, start at once and settle softly.
  Pages open in about two thirds of the time, and one that is closed halfway goes back from where it is.
- **Sheets** can be caught while they move, and a flick sends them off at the speed of your finger.
- **Lists make room**: a new task, habit, alarm, shopping item or payment opens up, a removed one closes behind it, and
  a ticked one shows its tick first. Notes in the grid slide to their new places.
- A space you let go of lands at the speed of your finger, and a swipe back you change your mind about springs back.
- Shortcuts on the keyboard (Ctrl+K, Ctrl+1 and on) switch without any animation.
- With less motion set on your device, fades stay and movement goes.
- The show and hide amounts button left the chat. It stays in Wallet, on the home dashboard and in Privacy.

### AirPods, without the LibrePods app (Android)
- **AirPods** (Apps): battery of each bud and the case, which bud is in an ear, and the listening mode (Off,
  Noise cancellation, Transparency, Adaptive, with the Adaptive strength slider).
- Conversation awareness, personalised volume, pause when you fall asleep, ear detection, Off mode, noise
  cancellation with one AirPod, swipe for volume, case sounds, microphone side, press speed, hold duration and which
  modes press and hold cycles through. Only what your AirPods report is shown. Rename from the ⋯ menu.
- **Pause when you take one out** and play again when it goes back in.
- **Stay connected**: keeps that working while Ember is closed, with one quiet notification that shows the battery,
  and reconnects when the AirPods come back.
- The AI can read the AirPods and propose a mode switch ("noise cancellation on, I'm on the train").
- Built on the protocol the LibrePods project documented. Windows has no way to open this channel, so the tile only
  shows on Android.

### Muse-style Ember design system
- **Clean airy palette & floating pill dock**: adopted the Ember design canvas light (`#FFFFFF` / `#F4F5F7` / `#1A63FF`) and dark (`#0E1012` / `#181B1F` / `#2A6BF2`) tokens, Inter tabular typography, `22px` cards, `28px` bottom sheets, floating `999px` pill bottom dock, and the new Ember mascot emblem across Chat and the navigation rail.

### Wallet: monthly report, shared expenses, a better Recurring
- **Monthly report** (Wallet → ⋯): what came in and went out, savings rate against last month and your usual,
  six months of in and out, where it went, top places, budgets kept, net worth and investing, and a plain-text
  summary to share. Hide amounts keeps it private.
- **Shared expenses**: split any expense equally, by amount or by percentage, see who owes you and what you owe,
  settle up in full or in part (optionally booking the money back as income). Splits sync between your devices.
- **Recurring** now shows fixed costs per month and per year, a category chart, what renews soon, price rises,
  items not seen in your bank lately (mark them stopped), repeating payments not kept yet, and free trials with an
  alert two days before they end.

### Wallet: insights, plan ahead, account pages and investing performance
- **Insights** (new quick action): this month against last month as a running line, a category donut, a calendar
  of daily spending, spending by weekday, top merchants, biggest purchases, and a "Worth a look" list of anything
  unusual. Categories and merchants open their own page with 12 months of history; a merchant's category can be
  set once for all its past and future payments.
- **Plan ahead**: safe to spend until payday (found from your salary), per day, a balance line to payday, the next
  30 days of bills on a day strip, and money alerts (large payment, low balance, bill due tomorrow, budget at 80%
  and 100%, a recurring payment that changed amount), never repeated and quiet during quiet hours.
- **Account pages**: tap an account for its balance over time (1M to All, touch to read a day), this month's money
  in and out, its recurring payments and a searchable list of its transactions. Linked banks show their consent.
- **Net worth**: cash and investments over time, change since a month and a year ago, and every account's share.
- **Investing**: a Performance section (time-weighted return per period, value against what you put in, growth
  split, dividends by month, allocation by holding, currency and type), a page per holding and a Dividends page.
- **Bank linking**: Ember now reads the return addresses registered on your Enable Banking application and says
  exactly what to add when they don't match. **Check setup** (Connections → Enable Banking → ⋯) tests the key,
  the application, the return address and the bank list in one go.

### Privacy: one-tap hide amounts
- **Hide financial amounts**: tap the eye button in Wallet or the **Hide amounts** item in the navigation menu (also in Me → Privacy) to mask all balances, transactions, budgets, holdings and cash numbers as `••••`.

### Research: files that follow you, and an overview with charts
- **Attachments and PDFs sync**: test attachments, raw curves and the PDF library now travel between your devices
  through the laptop, like the rest of your data. After each sync a device sends the laptop the files it lacks and
  fetches the ones it lacks itself. A file is never overwritten or deleted by sync, a half-sent file is thrown away
  and tried again next time, and the sync status says when files are still waiting to send.
- **In your backup**: Export (Import and export) now includes the research files, so one file restores everything on
  a new device. Restoring or merging puts back the files that are missing and leaves existing ones alone. The
  automatic daily and safety copies keep only the data, since the files themselves are never removed.
- **Research overview**: the Research home opens with what is coming up or late across plan, testing plan,
  annealing and next steps; progress per plan phase; tests per month over the last year (done shown darker);
  specimens tested out of planned; and the reading list by status.

### Astryx & Muse-inspired navigation shell
- **Collapsible sidebar & mobile menu**: wide windows now show a collapsible Astryx-styled sidebar (`AstryxSideNav`)
  with section headings, selected tab accents, keyboard shortcut hints and a sync status pill; phones keep the frosted
  bottom bar and gain a slide-out **Menu** drawer (`AstryxMobileDrawer`).
- **Pin Spaces and mini-apps**: pin, unpin and reorder your favorite Spaces and mini-apps in the sidebar and drawer,
  or jump straight to Bottom tabs customization from the same menu, while keeping Ember's warm paper look.

### Research (from Research Organizer), part 2
- **Tests, raw CSV curves & attachments**: log test records (`section: 'tests'`) with specimen type, machine options,
  parameters, results, lab-day checklist and auto/manual effective temperature. Import or paste comma-, semicolon- or
  tab-delimited CSV/TXT data, inspect interactive curves with yield and softening markers, auto-fill yield/softening
  metrics, attach files on disk under `research_files/`, and compare results and overlaid curves across tests.
- **PDF library & Ask AI**: keep PDFs on disk under `research_files/pdfs/`, link them to papers, open them with the
  system viewer, and ask AI about your Papers list (titles, authors, year, status, notes and abstracts only; hidden
  when AI help is switched off).
- **Windows tools & RO v2 export**: open or create each test's folder under `Documents/Research Tests/`, save up to
  7 daily rolling backups under `Documents/Research Tests/_backups`, export full Research Organizer v2 JSON backups
  (with optional PBKDF2-SHA256 + AES-GCM 256 password encryption), and import `tests` and `docs` from RO v2 backups.

### Finance hub, part 3: transactions, analysis, budgets, forecast & read-only MCP
- **All transactions** (Wallet → ⋯ → All transactions, and on the Entries header): unified searchable list across all
  accounts, filterable by account, category, direction (All / Expense / Income / Transfer), and source (All / Bank /
  Manual), with near-duplicate filtering, inline category overrides that can learn a rule for future syncs, and one-tap
  CSV export of the filtered rows.
- **Analysis & budgets** (Wallet → ⋯ → Analysis & budgets): transfer-adjusted net cash flow (matching own-account
  transfers across accounts within ±3 days and 2% FX tolerance), month-over-month comparison, paper-look category
  spending bars, per-category monthly budgets with 80% warning and 100%+ alerts, recurring payment detection, 1–3 month
  cash-flow forecast, and a categorization rules editor.
- **Time-Weighted Return (TWR)** on Investing when Trading 212 snapshot history is available, accounting for deposits
  and withdrawals.
- **Read-only MCP server** (`bin/ember_mcp.dart`): local JSON-RPC 2.0 stdio server exposing 9 strictly read-only tools
  (`get_overview`, `list_accounts`, `list_transactions`, `spending_by_category`, `list_budgets`, `list_recurring`,
  `get_portfolio`, `get_cashflow_forecast`, `get_sync_status`) for Claude Desktop and Claude Code. See
  [docs/FINANCE.md](docs/FINANCE.md).

### Research (from Research Organizer), part 1
- **Research** is a new app with eight sections, the same as Research Organizer's: Research plan, Testing plan,
  Results, Annealing, Papers, Notes, Discussions and Next steps. Every field, option and sort order is the same.
  Open it from Home, from a Lab space, or put it on the bottom bar (Me → Bottom tabs).
- **Import from Research Organizer**: pick a full backup made in Research Organizer (password-locked ones too). Ember
  shows what the file holds before writing anything and saves a safety copy first. Rows keep their ids and edit
  times, so importing again, or a newer file later, updates instead of doubling, the newer edit wins on either side,
  and deletions made in Research Organizer are honoured. Fields Ember doesn't show yet are kept as they are.
- **Synced and backed up** like the rest of Ember: research rows, specimen types, machines and the research profile
  travel to the other devices through the laptop and are in every backup and merge.
- **Next steps in To-do**: open research next steps also appear under Lists → To-do (Open, Today, Important, Done)
  in a Research group. Tick them off there or tap to open them.
- Tests with raw curves and files, the PDF library and Ask AI about papers come in part 2.

### Finance hub, part 2: link your banks
- **Link a bank** in Wallet → ⋯ → Connections and sync: pick ABN AMRO, Revolut, Eurobank or any of 2,500 European
  banks, approve read-only access at the bank, and Ember comes back with the consent. On a phone it opens by itself;
  on a computer you paste a short code.
- Linked accounts land on your existing bank cards, savings and other currencies get their own, and a first sync
  brings in up to a year of transactions. Transactions you imported from a bank file are not doubled.
- **Reconnect** renews a consent before it ends (the Spending banner warns two weeks ahead); **Disconnect** ends it
  and keeps your history.

### Quicker to use, and more private
- **Search jumps straight there.** Type part of an app or setting ("wea", "dark mode", "fingerprint") and a
  **Go to** row opens it. Chips narrow results to tasks, notes, events, money, spaces, shopping or habits. What you
  typed can become a task in one tap, dates included. With nothing typed, **Jump back in** shows the places you
  open most.
- **App lock** (Me → Privacy): a PIN plus fingerprint, face or Windows Hello, locking again after the time you
  choose. Off unless you turn it on.
- **AI help can be switched off.** The AI tab, Claude tile and "Ask" buttons go away, and Home's ask bar becomes
  a quick add for tasks. Switch it on again and the AI tab returns to its place.
- **Quiet hours** for notifications, 22:00 to 07:00 by default: alerts wait for the morning; your own task
  reminders and briefing times still ring.
- **Usage and errors** (Me → Privacy): start-up time, what you open most and a log of any errors, kept only on
  the device, with Copy all for bug reports.

### Finance hub, part 1: Trading 212 and the groundwork for bank sync
- **Trading 212** in Investing: add a read-only API key under Wallet → ⋯ → Connections and sync, and Ember
  reads cash, invested value, profit and loss, dividends and every position. It counts in the portfolio total
  and appears as an account, so net worth includes it.
- **Connections and sync**: keys stay in this device's secure storage and are never synced. The device with the
  keys fetches when the app opens (at most hourly), every 6 hours while it stays open, and on Sync now. A log
  shows every run and its errors.
- **Enable Banking** key setup for ABN AMRO, Revolut and Eurobank, a reconnect banner before a bank consent ends,
  category rules, ECB exchange rates and new finance tables (schema 9). Linking banks from the app comes next.
  See [docs/FINANCE.md](docs/FINANCE.md).

### Hub is now Ember
- **New name and icon.** The icon is a grid of paper tiles on a dark ground with a terracotta ember at its
  centre, in the same colours as the rest of the app, with a monochrome version for Android's themed icons. It
  shows on the launcher on Android, iPhone and Windows, in the Windows title bar, next to the side bar on wide
  screens and under Me → About.
- **Updates install over the old app.** The Android app id and signing key are unchanged, so Ember replaces Hub and
  keeps every note, task and setting. Backups made by Hub import as before, and phones and the laptop keep syncing
  while they are updated one at a time.
- The release files are now `Ember.apk`, `Ember-windows.zip` (run `Ember.exe`) and `Ember.ipa`. On the laptop,
  `server/setup-server.ps1` (was `setup-hub-server.ps1`) swaps the old Hub startup shortcut and firewall rules for
  Ember ones; unzipping the new build over the old folder also keeps an existing startup shortcut working.
- Exports are now called `ember-backup-DATE.json` and `ember-wallet-DATE.csv`.

### Small fixes
- A task you are editing is saved when you switch away from the app, so nothing is lost if the phone closes Ember
  in the background.
- When syncing with your own computer fails three times in a row, a small dot appears on your profile picture on
  Home. Me → Sync says what is wrong; the dot goes away after the next good sync.

### Merge your phone and PC without losing anything
- **Import → Merge** (was "Add to what's here") now combines two devices properly. Items are matched by their sync
  id instead of their number on the device, so a note from the phone can no longer overwrite a different note on
  the PC that happened to share its number. Links survive too: a space's notes, savings moves and habit check-ins
  follow their parent. When the same item was edited on both, the newest edit wins; nothing is deleted on either
  side, settings and mail accounts already on the device stay, and merging the same file twice adds nothing twice.
- **Safety copies**: before every merge or replace, and the first time a device syncs with the laptop (on both the
  device and the laptop), Hub saves a full copy under Import and export → Daily copies, labelled "before merge",
  "before replace" or "before first sync". The last 10 are kept, apart from the 14 daily ones.
- **Sync** now notices changes in every synced part of Hub (spaces, habits, shopping, savings, work log and more),
  not only notes, tasks, calendar and wallet, so they reach the other devices within seconds.

### A calmer, hand-set look, and Shopping in Lists
- **New look**: Hub now borrows the typography and colours of the owner's study site. Page titles, greetings and big
  numbers are set in Source Serif 4 at a medium weight, the interface stays in Inter, and the ground is warm paper
  (light) or charcoal (dark) with a clay accent. Cards are flat with a thin hairline instead of floating blocks,
  tabs are words with a short clay underline instead of filled pills, app marks are softly tinted squares instead of
  bright discs, the Home weather card is a plain paper card, icon buttons lost their grey circles, and the sparkle
  icons are gone. Accent choices are now Clay, Sage, Plum, Ochre, Harbour and Ink; dark mode offers Charcoal or True
  black. Everyone starts on Clay and Charcoal once; pick again under Me, Appearance.
- **Lists**: Shopping now sits in Lists next to To-do and Notes: tap "Shopping" in the title. The Shopping tile on
  Home and the Shopping widget open it there.
- **Repeats keep their day**: a monthly task on the 31st comes back on the 28th in February and on the 31st again
  in March (it used to stay on the 28th). Yearly tasks on 29 February work the same way. New: "Every two weeks".
- **Quick add understands more**: "next friday", "next week", "next month", "in 3 days", "in 2 weeks",
  "on the 15th" and "every other week".
- **Midnight**: Habits, the Calendar's today marker, and the Habits and Countdown widgets move on to the new day by
  themselves when they stay open over midnight.
- **Weather**: removing a city can be undone for a few seconds, right in the city list.
- **Calendar**: pull down on the day list or the agenda to fetch subscribed calendars again.

## November 2026

### Weather: a readable rain chart and correct numbers
- **Rain chart**: bars are now placed by time, so the two radar hours no longer squeeze the model hours into a
  quarter of the width, and the time labels are real clock times (whole hours) instead of one middle label that sat
  at the wrong place. The height follows Light, Moderate and Heavy bands with a legend on the side, and a dashed line
  shows where radar hands over to the model. Touch or drag the chart to read any step; the line above names the
  heaviest moment. Colours keep their contrast in light and dark.
- **Fixes**: just after midnight Buienradar's last steps of the evening were put a day ahead; Open-Meteo's
  15-minute rain was drawn 15 minutes late; drizzle under 0.1 mm/h was drawn as rain while the summary said dry;
  the chart now refreshes itself every five minutes and says so when radar is unreachable instead of vanishing.
- **Metrics**: the first hour shows the current temperature and sky, the day list title matches its ten days,
  wind shows its direction plus gusts (mph with Fahrenheit), and UV index and pressure were added. Cities in
  another time zone now line up their hours and the Home card with their own clock.

### Lists, a better calendar, purchase goals and easier mail
- **Lists**: To-do and Notes are now one app with one tab. Tap "To-do" or "Notes" in the title to switch; Lists
  opens on the one you used last. A bar or start tab that had Notes now opens Lists.
- **Calendar**: the day list shows start and end times with the calendar's colour, empty days offer "Add event",
  long-press a day to add an event there, the event sheet says how soon it starts and can duplicate, new events
  start at the next full hour, calendars are picked with colour chips, all-day reminders ring on the day at 9:00,
  and the week view is in the phone's view menu.
- **Wallet goals**: plan a purchase with a price, an optional date, link and notes; put money aside, see what is
  needed a month or a week and whether you are on track, then mark it as bought. A Goals widget for Home, and the
  Hub agent can read and propose goals.
- **Mail setup**: start from your address; Gmail, Outlook, Proton (Bridge), iCloud and Yahoo fill in themselves,
  other domains are looked up. Short steps per provider, a connection test with plain explanations, and accounts
  that are easy to edit or remove.
- **Fixes**: Home's greeting, Today strip and weather stay current; past rain times are dropped; reading a note no
  longer marks it edited; notes save when you leave the app; search results follow changes; the AI chat always
  answers, even after an unexpected error.

## October 2026

### Real supermarket offers
- Shopping's **Best prices** now looks up this week's real offers at 16 Dutch chains through PrijsProfeet, moves
  each item to the chain where it is on offer cheapest, and shows the price, the old price and until when. What
  no chain has on offer is still checked by your AI.
- Regular shelf prices too, from Checkjebon's open data: items not on offer go to the shop where they are cheapest
  per kilo or litre, with the product found shown under the item.
- The release page now always points at the newest build.

### Home layout fixes
- The ask bar and the tab bar are one frosted panel, so apps no longer peek through between them.
- A small widget alone on its row takes its wide form instead of leaving half the row empty.
- The Edit home button is now on the left and your profile picture on the right.
- Small widgets keep their figure in the middle of the card, and Home scrolls far enough that the last widget clears
  the bottom bar, in Edit home too.

### Your tabs, an agent that can change things, and 22 fixes
- **Choose your bottom tabs**: pick which tabs sit next to Home (Calendar, Wallet, To-do, AI, Notes), drag them into
  order and choose the tab Hub opens on. Hold the bar, or go to Me > Navigation.
- **Top of Home**: switch the greeting, weather card, Today strip and apps on or off, show apps grouped or as one
  grid, and drag apps into your own order.
- **Text size**: Standard, Larger or Largest on top of your phone's own setting. The black dark background is now
  called True black.
- **The Hub agent can change things**: edit, reschedule or delete tasks and events, add to or rewrite notes, edit
  recurring payments, add savings deposits, set your monthly budget, log Job hours, add important dates to a space
  and tick habits. Every change is a card with what it was before; deletes are red. **Add all** for several cards,
  and **Undo** after any of them.
- **Ask AI from inside apps**: Explain my month (Wallet), Plan my week (Calendar), Prioritise (To-do), Summarise
  (Notes).
- Home and Wallet always agree on what is left to spend. The Work widget shows overtime or hours owed. The Clock
  widget opens Calendar.
- Fixes: edits in the task, shopping and event sheets are no longer lost when you swipe them away or press back;
  date pickers no longer crash on old or far-off dates; Undo always undoes the last thing; "Clear all" done tasks
  asks first; Duplicate keeps a task's details; an all-day event's start no longer jumps to 23:00; new events start
  on the hour; mail dates show the year when needed; several sheets no longer overflow with large text or the
  keyboard up; the Job + button no longer covers the day counts; Wallet scrolls under the glass bar.

### Wallet tab, an agent that knows your data, Job hours
- **Wallet is a tab** next to Home, Calendar, To-do and AI. Back from any tab goes to Home; back on Home closes the app.
- **Am I on track?** Wallet's "Day by day" card: a bar per day, no-spend days, safe to spend today, where the month will
  end, and bills still to come. Rent and other recurring bills count as fixed costs, so an early-month rent payment
  no longer looks like overspending. Savings goals with a deadline say whether you are ahead or behind plan.
- **The Hub agent sees everything**: calendar for any dates (all calendars, repeats, all-day events), recurring
  payments and subscriptions, transactions, balances, savings, investments, notes, tasks with or without dates,
  habits, shopping, spaces, work log and weather. Changes still wait for your tap on Add.
- **Chat history**: every conversation is kept, with a History page to reopen, search, rename or delete them.
- **Token usage**: per message, per conversation, and totals for today, this month and all time, with cost for
  OpenRouter models.
- **Job hours**: hours worked or planned per day (or start and end times), contract hours per week or per weekday,
  and an overtime balance or hours still owed for the week, month and year.
- **Edit home, reworked**: tap or hold anywhere on a widget, Done sits at the bottom, one damaged widget no longer
  resets the whole layout, and Weather shows a "Choose a city" card instead of an empty slot.
- **Widgets open their app after resizing**: at Medium and Large the whole card opens Wallet, Tasks, Habits and so
  on, not just the small link in the corner.
- The ask bar on Home uses the same see-through glass and font as the tab bar.

### Fixes
- Empty screens scroll instead of overflowing on small phones.

### Simpler AI tab, and OpenRouter
- The AI tab is now the chat itself: a Chat or Hub agent switch, the conversation and a box to type in. A small model chip at the top opens AI settings. There is a Stop button while it thinks, a copy button under each answer, and a New chat button.
- OpenRouter: one key, any model. Paste any API key and Hub works out whose it is (OpenRouter, Anthropic, OpenAI, DeepSeek or Groq), checks it and is ready. With OpenRouter you pick from its live model list, with prices, and a few suggestions on top.
- Busy or rate-limited providers are retried once or twice before Hub shows a plain message.
- Claude Code (your Claude plan) is now in both builds.

### Claude plan through Claude Code
- Personal build only: AI chat, the Hub agent and the shopping price check can use your own Claude plan through Claude Code, on your computer or on the laptop running Hub in Server mode. If it cannot be reached, Hub opens the Claude app instead.

### iPhone
- Hub now builds for iPhone. The release has an unsigned `Hub.ipa` you install with Sideloadly or AltStore and a free Apple ID, no paid developer account.
- Reminders work on iPhone too; Hub asks for notification permission the first time you set one.

### Taps and more
- Every tap on Home lands: the gaps between app and shortcut rows used to swallow taps, and holding an app tile now starts editing Home instead of only showing a tooltip.
- Shortcuts open their apps more reliably on Android 11 and newer.
- AI chat remembers your last conversation, offers starter suggestions and can use a short summary of your day if you allow it.
- Search also finds recurring payments, saved space items, shopping and habits, and remembers recent searches.
- Optional end-of-day summary, and a tidier settings page with an About section.

### AI that works
- Two ways to pay: your subscription (through the Claude app, no API cost) or your own API key for Anthropic, OpenAI, DeepSeek or Llama. Keys live only in secure storage, with a test button and plain error messages.
- AI chat and a Hub agent: say "12 euro lunch" or "note: call the landlord" and confirm the cards it proposes.
- Shopping price check runs in the app with an API key.

### Fixes and polish
- Repeating tasks no longer duplicate; notes no longer double-save; calendar events right on clock-change days; notification taps open the right page.
- Wallet: no double saves, recurring payments booked once, cents kept on edit, "1.234,56" style numbers parse.
- Flatter cards, sliding pill toggles, quiet loading placeholders, no overflow on small phones or with large text.

### Spaces, customization and polish
- Spaces: make your own sections with a name, icon and colour; each gets dates, meetings, a plan, saved items and its own calendar, and appears on Home. Choose which apps Home shows.
- Home: widgets move out of the way as you drag, undo after removing, live previews in the gallery, new Month, Countdown and Focus widgets.
- Appearance: six accent colours, black or dark grey background, compact spacing, hide the greeting.
- To-do: hold a task to move it to today, tomorrow or next week, duplicate or delete; undo after ticking; sort options; quick add shows what it understood.
- Notes: hold a card to pin, recolour, copy or delete; list or grid; sort options.
- Habits: hold for a month view and tick any past day.
- Wallet: budgets on track or over, search, swipe to delete, spending patterns, upcoming bills strip, price-change notes, "remind me to cancel", save on payday.
- Faster start and lighter redraws; fixes for Weather and Mail spinners, calendar times on clock-change days, and small-screen overflows.

### AI tab and easier editing
- AI replaces Me in the bottom bar. Settings now open from your profile picture on Home.
- AI tab: what works today (shopping price check, Claude) and what is coming: DeepSeek, a model picker with a recommendation for each, your own API key, a Hub agent and personal agents.
- Hold any Home widget to start editing; controls now sit above each widget instead of covering it. Resetting the layout asks first.

### Wallet targets
- Monthly spending target: what is left, a daily allowance, whether you are on pace, bills still to come, no-spend days.
- Net worth across cards, savings and investments; round-ups into a savings goal; categories compared with your usual month.

### New look
- Black background in dark mode, flat cards without outlines, pill-shaped tabs and filters, round icons.
- Big balances with smaller cents; Wallet opens on the month's net figure with round Add, Recurring, Year and Import buttons.
- Plain sentence-case headings instead of small capitals.

### Automations, backup and habits
- Automations (Me → Automations): morning briefing, bill reminder the evening before, low-balance warning two days ahead, Sunday week review, overdue-task nudge, habit reminders. Each can be switched off or retimed.
- Backup (Me → Backup): save everything to a file, restore it on any device, and an automatic daily copy kept for two weeks.
- New Habits app and Home widget: daily or chosen days, streaks, 30-day rate, reminders.
- A fresh install starts with your open tasks as well as your recurring list.
- Small vibrations when ticking tasks and shopping items.

### Home and shortcuts
- Home is now a dashboard. Hold a widget to resize, reshape, restyle, recolour, move or remove it; add from 18 widget types.
- Shortcuts widget: open X, Instagram, Reddit, TikTok, GitHub, LinkedIn, Outlook, Gmail, banks or any link in one tap.

### Shopping
- New Shopping list: one line of input, items sorted by the cheapest shop for their kind, editable rules, remembered choices, and a Claude check for current prices.

### Wallet
- Bank cards with balances, monthly in and out, next payment and per-card recurring payments.
- Starter list of recurring payments, restorable from Recurring → "Add back my usual list".
- Savings goals and an investment portfolio with live prices.
- Month picker with "Now", swipe between months, year overview, CSV export.

### Planning
- Job and University spaces with dates, meetings, plans and saved items; Job has a work-day log.
- To-do: quick add in plain words, repeating tasks, Done and Snooze from the notification.
- Notes: colours, checklists, masonry layout.
- Calendar: swipe between periods and an endless agenda.

### Everything else
- News with General, Netherlands, Greece, Politics, AI, Tech, Investing, Economy, Sports and Science.
- Weather place picker and "use my location"; Buienradar for the next hours, Google Weather optional.
- Larger, cleaner text throughout.
- Fixed: daylight-saving days shifting dates; stale months showing in Wallet; Today missing items.

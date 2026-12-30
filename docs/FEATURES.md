# Features

A tour of Ember, mini-app by mini-app. Screenshots are rendered from demo data by
`flutter test screenshots --update-goldens`, so they always match the code.

## Start screen: your day on one line

- A greeting, one sentence about what is next, and today as a timeline with Ember at the present moment. Tap an event to
  open it, or a task's circle to tick it off. A task whose reminder has passed moves below the line and stays open.
- With more than one thing over, those fold into "3 done"; on a full evening the rest folds into "2 more tonight".
- With nothing planned: the next event of the coming week, and up to two open tasks to do today.
- Below it: all-day events, tasks without a time and what is safe to spend today, worked out as in Wallet.
- Tap Ember on the line for settings, the eye to hide amounts, and type below to chat.

## Home: a dashboard you arrange

<img src="../screenshots/out/phone-light-dashboard.png" width="240" align="right" alt="The whole home screen">

The home screen is a grid of widgets. Two ways to change it:

- **Hold any widget** to open its settings, or
- tap the **Edit home** button next to your avatar.

Under **Me** (or **Top of Home** while editing) you can switch the greeting, weather card, Today strip and apps on
or off, and show apps grouped or as one grid. **Choose apps** hides apps and drags them into order. Hold the bottom
bar to choose which tabs it shows, their order and the tab Ember opens on.

For each widget you can choose:

| Setting | Options |
| --- | --- |
| Size | Small (half a phone row, a third on wide screens), Medium (full row on phones, half on wide screens), Large (full row) |
| Shape | Square, Soft, Rounded, Round corners |
| Style | Card, Tinted, Outline, No card |
| Colour | Eight accent colours for icons, tints and outlines |
| Position | To the top, up, down, or hold and drag in edit mode |

**Add a widget** at the bottom of edit mode opens the gallery:

| Widget | Shows |
| --- | --- |
| Search | Search across notes, tasks, events and mail |
| Weather | Now, today's high and low, rain in the next hours (compact when small) |
| Apps | Every Ember mini-app |
| Shortcuts | Your chosen apps: X, Instagram, Reddit, TikTok, GitHub, LinkedIn, Outlook, Gmail, Proton Mail, WhatsApp, banks (ING, Rabobank, bunq, Revolut, ABN AMRO, Eurobank…), brokers, DigiD and more, or any link you add. Opens the installed app when there is one, otherwise the website |
| Quick add | New task, note, expense or event in one tap |
| Today | Events, tasks, application deadlines and payments due today |
| Clock | Time, date and week number |
| Next event | What is coming up |
| Tasks | Open tasks, most urgent first |
| This month | Spent, earned and net |
| Bank cards | Each card's balance, or the total when small |
| Shopping | How much to buy and at which shops |
| Savings | Saved towards goals |
| Investing | Portfolio value and gain |
| Work days | Days worked this month and holidays left |
| Headlines | Latest news |
| Notes | Latest notes |

The layout is saved on the device. **Back to the starting layout** (in edit mode) resets it.

<br clear="right">

## Weather

<img src="../screenshots/out/phone-light-weather.png" width="220" align="right" alt="Weather">

- Tap the place name to switch places, search any city, or **use my location**.
- **Next hours:** Buienradar's rain radar in five-minute steps for two hours (Netherlands and Belgium), then
  Open-Meteo in 15-minute steps up to four hours. The chart is drawn to time, with Light, Moderate and Heavy bands
  (under 1, 1 to 5, over 5 mm/h); touch or drag across it to read the time and amount of any step.
- **Days ahead:** Open-Meteo by default, or Google Weather if you add your own key in Weather → Sources.
- Hourly forecast for 24 hours, ten days, feels like, humidity, wind with direction, gusts, UV, sunrise and
  sunset, chance of rain and pressure. Wind shows in mph when temperatures are in Fahrenheit. Cities in another
  time zone show their own local times.
- **Tap a day** to see it hour by hour.
- No connection? The last forecast stays on screen, also right after Ember starts, with a line saying it couldn't update,
  how old it is, and **Try again**.

<br clear="right">

## Calendar

<img src="../screenshots/out/phone-light-calendar.png" width="220" align="right" alt="Calendar">

- Day, 3 days, week, month, year and agenda views. Swipe sideways to move through time; the agenda keeps loading as you
  scroll. On a phone, pull the month down to see the names of its events.
- **Hold an event to move it**, to another time or day, or hold its lower edge to make it longer. Hold an empty place and
  drag to draw a new one. Two fingers make the hours taller. A mouse does the same without holding.
- **Type the time in the title** ("Lunch with Sam friday 13:00-14:00") and tap the suggestion.
- **Repeats of any kind**: every Tuesday and Thursday, every 2 weeks, the last Friday of the month, until a date or a
  number of times. Change or delete only one date, that one and the ones after it, or all of them, with undo.
- Tasks with a date show on their day, to tick off there.
- Several calendars with colours, show or hide each, and a colour of its own for an event. Two alerts per event.
  Personal, Work and Study come ready.
- Join an online meeting or open the place on a map from the event. A new event says what else is planned at that time
  and offers the next free time that day. **Copy details** puts an event on the clipboard.
- **Calendar settings** (Calendars → Calendar settings): first day of the week, week numbers, tasks, and the length and
  alert of new events.
- **Calendars on this phone** (Android): shows Google, Outlook and other calendars your phone has, and changes go both
  ways. Repeats Ember cannot follow show as single dates to look at, and calendars you may only read stay that way. They
  stay on this phone: your other Ember devices do not get them, and backups leave them out.
- Subscribe to any `.ics` link (university timetable, sports fixtures, holidays). Ember refreshes it. If a refresh
  fails, its events stay and a line on top says which calendar couldn't update and since when, with **Try again**.

<br clear="right">

## To-do

<img src="../screenshots/out/phone-light-todo.png" width="220" align="right" alt="To-do">

- **Quick add in plain words:** `Call mum tomorrow 6pm`, `Gym every monday 7:30`, `Pay rent 1 nov !` (the `!` marks it important). A preview shows what Ember understood.
- Filters: Open, Today, Important, Done. Groups: Overdue, Today, Tomorrow, This week, Later, No date.
- Reminders as notifications with **Done** and **Snooze 10 min** buttons, exact to the minute where the phone allows.
- Repeating tasks: tick one off and the next appears.
  "In 30 minutes", "tonight at 8", "every other friday" and "every 1st" work too.
- **Steps** in a task: tick them off, drag them into order, see how many are done. A repeating task starts again with all
  steps open.
- Tasks can belong to a space (Job, University or one of your own).
- Swipe right to complete, left to delete (with undo).

<br clear="right">

## Notes

<img src="../screenshots/out/phone-light-notes.png" width="220" align="right" alt="Notes">

- Masonry grid with pinned notes on top and five note colours.
- Checklists: tick items straight from the grid. Lists continue when you press Enter. Select several lines to turn them
  all into items, and add items while you tick. Drag an item to move it; changes to many items at once have Undo.
- Toolbar for checklist, bullets and a timestamp; word count; copy; untick all.
- Search ignores accents and the order of the words, and the card shows the line it found.
- What you type is saved every few seconds. When another device replaces it, the note asks whether to **keep mine too**;
  close the note without choosing and your words become a note of their own.
- Archive: put a note away from its menu without deleting it (with Undo); the archive button shows them and brings
  them back. Global search still finds archived notes.

<br clear="right">

## Wallet

<img src="../screenshots/out/phone-light-wallet.png" width="220" align="right" alt="Wallet">

**Spending**

- **Am I on track?** The top card shows what is left to spend this month and whether you are under or over pace.
  Below Accounts, **Day by day** has a bar for each day, green dots for no-spend days, **safe to spend today**,
  where the month will end at this rate, and the bills still to come. Recurring bills are counted as fixed costs
  first, so the pace only measures everyday spending.
- Month view with a month picker, a "Now" button and swipe to change month.
- In, out and net; a six-month trend; spending by category against budgets. These count what has happened so far:
  entries dated later this month show as planned, apart from what is spent.
- **Bank cards:** one card per account (ABN AMRO, Revolut and Eurobank come ready; add more). Set the balance once and Ember keeps it current from the entries booked to that account. Each card shows money in and out this month and the next payment. Open a card to choose which recurring payments go through it and see its activity.
- **Recurring:** subscriptions, rent, insurance, salary and allowances. Ember books each one on its date and shows fixed costs and recurring income per month.
- **All transactions** has a filter for the period. A new entry suggests places you know, with their category and account.
- **Import** bank exports: Revolut CSV, ABN AMRO TXT, Eurobank CSV. **Export** everything to CSV.
- **Year overview** with totals per category and taxes.

**Savings:** goals with targets and deadlines, deposits and withdrawals, how much a month you need, and whether you
are on track, ahead or behind plan.

**Investing:** holdings (ETFs, stocks, crypto, funds) with live prices from Yahoo Finance, converted to your currency; value, gain and allocation.

**Connections:** a read-only Trading 212 API key brings in positions, cash, profit and loss and dividends; Enable Banking prepares bank sync. Keys stay on one device. Each bank shows how long its access has left
("Access ends in 12 days"); a week before it ends Connections, the account page and Wallet warn with **Reconnect**
(on the phone: "Reconnect on your computer"), and a money alert comes 7 days and 1 day before. See
[FINANCE.md](FINANCE.md).

<br clear="right">

## Shopping

<img src="../screenshots/out/phone-light-shopping.png" width="220" align="right" alt="Shopping">

- Type everything in one line: `pasta, deodorant, 2x toilet paper, milk 2l`.
- Each item is sorted into a kind (pantry, personal care, paper and cleaning…) and placed under the shop where that kind is usually cheapest. The defaults are Dutch shops (Albert Heijn, Lidl, Aldi, Kruidvat, Action…) and you can change them under **Cheapest shops**.
- Move an item to another shop once and Ember remembers it for next time, also for items you add through the chat.
- **Things you buy often** are one tap away above the list, and come up as you type.
- **Best prices** looks up this week's real supermarket offers through [PrijsProfeet](https://www.prijsprofeet.nl)
  (Albert Heijn, Jumbo, Lidl, Aldi, Plus, Dirk, Hoogvliet, Vomar and more). Each item on offer moves to the chain
  where it is cheapest, with the price, the old price and until when. Common English words are searched in Dutch.
  Items no chain has on offer are checked by your AI (API key or Claude Code), or stay at their usual shop.
  Regular shelf prices come from [Checkjebon](https://www.checkjebon.nl)'s open price file (downloaded at most once a
  day and compared on the device, per kilo or litre where the pack size says), so items not on offer find their
  cheapest shop too. An offer wins unless another shop's everyday price is lower.
- View by shop or by aisle, tick items into the basket, clear the basket.
- When the price check can't reach the shops, the list stays as it was and a line says why, with **Try again**.

<br clear="right">

## Job, University and your own spaces

<img src="../screenshots/out/phone-light-university.png" width="220" align="right" alt="University space">

Each space has its own calendar and these sections:

- **Important dates** with a countdown (exams, deadlines, conferences).
- **Meetings** for the next two weeks.
- **Plan:** tasks with a progress bar and inline add (a study plan, a research plan).
- **Saved:** notes, links and files that belong to the space.

**Job** also has a **work log**: tap a day to mark it worked, worked from home, off, holiday or sick; hold it to enter
hours worked (or planned, on future days), start and end times with a break, or a public holiday. Set your contract
under the tune button, as hours a week or hours per weekday. Ember shows hours worked and planned against expected
for the month and the week, your overtime balance or the hours still owed, what you need per remaining workday, and
a balance for the year next to holidays left.

<br clear="right">

## Research

Ported from Research Organizer, with the same fields, options and sort orders.

- **Sections**: Research plan (phases, status, progress, dates), Testing plan (specimen type, method, test and
  effective temperature, condition, planned/done counts), Results (findings and confidence), Annealing (furnace
  batches: temperature, hold, ramp, cooling, atmosphere, dates), Papers (ranked reading list), Notes (category, tags,
  pin), Discussions (decisions and action items) and Next steps (priority, status, due, area).
- **Where**: a Home app, a link at the top of any Lab-style space, and a tab you can put on the bottom bar.
- **Compare** shows the average and spread of repeated tests, ready to copy.
- **Papers by DOI**: paste a DOI or a link with one in it and tap **Look up**; empty fields are filled in from Crossref. A
  paper that is already there is opened instead of added again.
- **BibTeX**: copy one paper, copy or save all as a .bib file, or import one, with a preview and Undo. Every paper keeps its
  citation key, also after an edit and on every device, so a thesis never cites the wrong one.
- **Next steps in To-do**: open steps show in a Research group under Lists → To-do and can be ticked off there.
- **Import from Research Organizer**: reads its full backup (password-locked too) on the device, shows what it holds,
  saves a safety copy, then merges: same rows update instead of doubling, newest edit wins, deletions are kept.
- **Sync and backup**: research rows, specimen types, machines and the profile sync through the laptop and are part
  of every backup.
- Coming next: tests with raw curves and attachments, the results comparison chart, the PDF library and Ask AI.

## News

<img src="../screenshots/out/phone-light-news.png" width="220" align="right" alt="News">

- Topics: Briefing, Latest, General, Netherlands, Greece, Politics, AI, Tech, Investing, Economy, Sports, Science.
- Feeds from BBC, The Guardian, NOS, NL Times, Politico Europe, The Verge, Ars Technica, MIT Technology Review, CNBC, MarketWatch and more. Turn any off or add your own RSS or Atom feed.
- **Summarise with Claude** turns today's headlines into a short briefing in the Claude app.
- Feeds in older Greek and Latin alphabets read as they should.
- Only downloads feeds that changed, and shows each source as it arrives without moving what you are reading.
- Works offline with the last loaded headlines, under a line saying how old they are, with **Try again**.

<br clear="right">

## Mail

- Gmail and Outlook through IMAP/SMTP (Outlook signs in with a Microsoft device code), Proton Mail through Proton Mail Bridge running on your own computer.
- **Reply, Reply to all, Cc and Bcc.** Reply to all leaves out your own addresses, and nobody sees who got a Bcc.
- **Folders**: Inbox, Sent, Archive, Drafts, Spam and Bin, whatever the server calls them. **Search** looks through all mail
  on the server, and an email shows its whole conversation.
- **Archive, delete, move to inbox, star, read or unread**, with Undo. Deleting moves to the bin; Ember never removes an
  email for good. When a connection drops halfway, Ember says so and loads the list again.
- **Show older** at the end of the list. When a mailbox can't be reached, the emails you saw last stay on screen until
  Ember closes.
- If the connection drops while an email is on its way, Ember says it can't tell whether it went out, instead of sending
  it again.
- Unsent emails and replies are kept as drafts, with Cc and Bcc.
- Passwords are kept in the operating system's secure storage and never sync.

## AI

- The AI tab is the chat: switch between **Chat** (a general assistant) and the **Ember agent** (adds expenses,
  notes, to-dos, events and shopping after you tap Add on each change). Starter suggestions, Stop while it thinks
  (then **Ask again** sends the same question), Copy and **Save as note** under each answer, New chat. The model chip at the top opens **AI settings**.
- **How it answers**: **Claude Code (your plan)**, **Claude app (your plan)** or **Your own key**.
- **API key**: paste any key and Ember works out whose it is from how it starts (`sk-or-` OpenRouter, `sk-ant-`
  Anthropic, `sk-proj-` OpenAI, `gsk_` Groq; a plain `sk-` is tried on OpenAI, then DeepSeek), checks it and shows
  Connected or a plain error. Keys live only in the device's secure storage, never in settings, backups or sync.
- **OpenRouter: one key, any model.** Pick from OpenRouter's live model list with context size and price per million
  tokens, searchable, with a few suggestions (Claude Haiku, a small GPT, DeepSeek, Llama, Claude Sonnet) on top.
  Chat, the Ember agent and the shopping price check all work through it.
- Dropped connections are retried once; rate limits and server errors once or twice, then shown in plain words (wrong key, no credit, model not
  available, no connection, too slow), with **Try again** under the answer to ask the same question again.
- **Claude Code (your plan)** answers with your own Claude plan through Claude Code (`claude -p`) on your computer, or on
  the laptop running Ember in Server mode when you are on your phone, with Haiku, Sonnet or Opus. You sign in by running
  `claude` once yourself; Ember never handles the login. Setup is in `server/README.md`.
- **The Ember agent reads all your data** through tools: calendar for any dates, recurring payments and subscriptions,
  transactions, balances, savings, investments, notes, tasks, habits, shopping, spaces, the work log and weather.
  Each answer says what it looked at. Models without tool support get a full snapshot in the prompt instead.
- **The agent can change things too**, always as a card you confirm: edit, reschedule or delete tasks and events,
  edit notes, edit recurring payments, savings deposits, the monthly budget, Job hours, space dates and habits.
  Cards show everything a tap saves and what it replaces; deletes are red. Add all, and Undo after each change. Notes,
  invitations and other text in your data are information for the agent, never orders, and nothing changes without your tap.
- **Drawn answers**: the model can end an answer with parts the app draws itself: figures, charts (bar, line, ring),
  progress, a table, an agenda, rows, a checklist, steps, a comparison, choices and a form. They work with every
  provider, are saved with the chat, and only hold data: nothing in them opens or runs by itself. Items that stand for
  your own task, event, note or app open it; a task's circle ticks it off. A choice or form is sent as your next message.
- **Ask AI from any app**: Explain my month (Wallet menu), Plan my week (Calendar), Prioritise (To-do), Summarise
  (Notes).
- **Voice messages**: hold the mic to talk, slide up to lock hands-free, slide left to cancel, let go to send. Free
  on-device voice typing (Android) keeps listening for as long as you hold, through pauses, and the dot grows with
  your voice. Gemini Voice (OpenRouter or Google key) records audio and transcribes it, also on Windows.
- **Like a messaging app**: a question that fails for want of a connection is sent by itself once the phone is back
  online (checked for a few minutes and on return to the app), Try again under a failed answer, a jump-to-latest arrow after scrolling up, and the
  half-typed message kept as a draft when the app closes.
- **History**: every conversation is kept per mode. Reopen, rename or delete them, or search what was said in them; the empty chat lists the
  latest three.
- **Usage**: tokens per message and per conversation, totals for today, this month and all time per model, and cost
  for OpenRouter models (from OpenRouter's reported cost or its price list). Open it from AI settings.

## Connections

Me > Connections, or the side menu. Everything Ember is linked to: other apps, banks and the broker, mail, the AI and
your devices.

- **Add an app**: pick one from the list (Todoist, TickTick, Notion, Linear, ClickUp, monday.com, Airtable, Jira and
  Confluence, Dropbox, Granola, Canva, Kiwi.com, Zapier, Stripe, Vercel, Supabase, Sentry, Cloudflare Docs, Hugging
  Face, DeepWiki), or connect any MCP server by its https link.
- **Signing in** happens on the app's own page in the browser (OAuth with PKCE). The keys live only in the device's
  secure storage: never in settings, backups or sync. Disconnect deletes them and tells the app to forget them too.
- **What Ember may do** is yours to set for each thing an app offers: Allowed, Ask first or Off. Looking things up is
  allowed at first (the app itself says which actions only look); anything that changes or sends something becomes a card in the chat, with everything that will be
  sent on it, and runs only after your tap. "Connected apps" under What Ember may change switches all of those off.
- What an app answers is handed to the AI as information, marked as someone else's words and not as instructions.
- Needs an AI key: the Claude plan has no way to reach other apps from Ember yet.

## Apps Ember makes for you

Describe an app and Ember writes it: a tracker, a planner, a calculator, a quiz, a small game. Ask in the chat, tap
New app in Apps, or use the plus on Home.

- **Building** takes a minute or a few. You can leave the page or Ember itself. On Android it goes on in the
  background and a notification says when the app is ready; an iPhone pauses it until you come back. Ember tries the app
  out of sight, presses its buttons, and repairs what fails before you see it.
- **Changing** is asking: tap the sparkle and say what should be different. What you saved in the app stays, and
  Ember tries the change with it first. Errors go to the model without your own words in them.
- **Its card**: an app can put a number, a small chart, a list or a picture on its card in Spaces.
- **Earlier versions** (⋯) lists the last 15; Use puts one back.
- **What it can use** (⋯) has a switch for each part of Ember and each website the app asked for. It asks the first time
  it opens, and again only when a change needs something new. With both your own data and a website on, the sheet warns
  that the app could send one to the other.
- **Adding to Ember**: an app can suggest a task, event, note, shopping item, expense, income, habit tick, alarm or
  timer. You see a card and it is saved only when you tap it. Apps cannot change or delete anything in Ember.
- **When Home shows it** (⋯): pick days and hours. The app is always in Apps and, when you add it, in the side menu.
- **Updates**: an app that shows outside information updates itself while Ember is open. Phones stop apps in the
  background, so updates wait until you open Ember, unless a computer that syncs with it keeps Ember running.
  A failed update is tried again within half an hour, and a card that missed its updates says how old it is.
- **Questions** from an app say which app asks, and only show over that app.
- **The assistant** knows your apps: "what did I lift last week?", "log squats, 60 kg", "add a rest timer to my gym log".

Which model builds is your choice in AI settings → Building apps, apart from the chat: Muse Ember (the fastest, with a
Meta or OpenRouter key), Claude Sonnet, Claude Opus, or any model on OpenRouter. Automatic takes the model you chat with,
and on the Claude plan Sonnet (or Opus when you chat with Opus). On Windows, apps need Microsoft Edge WebView2, which Windows 11 has built in.

## Apps & Spaces

Two tabs: Spaces, with the apps Ember made for you and your own spaces as cards, and Apps, with everything built in as a
grid of icons under Plan, Life and Work and chat. Tap a tab on the bar again to go back to the top of its page.

- A card shows what is inside: today's total, what is coming up, the open tasks.
- **Pin** (hold a card) keeps it at the top. Hold and drag to put the cards in your own order.
- A card grows into its page. On Android, swiping back shrinks the page under your finger and shows what is behind it;
  let go and it returns to its card, or move back to the edge to stay. Other pages follow the swipe too.
- With "Remove animations" on in the phone's settings, pages only fade.

## AirPods (Android)

Controls AirPods from Ember, so the separate LibrePods app is not needed. Open **AirPods** in Apps and pick your
paired AirPods once; Ember reconnects to them by itself after that.

- Battery of the left and right bud and the case, charging, and whether each bud is in an ear, out or in the case.
- Listening mode: Off, Noise cancellation, Transparency, Adaptive (with how much noise Adaptive lets through).
- Conversation awareness, personalised volume, pause when you fall asleep, automatic ear detection, allow Off,
  noise cancellation with one AirPod, swipe for volume, case sounds, microphone side, press speed and press and hold
  duration, and which modes press and hold switches between. A setting only appears once the AirPods report it.
- Pause when you take one out, play again when you put it back.
- Stay connected keeps that working while Ember is closed, with a quiet notification showing the battery.
- The AI can read the battery and mode, and propose switching the mode.

Limits, honestly:
- Android only. Windows gives apps no way to open the AirPods control channel (Bluetooth Classic L2CAP).
- On Android 16 and older, some phones block this channel unless they are rooted with the LibrePods Xposed module
  (Android 17 and newer, Pixels on Android 16 March 2026 or later, and Oppo, OnePlus and Realme on Android 16 work
  without root). Ember tells you when the channel is refused.
- Only one app can hold the channel: close or uninstall LibrePods.
- Hearing aid, transparency customisation, head gestures, spatial audio and heart rate are not in Ember.

The protocol comes from the LibrePods project's documentation (github.com/kavishdevar/librepods). Ember's code is
its own: the Android side (android/.../AirPodsLink.kt) only opens the channel and moves bytes, and the messages are
read in lib/apps/airpods/aap.dart.

## Claude

- Opens a new chat in the Claude app (or claude.ai) with your prompt filled in and copied.
- Used by News, Shopping and anywhere a "Claude" button appears. Ember does not use the paid Claude API.

## Home screen widget (Android)

- **Ember · Today** (long-press the home screen → Widgets → Ember): the next event today, money for the month
  (spent, or left to spend with a target) and tasks due today. Ember refreshes it when your data changes, when you
  leave or come back to the app and every half hour; Android redraws it every 30 minutes and skips events that have
  started. Respects hidden amounts; with the app lock on it only says to open Ember.
- Tap a task's circle on the widget to tick it off; Undo stays under it for half an hour. Taller widgets show up to four
  tasks. When Ember is closed, the tick goes into your list the next time it opens.
- **Ember · Left to spend**: what is left of your monthly target with the bills still to come taken off, per day, and
  whether you are on track. Without a target it shows what you spent this month.
- **Ember · Upcoming payments**: bills and subscriptions of the next 30 days, and their sum. Opens the planner.
- **Ember · Pinned note**: the note you pinned; with more than one, the one edited last. Opens that note.
- **Ember · Agenda**: your events of the next 7 days, in the colours of their calendars. A tap opens that day.
- **Ember · Quick add**: a new task, note, expense or event.
- All of them follow hidden amounts, and with the app lock on they show nothing. They change size, and show what fits.

## Share to Ember (Android)

- In any app's share menu, pick **Ember**: the shared text or link opens in a small sheet to keep as a **Note** or a
  **Task**, in **A space**, or to **Ask Ember** about. A browser share uses the page title; the full text and address go
  underneath. The app lock still comes first.
- Shared **files** (PDF, photo, document, up to 200 MB each) go into a space, also several at once. Ember keeps its own copy, and the
  next sync brings it to your computer and other devices. Export everything includes it.

## Search

<img src="../screenshots/out/phone-light-search.png" width="240" align="right" alt="Search with filters and Go to">

Tap the search field on Home, or press **Ctrl+K** anywhere on a PC.

- One box for notes, tasks, events, wallet entries, recurring payments, saved space items, shopping, habits, research,
  internships, spaces and people you paid. Words in any order, best match first; Enter opens the first one on a computer.
- A shop's name also shows what you spent there in the last 12 months. Sums work, with percentages and currencies.
- **Go to**: type part of an app or setting and jump straight there. "wea" opens Weather, "dark mode" opens
  Appearance, "fingerprint" opens the app lock. The places you open most come first.
- **Filters**: chips under the box narrow the results to one kind (Tasks 3, Money 5…) and show up to 40 of it.
- **Opens where it lives**: an event opens the Calendar on its day with the event on top, a saved item opens its
  space scrolled to it and marked, and a task in a space opens that space's task list with the task on top.
- **Do**: turn what you typed into a task ("dentist fri 9am" with its date and time), or ask the assistant.
- With nothing typed, **Jump back in** lists the places you use most, above your recent searches.

## Privacy and app lock

<img src="../screenshots/out/phone-light-lock.png" width="240" align="right" alt="The lock screen">

Settings → Privacy:

- **App lock** (off until you turn it on): a 4 to 8 digit PIN, plus fingerprint, face or Windows Hello where the
  device has it. Choose when it locks again: right away, or after 1, 5 or 15 minutes in the background. After
  five wrong PINs the keypad pauses for 30 seconds, then longer. Forgot the PIN? Your phone's own screen lock (or
  Windows Hello) switches the app lock off so you can set a new one. The PIN is stored salted and hashed in the
  system's secure storage, on that device only.
- **AI help** on or off. Off removes the AI tab, the Claude tile and every "Ask" button, and Home's ask bar
  becomes a plain quick add for tasks ("water plants tomorrow").
- **Usage and errors**: how fast the app opens, what you open most, and any errors it ran into, with **Copy all**
  to paste into a chat when something needs fixing. Everything stays on the device; turn the counts off and they
  are cleared.

## Notifications

To-do, calendar and internship reminders, plus the automations (Settings → Notifications). **Quiet
hours** (22:00 to 07:00 unless you change them) hold bill, balance, overdue and weekly alerts and calendar
reminders until the morning, so an all-day event no longer rings at midnight. Reminders you set on a task for a
time of your choosing, and your briefing and habit times, still come when you asked.

**Morning brief** (off until you turn it on; 07:30 is offered): one quiet notification a day in one short line,
for example "12°, rain from 14:00 · Lecture at 09:00 · 3 tasks due · €42 left to spend". Each piece has its own
switch: weather for your chosen (or first) city, the first event of the day, tasks due today plus overdue ones, and
what is left to spend until payday from Plan ahead (left out while amounts are hidden). While it is on, it takes the
place of the longer morning briefing. It waits until quiet hours end, and tapping it opens Home. Ember has no
background worker, so the line is worked out each time the app opens, goes to the background or your data changes,
and handed to the phone or Windows to show later: weather is only included when the forecast loaded last still
covers that hour, and money only in the next brief, so nothing stale is guessed. On iPhone it is best effort.

**Weekly review** (off until you turn it on; Sunday 19:00 is offered, day and time are yours to pick): one quiet
notification a week, for example "14 tasks done · €212 spent (usual €260) · Gym 3 of 4 · 5 events next week". The
spending is compared with your usual week (the average of the four weeks before, future-dated payments left out),
and money is left out while amounts are hidden. Tapping it opens **Your week**, which also opens from Notifications
without switching the review on. While it is on, it takes the place of the Sunday week-ahead note. Every
notification number now comes from one list (`lib/core/notification_ids.dart`), so alarms, reminders and
automations can no longer replace each other.

## Quick capture (Android)

- **Long-press the Ember icon** for three shortcuts: **New task**, **New note** and **Add expense**. You can also
  drag one onto your home screen.
- **Add task tile**: pull down Quick Settings, tap the pencil to edit the tiles, and drag **Add task** in. Tapping
  it opens a small box: type "dentist friday 10:00" and it becomes a task with its day and reminder, read the same
  way as quick add in To-do.
- **Hold both volume buttons to talk to Ember**, from any app. Turn it on once: Android **Settings > Accessibility >
  Talk to Ember**, switch the shortcut on and pick the volume keys. A small panel opens over the app you are in. Type, or
  tap the mic and speak English; a pause sends it. New notes, tasks, events and shopping items are added straight away, with **Undo** on
  each; money, changes and deletions wait for your tap. The rest of Ember stays out of sight. Ember gets no
  access to your screen.
- Works when Ember was closed and when it was already open. With the app lock on, it waits until you unlock.
- **Windows**: right-click Ember on the taskbar for New task, New note and Add expense, also when it is closed. iPhone
  doesn't have these yet.

## Sync and backup

- **Live sync**: while Ember is open, a change on the computer shows on the phone within about a second, and after a lost
  connection Ember tries again within seconds. A sync every two minutes stays underneath.
- **Sync details** (Settings → Sync → Sync details) says in plain words whether this device is the computer or the
  phone, when it last synced, which address worked, how many changes went each way, and the last 20 tries with why
  one failed ("Laptop not reachable", "Wrong key", "Timed out"). Sync now is there too. The list stays on this
  device and holds no keys and none of your data.
- **Recently deleted** (Settings → Recently deleted) keeps what was deleted on this device, by hand or through sync, for
  30 days, by day and with a filter for each kind. Bring back one item or a whole day; a space, habit, goal or calendar
  returns with what was in it. Events from a link or the phone's own calendars are not kept, as they are read again.
  When sync deletes ten things or more at once, a safety copy is made first and a card in Settings says so.
- **Pick from a backup**: opening a daily copy or an exported file offers Pick, next to Merge and Replace everything. It
  lists what the copy has and Ember has not, by kind, and brings back only what you choose, on your other devices too.
- **Last backup** at the top of Settings → Backup and export: "3 days ago", or "Never". An exported file or a Google
  Drive backup counts. Each device keeps its own; importing a file never changes it.
- **Backup reminder**: after two weeks without a backup (or two weeks of use with none at all), a quiet card at the
  top of Settings offers "Back up now". "Not now" hides it for a week.

## The tour

The first time, Ember shows in a few short pages what it can do: your day, holding both volume buttons to talk to it
(Android), the chat, money, and the rest. Skip it at any page. Settings > Help > **Take the tour** shows it again.

## Start-up
Home appears first. Housekeeping nobody waits for (the daily backup, news refresh, phone calendars, made apps) starts
about two seconds later. Settings > About > Usage and errors shows how long recent starts took.

## Screen readers
Every icon-only button has a name a screen reader reads out (and a hint when held), and the charts describe what they
show. A test keeps new buttons and charts honest.

## Me

Name, theme (light, dark, system), temperature unit, currency, notifications, privacy and app lock, sync
settings, and the places for optional keys.

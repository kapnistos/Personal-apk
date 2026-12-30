# Privacy

Ember keeps your data on your devices. There is no Ember account, no analytics and no crash reporting.

## What leaves the device, and when

| When | Sent to | What |
| --- | --- | --- |
| Weather opens or refreshes | Open-Meteo, Buienradar | The coordinates of the selected place |
| Weather with your Google key | Google Weather API | Coordinates and your key |
| "Use my location" | BigDataCloud | Your coordinates, to get the place name |
| Shopping "Best prices" | PrijsProfeet (prijsprofeet.nl) | The names of the items on your list, one search each, no account or key |
| Shopping "Best prices", at most once a day | Checkjebon (checkjebon.nl) | Nothing: Ember downloads their public price file and compares on the device |
| Searching for a place | Open-Meteo geocoding | The search text |
| The first start, on its page about the weather | Open-Meteo geocoding | The town that names your time zone (such as Paris), to fill in a first city. No location is read |
| Investing prices refresh | Yahoo Finance | Ticker symbols you entered |
| Tapping Look up for a research paper | Crossref | The DOI you typed |
| News refreshes | Each enabled feed's website | A normal web request |
| Mail | Your mail provider (or Proton Mail Bridge) | Your login and the emails you send, over TLS |
| Adding a mailbox Ember does not know | Thunderbird's address book of providers, the website of your mail domain, Cloudflare DNS | The part after the @; your mail domain's own website gets the whole address |
| Signing in to Outlook mail | Microsoft | The sign-in, on Microsoft's own page |
| The AI chat, when you ask something | The AI provider whose key you added, or your own Claude plan through your computer | Your question, the chat so far, and the parts of Ember needed to answer it, such as events, tasks, notes or amounts |
| Voice typing | The speech service of your phone, often Google's | What you say while the microphone is on |
| Voice with Gemini, when you choose it | Google, or OpenRouter | The recording, with your key |
| Bank link, when you set one up | Enable Banking and your bank | Your approval at the bank; Ember then reads accounts, balances and transactions. The bank sends you back through a page on GitHub, which passes on a one-time code and keeps nothing |
| Trading 212, when you set it up | Trading 212 | Your read-only key |
| Exchange rates, when you use more than one currency | The European Central Bank, Frankfurter | The currencies and dates |
| Google Drive backup, when you switch it on | Your own Google Drive | The backup; encrypted only when you set a backup password |
| Calendars on this phone (Android, when you switch one on) | The calendar storage of your phone | What you add, change or delete in that calendar. The account it belongs to, such as Google, then syncs it as always |
| A connected app (Connections) | That app | What the assistant looks up or, after your tap, sends there. What it answers also goes to your AI provider |
| Sync | Your own computer | Changed rows and files, with your sync key. Not encrypted by Ember: on your home network others on it could read along, Tailscale does encrypt it |
| Building or changing an app | The AI you picked under Building apps | What you asked for and the app's own code; when changing, the names of the fields it saved, never their contents |
| An app Ember made, with a website you allowed | That website | What the app asks for; with parts of Ember also switched on, the app could include what it read there |
| An app Ember made, with AI switched on | Your AI provider, or your Claude plan | The question the app writes, at most 40 a day per app |
| A question in the chat or the talk panel | The AI you picked in AI settings: a provider with your own key, Anthropic with your Claude plan, or the agent on your computer and the provider set up there | The question, the recent part of that chat, your first name, currency and time zone, and what it reads in the parts of Ember you switched on (see below) |
| A question about mail, with Mail switched on for AI | The same AI | Sender, subject and date of emails, and the text of the ones it opens, at most 8,000 characters each |
| Claude buttons | The Claude app or claude.ai | The prompt shown, only when you tap. When that part is switched off for AI, Ember asks first |
| Shortcuts | The app or site you tapped | Nothing from Ember |

Apart from sync with your own computer and an AI server of your own at home, every connection is encrypted. Ember
refuses to open an unencrypted one to a site on the internet (`lib/core/plain_http.dart`).

## What AI may read and change

AI settings → What AI may read and change has a switch for each part of Ember: mail, wallet, calendar, tasks and habits,
notes, shopping, spaces, weather and place, alarms and timers, AirPods, your apps and connected apps. Each is Off, Read,
or Read and change. Three buttons set them all: Private (everything off), Read only, and Everything. Mail is only opened
after a question of its own.

- A new install starts with everything off, and asks with the first question. Who had Ember before the switches keeps
  what was on; mail is off for everyone until switched on.
- Off holds for every way out: the chat with a key, Claude Code, the Claude app, the agent on your computer, the talk panel,
  search, recently deleted things, and the MCP server (`bin/ember_mcp.dart`, which follows the Wallet switch of the
  computer it runs on).
- The agent on your computer gets the switches with each question and closes those parts of the database for itself. One
  that is too old for that is not asked anything while something is switched off.
- Apps Ember made cannot read a part that is off for AI, whatever they were allowed before. An app that uses such a part
  cannot ask the AI at all, because it may have saved something it read earlier.
- Switching something off also means that what was said in chats before that moment is no longer sent. It stays on your
  screen until you delete the chat. What was sent earlier is with your AI provider, under its own rules.
- Calendar holds all events and Tasks all to-dos, also those that belong to a space.
- Mail is read through the inbox only. AI never sends, deletes, moves or marks mail; at most it prepares a draft that you
  check and send. The text of emails is not written to the database or logs, but the answers and drafts it leads to are
  part of the chat, and stay in the chat history and its backups until you delete them.
- The switches belong to one device. They are not synced, not in backups, and a backup never changes them.

## Sync

- Devices sync with your own computer only, encrypted with the sync key. With a device that still runs 1.1.0 or older it is
  not encrypted, and the sync page says so.
- "Find my computer" asks the machines on your Wi-Fi whether they are your computer. They get a random number, not the key
  or anything about you, but can tell that Ember is asking.
- After a sync the phone knows the name of the computer and shows it on the sync page.
- Up to 1.1.0 the key itself went over the network. If that was ever a network shared with strangers, make a new key:
  switch sync off and to Server again on the computer, and fill in the new key on the phone.

## On the device

- The database is in the app's private storage.
- The last forecast of each place is kept in one small file in the app's private folder (`weather.json`), so Weather has
  something to show without a connection. It holds the coordinates of those places, "My location" among them, for up to
  12 places. Forecasts older than three days are not used. It is not synced and not in Ember's backups.
- Emails are never written to the device: Mail keeps the last inbox only while Ember runs. An email you started and did
  not send is kept as a draft, and an attachment only when you keep it in a space. One you open in another app is a temporary copy, cleared
  the next time you open one after a day.
- What you bought before (Shopping) stays on the device and is in its backups. A chat answer saved as a note syncs like
  any other note.
- Mail passwords and tokens are in the operating system's secure storage (Android Keystore, Windows
  Credential Manager).
- Optional API keys stay in the local settings.
- Deleted items stay on the device for 30 days (Settings → Recently deleted) so they can come back. They are not synced
  or in backups; Empty removes them at once, with the files Ember kept for them on that device.
- Android's own Google backup is off for Ember, so its database and saved keys are not copied to Google Drive. To move to
  a new phone, use an Ember backup or sync.
- The app lock's PIN is stored salted and hashed (SHA-256) in the system's secure storage, never in backups or
  sync, so each device has its own.
- The error log and usage counts (Settings → About → Usage and errors) are one small file in the app's private
  folder. Ember has no analytics or crash reporting service: nothing in that file is sent anywhere. Values from your data and full web addresses are left out of it.

## Apps Ember makes

The code of these apps is written by an AI model, so Ember does not trust it. Each runs in a sandbox without network
access, storage or a way to reach the rest of Ember. Everything goes through a small list of requests that Ember checks:

- Its own data, up to 5 MB, and nobody else's.
- The parts of Ember you switched on for it, to read only, and only while that part is on for AI as well. Changing anything in Ember takes your tap on a card.
- `https` pages on the exact websites you switched on, fetched by Ember without cookies. Redirects to other sites and
  addresses on your home network are refused.

`tool/made/sandbox_test.mjs` attacks the sandbox in Chromium and WebKit; run it after changing `assets/made`.
`integration_test/made_web_test.dart` does the same in the web view Ember really uses. Run it on an emulator only,
`flutter test integration_test/made_web_test.dart -d emulator-5554`: it installs over the app on the device and removes it
afterwards.

## The public repository

The public source contains no personal data. The starting list of recurring payments
(`lib/core/db/my_recurring.dart`) is empty there; fill it with your own if you build Ember for yourself.

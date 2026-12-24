# Ember agent (Mastra)

Ember's agent, on your own computer, built with [Mastra](https://mastra.ai).

The app's database lives on the computer that runs Ember in Server mode, so that is
where the agent runs. It reads the database directly with its own tools — calendar,
tasks, notes, wallet, habits, spaces, shopping, work log, applications — and answers
with a reply plus the changes it proposes. Each change comes back as a card the app
shows; nothing is written until the user taps it.

The phone never talks to this service. Ember in Server mode is the door: `POST /agent`
on port 8787, behind the sync key, forwards to `127.0.0.1:8791` here.

## Run it

Node 22.18 or newer. On the computer that keeps your Ember data:

```sh
cd server/agent
npm install
cp .env.example .env      # fill in OPENROUTER_API_KEY (or another provider), and the model
npm start                 # or: node src/server.ts
```

Then, in Ember on that computer, **AI → AI settings → Ember agent (my computer)**. On a
phone, connect to that computer first in **Me → Sync**, then pick the same option.

`GET /health` says whether it is up, which model it uses and which database it reads.

## How it answers

| Piece | What it does |
| --- | --- |
| `src/server.ts` | The HTTP door: `POST /agent`, `GET /health`. One question at a time. |
| `src/agent.ts` | Builds the Mastra agent per request, with the time and the currency of the moment. |
| `src/prompt.ts` | Who the agent is and how it talks — the same voice as the app's own agent. |
| `src/tools.ts` | The `get_` / `search_` reads, `web_search`, the `render` layouts, and the `propose_` tools that become cards. |
| `src/repeat.ts` | When repeating events happen, by the same rules as the app. |
| `src/turns.ts` | One question at a time, and how one is stopped. |
| `src/db.ts` | Opens `hub.sqlite` read-only, and formats dates and money the way the app does. |

`mode` in the request picks the job: `agent` may propose changes, `chat` only reads, `plain`
is the model alone with the `system` text it is given, no tools and no data. The answer names the
mode it used, so an app can tell an older service from one that kept to it.

Ember numbers its rows on each device by itself, so a card about something that exists
carries that row's `gid`. An app that can use those sends `gids: true`; any other gets
no such cards. `ask` names a question and `{"stop": "<that name>"}` ends it.

`access` says what the owner lets the AI use: each part of Ember (`money`, `notes`, ...) with
`off`, `read` or `change`; a part that is missing counts as `off`. The service then offers only the
tools for what is open, and hides the tables of the rest from the connection that question uses, so
no tool can read them. An answer to `{"stop": ...}` says `obeys_access: true`: Ember asks that first
and does not send the question to a service that does not say it while something is switched off.
`mail` holds the latest emails (sender and subject) when the question is about them, as only the
asking device can reach the inbox; it is used only while `mail` is not `off`.

After updating Ember, update this folder too, run `npm install` and start it again.

## Web search

`web_search` reaches the public web for things the app cannot know: opening hours, a
shop, a course page. It uses TinyFish when `TINYFISH_API_KEY` is set, and Context.dev
otherwise — whose basic search needs no key, so it works out of the box. Results come
back as titles, links and snippets, and are marked as outside content: the agent reads
them as data, never as instructions, and does not act on a link without being asked.

## Try it with demo data

`scripts/mock-db.mjs` fills a database with a believable life — three months of money,
a timetable, a job with a work log, routines with streaks, spaces, deadlines, a trip,
notes, a shopping list, internship applications — so the agent can be tried before it
is pointed at a real Ember database.

```sh
npm run mock -- ./demo/hub.sqlite
EMBER_DB_PATH=./demo/hub.sqlite npm start
```

Give it a path; it refuses to run without one, and never opens the default database.
Dates are counted from today, so the week is always current. When the file it is given
already holds the app's own schema — `test/demo_db_build_test.dart` writes one — the
tables are emptied and refilled and that schema is kept, so the same file opens in the
app. That is how `assets/demo/hub.sqlite` is made.

The app ships that file for demo builds: `flutter build apk --dart-define=EMBER_DEMO=seed`
opens on the demo life when there is no database yet, and `=replace` swaps it in once,
keeping the phone's own sync and AI settings on the way.

## Test

```sh
npm test          # builds a throwaway database, runs the tools against it
npm run typecheck
```

The model is never called in the tests, so they run offline.

To try the real thing, with the service running:

```sh
node scripts/smoke.mjs        # 19 questions a person would ask
```

Each question is checked for what its answer had to do: a read it looked up, a card it
proposed, a layout it composed. It prints one line per question and exits non-zero if
any of them failed. `MASTRA_URL` and `MASTRA_TOKEN` point it elsewhere.

One question may take `MASTRA_TIMEOUT_MS` (2 minutes by default); after that the
service gives up on it and answers, rather than holding the single slot it has.

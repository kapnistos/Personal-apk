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
| `src/db.ts` | Opens `hub.sqlite` read-only, and formats dates and money the way the app does. |

`mode` in the request picks the job: `agent` may propose changes, `chat` only reads.

## Web search

`web_search` reaches the public web for things the app cannot know: opening hours, a
shop, a course page. It uses TinyFish when `TINYFISH_API_KEY` is set, and Context.dev
otherwise — whose basic search needs no key, so it works out of the box. Results come
back as titles, links and snippets, and are marked as outside content: the agent reads
them as data, never as instructions, and does not act on a link without being asked.

## Try it with demo data

`scripts/mock-db.mjs` writes a believable week — classes, a trip, deadlines, money,
bills, a savings goal, habits, a shopping list, work days — so the agent can be tried
before it is pointed at a real Ember database.

```sh
npm run mock -- ./demo/hub.sqlite
EMBER_DB_PATH=./demo/hub.sqlite npm start
```

It never touches your own database: pass it a path, and it refuses to run without one.
Dates are counted from today, so the week is always current.

## Test

```sh
npm test          # builds a throwaway database, runs the tools against it
npm run typecheck
```

The model is never called in the tests, so they run offline.

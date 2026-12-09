# Ember server (Windows laptop)

The laptop stays on and does the jobs a phone cannot do alone.

| Job | Status |
| --- | --- |
| Proton Mail on the phone (Bridge runs here, phone connects over Tailscale) | Ready, run the setup script |
| Private network between phone and laptop (Tailscale) | Ready, run the setup script |
| Sync notes, tasks, calendar and wallet between phone and PC | Ready: Me → Sync in Ember |
| Automatic bank sync through Enable Banking | Planned |
| Claude plan for AI (Claude Code on the laptop) | Ready: see below |
| Ember's own agent for AI (Mastra on the laptop) | Ready: see below |

## Setup

1. Copy this folder to the laptop.
2. Open PowerShell **as Administrator** in this folder and run:

   ```powershell
   Set-ExecutionPolicy -Scope Process Bypass
   .\setup-server.ps1
   ```

3. Answer the questions. Each step asks before changing anything.

Nothing is opened to the internet: the Bridge ports only accept connections
from devices in your own Tailscale network (100.64.0.0/10).

## How sync works

Ember on the laptop is the server ("Server" in Me → Sync). Every other
device points at the laptop's Tailscale address with the sync key it shows.
Each change carries the time it was made, and the newest edit wins. Deletions
sync too. Mail accounts and passwords never leave the device they were added on,
and subscribed calendars are downloaded by each device itself.

## Ember's own agent for AI (Mastra on the laptop)

With **AI → AI settings → Ember agent (my computer)**, Ember's agent runs on this
laptop, built with [Mastra](https://mastra.ai), in `agent/`. It reads Ember's own
database here with its own tools — calendar, tasks, notes, wallet, habits, spaces,
shopping, work log, applications — and answers with a reply plus the changes it
suggests. Each change comes back as a card you tap to add, so nothing is saved
without you.

Phones send the question to this laptop over Tailscale (`POST /agent` on port 8787,
with the same sync key), and Ember hands it to the agent on `127.0.0.1:8791`, reachable
from this computer only. Start it before it is used, and keep it with the laptop:

```sh
cd agent
npm install
cp .env.example .env      # OPENROUTER_API_KEY (or another provider) and the model
npm start
```

`GET http://127.0.0.1:8791/health` says whether it is up. Without it, the AI tab in
that mode says the agent is not running and nothing else changes.

## Claude plan for AI (Claude Code on the laptop)

With **AI → AI settings → Claude Code (my plan)**, Ember answers chat,
Ember agent and shopping price checks with Claude Code's headless mode
(`claude -p`), which counts toward your own Claude Pro or Max plan's usage
limits instead of costing per question. On a desktop it runs Claude Code there;
phones send the question to this laptop over Tailscale (`POST /ai` on port
8787, with the same sync key), one question at a time.

1. Install Claude Code on the laptop using Anthropic's official instructions
   (https://code.claude.com/docs/en/setup).
2. Open a terminal and run `claude` once. Sign in with the Claude account that
   has your Pro or Max plan, then quit. Ember never sees this login or its tokens.
3. Keep Ember running on the laptop in **Server** mode (Me → Sync), and point the
   phone at it as a client.
4. In the AI tab tap the model chip, pick **Claude Code (my plan)** and tap **Test**.

If the laptop cannot be reached, or Claude Code there is missing or signed out,
Ember opens the Claude app with the question instead. When your plan's usage
limit is reached, Ember says so; it resets later.

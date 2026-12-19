# Project history

A condensed log of the Claude project that built Ember (Oct to Dec 2026). PR numbers refer to this repo.

## Goal

A personal WeChat-style super app for Windows and Android (iPhone added later as a free unsigned IPA): weather,
mail (Proton via Bridge, Gmail, Outlook), notes, to-do, finance, calendar, news, shopping, work/study spaces and
Claude access using his own Claude plan. Later self-hosted on his own always-on Windows laptop. No cloud account.

## Timeline

- **2026-10-29/30: plan and first builds.** Flutter chosen. Dashboard Home with widgets, Weather (Buienradar for
  the next hours, Open-Meteo/Google for longer), Calendar (Proton Calendar style), To-do, Notes, Wallet (cards,
  subscriptions, savings, investing), Shopping (cheapest Dutch shop: Checkjebon open data + PrijsProfeet offers,
  AI as fallback), Spaces (University, Lab, Job, own spaces), Internships, News (RSS topics), Mail (IMAP),
  sync through the laptop (port 8787), import/export of all data. Permanent Android signing key added.
  Work moved from the private repo to this public repo on 2026-10-30; the private repo is no longer maintained.
- **AI decisions (2026-10-30):** both "My subscription" (hand-off to the Claude app / `claude -p` on the laptop,
  phones relay through it) and own API keys (any provider, OpenRouter model picker). Claude Code option stays in
  the public app. The agent proposes actions and writes only after "Add".
- **2026-11-06:** Notes and To-do merged into one Lists app; Shopping later moved into Lists too.
- **2026-11-16 (PR 2):** weather rain chart and place clock.
- **2026-12-07 (PR 3):** "paper" look based on his study-site style; schema 8 (monthly repeat drift fixed).
- **2026-12-08:** merge-sync without data loss (PR 4, safety copies before merges); renamed to **Ember** with the
  3x3 tile icon (PR 5); finance hub phases 1-2 (PR 6, Enable Banking + Trading 212), bank linking (PR 9);
  one app lock, AI on/off switch, quiet hours, local diagnostics (PR 8). Phone and PC data merged and live sync
  started.
- **2026-12-09:** Research Organizer merged into Ember (PRs 7, 11, 14: Research tab, file sync, overview charts);
  speed pass (PR 13); finance phases 4-8 by Georgios (PR 12: forecast, transfers, MCP); insights, planner,
  net worth, returns (PR 17); Hector's Mastra agent and floating bar (PR 15 via 18); side menu (PR 10);
  Muse-inspired chat-first Home (Georgios's push, then PRs 22-23). PR 19 (space cover pages) was closed on his
  request.
- **2026-12-10:** menu/bar pinning and reset fix, Clock and Convert apps, chat pins (PR 25); AirPods control
  (PR 24); calendar fix (PR 27); round message bar (PR 29); own-account transfers excluded from totals
  (schema 11); Hector's batch merged as PR 38 (schema 14), installed on phone and PC with all data and 4 bank
  connections kept.
- **2026-12-10/11 (Georgios's own pushes to main):** Revolut-style Wallet, AI tab removed (chat lives on Home),
  Lists speed-up, voice messages, AirPods socket fix, AES-256-GCM encrypted backups, Google Drive backup,
  restore verification, pre-upgrade snapshots.
- **2026-12-13:** project moved to plain Claude Code (this folder).
- **2026-12-17/18 (cloud Claude Code, merged with his OK):** voice messages that keep listening through Android's
  short rounds and error 11, one message at a time, a retry after a dropped connection (PR 54); Try again,
  jump-to-latest and chat drafts (PR 55); voice bar redraws alone, markdown kept per turn (PR 56); Share to Ember
  (PR 57); icon button labels (PR 58); send-when-online (PR 59); the Android "Today" widget (PR 60); then widget
  rows that open their page, a bounded automatic resend and fixes for 2x text.

## Plan documents (claude.ai artifacts, his account)

Personal super app plan, Finance hub plan, Research Organizer merge plan, Muse redesign mockup. Links are in the
private notes.

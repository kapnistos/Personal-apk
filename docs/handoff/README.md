# Continuing Ember in Claude Code

Until December 2026 Ember was built in a Claude project (claude.ai) with many parallel threads. From now on it is
continued in plain [Claude Code](https://code.claude.com/docs/en/setup) on Georgios's Windows PC.

Everything Claude needs is in this repo:

| File | What it holds |
| --- | --- |
| [`/CLAUDE.md`](../../CLAUDE.md) | Rules, preferences, build and release steps. Loaded automatically. |
| [HISTORY.md](HISTORY.md) | What was built, when, and which decisions were made. |
| [OPEN-WORK.md](OPEN-WORK.md) | What is unfinished or planned next. |
| [NOTES.md](NOTES.md) | Technical notes per area (sync, finance, research, menu, AirPods, design). |
| [../ROADMAP.md](../ROADMAP.md) | The product roadmap. |

Private things (device addresses, PC paths, sync and signing key copies, screenshots, the unfinished finance
branch) are in a separate private bundle that is never committed. Unzip it into the folder that holds this repo
(for example `C:\claude\`), so that `C:\claude\CLAUDE.local.md` sits next to `C:\claude\personal-apk\`.
Claude Code loads `CLAUDE.local.md` files from parent folders automatically. `CLAUDE.local.md` and
`ember-private/` are also in `.gitignore`, in case they are ever copied inside the repo.

## Set-up on Windows (once)

1. Install [Git for Windows](https://git-scm.com/downloads/win) (default options).
2. Open PowerShell and install Claude Code: `irm https://claude.ai/install.ps1 | iex`
3. Clone the repo: `cd C:\claude` then `git clone https://github.com/kapnistos/Personal-apk.git personal-apk`
4. Unzip the private bundle into `C:\claude\`.
5. `cd C:\claude\personal-apk` then `claude`. Sign in with the Claude account (plan login, no API key).
6. The first time Claude pushes, Git opens a browser window to sign in to GitHub. Optional: install the GitHub
   CLI (`winget install GitHub.cli`, then `gh auth login`) so Claude can open PRs and check builds.

GitHub Actions builds keep working unchanged: the Android signing key lives in the repo's GitHub secrets, so
releases are still signed with the same key and install over the existing app.

## Good first prompts

- "Read CLAUDE.md and docs/handoff, pull the latest main, and tell me where we are."
- "Continue with the next item in docs/handoff/OPEN-WORK.md."

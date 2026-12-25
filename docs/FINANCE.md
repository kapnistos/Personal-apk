# Finance hub

The Wallet reads your bank accounts and your Trading 212 account by itself, so spending, saving and investing
come from the source instead of being typed in. Everything is read-only: nothing here can make a payment or
place a trade.

## How it is put together

| Part | Where |
| --- | --- |
| Tables (schema 9) | `lib/core/db/finance_tables.dart`: `fin_connections`, `balance_snapshots`, `category_rules`, `broker_positions`, `invest_activity`, `portfolio_snapshots`, `fx_rates` (per device), `sync_runs`. Bank transactions are `entries` rows with `source = enablebanking`. |
| Bank aggregator | `lib/core/finance/bank_provider.dart` (interface) and `enable_banking.dart`. Another aggregator (GoCardless Bank Account Data, Salt Edge) is one more implementation of `BankProvider`. |
| Broker | `lib/core/finance/trading212.dart`: GET-only client, per-endpoint spacing, 30 s cache, back-off on HTTP 429. |
| Exchange rates | `lib/core/finance/fx.dart`: ECB daily reference rates. Amounts are stored in the currency chosen in Settings, with the original kept; the rule is in `wallet_currency.dart`. |
| Categories & rules | `lib/core/finance/categorize.dart`: your rules first (plus `learnCategoryRule` from overrides), then the built-in guesses. A category you set by hand (`categoryLocked`) is never overwritten. |
| Transfers & dedup | `lib/core/finance/transfers.dart`: `dedupEntries` (±1 day, same account/amount/description) and `detectTransfers` (±3 days, cross-account opposite-sign within 2% FX tolerance). |
| Budgets, forecast & TWR | `lib/core/finance/forecast.dart`: `wallet.categoryBudgets` + 80%/100% alerts, recurring payment detection, 1–3 month cash-flow forecast, and sub-period Time-Weighted Return (TWR). |
| Sync | `lib/core/finance/finance_sync.dart`: runs when the app opens (at most hourly), every 6 hours while it stays open, and on Sync now. Every run is logged. |
| Screens | `wallet_page.dart`, `transactions_page.dart` (search, filters, inline rule learning, CSV export), `analysis_page.dart` (transfer-adjusted cash flow, MoM comparison, category bars, budgets, rules), `investing_page.dart` (TWR), `connections_page.dart`. |
| Read-only MCP | `lib/core/finance/mcp_server.dart` + `bin/ember_mcp.dart`: local JSON-RPC 2.0 stdio server with 10 read-only tools for Claude Desktop / Claude Code. |

## Keys and where they live

Keys are entered on one device (the laptop is a good choice) and kept in that device's secure storage
(Windows Credential Manager, Android Keystore, iOS Keychain). They are never written to the database, backups or
sync. That device fetches the data; the others receive it through normal sync.

## Trading 212

1. In Trading 212: Settings → API (Beta) → Generate API key.
2. Tick only the read permissions: account data, portfolio, history. Leave order placing off.
3. Optionally restrict the key to your home IP address.
4. Copy the key and the secret (the secret is shown once) into Wallet → ⋯ → Connections and sync → Trading 212.

The API covers Invest and Stocks ISA accounts. Ember stores positions, cash, invested value, unrealised and
realised profit, dividends, deposits, withdrawals, fees and interest, plus one snapshot per day for history.

## Enable Banking (ABN AMRO, Revolut, Eurobank)

Enable Banking's restricted mode is free for linking your own accounts.

1. Sign up at enablebanking.com and open the Control Panel → API applications.
2. Add an application: environment **Production**, keep "generate the private key in the browser". Save the
   `.pem` file it downloads and note the application id.
3. Click "Activate by linking accounts" and link ABN AMRO, Revolut and Eurobank. The application then shows as
   restricted and active.
4. In the app: Connections and sync → Enable Banking → Set up, enter the id and choose the `.pem` file.

### Linking a bank

Connections and sync → Link a bank → pick the country (Revolut is under Lithuania) and the bank. Your browser opens
the bank, where you approve read-only access for up to 180 days. The bank then sends you to
`https://kapnistos.github.io/Personal-apk/eb-callback` (`docs/eb-callback.html`), a static page that hands the
one-time code back: on a phone it opens Ember by itself (`ember://eb-callback`), on a computer it shows the code to
paste in the window that is waiting. The code is useless without the private key on your device.

The first current account goes on the card named after the bank (your ABN AMRO, Revolut and Eurobank cards keep
their colour and history); savings accounts and other currencies get their own cards. Disconnect ends the consent
and turns the cards back into cards kept by hand; transactions stay.

**Before a consent ends.** The end date comes from Enable Banking (`access.valid_until` of the session) and is kept on
the connection (`fin_connections.valid_until`), which syncs, so the phone knows it too. Days left are calendar days
(`consentDaysLeft` in `lib/core/finance/bank_consent.dart`, built on `daysBetween`/`dateOnly`, so summer time does
not shift them). Connections and the bank's account page show a quiet "Access ends in 12 days"; from 7 days left it
turns into a warning, "ABN AMRO access ends in 5 days", with **Reconnect** (the same flow, which renews the same
connection and cards) and the banner at the top of Wallet. Where the bank key is not on the device (the phone) it
says "Reconnect on your computer" instead of offering the button. A money alert (kind `consent`, always on) is
raised once 7 days before (`consent7:<id>:<end date>`, or the first check after that if none ran on the day) and
once the day before (`consent1:…`). It uses the same seen list as the other money alerts, so it is never repeated,
and its notification waits for the end of quiet hours. A reconnect has a new end date and so gets alerts of its own.

The return page needs GitHub Pages on the repository: Settings → Pages → Deploy from a branch → `main`, folder
`/docs`. Add the same address as an allowed redirect URL of the Enable Banking application.

PSD2 only covers payment accounts: savings accounts and credit cards may not be visible and stay as accounts you
update by hand.

### Provider notes

- **ABN AMRO** (`NL`): Enable Banking consents typically last 90–180 days. Manual `.TXT` (tab-separated) exports imported earlier are matched against synced entries by account, date, and amount so nothing is doubled.
- **Revolut** (`LT` in Enable Banking): multi-currency sub-accounts get their own cards (`Revolut USD`, etc.) and amounts are converted to the wallet's currency using ECB reference rates while keeping the original currency and amount. Top-ups / internal moves between ABN AMRO and Revolut are treated as transfers between your own accounts (see below).
- **Eurobank** (`GR`): supports Enable Banking PSD2 sync as well as Greek-header CSV exports (UTF-8 or Windows-1252). Greek uppercase merchant names are accent-normalized when matching categorization rules.
- **Trading 212**: read-only API key (account data, portfolio, history; leave order placing off). Daily `portfolio_snapshots` plus deposit/withdrawal `invest_activity` power the sub-period Time-Weighted Return (TWR) shown on Investing.

## Transactions, Analysis, Budgets & Forecast

- **All transactions** (`Wallet → ⋯ → All transactions`): search across all accounts, filter by account, category, direction (All / Expense / Income / Transfer), or source (All / Bank / Manual), hide near-duplicate entries, tap any row to override its category (optionally learning a `category_rules` rule for unlocked rows), and export the filtered rows to CSV.
- **Analysis & budgets** (`Wallet → ⋯ → Analysis & budgets`): transfer-adjusted net cash flow, month-over-month comparison, paper-look category bars, per-category monthly budgets (`wallet.categoryBudgets`) with 80% warning and 100% over-limit alerts, detected recurring payments, a 1–3 month cash-flow forecast, detected own-account transfers, and a rule editor.

## Transfers between your own accounts

Money moved between your own accounts (ABN AMRO to Revolut, a Revolut top-up, a deposit at Trading 212, savings) is not income or spending. Every transaction stays visible as normal, but these are left out of income, spending, the monthly report, insights, budgets, the forecast, money alerts, the AI's answers and the MCP server. Code: `lib/core/finance/own_transfers.dart`; screen: `Wallet → ⋯ → Transfers between my accounts`.

A transaction counts when any of these holds (in this order):

1. You said so (`entries.transfer_mark = 'own'`), or the bank named one of your own accounts as the other side (`'iban'`, set when a bank sync stores it; matched on the last four digits Ember keeps of each account). `'not'` means you said it is real income or spending, and always wins.
2. Its kind is Transfer.
3. The same amount (2% FX tolerance) leaves one of your accounts and lands in another within ±3 days (`detectTransfers`). The full scan runs over every transaction, so pairs that cross a month end are found too.
4. The other side is your own name as banks show it (set on the screen above; a relative with the same surname but another first name does not match).
5. The other side is the bank or broker of another of your accounts (e.g. "Revolut Bank UAB" on ABN AMRO), or the bank words it as a move between own accounts ("eigen rekening"), or money comes in as a top-up ("Top-Up by *1234").

Tap any transaction to switch "Transfer between your accounts" on or off, or "Let Ember decide" to go back to automatic. The whole thing can be switched off (`money.ownTransfers = off`), which counts them as income and spending again. The mark was added in schema 11 as a nullable column; it syncs like the rest of the row, and older devices simply ignore it.

## Read-only MCP server (Claude Desktop & Claude Code)

Ember includes a local, strictly read-only [Model Context Protocol](https://modelcontextprotocol.io/) server (`bin/ember_mcp.dart`) speaking JSON-RPC 2.0 over stdio. It opens your local SQLite database for reading only, never upgrades it, and refuses a file from another Ember version. It never makes bank/broker API calls, writes to the database, or exposes API keys, PEM files, or session tokens.

### Exposed tools (10, read-only)

1. `get_overview` — monthly income, transfer-adjusted spending, net cash flow, and net worth
2. `list_accounts` — accounts, kinds, currencies, and current balances
3. `list_transactions` — search/filter entries with optional transfer exclusion
4. `spending_by_category` — transfer-adjusted category totals for a month or date range
5. `list_budgets` — monthly target and category budgets with `none` / `warn80` / `over100` alerts
6. `list_recurring` — configured subscriptions plus recurring patterns detected from history
7. `get_portfolio` — broker positions, manual holdings, snapshot summary, recent activity, and TWR
8. `get_cashflow_forecast` — 1–3 month projected income, recurring bills, discretionary spend, and ending balance
9. `get_payday_plan` — what is safe to spend until the next payday, per day, and the payments due before it
10. `get_sync_status` — non-secret connection status and recent `sync_runs`

### Claude Desktop setup

Add an entry to your `claude_desktop_config.json` (on Windows `%APPDATA%\Claude\claude_desktop_config.json`, on macOS `~/Library/Application Support/Claude/claude_desktop_config.json`), pointing `--db` to your local Ember SQLite file:

```json
{
  "mcpServers": {
    "ember-finance": {
      "command": "dart",
      "args": [
        "run",
        "/path/to/Personal-apk/bin/ember_mcp.dart",
        "--db",
        "/path/to/hub.sqlite"
      ]
    }
  }
}
```

### Claude Code setup

Register the server with Claude Code in the repository directory (or pass `EMBER_DB_PATH`):

```bash
claude mcp add ember-finance -- dart run /path/to/Personal-apk/bin/ember_mcp.dart --db /path/to/hub.sqlite
```

## Credits

The Enable Banking request flow and error handling follow
[BankMCP](https://github.com/noskillish/bankmcp) (MIT licence, Copyright (c) 2026 Nils Smed).

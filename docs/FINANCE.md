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
| Exchange rates | `lib/core/finance/fx.dart`: ECB daily reference rates, amounts stored in EUR with the original currency kept. |
| Categories | `lib/core/finance/categorize.dart`: your rules first, then the built-in guesses. A category you set by hand is never changed. |
| Sync | `lib/core/finance/finance_sync.dart`: runs when the app opens (at most hourly), every 6 hours while it stays open, and on Sync now. Every run is logged. |
| Screens | Wallet → ⋯ → Connections and sync; the Trading 212 section on Investing; a reconnect banner on Spending. |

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
`https://kapnistos.github.io/personal-apk/eb-callback` (`docs/eb-callback.html`), a static page that hands the
one-time code back: on a phone it opens Ember by itself (`ember://eb-callback`), on a computer it shows the code to
paste in the window that is waiting. The code is useless without the private key on your device.

The first current account goes on the card named after the bank (your ABN AMRO, Revolut and Eurobank cards keep
their colour and history); savings accounts and other currencies get their own cards. Two weeks before a consent
ends, Spending shows a banner and the bank shows **Reconnect**, which renews the same connection and cards.
Disconnect ends the consent and turns the cards back into cards kept by hand; transactions stay.

The return page needs GitHub Pages on the repository: Settings → Pages → Deploy from a branch → `main`, folder
`/docs`. Add the same address as an allowed redirect URL of the Enable Banking application.

PSD2 only covers payment accounts: savings accounts and credit cards may not be visible and stay as accounts you
update by hand.

## Credits

The Enable Banking request flow and error handling follow
[BankMCP](https://github.com/noskillish/bankmcp) (MIT licence, Copyright (c) 2026 Nils Smed).

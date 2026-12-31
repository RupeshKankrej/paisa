# Expense Tracker App — Product & Technical Spec

Oct 30, 2026 · @Rupesh

## 1. Overview

A personal expense tracker for iPhone (Android later) that turns bank SMS alerts into categorised expenses, tracks spend against a monthly salary and per-category budgets, and shows daily, monthly and date-range dashboards. Offline-first, single user, no backend in v1; an optional account to sync devices is planned (5.28). It goes online for one thing only, and only once turned on: mutual fund prices (5.23).

**Done means:** the app runs on Rupesh's iPhone 15 from a TestFlight or direct Xcode install, ingests HDFC debit/credit SMS automatically via a Shortcuts automation, supports manual expenses, budgets, all dashboards listed below, and has a home-screen widget.

**Working name:** Paisa (placeholder, rename freely). Currency is INR only in v1; amounts stored as integer paise to avoid float errors.

**How to use this spec with Claude Code:** work through Section 4 phase by phase. Each phase has acceptance criteria; do not start the next phase until the current one passes on a device or simulator. Section 5 holds the detailed behaviour for each feature and is the reference while building that phase.

## 2. Platform decision

**Decision: Flutter (Dart) for the app, with thin native layers — Swift for the iOS App Intent and WidgetKit widget, Kotlin for the Android SMS receiver and widget later.** One codebase carries all UI, parsing, budgeting and chart logic to Android unchanged; only the \~5% that touches the OS is written twice.

### 2.1 The iOS constraint that shapes everything

iOS does not let any third-party app read SMS. There is no permission to ask for. The app therefore cannot "watch" messages the way an Android app can. The workaround is a **Shortcuts personal automation** that the user sets up once:

1. Shortcuts app → Automation → "When I get a message" → filter by sender (the HDFC sender ID, saved as a contact) or by message text containing "HDFC Bank".
2. Action: run the app's **App Intent** ("Ingest bank message") with the message body as input. Set the automation to **Run Immediately** (available since iOS 17), so no tap is needed.
3. The intent runs in the background without opening the app, writes the raw text into a shared inbox (App Group container), and returns.
4. Next time the app opens or resumes, it parses the inbox into expenses.

Risks to validate in Phase 0 before writing any UI: (a) the automation fires for SMS from alphanumeric sender IDs like `VM-HDFCBK`; (b) it fires when iOS sorts the SMS into the Transactions filter; (c) the App Intent is reachable without opening the app. If (a) or (b) fails, fall back to the "contains text" filter. A **Share Extension** (share a message to the app) is the manual fallback and should exist regardless.

### 2.2 Why Flutter over the alternatives

| Option | Verdict | Reason |
| --- | --- | --- |
| Flutter | Chosen | One Dart codebase for iOS + Android; mature SQLite (drift) and charts (fl\_chart); `home_widget` package bridges to WidgetKit and Glance; large body of examples for Claude Code to draw on; hot reload speeds iteration |
| Kotlin Multiplatform + Compose Multiplatform | Runner-up | Kotlin is closest to Java; shared logic is excellent, but iOS Compose UI still has fewer worked examples and widget/intent plumbing is as native as Flutter's anyway |
| Native SwiftUI | No | Fastest iPhone result, but the Android app would be a full rewrite |
| React Native | No | Works, but weaker SQLite/charting story and adds a JS toolchain you don't otherwise use |

### 2.3 What the native layers must do

| Platform | Native code | Purpose |
| --- | --- | --- |
| iOS | `AppIntent` in Swift (`IngestBankMessageIntent`) | Entry point for the Shortcuts automation; appends raw text to the App Group inbox |
| iOS | Share Extension | Manual fallback: share a message to the app |
| iOS | WidgetKit extension (SwiftUI) | Home-screen widget reading a summary JSON from the App Group |
| Android (later) | `BroadcastReceiver` for `SMS_RECEIVED` | Automatic capture; needs `RECEIVE_SMS`; fine for a sideloaded personal app, Play Store would require justification |
| Android (later) | Glance widget | Same summary JSON |

### 2.4 Toolchain and accounts

- macOS with Xcode (the MacBook Air), Flutter stable channel, CocoaPods.
- Apple ID: a free account (Xcode "Personal Team") is enough for everything in this spec. App Groups, App Intents, the widget extension and the Share Extension all work with free provisioning. The costs: the install expires every 7 days (re-run from Xcode to refresh; the automation stops while it is expired), no TestFlight, and at most 10 new bundle IDs per week, so keep the App Intent inside the main app target rather than a separate extension. The **Apple Developer Program (USD 99/year)** is optional and only buys TestFlight and a 1-year signature.
- State management: Riverpod. Database: drift (SQLite). Charts: fl\_chart. Widget bridge: home\_widget. Navigation: go\_router.
- Minimum iOS 17 (needed for Run Immediately automations and modern App Intents).

## 3. Architecture

All parsing and business logic lives in Dart; native code only moves bytes in and out of the App Group container.

&#91;embedded content: system architecture · iOS capture path, shared container, Flutter core, widget\]

The App Intent and Share Extension only append raw text to `inbox.jsonl`; the Flutter app parses it on launch and resume and writes `widget_summary.json` after every change, which the widget renders.

### 3.1 Project layout

```
paisa/
  lib/
    core/          money (paise), dates, month keys, result types
    data/          drift tables, DAOs, migrations
    domain/        models, budget maths, parser
    features/
      ingest/      inbox reader, bank templates, dedup
      expenses/    list, add/edit, swipe actions
      budgets/     categories, limits, salary
      home/        month summary
      dashboards/  charts
      settings/    tracked senders, data export
    widget/        summary JSON writer (home_widget)
  ios/
    Runner/        Flutter host
    IngestIntent/  AppIntent target (Swift)
    ShareExt/      Share Extension target
    PaisaWidget/   WidgetKit extension (SwiftUI)
  test/            parser golden tests, budget maths tests
```

### 3.2 Data model (drift / SQLite)

| Table | Columns | Notes |
| --- | --- | --- |
| `tracked_senders` | id, label, match\_pattern, bank | Which messages to parse, e.g. `HDFC Bank` or sender `HDFCBK` |
| `categories` | id, name, color, icon, sort\_order, is\_archived | Seeded with defaults (Food, Travel, Rent, Bills, Shopping, Health, Entertainment, Other); user can add/rename |
| `budgets` | id, account\_id, category\_id, month (nullable), amount\_paise | `month = NULL` is the default limit; a row with a month overrides it for that month. Each account has its own (5.20) |
| `salary` | id, account\_id, month (nullable), amount\_paise | Same override pattern as budgets. Salary accounts only |
| `accounts` | id, name, kind (salary/savings), emoji, color, last4 (nullable), bank (nullable), sort\_order, is\_archived | Phase 15 (5.20). The default account's id is the `default_account` setting, the one the tabs show `current_account` |
| `transactions` | id, type (debit/credit), amount\_paise, occurred\_at, counterparty, account\_last4, bank, ref\_no, source (sms/manual/share/email), category\_id (nullable), account\_id (nullable), note, raw\_text, created\_at, updated\_at | Uncategorised = `category_id IS NULL`; still counted in month totals |
| `balance_points` | id, account\_id, at, amount\_paise | Phase 16 (5.21). What an account held at a moment; balances are computed from these, never stored |
| `transfers` | id, from\_account, to\_account, amount\_paise, occurred\_at, note, from\_message, to\_message | Phase 16 (5.21). Never in `transactions`, so no total picks them up. The two message columns hold the transaction rows a transfer was marked from, as JSON, to put them back |
| `holdings` | id, name, kind (fund/stock), code (nullable), code\_name (nullable) | Phase 17 (5.22). Units, cost and value are computed, never stored. `code_name` is the fund's name at AMFI as picked by the user (5.23); while it is null the code is only a typed note |
| `trades` | id, holding\_id, type (opening/buy/sell), units\_e4, amount\_paise, occurred\_at, account\_id (nullable), message | Phase 17 (5.22). Never in `transactions`. `account_id` is the account that paid or was paid; `message` holds the transaction row it was marked from, as JSON |
| `holding_prices` | id, holding\_id, at, price\_e4, fetched\_code (nullable) | Phase 17 (5.22). Every price, with its date. `fetched_code` is the fund code it was fetched for (5.23), null for a typed one |
| `ingest_log` | id, fingerprint (unique), ingested\_at, status (parsed/ignored/failed), ref\_no, raw\_text, received\_at, source, type, amount\_paise, paid\_on, account\_last4, bank, same\_as, ask\_about | Dedup store: fingerprint = SHA-256 of normalised raw text. Since schema 11 (5.24) it also keeps what each message said, so an entry that was edited or deleted is still known when its payment arrives again. `raw_text` is kept while a message is unread. `same_as` and `ask_about` point to another line of the log |
| `bills` | id, account\_id, name, emoji, category\_id (nullable), amount\_paise, amount\_varies, due\_day (1–31), starts\_on, instalments (nullable), payee (nullable), is\_archived | Phase 25 (5.29). A loan is a bill with `instalments`, the number still to pay when it was added |
| `bill_payments` | id, bill\_id, due\_month (`YYYY-MM`, the calendar month it was due in), transaction\_id (nullable) | Phase 25 (5.29). Unique per bill and month. No transaction means it was skipped |
| `events` | id, account\_id, name, emoji, color, budget\_paise, starts\_on, ends\_on, auto\_add, outside\_limits | Phase 26 (5.30). A trip or event. `transactions` gains `event_id` (nullable) and `event_auto`, whether it joined by itself. The two dates are kept at midday, so that they are the same day in another time zone |
| `wishes` | id, account\_id, name, emoji, price\_paise, category\_id (nullable), is\_need, state (waiting/bought/skipped), ask\_on (nullable), created\_at, decided\_at (nullable) | Phase 27 (5.31). In no total anywhere. `price_paise` is 0 for a shared one until its price is typed; `ask_on` is kept at midday, as an event's days are |
| `goals` | id, account\_id (a savings one), from\_account\_id (a salary one), name, emoji, color, target\_paise, start\_paise, planned\_paise, is\_archived | Phase 29 (5.33). `transfers` gains `goal_id` (nullable). What is saved is computed, never stored |
| `sync_records` | sync\_id, table\_name, row\_key, changed\_at, is\_deleted | Phase 22 (5.27). One for every row that syncs, kept by triggers. `row_key` is the row's id on this device, or a setting's key |

`month` is stored as `YYYY-MM` text and names a period, which is a calendar month or a salary-day period depending on the user's toggle (5.11). All amounts are integer paise; units and unit prices are integers in ten-thousandths (`_e4`). A credit from the tracked account is **income**; a debit is an **expense**. A transfer between own accounts is neither (5.21), nor is buying or selling an investment (5.22).

### 3.3 Shared files in the App Group

| File | Writer | Reader | Shape |
| --- | --- | --- | --- |
| `inbox.jsonl` | App Intents, Share Extension | Flutter app (then truncated) | One JSON per line: `{"text": "…", "received_at": "ISO-8601", "source": "intent"}`. `source` is `intent` for an SMS, `email` or `share`. At most 65,536 characters of a message are kept, cut between words. Quick add (5.19) writes `{"source": "quick_add", "received_at": "…", "type": "debit", "amount_paise": 12000, "category_id": 3, "name": "…"}` and the reader inserts it like a manual expense. From Phase 27 a shared product is `{"source": "wish", "text": "…", "received_at": "…"}` (5.31), with milliseconds so that the same product can be shared again, and from Phase 28 a bill ticked on a widget is `{"source": "bill_paid", "bill_id": 2, "due_month": "2027-01", "received_at": "…"}` (5.32) |
| `categories.json` | Flutter app | `AddExpenseIntent` | `[{"id": 3, "name": "Food", "emoji": "🍔", "type": "expense"}, …]` in the user's sort order, archived ones left out; rewritten whenever categories change and on every launch |
| `widget_summary.json` | Flutter app | WidgetKit | `{"month": "2026-10", "spent_paise": …, "salary_paise": …, "remaining_paise": …, "transfers_paise": …, "top_categories": [...], "daily_spent_paise": [...], "quick_categories": [...], "updated_at": "…"}`. The default account only (5.20); salary and remaining are null when it is a savings account. Remaining counts transfers (5.21) and investments bought or sold with the account (5.22); `transfers_paise` is the net of both, negative when more went out. What investments are worth is never in it. Phase 28 adds the fields in 5.32 and changes none of these |

The SQLite file itself stays private to the app in v1; the widget never opens the database.

## 4. Phase plan for Claude Code

Build in this order. Phase 0 is a spike that de-risks the only part we cannot control (iOS message capture); do it before any UI. Each phase ends with the acceptance checks listed; run `flutter test` and a device install before moving on.

**Order from here:** 20, 21, then **25 to 31, then 22 to 24**. Phases 25 to 31 add tables; built first, those tables get their permanent ids in Phase 22 together with everything else.

| Phase | Scope | Acceptance |
| --- | --- | --- |
| 0. Capture spike | Empty Flutter app + Swift `IngestBankMessageIntent` (in the main app target) writing to App Group `inbox.jsonl`; Shortcuts automation set up by hand on the iPhone; signed with the free Personal Team | Send yourself a test SMS containing "HDFC Bank"; `inbox.jsonl` gains a line without the app opening. Record which automation filter worked |
| 1. Foundation | Project scaffold (Riverpod, go\_router, drift), tables from 3.2, seed categories, money/date utilities, app theme, bottom tab shell (Home, Expenses, Categories, Dashboards, Settings) | App launches on simulator and device; `flutter test` passes on money and month-key helpers |
| 2. Parser + ingest | Dart parser with per-bank templates (HDFC debit, HDFC credit), fingerprint dedup, `ingest_log`, inbox reader on launch/resume, Settings screen to add tracked senders | Golden tests pass for the two sample messages in 5.1; same message delivered twice creates one transaction |
| 3. Expenses screen | Month picker, list grouped by day, uncategorised rows greyed, tap-to-categorise sheet, swipe-left delete with undo snackbar, edit sheet, manual add via FAB | All of 5.2 to 5.4 verified on device |
| 4. Budgets + Home | Salary (default + per-month override), per-category limits (default + per-month override), month-boundary toggle and Period helper (5.11), Home summary (spent / remaining / month picker), Categories screen with coloured progress bars | All of 5.5 to 5.7 verified; totals match a hand-computed month |
| 5. Dashboards | Month-wise expense vs income bars, day-wise spend for a month, date-range chart, budget pie with over-salary handling | All of 5.8 verified against seeded data, including a month where spend > salary |
| 6. Widget | `home_widget` bridge writing `widget_summary.json`; WidgetKit extension with small + medium families; App Group entitlement on all targets | Widget on the home screen shows current-month spent/remaining and updates after adding an expense |
| 7. UI: design system + shell | Theme tokens from 5.12 (dark palette, type scale, radii, category colours), shared widgets (pill bottom nav, floating FAB, filter chips, card list rows, month dropdown, hero number, bottom sheet), app settings button; every existing screen swapped onto the new shell with no behaviour change | Side-by-side with docs/design/reference/ screenshots: nav, chips, cards and FAB match; all Phase 3–5 acceptance checks still pass |
| 8. UI: Activity, Add, Summary | Activity screen (hero total + day-bar chart header, day-grouped cards), month picker sheet (5.13), full-screen Add/Edit sheet with custom keypad and category strip, Summary screen (donut ring with month in the centre, category rows with count, amount and %) | Screens 01–04 and 10 of the reference set reproduced on device; swipe on any chart changes month; swipe-delete, categorise and edit still work; uncategorised rows still dimmed |
| 9. Categories | Category model gains type (expense/income), emoji, colour, sort order; Categories screen (Expense/Income segment, reorderable list, tap-to-edit sheet, swipe-left delete with confirmation that uncategorises transactions, quick-add suggestions, New category); New-category sheet with emoji and colour pickers; category grid sheet with Expense/Income toggle and pencil; category filter sheet from the All categories chip and the Summary pencil; Categories entry in Settings (5.14) | Screens 11–16 and 24–26 reproduced; tap opens the edit sheet and swipe-left shows delete; deleting a category with transactions leaves them uncategorised and still counted; a category added with a custom emoji and colour appears in the add sheet, Summary donut and filter; filter narrows Activity and Summary; reorder persists |
| 10. UI: Budget, Analytics, Settings | Budget screen with per-category budget cards, Add-category picker and keypad sheet with over-salary validation (5.16), allocate sheet; Analytics with 6-period swipe window and amount/percent toggle (5.17), income vs expenses bars, income-left bars, calendar heatmap, grouped Settings list with Categories entry; empty states; light theme variant | Screens 05–09 and 18–23 reproduced; a category budget that would exceed salary cannot be saved; swiping an Analytics card moves only that card; tapping a calendar date lists its expenses, which can be edited and swiped to delete; over-salary pie case from 5.8 still handled; app usable in light and dark |
| 11. Motion + Liquid Glass | Animation pass (5.15): sheet, tab and month transitions, count-up numbers, haptics, hero chart swipe; Liquid Glass treatment on bottom nav, FAB, chips, sheets and the widget on iOS 26+, flat fallback below; Reduce Motion / Reduce Transparency honoured; frame-time budget checked with DevTools | No dropped frames scrolling Activity with 500 transactions on the iPhone 15; glass surfaces visibly refract content behind them on iOS 26; widget matches the app's glass look |
| 12. Polish + release | Share Extension, monthly Excel export (5.10) plus CSV/JSON, backup/restore of the SQLite file, app icon, TestFlight build | Installed from TestFlight; export produces a file openable in Numbers/Excel |
| 13. Name/note + Quick add | SMS party goes into `note`, not the name; row title = name, else note (5.18); one-time migration of existing SMS rows; Name and Note as chips that expand in place into a field with a recent-values row above (5.18); `AddExpenseIntent` App Intent and App Shortcut, run from Shortcuts or Back Tap, with type, amount, category and name prompts and a result card (5.19); `categories.json` in the App Group | A new HDFC SMS lands with an empty name and the party in the note, and the row shows the note; typing a name shows the name instead; old SMS rows the user never renamed are migrated, renamed ones are left alone; tapping the Name chip expands it in place with recent names above it, picking one fills and collapses it, and the chip shows the text afterwards; a Back Tap double-tap on the lock screen adds an expense or an income without unlocking or opening the app, and it appears in Activity on the next launch with the chosen category of the right type |
| 14. Polish | A review of every screen and ten agreed fixes, no redesign (see PROGRESS) | Every screen re-rendered in light and dark, small and large iPhone, large text, with no overflow; existing tests pass |
| 15. Accounts | Several accounts of kind salary or savings (5.20): `accounts` table and `transactions.account_id` with a migration, the Accounts tab's list with add, edit, archive and reorder, an account chip in the add/edit sheet, one current account that Activity, Summary, Budget and Analytics show, salary and limits per account, bank messages routed by last 4 digits, account names in the exports | After the upgrade every existing row is in one salary account and every total on every tab is unchanged; a second account can be added and used, and nothing of one account shows in another; a message with its last 4 digits lands in it; an old backup still restores |
| 16. Balances | Running balances for savings, Set balance, transfers and the combined total (5.21); templates for the bank messages that fail today | A savings balance worked by hand over two months matches and does not reset; a transfer changes both accounts and no spending or income figure |
| 17. Investments | Stocks and mutual funds with prices typed in (5.22), counted in the combined total | Units, invested amount, value and gain match a hand-worked example |
| 18. Automatic prices | Daily mutual fund prices, and stock prices if a reliable free source exists (5.23) | Works offline with the last known prices and their date; nothing but fund or stock codes leaves the phone. Built for funds, and not even codes leave it; no source for stocks may be used (5.23) |
| 19. Email alerts | Bank emails as a second way in (5.24): HDFC email templates, the same payment seen by SMS and email counted once, Unparsed messages read again when a format is added, setup steps in Settings | An HDFC email handed over by the Shortcuts automation becomes the right entry; an SMS and an email for one payment make one entry, in either order; a message waiting in Unparsed is read once its format is known |
| 20. Any bank | The user adds a bank and teaches Paisa its messages (5.25), with no app update | A bank that is not built in is added from sample messages, and its later messages are read; a message that does not match stays in Unparsed |
| 21. Android app | Paisa on Android with its own separate data (5.26) | An Android phone installed by cable reads a new HDFC SMS by itself; the same tests pass; every screen works with no glass; the iPhone app is unchanged |
| 22. Sync-ready data | Permanent ids, change times and remembered deletions (5.27). Nothing online, nothing visible | Every figure is the same after the upgrade; backups from schema 5 on restore; a deleted entry leaves a record of its deletion |
| 23. Account and sync | Sign in on each device; data encrypted on the device before upload (5.28) | Two devices end with the same figures after offline edits on both; the same bank message on both makes one entry; the server holds no readable amount, name or note; a second test user can reach none of the first one's rows |
| 24. Safety | App lock, signed-in devices, delete online data (5.28) | A locked app shows no figure; a removed device stops syncing; deleting online data leaves the device's own copy |
| 25. Bills and safe to spend | Bills and loans with due days, payments matched to bank messages, the "set aside" and "safe to spend" sums, the Plan page, the Budget ring in three parts and the line on Activity (5.29) | A month worked by hand matches to the paisa; paying a planned bill leaves "safe to spend" unchanged; until a first bill is added every figure and screen is as before |
| 26. Trips and events | Budgets with a start and end date, expenses marked to them by themselves or by hand, a dashboard each and a summary at the end (5.30) | Spending on a trip leaves "safe to spend" unchanged until the trip's budget is passed; a trip across a salary day matches a hand-worked example; deleting a trip deletes no expense |
| 27. Should I buy it? | The check with its answers, the waiting list and reminders, opened from Budget, Plan, Shortcuts and the share sheet (5.31) | Each rule gives the answer worked by hand on both sides of its limit, and names itself; checking an item changes no figure; nothing goes online |
| 28. Widgets | Safe to spend, Coming up, Trip, Waiting list and the lock-screen set (5.32) | The daily amount is right the morning after without opening Paisa; a bill ticked on the widget is one entry in Paisa, also when its bank message arrives; the four older widgets are unchanged |
| 29. Goals | Goals kept in a savings account and fed by transfers, their line on Accounts, and the Goal widget (5.33) | A transfer to a goal is in no spending figure and lowers "set aside" and "left" by the same amount; balances and the combined total are unchanged |
| 30. Forecast and category suggestions | The "Until salary day" card on Analytics, and a category suggested from the name (5.34) | The forecast matches a hand-worked month; a suggestion never replaces a category the user picked |
| 31. Insights | Up to three insights on Summary, the Insights page and the month review (5.35) | Every insight matches a sum worked by hand on both sides of its limit; none that compares months appears with fewer than three full ones |

### 4.1 Working agreement for Claude Code

- One phase per session; start by reading this spec and the previous phase's notes in `docs/PROGRESS.md`, end by updating that file.
- Never widen a phase. Anything discovered goes into `docs/BACKLOG.md`.
- Parser and budget maths are pure Dart with no Flutter imports, so they are unit-testable and reusable on Android.
- Every amount in the UI is formatted through one `Money` helper (`₹1,23,456.00`, Indian grouping).
- Prefer `flutter run` on the physical iPhone for Phases 0, 2, 6 and 7; the simulator cannot receive SMS or run the Shortcuts automation end to end.

## 5. Feature specifications

### 5.1 Message ingestion and parsing

**Tracked senders.** Settings lists tracked senders; each has a label, a bank (HDFC in v1; the enum is extensible) and a match rule. A message is parsed only if it matches a tracked sender's rule; everything else is ignored and logged as `ignored`. Default seed: one HDFC rule matching text that contains `HDFC Bank`.

**Parsing pipeline.** `inbox.jsonl` → normalise whitespace → fingerprint (SHA-256 of normalised text) → skip if fingerprint in `ingest_log` → try each template for the matched bank in order → first match wins → insert transaction with `source = sms`, `category_id = NULL`, the parsed `party` in `note` and `counterparty` (the name) left empty (5.18) → log `parsed`. No template match → log `failed` and keep `raw_text` so the user can see it under Settings → Unparsed messages and add it manually.

**HDFC templates (regex, case-insensitive, multiline).** Capture groups are named.

| Template | Fields | Sample |
| --- | --- | --- |
| HDFC UPI debit | `Sent Rs.(?<amount>[\d,]+\.?\d*)` · `From HDFC Bank A/C \*(?<last4>\d{4})` · `To (?<party>.+)` · `On (?<date>\d{2}/\d{2}/\d{2})` · `Ref (?<ref>\d+)` | `Sent Rs.120.00 From HDFC Bank A/C *4321 To SAMPLE ENTERPRISES On 30/10/26 Ref 600000000001` |
| HDFC credit | `INR (?<amount>[\d,]+\.?\d*) deposited in HDFC Bank A/c XX(?<last4>\d{4}) on (?<date>\d{2}-[A-Z]{3}-\d{2}) for (?<party>.+?)\.Avl bal` | `Update! INR 1,23,456.00 deposited in HDFC Bank A/c XX4321 on 28-OCT-26 for NEFT Cr-BANK0000001-DEMO PAY PRIVATE LIMITED-SAMPLE PERSONS-BANKN00000000001.Avl bal INR 2,34,567.89.` |
| HDFC UPI credit | `Rs.(?<amount>[\d,]+\.?\d*) credited to HDFC Bank A/c XX(?<last4>\d{4}) on (?<date>\d{2}-\d{2}-\d{2}) from VPA (?<party>.+?) \(UPI (?<ref>\d+)\)` | Invented values: `Credit Alert! Rs.2,500.50 credited to HDFC Bank A/c XX1111 on 31-10-26 from VPA sample.person@okbank (UPI 600000000123)` |

A template may also name a `balance` group, the "Avl bal" some messages carry; 5.21 says what it is used for. A balance that is missing or unreadable never fails the message.

Date formats to support: `DD/MM/YY`, `DD-MMM-YY`, `DD-MM-YY`. Two-digit years map to 20YY. Amount strips commas and converts to paise. For credits, `party` keeps the whole NEFT/IMPS descriptor; the row title shows the first 40 characters.

**Dedup.** Fingerprint is the primary key. As a second guard, if a new transaction has the same `ref_no`, `amount_paise`, `occurred_at` date, type, bank and account digits as an existing one, or as a message a transfer holds, treat it as a duplicate. Type and digits count because a transfer between two own accounts brings two messages with one ref, and both must be kept (Phase 16). What the messages said is compared (`ingest_log`), not their entries, which may have been edited or deleted. Manual expenses are never deduped, but a message read again from Unparsed asks about one that looks the same (5.24). The last processed `received_at` is stored in settings so the inbox reader can also skip stale lines if the file is ever replayed. A line up to a minute older is still read, as two automations can write at once.

**Other banks later.** Adding a bank = adding a template file in `domain/parser/templates/<bank>.dart` plus golden tests; no UI change.

### 5.2 Expenses screen

- Month selector in the app bar (dropdown; default current month; same component as Home).
- List grouped by day, newest first. Each row, as in reference 01 (Rupesh, Phase 11): emoji on a soft rounded square (or a grey placeholder), title (5.18: the name, else the note), amount (debits plain, credits green with a plus, paise only when there are some). No time.
- **Uncategorised rows are dimmed** with a "Tap to categorise" hint: the icon at 50% opacity, the text in `textSecondary` so it stays readable, income still green (Phase 14). They still count in all totals.
- Tap or long-press any row, categorised or not → edit sheet (5.4), where its category is chosen from the strip or the category grid sheet (5.14).
- **Swipe left** → red delete background → on release, delete with a 5-second undo snackbar. Deleting an SMS-sourced expense keeps its `ingest_log` fingerprint so it is not re-imported.
- FAB at bottom-right with a plus icon → manual add sheet (5.3).
- Credits (income) appear in the same list with a filter chip to show All / Expenses / Income.

### 5.3 Manual expense

Bottom sheet with: amount (numeric keypad, required), type (expense/income, default expense), category (required for manual), date (default today), name (optional) and note (optional) as expanding chips with recent-value suggestions (5.18). Saves with `source = manual`.

### 5.4 Edit expense

Same sheet as 5.3 pre-filled. For SMS-sourced rows the amount and date are editable but a small "from SMS" tag shows the original raw text in an expandable section.

### 5.5 Salary and budgets

- **Salary.** Settings → Salary: a default monthly amount. On the Home screen, tapping the salary figure opens "Salary for \<Month>" where the user can set an override for that month only. Resolution: `salary(month) = override(month) ?? default`.
- **Category limits.** Categories screen → tap a category → set a default monthly limit. Same per-month override rule as salary. Categories without a limit show spend only, no bar.
- The sum of category limits cannot exceed the period's salary; the per-category keypad sheet blocks any amount that would (5.16).

### 5.6 Home screen

Top card, always for the selected month (default current, dropdown to change):

- Spent this month (sum of debits), Salary (resolved), Remaining = Salary − Spent. Remaining turns red when negative.
- A thin progress bar of Spent / Salary, capped visually at 100% with an overflow marker when spent exceeds salary.
- Below: last 5 transactions and a count of uncategorised items with a shortcut to the Expenses screen filtered to them.

### 5.7 Categories screen

- Same top card as Home (spent / salary / remaining) so the user never loses the overall picture.
- One row per category: name, spent / limit, progress bar coloured by ratio: green < 70%, amber 70–100%, red > 100%. Uncategorised spend appears as its own grey row at the top when non-zero.
- Month selector as on Home.

### 5.8 Dashboards

All charts use fl\_chart and the same month/date pickers. Empty states show a short message, never an empty axis.

| Chart | Behaviour |
| --- | --- |
| Month-wise expenses vs income | Grouped bars, one pair per month, last 12 months by default; scrollable further back. Tapping a bar shows the exact amounts |
| Day-wise spend | Bars for each day of the selected month (default current). Days with no spend render as zero-height. A dashed horizontal line marks the daily average |
| Date-range spend | Start and end date pickers (default last 30 days). Line of daily spend plus a total and average in the header. If the range exceeds 90 days, aggregate by week |
| Budget pie | See below |

**Budget pie.** One slice per category with a limit, plus an "Unallocated" slice for `salary − Σ limits` when positive. Each slice is drawn in its category colour at light opacity for the full limit, and dark opacity for the portion spent (so a slice half-dark = half of that budget used). Spend beyond a category's limit fills the slice fully dark and adds a red outline. **Over-salary case:** when total spend exceeds salary, the pie is drawn with the outer ring representing total spend instead of salary, the salary boundary is shown as a thin ring inside it, and the header reads "Over salary by ₹X". Uncategorised spend is a grey slice. A legend lists category, limit, spent, remaining.

### 5.9 Settings

Tracked senders · Salary default · Categories (manage, reorder, archive) · Unparsed messages and possible duplicates · Setup steps for SMS and email (5.24) · Month boundary (5.11) · Automatic prices (5.23) · Export: Excel per month (5.10), CSV, JSON · Backup/restore · About. No login, no cloud sync in v1.

### 5.10 Monthly Excel export

From Settings → Export, or from the overflow menu on the Expenses screen, the user picks a month (same month picker as everywhere else) and gets an `.xlsx` file via the iOS share sheet (save to Files, AirDrop, mail). Use the `excel` Dart package; no native code.

Workbook layout:

| Sheet | Contents |
| --- | --- |
| `Expenses` | One row per debit: Date, Time, Counterparty, Category (or "Uncategorised"), Amount (₹, number format with Indian grouping), Source (SMS/Manual), Note, Ref no. Sorted by date. A bold total row at the bottom |
| `Income` | Same columns for credits |
| `Transfers` | Only when the month has any (5.21): Date, Time, From, To, Amount, Note. In neither of the sheets above |
| `Investments` | Only with a holding (5.22): every holding as it is on the day of the export, whatever the month, with units, invested, price and its date, value, gain; then that month's purchases and sales. In none of the sheets above |
| `Summary` | Salary for the month, total spent, transferred out and in and invested when there were any, remaining, then one row per category: Limit, Spent, Remaining, % used |

File name: `Paisa_<YYYY-MM>.xlsx` (or `Paisa_<start>_<end>.xlsx` when the period is salary-day based, see 5.11). Amounts are written as numbers, not strings, so Excel can sum them. A "Export all months" option writes one workbook with a sheet per month, and one Investments sheet with every purchase and sale.

**CSV (Rupesh, Phase 12).** Export and import use the Quanto columns: Date (`DD/MM/YYYY`), Amount (thousands grouping, two decimals), Category, Name, Account, Type (`Expense`/`Income`). Import previews before writing, creates missing categories by type, saves rows as `source = manual`, and skips rows already present (same day, amount, type and name, counted, so identical rows in one file are kept and a repeat import adds nothing). **Transfers are left out of the CSV** (Phase 16): the format has only Expense and Income, and writing them as either would turn them into spending or income in whatever reads the file, Paisa's own import included. Settings says so under the exports. Purchases and sales of investments are left out for the same reason (Phase 17). A row marked as a transfer or an investment still counts as present, so importing an older CSV does not bring it back as spending.

**Export for AI (Rupesh, Phase 12).** A Markdown file to give to any AI assistant: instructions, definitions, per-period totals, per-category spend against limits, then every transaction, then transfers between own accounts on their own, then investments on their own, with a note that no investment advice is asked for. Raw SMS text, ref numbers and account numbers are left out.

### 5.11 Month boundary: calendar or salary day

Settings → Month boundary: a toggle between **Calendar month** (1st to last day, the default) and **Salary day to salary day**, with a day-of-month picker (1–31) that appears when the second option is chosen. Changing the toggle or the day re-computes every screen immediately; stored transactions are untouched.

Rules when salary-day mode is on with salary day `D`:

- A period runs from day `D` of one month to day `D − 1` of the next, inclusive. For `D = 28`: 28 Oct – 27 Nov.
- If a month has fewer days than `D` (e.g. `D = 31` in November), the period starts on that month's last day.
- The period is **labelled by the month it ends in** (28 Oct – 27 Nov is "November 2026"), because that is the salary that funds it. The month picker shows the label with the date range underneath.
- `salary`, `budgets` and the widget summary continue to key on the period label (`YYYY-MM`), so overrides survive a toggle flip.
- Day-wise and date-range charts use the period's real dates. The month-wise bar chart uses period totals.

Implementation: one pure function `Period.forMonthKey(key, settings)` and `Period.containing(date, settings)` in `core/`, used by every query; never compute month ranges inline in screens. Unit-test both modes, including the 31st and February cases.

### 5.12 Visual design language

The target look is defined by twenty-six reference screenshots stored in `docs/design/reference/` (numbered `01-activity.png` … `26-category-edit-sheet.png`). They come from another app, so the goal is the same layout, density and feel built from our own widgets, not a pixel copy: no third-party logos, icons or seasonal decorations (the ghosts are a Halloween theme, leave them out). Phases 7–11 build toward them. Claude Code should open the relevant screenshot with its image tool before building each screen.

**Tokens (Phase 7, `lib/core/theme/`).**

| Token | Value | Used for |
| --- | --- | --- |
| `bg` | near-black navy `#121619`; Activity header fades from `#1E3A4C` to `bg` | Page background, hero gradient |
| `surface` | `#1C2227` | Cards, chips, keypad keys, bottom-nav pill |
| `surfaceRaised` | `#262D33` | Selected chip, pressed key |
| `textPrimary` / `textSecondary` | `#FFFFFF` / `#8A949C` | Numbers and labels / captions, axis ticks |
| `accent` | `#F2F2F2` | FAB and primary button (light button on dark) |
| `income` / `expense` | `#4CC38A` / `#5AA9F5` | Analytics bars, pills |
| `income` / `debit` text | dark `#4CC38A` / `#E8737A`; light `#1E7A4F` / `#BF3B45` | Income and over-budget text, at least 4.5:1 in both themes (Phase 14) |
| `delete` | `#C64B46` | Red shapes: swipe-delete, destructive buttons, over-budget rings, bars and outlines |
| Category colours | blue `#5AA9F5`, coral `#E8737A`, violet `#7B6CF6`, orange `#F2A65A`, amber `#F0C36A`, purple `#B36CF6`, pink `#F07AC8`, green `#4CC38A` | Category icon border, donut slices, calendar cells; seeded per category |
| Radii | cards 20, chips and keys 16, FAB and icon tiles 999 |  |
| Type | display 56/700 for hero amounts, 34/700 for donut centre, 17/500 body, 13/400 captions; system font (SF Pro on iOS, Roboto on Android) |  |

**Shared components (Phase 7).** Floating pill bottom nav with five items (Activity, Summary, Budget, Analytics, Accounts; `Accounts` can stay a placeholder until multi-account exists); round light FAB bottom-right on every tab, which slides away while a list scrolls down and returns on scrolling up, at the top and on a tab change (Phase 14); horizontally scrolling filter chips (search icon chip first, then Expenses/Income, Monthly, All accounts, sort); day-grouped card list with the day total right-aligned in the group header; category icon tile = emoji on `surface` with a 2 px border in the category colour; month dropdown as a small caption with a chevron above a large number; round translucent settings button top-left.

**Per screen.**

| Ref | Screen | What to match |
| --- | --- | --- |
| 01 | Activity (our Expenses screen) | Gradient header, "This month ▾" caption, hero spend amount, faint day-wise bar chart for the period with 0 axis labels, filter chips, grouped cards, FAB |
| 02 | Add / Edit | Full-height sheet: refresh and delete icons top, hero amount with a clear button, date chip, account chip, name chip, scrollable category strip with a "more" grid button, 3×4 custom keypad with a light arrow key to confirm |
| 03–04 | Summary (our Categories screen) | Thick donut ring of category slices, month and total in the centre, same chips, category rows: icon tile, name, count badge, amount, % pill. Our spec adds the per-category budget bar under each row and the uncategorised grey row |
| 05 | Budget | Large ring "Left this month ▾ / ₹X of ₹Y" (salary is the ring total); budgeted categories listed under it as cards with a ring-style icon, "₹a left / of ₹b"; "Add category" row at the end of the card; pencil button edits. See 5.16 |
| 06 | Allocate budget sheet | "X% set · ₹a / ₹b" progress with "₹c left to allocate", category rows with amount and % that update live, sticky Confirm; tapping a row opens the per-category keypad sheet (refs 20–21). See 5.16 |
| 07 | Analytics (top) | Chip row, card with Income/Expenses legend and totals, grouped rounded bars per month with k-formatted axis, selected month pill under the axis; horizontal swipe moves the 6-month window (5.17) |
| 08 | Analytics (bottom) | "Income left" bar card with an amount / percent segmented toggle and dashed outline bars for months with no income; Calendar heatmap: 7-column grid, cell intensity by spend, k-formatted amounts, grey cells for zero days; both swipe with the same window (5.17) |
| 09 | Settings | Grouped list with icon tiles, trailing value and chevron, toggles; sections Preferences and Privacy & security; our Month start day row is the 5.11 toggle |

**Charts.** Keep fl\_chart but theme it: rounded bar caps, no grid lines, axis labels in `textSecondary`, bar glow via a soft shadow. The budget pie from 5.8 becomes the Summary donut; the over-salary case keeps its thin inner ring and red outline.

**Motion** is specified in 5.15 and built in Phase 11.

### 5.13 Month picker

Reference `10-month-picker.png`. Tapping any "This month ▾" / "September ▾" caption opens a bottom sheet titled **Select date**:

- A horizontally scrolling row of year chips, current year first and selected (outlined), going back to the earliest year with data (minimum 5 years).
- A 3×4 grid of month chips. The selected month is outlined; months after the current month in the current year are disabled (dimmed, not tappable).
- Tapping a month closes the sheet and updates every screen bound to the selected period. The selection is app-wide, not per screen.
- In salary-day mode (5.11) the chip label stays the month name; the date range shows as a caption under the grid ("28 Sep – 27 Oct").
- Footer tip: "Swipe on any chart to change months". Horizontal swipe on the Activity header chart and Summary donut moves one period: **swipe right = previous, swipe left = next**; next stops at the current period. Every date-related swipe follows this direction.

### 5.14 Categories

References `11-category-grid.png` to `16-categories-income.png`. Categories are typed: **expense** or **income**. The `categories` table from 3.2 gains `type`, `emoji` and keeps `color` and `sort_order`. Income categories replace the plain "credit" bucket: an income transaction can be tagged Salary, Investments, etc., and the salary used for budgeting (5.5) stays a separate setting.

**Category grid sheet (ref 11, 15).** Opened from the Add/Edit sheet's "more" grid button. Expense/Income segmented control at the top; 4-column grid of tiles (emoji + name, truncated with an ellipsis); dashed "Add new" tile at the end; pencil button top-right opens the Categories screen.

**New category sheet (ref 12, 13).** Title "New expense category" / "New income category". Name field (auto-focused); emoji button opening the system emoji keyboard (default emoji 🎯); colour button that expands a 42-swatch palette below the Add button, selected swatch ringed. Add is disabled until a name is entered. Names are unique per type, case-insensitive.

**Categories screen (ref 14, 16).** Back button, title "Categories", Expense/Income segment, then the user's categories as a reorderable card list (drag handle on the right, long-press to reorder; order drives every grid and list). Row actions (refs 24–26): tap a row → "Expense category" / "Income category" edit sheet pre-filled with name, emoji and colour, with Delete (left) and Save (right) buttons; swipe left on a row → red trash action, same as the expenses list. Both delete paths open a confirmation sheet: trash icon, "Are you sure you want to delete this category?", a red "Delete category" button and Cancel. Deleting never removes transactions: every transaction in that category is set to uncategorised (\`category\_id = NULL\`) and its budget limits are removed; the confirmation copy says so ("Its N transactions will be moved to Uncategorised"). Below: **Quick adds**, a fixed suggestion list per type with a "+" that adds it in one tap and removes it from the suggestions. Expense suggestions: Miscellaneous, Loan, Bills, Healthcare, Taxi, Public transport, Pets, Gifts, Travel, Education, Kids, Donations. Income suggestions: Part-time, Savings, Emergency fund, Tips, Retirement fund, Refunds, Interest. Sticky "New category" button at the bottom. Reachable from the pencil buttons and from Settings → Categories.

**Category filter sheet.** Opened from the "All categories" chip on Activity and from the pencil on Summary. Same grid as the category grid sheet, but tiles are multi-select (ticked tiles are outlined in their colour); "All" and "None" shortcuts; Expense/Income toggle; pencil to the Categories screen; "Add new" tile. The chip label becomes "3 categories" when a subset is active and the filter persists until cleared. The filter applies to the Activity list, its header chart, the Summary donut and rows.

**Seed data.** Expense: Housing, Food, Groceries, Utilities, Transportation, Shopping, Clothes, Going out, Entertainment, Subscriptions, Extras, Medicines, Investments. Income: Salary, Investments. Each with the emoji shown in the references and a colour from the 5.12 palette.

### 5.15 Motion and Liquid Glass

**Motion.** Sheets slide up with a drag handle and dim the page behind; reference `27-ui-animation.mp4` sets the feel (Rupesh, Phase 11). The bottom-nav selector is a clear glass lens: on a tap it crosses to the tab in about 100 ms with no bounce, level with the bar, then clears slowly into the dark resting pill while the bar swells slightly; under a finger it follows along the bar and swells past it, and the tab changes on release. Changing tab slides the pages sideways (320 ms) while the nav, FAB and settings button stay still. The Summary and Budget rings draw themselves clockwise on entering the tab; a month change only recolours them. Bars grow from zero on entering a tab and on a month change. A month swipe moves the header 1:1 with the finger and carries it off the side, and the next month comes in from the other; hero numbers count up on period change (200 ms); category tiles and list rows fade-and-slide in on first appearance (staggered 20 ms, capped at 10 items); swipe-delete reveals a red background and the card springs back on cancel; haptics on FAB, Confirm, Add, swipe-delete and reorder. All motion checks `MediaQuery.disableAnimations` / iOS Reduce Motion and collapses to instant transitions when set.

**Liquid Glass.** iOS 26 introduces Liquid Glass; Flutter's own Cupertino widgets do not yet render it (tracking issue flutter/flutter#170310), so the app ships a hand-built glass surface and swaps to native where it pays off:

| Element | Treatment |
| --- | --- |
| Bottom nav pill, FAB, filter chips, settings button | `GlassSurface` widget: `BackdropFilter` blur 20–30 px + slight saturation boost + 1 px inner highlight; at most two stacked glass layers on screen |
| Sheets (month picker, add/edit, category grids) | Same surface; content behind stays visible through the sheet's top edge |
| Native option | Evaluate `liquid_glass_native` (real SwiftUI glass via platform views, iOS 26+, fallback below) for the tab bar and sheets; adopt it only if scrolling stays at 120 Hz on the iPhone 15 |
| Below iOS 26 and on Android | Flat `surface` colour, no blur |
| Widget | WidgetKit on iOS 26 applies glass automatically to system containers; keep the widget's own background transparent and use `containerBackground` so it adopts the system look |

Reduce Transparency turns every glass surface into the flat `surface` colour. Frame budget: measure with Flutter DevTools on the physical phone; the Activity list with 500 transactions must stay under 8 ms per frame at 120 Hz.

### 5.16 Budget screen and per-category budgets

References `18-budget-with-category.png` to `21-budget-keypad-over.png`. Refines 5.5 and 5.7 for the new look.

**Budget screen (ref 18).** Ring shows `remaining / salary` for the selected period. Below it, one card listing every category that has a limit: ring-style icon tile (the ring fills with the category colour as its budget is used), name, "₹left left" over "of ₹limit"; a final **Add category** row with a "+" tile. Tapping a category row opens its keypad sheet (below). Tapping Add category or the pencil opens the Allocate sheet.

**Allocate sheet (ref 06, 19).** Header card: "N% set", "₹allocated / ₹salary", thin progress bar in `income` green, "₹unallocated left to allocate". Every expense category is listed with its limit and share of salary; tapping a row opens that category's keypad sheet, and the header updates live when the sheet returns. Confirm saves all limits for the period.

**Per-category keypad sheet (ref 20–21).** Title "🏠 Housing monthly budget"; subtitle "₹X budget left" = salary − (all other limits) − (this amount as typed). Hero amount, clear button, 3×4 keypad, arrow key to save, back chevron, Done in the top bar. **Validation:** when the typed amount makes the subtitle negative, the subtitle turns red ("−₹10,000 budget left"), the arrow key and Done are disabled, and the sheet cannot be submitted. The limit is the salary resolved for the selected period (5.5), so a per-month salary override raises or lowers the cap for that month only. The "sum of limits can exceed salary" allowance in 5.5 is withdrawn.

### 5.17 Analytics swipe and income-left toggle

References `22-analytics-range.png`, `23-analytics-calendar-range.png`. The Analytics page shows a **6-period window** (e.g. Dec '25 – May) with the selected period highlighted as a pill under the axis. Every card is independent: its swipe and its selected period move no other card, and none of them changes the app-wide month (Rupesh, Phase 10 device check). A horizontal swipe on the income/expenses card or the income-left card moves that card's window: **swipe right = previous 6 periods, swipe left = next 6**, stopping when the window's last period is the current one. Tapping a bar selects that period and shows its figures at the top of that card. The first label in a window that crosses a year carries the year ("Dec '25").

**Income.** A period's income on these cards is its salary (5.5) plus its other credits (Rupesh, Phase 10 device check). If the period has a credit tagged with the Salary income category, that credit is the salary and the setting is not added. Periods before the first transaction add nothing.

**Income left card.** Segmented toggle top-right: coin icon = amount, % icon = share of that period's income. Amount mode plots `income − expenses` per period; percent mode plots `(income − expenses) / income`, and a period with zero income draws a dashed outline bar with no value. The header number follows the toggle for the selected period. The choice persists across launches.

**Calendar card.** Shows its month and year at the top and swipes one month at a time on its own. Tapping a date opens a sheet with a close button, the date as the title ("Friday, 25 Sep"), "Total amount" and that day's expenses. Tapping a row opens the edit sheet (5.4); swiping it left deletes it with the 5-second undo, as on Activity.

### 5.18 Name, note and the row title

Reference `28-expanding-text-field.mp4` (Rupesh, Phase 13): the Name chip expanding into a field with a row of recent names above it.

**Where SMS text goes.** The message's party (`To SAMPLE ENTERPRISES`, or a credit's whole NEFT descriptor) is stored in `note`; the name (`counterparty`) stays empty so the user can give it one later. The raw message stays in `raw_text` under "from SMS" (5.4).

**Row title.** Everywhere a transaction is listed (Activity, the calendar day sheet, the widget's lists if any), the title is the name if it is not blank, else the note, else the category name, else "Expense"/"Income". One line, first 40 characters. This rule lives in one pure Dart helper in `lib/domain` with unit tests.

**Migration.** A one-time drift migration moves `counterparty` into `note` for rows with `source = sms` whose `note` is empty and whose `counterparty` still equals the party re-parsed from `raw_text`. Rows the user renamed, or that already have a note, are not touched. Excel/CSV/JSON exports keep their Name and Note columns as stored.

**Name and Note chips (ref 28).** In the add/edit sheet, Name and Note are chips in the chip rows under the hero amount (Name next to the date/account chips, Note on the row below), not rows that open a dialog and not always-open text fields. The chip shows its placeholder in `textSecondary` while empty and the entered text (one line, ellipsised) once set.

Tapping a chip expands it **in place** (180 ms) into a full-width outlined text field with the chip's icon leading and the cursor already in it; the other chips on that row fade out, the keyboard rises, and the sheet scrolls so the field sits just above the keyboard. The category strip stays visible below the field so a category can still be picked without closing it.

Directly above the expanded field a horizontally scrolling row of **recent-value chips** appears: the distinct names (or notes) used on this type of transaction before, most recent first, up to 10, excluding blanks and the current value. Tapping one fills the field and collapses it. Typing filters the row to values that start with the typed text. The row is hidden when there are no matches.

Confirming (the keyboard's return key, tapping outside the field, or picking a category) collapses the field back into a chip showing the text; an empty field collapses to the placeholder. Name is one paragraph; Note allows new lines and collapses to its first line. While the field has text, a clear (⊗) button sits at its end; it empties the field and leaves it open. The collapsed chip's text can also be long-pressed to clear.

Timing. Expand and collapse run 220 ms on Curves.easeOutCubic from one controller that drives the field width, the focus outline, the sibling chips' opacity and the recent-values row together. Sibling chips and rows stay in the widget tree at reduced opacity so the layout never shifts. The sheet does not resize for the keyboard, and nothing in it moves for the keyboard: the amount is pinned from the top, the number pad and the chip block (chip rows and category strip) from the bottom. The keyboard slides over the pad and the lower part of the strip, as in reference 28. Focus, and so the keyboard, is requested once the field has finished widening, as in reference 28; on collapse the keyboard leaves as the field shrinks. Chip and field text is single-line, clipped, never wrapped.

### 5.19 Quick add from Shortcuts and Back Tap

References `29-back-tap-quick-add.mp4`, `30-back-tap-amount-prompt.png` (another app's version; ours should be a step up).

**What the reference shows (ref 29).** From the **lock screen**, a Back Tap double-tap raises a "Back Tap" banner naming the shortcut, then a system dialog "Enter amount" with an Amount field, Cancel and Done, the number pad, and a ± key; Done saves and the dialog disappears without the phone being unlocked. Ours must work the same way from the lock screen, with the steps below in place of the single prompt.

**What it is.** A Swift `AddExpenseIntent` App Intent in the main app target, next to `IngestBankMessageIntent`, with `openAppWhenRun = false`, published through an `AppShortcutsProvider` as "Add expense in Paisa" so it shows in the Shortcuts app without setup. The user binds it to Back Tap (Settings → Accessibility → Touch → Back Tap → Double Tap) or the Action button; if Back Tap does not list App Shortcuts, a one-action shortcut in the user's library works, and Settings → Quick add shows these steps.

**Flow.** The prompts are system dialogs over whatever is on screen, as in ref 30:
1. **Type**: "Expense or Income?" as two buttons, Expense first and default. This replaces the reference's ± key.
2. **Amount**: "How much did you spend?" / "How much did you receive?" with the decimal keypad; `₹` in the prompt. Zero or blank is rejected with a re-prompt.
3. **Category**: the categories of the chosen type from `categories.json`, each "🍔 Food" or "💰 Salary", in the user's order, plus "Skip" (saves uncategorised). Categories are an `AppEntity` with an `EntityQuery` reading the JSON and filtering on `type`.
4. **Name**: optional, one line, "Skip" leaves it empty.
5. **Result card** (a SwiftUI snippet in the dialog): "₹120 · 🍔 Food" for an expense or "+₹1,23,456 · 💰 Salary" in `income` green for income, the name if given, and "₹X left this month" from `widget_summary.json` adjusted by this amount. No button to press; it dismisses itself.

On iOS 26+, steps 3–5 may become one interactive snippet (category chips and Save), if the App Intents snippet API allows it without opening the app; otherwise keep the step-by-step flow above.

**Saving.** The intent appends one `quick_add` line to `inbox.jsonl` (3.3) with `received_at` = now; it never opens SQLite. Because the intent runs while the phone is locked, `inbox.jsonl` and `categories.json` are written with file protection `completeUntilFirstUserAuthentication` (not the default `complete`), or the append fails on the lock screen; `widget_summary.json` the same, so the result card can read it. The line's `type` is `debit` or `credit` from step 1. The Flutter inbox reader inserts it on the next launch or resume as `source = manual` with that type, `occurred_at` = `received_at`, never deduped; a `category_id` that no longer exists, or one whose type does not match, saves uncategorised. As with SMS, the widget and totals catch up when the app next opens.

### 5.20 Accounts (Phase 15)

Agreed with Rupesh on 2026-12-29, with a sketch of the Accounts tab. Changed the same day, after trying the first build on the iPhone: accounts are fully separate, not one view with a filter.

**Kinds.** A **salary** account works month to month, as the whole app did before accounts. A **savings** account keeps a running balance that never resets (5.21, Phase 16). The user can add any number of either.

**Data.** `accounts`: id, name, kind (`salary`/`savings`), emoji, color, last4 (nullable), bank (nullable), sort\_order, is\_archived. `transactions` gains `account_id`. The default account's id is a setting. Names are unique, case-insensitive; so is a last4 within a bank.

**Migration.** Creates one salary account, "Salary account", with the last4 most rows carry, makes it the default and puts every existing row in it. No total on any tab may change. Salary and category limits go to the default account, or to the first salary account if the default is a savings one. A backup from before is upgraded the same way when restored. (The first build, schema 6, had one shared salary and set of limits; schema 7 gives them an account.)

**Which account a row gets.** The add sheet has an account chip, starting on the current account; it is hidden while there is only one. Saving to another account makes that one current, so the row stays in view. A bank message goes to the account with its last 4 digits, else to the default account. Quick add and the widget's add links use the default account. Adding an account whose last 4 digits are already on existing rows offers to move those rows to it.

**One account at a time.** The app has one current account, remembered across launches and starting on the default. Activity, Summary, Budget and Analytics show only that account: rows, totals, charts, the calendar and its day sheet, the uncategorised count, and recent names and notes. No view on those tabs mixes accounts. With two or more accounts the top bar of each names the current one and switches it. The category list, month boundary, selected month and category filter are shared.

**Salary and limits** belong to one account. Each salary account has its own salary, limits and "left this month"; Settings → Salary edits the current one's. A savings account has no salary: its Budget tab shows its balance (5.21), what was spent this month and its own optional limits, with no cap and no "left of" or "Over salary" line. The widget shows the default account.

**Accounts tab.** The only place listing every account: emoji, name, kind and last 4 digits. A salary account shows what is left this month, or what was spent when no salary is set, and a savings account its balance (5.21). Tap to make it current, which is marked, and to open a savings account's entries; the pencil edits; hold and drag to reorder. An account with transactions or transfers can be archived, not deleted; the default account can be neither. An archived account can still be tapped to look at its rows.

**Exports.** CSV, Excel and the AI report carry the account's name (never its digits in the AI report); JSON and backup carry the table. Excel's month Summary and the AI report keep each account's salary, limits and spending apart. CSV import matches accounts by name and puts unknown ones in the default account.

### 5.21 Balances, transfers and the combined total (Phase 16)

**Balance.** `balance_points`: account\_id, at, amount\_paise. A savings account's balance is its latest point plus credits, less debits, plus and less transfers after that point. It is always computed, never stored, so editing or deleting an old row corrects it, and no month or salary day resets it. Adding a savings account asks for today's balance, the first point; it can be left blank. **Set balance** adds another when the bank disagrees. An account with no point shows no figure and asks for one.

**What a point holds.** Everything dated up to and including its moment, to the second. A row dated before the latest point, or at the same moment, is already in it and does not change the balance; it still counts in its month's spending. Rows after it count, also those dated ahead, as in the month totals. Rows before the first point show no balance.

**Entries.** A tap on a savings account makes it current and opens its entries: balance today, Transfer and Set balance, then every row, transfer and balance point by day with the balance after each. Rows edit and swipe-delete with Undo as on Activity; so do balance points.

**Transfers.** `transfers`: id, from\_account, to\_account, amount\_paise, occurred\_at, note, and the messages it was marked from. They are a table of their own, so no spending or income figure can pick them up; "Income left" on Analytics is income less expenses, so it does not move either. Added from the Accounts tab or a savings account's entries; edited, or deleted with Undo, from either account's list. A transfer out of a salary account lowers what is left this month on Budget, Summary, the Accounts tab and the widget, and one into it raises it. Budget and Summary show it on its own line ("₹20,000.00 transferred out"), and the small widget beside the month; otherwise the combined total would count that money twice. Each account shows only its own side (5.20), in Activity as a plain row, "To Savings account", which any filter hides.

**Marking a message.** The edit sheet of a bank message has Mark as transfer, with two or more accounts (under "Mark as…", beside Mark as investment, since Phase 17). It asks for the other account and offers to join the matching row there: the same amount in the other direction within two days, with the same ref if both have one. That can be a message, a row typed in by hand, or a transfer already entered. The rows leave the transactions and are kept in the transfer, dated when the money left. If the other account's message arrives later, it joins by itself, as it would otherwise count the money twice. A message never joins a hand-typed transfer by itself. **Not a transfer**, in the transfer's sheet, puts the rows back as they were.

**Combined total.** The Accounts tab opens with one total: each savings balance, what is left this month in the salary accounts, and investments (5.22). A line under it gives the parts, each named, what is left labelled "left this month", as it starts again with each period, as on Budget. Archived accounts, savings accounts with no balance and salary accounts with no salary are left out and named under the total. With nothing known the total is a dash, not zero. Below it, each account with its own figure.

**Trust.** A balance is only right if every message is read. Phase 16 adds the UPI credit template and compares the newest "Avl bal" in a savings account's messages with the balance computed at that moment. When they differ, the account is marked "bank differs" and its entries offer the bank's figure as a new point at that message's moment. Nothing changes until the user taps it, and setting a balance later settles it. Only messages with the account's own digits are compared.

### 5.22 Investments (Phase 17)

Stocks and mutual funds, with units and prices typed in by the user. Paisa shows figures only: no advice, ratings or suggestions. An insight may compare what was invested with an amount the user set (5.35), and nothing more. Fund prices can also be fetched (5.23).

**Data.** `holdings`, `trades` and `holding_prices` (3.2). Names are unique, case-insensitive. Units and prices have at most four decimals and eight digits before the point, kept as integers in ten-thousandths; money is integer paise. The maths is in `lib/domain/holdings.dart` and uses no doubles.

**Starting simply.** Adding a holding asks for the name, the units held, what was paid for them in all and today's price, not each old purchase. That is its **starting units** entry; it touches no account. Units can be left blank, to start from the first purchase, and so can the price.

**What the starting units hold.** Everything dated up to and including their moment, as a balance point does (5.21). A purchase or sale dated then or before is already in them: it still moves its account's money, but its units and cost are not added again, and its units may be left out. This is what keeps last month's SIP message from being counted twice in a fund entered today.

**Rules.**
- **Units held:** starting units, plus purchases, less sales, in order of date. At one moment purchases come before sales.
- **Invested:** what the units still held cost, at **average cost**. A sale of `s` units out of `u` leaves `(u − s) / u` of the cost, whatever it was sold for. The cost is kept as an exact fraction through all entries and rounded to paise once, at the end, so many small sales lose nothing.
- **Value:** units × latest price, rounded to paise once. The latest price is the one with the newest date.
- **Gain or loss:** value less invested, for the units still held, in rupees and as a percentage of invested to two decimals. No percentage when nothing was paid. What past sales made is not in it.
- Halves round away from zero.
- **Refused, with the reason shown:** any entry, edit, delete or undo that would leave a sale of more units than were held on its date, or an entry after the starting units with no units.
- A purchase can cost ₹0 (bonus shares) when no account paid.

**Prices.** Each keeps its date, today unless another is picked, and stays in the history. Every value shows the date of its price; several together show it when it is one date, else the oldest. A holding with units and no price has no value: it shows a dash and "not counted" and is named under the total. It is never taken as zero or guessed from its cost.

**Accounts.** A purchase can name the account that paid, and a sale the one it went into; neither has to. It then lowers or raises that savings balance, or that salary account's "left this month", exactly as a transfer does, and is never spending or income. Budget and Summary show it on the line for transfers ("₹5,000.00 invested"), as the figures would not add up without it. It is a neutral row in that account's Activity and entries, which any filter hides. An account with purchases or sales can be archived, not deleted.

**Marking a message.** Mark as investment, on a bank message's edit sheet, turns the row into a purchase, or a sale for money that came in. It asks which holding and how many units; not for units when the starting units already have them. If the purchase was typed in already (the same amount within two days, with the same account or none), it offers to join that one. The row leaves the transactions and is kept in the trade, so the bank sending it again or an older CSV does not bring it back. **Not an investment** puts it back as it was. An unmarked message stays spending: nothing is marked by itself.

**Where it shows.** Only on the Accounts tab: an Investments section under the accounts, with a row for mutual funds and one for stocks, each opening its list, and a page per holding with value, gain, units, invested, average cost and every entry, which can be edited, or swiped away with Undo. Deleting a holding also undoes what its entries did to accounts; it says so first, and has Undo. Gain and loss carry a plus or minus and are read out as "Gain" or "Loss", not told by colour alone. No value or gain is on any other tab or in the widget.

### 5.23 Automatic prices (Phase 18)

Mutual fund prices from AMFI, off until the user turns them on. Stock prices stay typed in. Rupesh agreed to this, and to nothing else going online, on 2026-12-29.

**Sources, checked 2026-12-29 on their own pages.**

| Source | Finding | Result |
| --- | --- | --- |
| AMFI, funds | Its [NAV Download page](https://www.amfiindia.com/net-asset-value/nav-download) links [NAVAll.txt](https://portal.amfiindia.com/spages/NAVAll.txt): every fund's latest price in one text file, over https, with no account or key. 1.5 MB, sent compressed, 14,573 lines with a fund. `;` between eight columns: code, two ISINs, name, plan, option, price, date (`29-Dec-2026`). At 23:16 IST most prices were that day's, and the file was 17 minutes old; AMFI's pages that could be read give no update time. The [terms](https://www.amfiindia.com/terms-of-use) allow personal, non-commercial use, do not mention automatic downloads, and forbid publishing the content or storing a significant part of the site | Used |
| NSE, stocks | The [terms](https://www.nseindia.com/static/nse-terms-of-use) prohibit any "systematic or automated data collection" | Not used |
| BSE, stocks | The [disclaimer](https://www.bseindia.com/static/about/disclaimer) prohibits reproducing its data, and its site refuses automated requests | Not used |

No other stock source that is official, free and without an account or key was found; unofficial and scraped ones are not used. Under AMFI's terms the app is for personal use: publishing it would need AMFI's consent. A third-party mirror was not needed.

**What is sent.** One `GET` of that file, the same for everyone: no query, body, cookie or account, and the user agent `Dart`. Funds are looked up on the phone, so not even their codes leave it. AMFI sees the internet address and the time, as any site does, and the setting says so. The list is kept in memory only; the database gets just the linked funds' prices.

**When.** While the setting is off, nothing. While on: by itself on opening Paisa or coming back to it, at most once a calendar day and only with a linked fund, plus Refresh and searching for a fund. A failed try, a manual refresh and a search count as the day's. No background work. Turning it off keeps prices and links. The setting is in backups like every other one.

**Linking.** On a fund's page or in the setting: search AMFI's list by name or code, and pick. The search starts with the holding's name, but nothing is linked until it is picked. A code typed in before Phase 18 is a note, not a link. Picking another fund removes the prices fetched for the earlier one, as they were never this fund's; removing the link keeps them. Typed prices are never removed.

**The rule for a fetched price** (`stepFor` in `lib/domain/fund_prices.dart`). It is dated the day the list gives, never the day of the download. By day, not time:
- A price typed in for that day or a later one stays, and the fetched one is not stored. If one is typed later for a day that has a fetched price, the typed one is used.
- A fetched price of that day is replaced when the list corrects it. An older one than the last fetched is not stored.
- Refused: a day in the future, and more than ten times up or down from the last price before that day. The fund then says so, and the price can be typed in.
- Changing a fetched price by hand makes it a typed one.

The price's line says "AMFI's price" and the history says "From AMFI" or "Typed in".

**Reading the list.** https only, certificate checked, no redirect followed, 30 seconds, at most 8 MB unpacked. Prices become integers in ten-thousandths without a double; the few with more decimals are rounded, halves up. "N.A.", zero, negative, more than eight digits before the point and unreadable dates drop that line only. A file without its column names, or whose last line is not whole, is refused. All prices are stored together or none.

**Failure.** Every price stays as it was. The status says in a sentence what went wrong, with the date and time of the last good update and Refresh.

### 5.24 Email alerts (Phase 19)

Agreed with Rupesh on 2026-12-30. News reports say HDFC and other banks stop SMS for UPI payments of ₹500 or less from January 2027 (HDFC from the 1st), while emails continue. The bank's own notice has not been seen.

**How it gets in.** A second Shortcuts personal automation, **Email** from the bank's alert address, set to run immediately, runs the same `Ingest bank message` intent (2.1) with the email as input. Paisa never signs in to a mailbox and never goes online for this. The Share Extension stays the manual way. The email has to reach Apple's Mail app, and how quickly it does depends on the account.

**Which way it came.** The intent has a Kind, SMS or Email, SMS unless set, so an automation made earlier keeps working. A format can also be marked as an email's, for one that was shared or came without the Kind. A message with no text is refused with an error Shortcuts shows, not dropped.

**Reading it.** An email is longer than an SMS and can carry a greeting, a footer, links and HTML leftovers. Tags, entities, invisible characters and line breaks are taken out before reading (`messageWords`); the stored text and the fingerprint are untouched. Templates match only the sentence that states the transaction, and every part of a pattern has a length limit, so none can hang. An email that states two different payments is not read. As for SMS, a message that does not match is kept whole in Unparsed and nothing is guessed. An email that names no tracked sender is kept there too, as its automation is set to the bank's own address; an SMS that names none is still dropped without its text. Wording is confirmed only by a real message; one that is not yet confirmed is marked so in the code and in PROGRESS.

**One payment, two messages** (`lib/domain/same_payment.dart`). A payment can send an SMS and an email. With the same reference number, amount, direction, account and date they are one entry, whichever comes first, and the later one only fills in what the first lacked, never what the user has changed. This compares what the messages said, so it also holds for an entry that was edited, deleted, or is held by a transfer or an investment.

Without a reference on both, the same amount, direction and account on the same date from the other channel is not dropped by itself: both are kept and counted, and the user is asked. The date is the one in the messages, as an email can arrive hours late. The same reference with a date up to two days apart is asked about too. If the user deleted the first entry, the later message is held back until they say. Two equal payments by the same channel are always two entries, and one message of each channel is paired at most.

**The question** is on Activity for the current account and in Settings → Possible duplicates: **Same payment** or **Two payments**. "Same" keeps the first entry, or the later one if only that is changed, or is a transfer or an investment; it takes over a name, category, note or reference the kept one lacks. Deleting either entry by hand settles it too.

**Unparsed is read again** when the app has a format it did not have before, and on request. A message read this way keeps its own date and arrival time. If an entry typed in by hand looks the same (amount, direction and account, within seven days; a transfer or investment within two), nothing is added until the user says whether it is the same payment. "Same" keeps what they typed and fills in the rest.

**Setup** is in Settings, with the steps for the SMS and the email automation. Checked on Apple's pages on 2026-12-30:

| Question | What Apple's guide says |
| --- | --- |
| Email trigger | [iOS 26](https://support.apple.com/guide/shortcuts/communication-triggers-apdd711f9dff/9.0/ios/26): Sender, Subject Contains, Account, Recipient; all that are set must match. The iOS 27 guide lists Email and Message as automations that can run by themselves, without their options |
| Running without asking | [iOS 27](https://support.apple.com/guide/shortcuts/add-automations-apdfbdbd7123/10.0/ios/27): the shortcut's info button → Privacy → Allow Running When Locked. "Run Immediately" is on no page that was read |
| What an email hands over | Not stated: neither whether it is the body, nor its form. The steps assume Shortcut Input is text or can become text |
| Mail app, locked iPhone, delay | Not stated for the Email trigger |

### 5.25 Any bank (Phase 20)

**Adding.** Settings lists banks. A bank has a name, the words or sender that identify its messages, and the accounts it holds. HDFC is built in; the `bank` enum gives way to a table, and existing rows keep their bank.

**Teaching a format.** The user pastes a message or picks one from Unparsed, marks the amount, date, payee, account digits and, if there is one, the reference, and says whether money went out or came in. Paisa turns that into a pattern, with the rest of the sentence as fixed text, and shows how it reads the user's other messages before it is saved. A format can be edited, switched off and deleted; entries already made stay.

**Safety.** A format needs an amount, a direction and an account to be saved. A message that matches two formats differently, or has an impossible amount or date, goes to Unparsed. A format can never run code or hang the app: the user marks parts, and never types a pattern.

### 5.26 Android app (Phase 21)

The same Flutter code, with a Kotlin SMS receiver that appends to the app's private inbox file in the format of 3.3. The user grants `RECEIVE_SMS`; without it, adding by hand and sharing text still work. Installed by cable. The home-screen widget, quick add, import of old SMS and Google Play are not in this phase.

Android has no Shortcuts, so bank emails are not read there. They reach Android from the iPhone through sync (5.28).

### 5.27 Sync-ready data (Phase 22)

Every row that syncs gets a random id that is unique across devices, a change time and, once deleted, a record of the deletion. Rows that both devices make by themselves, such as built-in categories, get the same id on both. A new migration and nothing online.

### 5.28 Account, sync and safety (Phases 23 and 24)

**Who.** Rupesh alone at first; friends may join later (decided 2026-12-30). A friend has their own account and sees only their own data. Seeing or splitting expenses together is not planned.

**Made for more than one person from the start**, as these are hard to add later:
- Every row on the server belongs to one user, and the server itself refuses everyone else. Tested with two users.
- Every user has their own encryption key and recovery key. No key is shared or built into the app, and Rupesh, who runs the server, cannot read a friend's data.
- No bank, account, name or address of Rupesh's is built into the app.
- Sign-up is closed: Rupesh adds a person. There is no public sign-up.

**Sync.** Paisa works in full without an account and offline. Changes are sent when there is a connection. When two devices edit the same entry, the later change wins; a deletion beats an older edit. A bank message is counted once whichever device reads it, by the same rules as 5.24. Joining a device that already has data asks first: join the two, or replace this device's.

**Safety.** Data is encrypted on the device before upload, from the first version. The recovery key is shown once, for the user to save; without it and without a signed-in device the online copy cannot be opened, and Paisa says so before turning sync on. Backup and restore stay.

**Before a friend joins**, not part of these phases: an email service for sign-in and password mails, a way to install (Apple's paid membership for iPhone; by cable or Google's current rules for Android), and a short privacy note.

**To confirm before Phase 23:** the service (Supabase proposed), its limits then, and any new packages. Rupesh agreed to go online for fund prices only (5.23); starting Phase 23 needs its own yes.

### 5.29 Bills, loans and safe to spend (Phase 25)

Agreed with Rupesh on 2026-12-31 for 5.29 to 5.35, from drawings of the screens. The drawings used invented figures; the rules here decide.

**What it answers.** "Left this month" (5.21) does not know what is already promised. **Safe to spend** is what is left after that:

- `set aside` = bills still to pay + trips (5.30) + goals (5.33)
- `safe to spend` = left this month − set aside
- `a day` = safe to spend ÷ days from today to the period's last day, today included, rounded down to a whole rupee

Salary accounts with a salary only, and only the current period. Other periods, savings accounts and accounts with nothing planned show what they show today. The maths is pure Dart in `lib/domain/safe_to_spend.dart`.

**Bills.** Name, emoji, amount, day of the month, account, and a category for its expense. Monthly only. In a month without that day it is due on the last day. The first one due is on or after `starts_on`, the day it was added unless changed. **Amount varies** marks one such as electricity: its amount is an estimate, and what was paid is what counts once it is paid. Editing a bill changes what is still to pay, never a payment made. An archived bill has nothing more due and keeps its payments; one with no payments can be deleted.

**Loans.** A bill with a number of instalments left. Each payment lowers it, a skipped month does not, and at zero the bill is finished. Interest is not worked out, and no debt is taken off the combined total (5.21).

**Still to pay** is every unpaid month due before the period ends, also ones overdue from earlier periods. One due on the next salary day belongs to the next period, as that salary pays it.

**Paid.** A payment links one month of a bill to one transaction. The expense is in "spent" and in its category like any other; the bill leaves "set aside" in the same change, so nothing is counted twice. Ways to get there:
- **By a bank message.** A debit in the bill's account is linked by itself only when its payee is the bill's payee and the amount is equal, or the bill's amount varies, and it is dated from 10 days before that due day to the day before the next one. The payee is learnt from the first payment the user links, and compared without case or punctuation. If only the amount fits, or two bills do, Paisa asks and links nothing.
- **By hand.** The circle on a bill adds its expense through the add sheet, filled in, or links one already there. If its bank message comes later and fits the bill, the two become one entry, keeping what the user typed (as 5.24). If the two amounts differ, Paisa asks first, as they may be two payments.
- **Skip this month.** Nothing is due and no expense is made.
- **Not this bill** unlinks a payment and keeps the expense. Deleting the expense, or marking it as a transfer or an investment, makes the bill unpaid again; Undo links it back.

**Plan page.** Opened from Budget's Set aside card, not a sixth tab, and from Settings → Bills, trips and goals, which is the way to add the first one. "Before <salary day>" lists the bills by due day with a circle, the due date, "Paid" or "Overdue", and instalments left; then the salary day; then trips and goals once their phases are built. + adds one.

**Budget.** The ring has three arcs of the salary: safe (`income`), set aside (amber `#F0C36A`; a darker amber in light, at least 3:1 on `bg`) and the rest, with a legend, as colour alone must not tell them apart. The centre reads "Safe to spend", the amount and "₹X a day, N days". The line under it keeps "₹X left of ₹Y" and the way to edit the salary. Then the Set aside card, then the category limits as they are. When safe to spend is negative the centre says "Short by ₹X" in `debit` and there is no daily amount.

**Activity.** Under the month's total, one line: "Safe to spend · ₹X a day". A tap opens Budget. Current period only.

**Category limits** (5.5, 5.16) do not know about bills: a rent of ₹22,000 needs a Housing limit that allows it.

**Exports.** JSON and backup carry both tables. Excel's month Summary gains set aside and safe to spend; the AI report lists the bills. CSV keeps its columns (5.10).

### 5.30 Trips and events (Phase 26)

A budget for something with dates: a trip, a wedding, a festival, a house move. Called "Trips and events" in the app and `events` in the data.

**Making one.** Name, emoji, colour, budget, first and last day, the account that pays, and two switches, both on: **Add new expenses by itself** and **Keep out of monthly limits**. It then offers the expenses already dated inside it, and "Add earlier expenses" picks others, such as tickets booked before.

**Which expenses.** An expense has at most one event, and keeps its category.
- While an event runs, a new debit dated inside it joins by itself, from any way in (bank message, quick add, add sheet) and from **any account**. A payment linked to a bill does not. This happens once, when the row is made, so one the user takes out stays out.
- Two events that add by themselves cannot overlap; the second is saved with that switch off, and says so.
- The add/edit sheet has an event chip, shown when an event is running or chosen. Activity shows the event's emoji on its rows.
- Each day with rows that joined by themselves shows how many on the dashboard, and each comes out with one tap.
- One that joined by itself leaves when it is linked to a bill later, as the bill already set that money aside. One put there by hand stays.
- A credit joins only by hand. A refund then lowers what the event has spent, and stays income in the month as today.

This is the one place that shows rows of several accounts together, an exception to 5.20; a row from another account names it.

**Set aside.** Only for the salary account that pays. For the current period:
1. `base` = budget less what was spent on it before the period began
2. `portion` = base × the event's days inside this period ÷ its days from the period's start on, rounded up to a paisa
3. `set aside` = portion less what was spent on it in this period, never below zero

"Spent" in these three lines leaves refunds out, as "left this month" does not have them either; the dashboard counts them. Spending from another account lowers `set aside` too, as this salary no longer has to pay for it.

`set aside` is zero for an event that has ended, that starts after this period, or that a savings account pays. For an event inside one period this is simply its budget less what was spent, so its spending leaves "safe to spend" where it was until the budget is passed.

**Monthly figures.** Event spending always counts in the month's spent, its category's total, the donut and Analytics. With Keep out of monthly limits it does not count against category limits, and that category's row says "₹X on trips".

**Dashboard.** Opened from the Plan page.
- **Left** = budget less spent, large, with "day N of M", then left ÷ days left (today included) as "a day", and what was spent.
- **Money left:** a line of what was left at the end of each day, and a dashed line at an even pace from what was left when it began down to zero on the last day. The heading is the difference after today: "₹X better than plan", "₹X over plan" or "On plan". Below zero the line and heading are `debit`.
- **Each day:** one bar per day, and "₹X before the trip" when there was any.
- **Where it went:** categories with amount and share, then the entries by day.
- Before it starts: days to go and what is spent so far. After it ends: total, under or over budget, average day (without what came before), biggest day and top category. Expenses can still be added and taken out.

**Plan page.** It lists the account's trips and events with what is left of each, those that have ended last, and those a savings account pays for, as that has no Plan page.

**Deleting** one keeps its expenses, unmarked, and has Undo.

**Exports.** JSON and backup carry it. Excel's transaction sheet gains a Trip column, and the AI report names it. CSV keeps its columns.

**Not in it:** other currencies, and splitting with other people (5.28).

### 5.31 Should I buy it? (Phase 27)

For the urge to buy something: a name, a price, a category, and "I want it" or "I need it". Fixed rules on the phone, **no AI and nothing sent**. It knows whether the item fits the money, never whether the price is fair or the product good, and says so.

**The answer** is the first rule that applies:

| # | When | Answer |
| --- | --- | --- |
| 1 | The price is more than safe to spend | **Not now**, "₹X more than is safe to spend" |
| 2 | It passes the category's limit | **Wait** until the next period if the price fits that whole limit; if not, Wait with no date, "more than your whole Shopping limit" |
| 3 | The daily amount falls by 25% or more | **Wait** until the next period |
| 4 | It is a want, and the price is at least the user's amount (₹2,000 at first) | **Sleep on it** until tomorrow |
| 5 | None of these | **Go ahead** |

A need skips 3 and 4. An item that has been on the waiting list since an earlier day skips 4, as it has been slept on; otherwise a big want would be put off for ever. Rule 3 compares the price with safe to spend itself, as the days are the same before and after, so rounding the daily amount to a rupee changes no answer. Once goals exist (5.33), a price above safe to spend that would fit without this period's goals is a **Wait**, "would delay Goa trip", not a Not now.

**Under the answer,** every figure it used: safe to spend and the daily amount after buying, the category's limit, bills and goals, each with a tick or a cross and its amount, not colour alone. The price is also given in days of salary (salary ÷ 30, one decimal). With no bills entered it adds "Paisa knows of no bills, so this may be too hopeful". Without a salary, or for a savings account, it asks for a salary instead of answering.

**Then the user decides.** Remind me, Skip it, and "Buy anyway" on every answer but Go ahead, which has "I bought it". Remind me uses the answer's own day; for one without a day the user picks it. Buying opens the add sheet filled in, and the item is bought only once that is saved. After a Not now, "Make it a goal" (Phase 29) proposes a monthly amount and says how many months it takes.

**Waiting list.** Items still being thought about, with the day Paisa asks again, and skipped ones. "Decided not to buy" adds up the prices of the skipped ones. It is a figure to enjoy, not money: it is in no total. "Move to goal" (Phase 29) opens a transfer filled in. When the day comes the check runs again with that day's figures. An item can be deleted. The list belongs to one account, as everything else does (5.20), and also holds the user's amount for rule 4.

**Reminders** are local notifications at nine in the morning, through Paisa's own Swift channel `paisa/reminders`. The app sends all of them each time the list changes and on every opening, so none is left over from an item that was decided or deleted, or from before a restore. A tap opens the check on that item. iOS is asked for permission at the first Remind me, never at launch; if refused, the list still asks inside the app. The text names the item and no amount; an amount in a shared name is left out of it.

**Ways in.** A row on Budget and on the Plan page; `paisa://buy`; an App Shortcut "Should I buy it?" that opens the app, for Back Tap; and the share sheet, where the Share Extension asks "Bank message" or "Something to buy" and the second writes a `wish` line (3.3). Its first line becomes the name; a link is kept as text and never opened, so the price is usually typed. A share that is only a link has the link as its name. The link, the shortcut and what is shared all go by the default account; the rows go by the account shown.

### 5.32 New widgets (Phase 28)

Added to the four of section 6, which stay as they are, as are their kinds. All show the default account.

| Widget | Sizes | Shows |
| --- | --- | --- |
| **Safe to spend** | small, medium | Amount, a day, days to salary; medium adds set aside and +. A blue level behind stands for safe ÷ left, and is lower as it shrinks. Short: red, "Short by ₹X" |
| **Coming up** | medium | The next three bills with date, amount and a circle, and the sum before salary day |
| **Trip** | small, medium | The running trip, else the next one: left, a day, day N of M, and the line of money left; medium adds better or over plan |
| **Waiting list** | small | The item Paisa asks about next, its price and the days to go |
| **Lock screen** | circular, rectangular, inline | Safe to spend as a gauge; the amount and the next bill; "₹X a day" |

**Data.** `widget_summary.json` gains, all for the default account:
- `period_end`: the first day of the next period.
- `safe_paise` and `set_aside_paise`: today's, null without a salary or with nothing planned.
- `set_aside_changes`: `[{"from": "2027-01-13", "set_aside_paise": …}]`, as a trip that ends inside the period gives back what it did not use, and with nothing left planned it becomes null.
- `bills`: id, name, emoji, amount, `due_on` and `due_month`. Every one still to pay before `period_end`, overdue ones too, for their sum, and later ones up to three in all.
- `trips`: name, emoji, first and last day, budget, left, and `left_by_day_paise`, what was left when it began and at the end of each of its days. All that have not ended, by first day, as the next can begin before Paisa is opened again.
- `wish`: id, name, emoji, price and `ask_on`, or null.

A file without them, as an older app wrote, shows "Open Paisa". Where only the thing itself is missing, the widget says so: no salary, no bill, no trip, an empty waiting list.

**By the day.** "A day", "days to go" and "day N of M" change at midnight without the app, so the timeline has one entry for each day until `period_end`. From that day on all of them say "Open Paisa for the new month" and show no amount. The sums are in `ios/PaisaWidget/Plan.swift`; its tests read `test/fixtures/widget_summary.json`, which the Dart tests write and check.

**Ticking a bill.** The circle is a button (App Intent, iOS 17) that appends a `bill_paid` line to `inbox.jsonl` (3.3) and shows it ticked at once. The app then does what the circle on the Plan page does, for the bill's amount and at the time of the tap; one paid, skipped, archived, deleted or finished by then is left alone. If Paisa was still asking whether a bank message paid that month, and there is only one such message, the tick is the answer Yes and no expense is added.

The unread line itself is the tick: a widget that is drawn again finds it there, and a second tap writes nothing. The ticked bill stays until midnight and then makes room for the next one; set aside and the sum leave it out at once. Only bills due before `period_end` have a circle, as on the Plan page.

**Private.** Amounts are marked `privacySensitive`, so iOS can hide them on a locked phone.

**Still true:** a bank message that arrives while Paisa is closed is in no widget until the app opens (section 6).

### 5.33 Goals (Phase 29)

**A goal** has a name, emoji, colour, target, the savings account it is kept in, the salary account that pays, an amount planned for each period, and what is already saved at the start. `saved` = the start + transfers into it − transfers out of it.

**Transfers.** The transfer sheet has a goal chip when the savings account has goals. A transfer has at most one. Nothing else feeds a goal: income straight into savings is not in one until the user says so by editing its start.

**Set aside** = the smaller of the planned amount and what the target still lacks, less what its salary account transferred to it in this period, never below zero. What it lacks is taken as it was before those transfers, or paying a part of the last stretch would release the rest. An archived goal, or one with nothing planned, sets nothing aside. A planned transfer therefore lowers "left" and "set aside" together, and "safe to spend" stays.

**Where it shows.** Tiles on the Plan page, a line with a bar under its account on the Accounts tab, and a small **Goal** widget with a ring. The widget shows the default account's goal closest to its target, or a reached one when there is no other; `widget_summary.json` gains `goal`: name, emoji, saved and target, or null. No balance and no total changes. When the goals of an account add up to more than its balance, the account says so.

**With the others.** A trip whose account is a savings one can name a goal kept there: its budget starts as what is saved, and nothing is set aside for the trip. The goal only fills in the budget; the trip keeps no link to it. The waiting list and the buying check gain their goal buttons and rule (5.31).

"Make it a goal" proposes a tenth of the salary a month, in whole hundreds of rupees; the goal then takes the item's place on the waiting list. "Move to goal" is on skipped items: the transfer is for the price that was not spent.

A reached goal has nothing more set aside. Deleting one keeps its transfers, unmarked, with Undo. Archiving one, as when its money has been used, takes it off Accounts, the widget and set aside.

**Exports.** JSON and backup carry it. Excel's transfers gain a Goal column, and the AI report lists the goals.

### 5.34 Forecast and category suggestions (Phase 30)

**Until salary day** is the first card on Analytics: a line from what is left now to the period's last day, with a dot where bills are due. Current period of a salary account with a salary only; it does not swipe.
- **Bills** go out on their due day, overdue ones today; **trips** in equal parts over their days left; **goals** on the last day.
- **Everyday spending** goes out each day after today at the period's own pace: debits that belong to no bill and no trip ÷ days so far, today included. In the first 7 days the last period's pace is used; with neither there is no everyday part, and the card says so.
- The heading is what would be left on the last day, "About ₹X", rounded to ₹100. If the line goes below zero, it is the first day it does, in `debit`.

**Category suggestions.** For a row whose title (5.18) equals an earlier one's, without case, spaces or punctuation, Paisa suggests the category last used for it, of the same type.
- **Add sheet:** the category is preselected and marked "Suggested". Picking another replaces it; a category already picked is never changed.
- **Bank messages** still arrive uncategorised. Their row shows the suggestion, dimmed, with a tick to accept it, and "Accept all" when there are several. Nothing is categorised without a tap.

### 5.35 Insights and the month review (Phase 31)

One line on what stands out, the sum behind it, and one thing to do. Fixed rules in `lib/domain/insights.dart`: **no AI and nothing sent**. Not the AI summary of section 7. For a second opinion there is Export for AI (5.10), which the user shares.

**The rules,** in this order. "Usual" is the average of the last three full periods up to the same day of the period; bills and trips are left out of both sides.

| Insight | When | Offers |
| --- | --- | --- |
| **Limit** | From day 7: at this period's pace, bills counted once, a category would pass its limit | "Keep it under ₹X a day" |
| **Above usual** | A category is at least 20% and ₹500 above usual | See its expenses |
| **Bill went up** | A bill that does not vary was paid at least 5% more than the time before | Change the bill |
| **Small ones** | At least 10 expenses under ₹300 that make ₹2,000 or more, and more than usual | See them |
| **Save more** | All of the last three periods ended with money left; half of the lowest, rounded down to ₹100, is ₹1,000 or more | A larger plan for a goal, or a transfer filled in |
| **Investing** | The user has set a monthly amount to invest; past the middle of the period less was bought, and the rest fits in safe to spend | Add an investment |
| **Well done** | A category is at least 20% and ₹500 below usual | Nothing; it is one line under the others |

- **Three at most,** then one Well done. "Not useful" hides that kind; Settings → Insights brings it back, and has the monthly amount to invest.
- Those that compare months need three full periods with entries. Until then only Limit and Bill went up can appear.
- **Investing** never names a fund, a stock or an amount of Paisa's own. The amount is the user's (5.22).
- Wording states the figure and does not scold.

**Where.** One card on Summary with the first insight and how many there are, for the current period only; it opens the Insights page. No card when there is none.

**Month review.** Once, when Paisa is first opened in a new period: what was left, salary, spent, transferred and invested, the category that rose and fell most against the period before, what was decided against (5.31), and one thing to try, which is the first of Save more, Above usual and Limit that applies. "Do this" opens it filled in. Earlier reviews are kept behind the clock on the Insights page and worked out again from the data, not stored.

## 6. iOS home-screen widget

A WidgetKit extension (SwiftUI) that reads `widget_summary.json` from the App Group; it never touches SQLite or the Flutter engine. The Flutter app rewrites the JSON and calls `WidgetCenter.reloadAllTimelines` (via `home_widget`) after every transaction, budget or salary change.

- Four widgets on a dark card of rounded tiles (Rupesh, Phase 12): **Spent and remaining**, the original (small: spent, remaining, salary bar; medium: adds top 3 categories and an add link), **Left this month** (small: ring; medium: ring, +, −, Activity, Analytics), **Quick categories** (medium: ring and the first four expense categories), **Month's expenses** (medium: total, day bars, +, −). The ring's arc is spend against salary. + adds income and − adds an expense; a category tile opens the add sheet on it (`paisa://add?type=income`, `paisa://add?category=<id>`, `paisa://dashboards`).
- Families: `systemSmall` and `systemMedium` in v1; the lock screen comes in Phase 28 (5.32), with four more widgets.
- Content is still to be decided; the JSON already carries month, spent, salary, remaining, top categories and `updated_at`, so the widget can start as "Spent / Remaining this month" with a progress bar and grow from there without changing the bridge.
- Tapping the widget deep-links to the Expenses screen (`paisa://expenses`); a secondary small button on the medium family deep-links to the manual-add sheet (`paisa://add`).
- Because the SMS intent does not run the Flutter engine, the widget lags until the app is next opened. If that proves annoying, Phase 7+ can port the two HDFC regexes to Swift so the intent updates the summary directly.

## 7. Future phases

**Android.** Now Phase 21 (5.26); the widget and the import of old SMS stay here. Same Flutter code. Add a Kotlin `BroadcastReceiver` for `android.provider.Telephony.SMS_RECEIVED` that appends to the app's private inbox file, plus a Glance widget reading the same `widget_summary.json`. Needs `RECEIVE_SMS` at runtime; fine for a sideloaded APK, Google Play would require a declaration form. Optionally a one-time import of historical SMS via `READ_SMS` to backfill months.

**AI summary.** Not planned; the insights of Phase 31 (5.35) use no AI and send nothing. A "This month" card that sends an anonymised aggregate (category totals, counts, deltas vs last month, never counterparty names unless the user opts in) to the Claude API and shows a 3–4 sentence summary and one suggestion. Needs an API key stored in the iOS Keychain, a settings toggle, and a cached result per month. Keep the prompt and schema in `features/ai/`.

**Other candidates (backlog, not committed):** recurring expense detection (bills are entered by hand in Phase 25), iCloud backup of the SQLite file, Face ID lock. (The "add expense" intent is now Phase 13, 5.19.)

## 8. Open questions

- [ ] Does the Shortcuts message automation fire for `VM-HDFCBK`-style senders on your iPhone 15 and iOS version? (Phase 0 answers this; try sender-contact filter first, then text-contains.)
- [ ] Is a weekly re-install from Xcode acceptable long-term, or will you want the Apple Developer Program later for TestFlight and year-long signing?
- [ ] Should credits other than salary (refunds, cashbacks, transfers from your own accounts) count as income, or be tagged as a separate "Transfer" type and excluded from income charts?
- [ ] Month boundary is now a user toggle (5.11). Should the salary-day picker default to the day your HDFC credit usually lands, or stay blank until set?
- [ ] Default category list: keep the seed in 3.2 or start from your own?
- [ ] Which bank is the second account with? If not HDFC, Phase 15 or 16 needs sample messages with the personal details changed.
- [x] May Paisa go online for prices (Phase 18)? Yes, on 2026-12-29, for prices only (5.23).
- [x] Reminders (Phase 27) need local notifications: through our own small Swift channel, or a package? Our own channel, on 2026-12-31: three calls to Apple's framework do it, like the four channels there are, and a package would add a dependency and its time zone data.
- [ ] App name: keep "Paisa" or pick another before Phase 1 (bundle ID and App Group ID derive from it).

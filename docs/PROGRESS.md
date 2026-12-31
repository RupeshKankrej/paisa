# Progress

## Phase 22: Sync-ready data (2026-12-31)

Status: built on branch `phase-22-sync-ready` (from `main`), not merged or pushed. SPEC 5.27. On the iPhone since 2026-12-31.

### What was built
- **One new table, `sync_records`** (schema 16): for every row that syncs its permanent id, when it was last changed, and whether it was deleted. No other table is changed, nothing goes online and nothing visible changes.
- **Database triggers keep it**, three for each table, made again after every upgrade. No code that writes has to remember anything, so bulk updates, reorders, imports, messages and widget ticks are covered, and so is any table added later.
- **An update that changes nothing is not a change.** A reorder records only the rows that moved.
- **Undo** brings a row back with its id and takes its deletion record away. A row held by a transfer or a purchase keeps its id in the held copy and has it again when it is put back, also after a restore.
- **Restore** counts as a change made now: the backup's rows come back with their ids, and rows added since the backup are recorded as deleted.
- **The upgrade is one transaction**, the version number with it. Before, a failure part way could leave a database that no version could open.
- The code is in `lib/data/sync_records.dart`.

### What syncs
Every table does, except `sync_records` itself. Most rows have a random id. These have one worked out from what they are, as two devices can each make the same one:

| Table | Id made from |
| --- | --- |
| `categories`, the built-in ones | type and first name, also after a rename or edit |
| `accounts`, the first; `tracked_senders`, HDFC | fixed |
| `budgets` | account, category, month |
| `salary` | account, month |
| `bill_payments` | bill, month |
| `holding_prices`, fetched ones | holding, fund code, day |
| `ingest_log` | the message's fingerprint |
| `settings` | key |

Random only: the user's own categories, accounts and senders, `transactions`, `events`, `balance_points`, `goals`, `transfers`, `holdings`, `trades`, typed prices, `bills`, `wishes`.

| Settings that sync | Settings of one device |
| --- | --- |
| `salary_day`, `default_account`, `sleep_from_paise`, `hidden_insights`, `invest_monthly_paise` | `current_account`, `category_filter`, `income_left_percent`, `appearance`: what this screen shows. `auto_prices`: leave to go online. `prices_tried`, `prices_updated`, `last_received_at`, `formats_read`, `seen_period`, `bill_questions`: what this device did |

A new setting must be put in one of the two lists in `sync_records.dart`; saving it fails in debug and in tests until then.

### Decisions
- **A table beside the others, not columns in each.** The upgrade then only adds, and never rewrites the user's rows.
- **Limits, salary and bill payments have a worked-out id** though the spec says random. The database allows one of each, so two devices that each set the same limit would otherwise collide.
- **The two entries two devices make from one message have different ids.** SPEC 5.28 joins them by the rules of 5.24. The log lines behind them have the same id, which finds them.
- **What a new install starts with is dated 0**, so it never wins over a change on another device. Rows from before this upgrade are dated at the upgrade, as their real change times are not known.
- A change is always dated later than the one before it, also when the clock was put back.
- Built-in categories are told by their number, also the eight of Phase 1. When it cannot tell, a category counts as the user's own: having one twice is better than joining two that differ.
- Rows deleted before this upgrade have no record.

### For Phase 23
- The other tables point to each other by this device's own numbers. These must be turned into permanent ids and back, also inside text: `default_account`, `same_as` and `ask_about` in `ingest_log`, and the rows held as JSON in `transfers` and `trades`.
- A worked-out id can hold a month, a fund code or a message's fingerprint, and category names. The server must not see them as they are.
- `ingest_log` holds the text of unread messages. Decide whether that goes up, encrypted, or stays.
- `transactions` can pay one bill month only, and category names are unique by code, not by the database. Two devices can break either.
- A later upgrade that drops a column must first drop that table's triggers, or SQLite refuses.

### Checks
- `flutter analyze`: no issues. The whole suite: 794 passed, 3 skipped, as they need the private Quanto file. Formatting is clean. The new tests also pass in UTC, as CI runs.
- `test/fixtures/schema_15.sql`, with rows in every table, and every amount the Phase 31 build showed for it were recorded before any change. After the upgrade every amount on every tab is the same, for both accounts, and every row is identical. Data and backups from schema 5 to 15 too.
- The upgrade from schemas 5, 7 and 15 was stopped at each of its statements in turn. Each time the old data was untouched, and the next opening upgraded it.
- Every column of every table: changing it is recorded, for that row only.
- Once, in a copy, every database the suite closed was checked, but for those broken on purpose: 664, each with exactly one record for each row.
- 18,000 rows upgrade in 0.18 s on this Mac, and back up and restore in 0.6 s.
- **Run on a simulator** (iPhone 18 Pro, iOS 27.2) over the Phase 31 build, with its own sample data and with the fixture's: all five tabs read the same before and after, `categories.json` is the same, and `widget_summary.json` differs only in its time. A message in the inbox became an entry, and a delete and an Undo were recorded.
- The app builds, unsigned, as a release for the phone.
- The time the upgrade takes on the iPhone is not measured.

### What to verify on the device
1. Back up first, then install in place. Every figure and tab is as before.
2. Delete an entry and Undo. Add one, and let a bank message arrive.
3. Make a new backup afterwards. An older Paisa cannot restore it.

### Open issues
- Nothing in the app shows or uses the records yet, so a mistake in them would only be seen in Phase 23.
- Installed on the iPhone 15 on 2026-12-31 (`52cc44a`, schema 16), in place with `devicectl`, after a new backup by Rupesh. It launched and stayed open; the data was not read or copied. Rupesh confirmed the same day that the figures are right. They did not say which of the other steps above they tried. The profiles were renewed and expire on 2027-01-07 at 18:12 IST.
- Still open from before: what Phases 30 and 31 list.

## Phase 31: Insights and the month review (2026-12-31)

Status: built on branch `phase-31-insights` (from `main`), not merged or pushed. SPEC 5.35. On the iPhone since 2026-12-31.

### What was built
- **A card on Summary**, for the current period only: the first insight, the sum behind it and how many there are. No card when nothing stands out.
- **The Insights page**, from that card or from Settings → Insights: at most three insights and one Well done, each with one thing to do. "Not useful" hides that kind; hidden kinds are listed under the insights with "Bring back". The monthly amount to invest is at the bottom.
- **What they offer** opens the sheet that already exists, filled in: the category's limit, the expenses in the sum, the bill on its new amount, a larger plan for a goal, a transfer, or a purchase of an investment.
- **The month review**, once, when Paisa is first opened in a new period: left, salary, spent, transferred, invested, what rose and fell most, what was decided against, and one thing to try with "Do this". Earlier ones are behind the clock on the Insights page.
- **Data:** no schema change, still 15. Three rows in `settings`: `hidden_insights`, `invest_monthly_paise` and `seen_period`. Backup and restore carry them as they do the other settings; the JSON export has no settings, as before. The rules are in `lib/domain/insights.dart`, what they are fed in `lib/data/insights.dart`.

### Decisions
- **Three full periods:** each is over and has an entry, and the account's first entry is no later than the first day of the oldest. A month Paisa was only used in for a part would make "usual" too low. Someone whose first entry is on day 2 waits one period longer.
- **One insight of each kind,** the one with the most rupees, or three categories over their limits would leave room for nothing else.
- **Per account,** as everything else: the one the tabs show. The review too.
- **Limit** also counts bills still to pay in that category, once. What a day may cost includes today, as safe to spend does. Once the limit is passed it says by how much.
- **Bill went up** is for a bill last paid in this period, and goes once the bill's amount is what was paid.
- **Save more** offers the goal closest to its target that can take a larger plan; without one, a transfer to the first savings account; without that, adding one. A salary of 0 counts as none.
- **Investing** counts purchases from every account, also those that name none, as the amount is the user's for all of them. The user picks the holding and types the amount.
- **Uncategorised spending** is no category: it is in Small ones only.
- **The first opening after this update shows no review.** Paisa only notes the period. It also waits while a sheet is open, and a period without entries has no review.
- In a review the changes are of whole category totals, as on Summary, so bills and trips are in them; they need the period before to be a full one. What it offers to try is worked out as on that period's last day, and a hidden kind is not offered.

### Checks
- `flutter analyze`: no issues. The whole suite: 772 passed, 3 skipped, as they need the private Quanto file. Formatting is clean.
- Every limit is tested on both sides with sums worked by hand. Such as: 1,000 in 10 days comes to 3,100 in 31, so a limit of 3,100 is fine and 3,099 is not; usually 5,000, so 6,000 is above usual and 5,999 is not.
- Tested: with two full periods only Limit and Bill went up appear; the order, three and one; hiding and bringing back; the review once per new period, and changed by an entry added to its period later; a backup with and without the settings.
- Data from schema 5 to 14 shows the same amounts as before. Those tests leave out the new card.
- The app builds, unsigned, as a release for the phone.
- Rendered with invented data: Summary, Insights and a review, in dark on an iPhone 15, in light on an SE, and at 1.35x text on the SE in both. No overflow. These renders use a real font and draw emoji as boxes.
- **Not run on a simulator or phone.** Not seen: VoiceOver, and the review over a page or sheet left open when the app resumes.

### What to verify on the device
1. Back up first, then install in place. Every figure is as before, and no review comes up.
2. Summary, on the current month: a card, if anything stands out. Check one sum against the list its button opens.
3. "Not useful" on one, then "Bring back".
4. Settings → Insights → To invest every month: set an amount. The insight comes past the middle of the period, if less was bought and the rest is safe to spend.
5. The clock: open last month's review and compare it with Summary and Budget on that month.
6. On the next salary day: the review comes up once, and not again on the next opening.

### Open issues
- Installed on the iPhone 15 on 2026-12-31 (`c740ed7`, schema 15 as before), in place with `devicectl`, after a new backup by Rupesh. It was not opened from here, and the data was not read or copied. Rupesh opened it and confirmed the same day that the figures are right. They did not say which of the other steps above they tried. The profiles were not renewed.
- New bank messages have no category until one is accepted, so a category can look below usual, and Well done can be wrong, until then (backlog).
- Save more stays after a plan was raised or a transfer made, until a period ends with less left; "Not useful" hides it (backlog).
- Still open from before: what Phase 30 lists. The profiles expire on 2027-01-07 at 15:31 IST.

## Phase 30: Forecast and category suggestions (2026-12-31)

Status: built on branch `phase-30-forecast` (from `main`), not merged or pushed. SPEC 5.34. On the iPhone since 2026-12-31.

### What was built
- **Until salary day**, the first card on Analytics: a line from what is left now to the last day, with a dot where bills are due. The heading is "About ₹X", or in red "Below zero on 24 Jan". A line under it gives the everyday spending it counts with, or says there is none to go by. Only for a salary account with a salary; it does not swipe.
- **Add sheet:** a name, or a note without a name, that was used before preselects its last category, marked "Suggested" and first in the strip. Picking any category ends it.
- **Uncategorised rows** show "Suggested: Food", dimmed, with a tick. With two or more on Activity there is "Accept all" above the list, for the rows in that list only.
- **Data:** no schema change, still 15. The sums are in `lib/domain/forecast.dart`, the matching in `lib/domain/suggestions.dart`.

### Decisions
- **Days are the end of the day.** The first point is now, the next the end of today, so what goes out today can be seen.
- "The first 7 days" means days 1 to 7; from day 8 the period's own pace is used. A pace of zero counts as none to go by.
- The last period's pace is its spending ÷ all its days, also if Paisa was first used in the middle of it. It is then too low for that first week.
- An expense dated after today is out of the pace, but already out of what is left, as on Budget.
- A salary of 0 counts as none, as in the buying check.
- **Suggestions look at every account.** A shop is the same whichever account paid, and categories are shared. No other account's row is shown.
- "Last used" goes by the date of the entry, as recent names do, so a later row can also suggest for an older one that has no category.
- An archived category, or one of the other type, is never suggested; the one used before it is.
- The tick is on every row without a category, also one from an import, and wherever such rows are listed: Activity, a day on Analytics, a savings account and a trip.
- Opening a bank message does not preselect its suggestion, or saving another change there would categorise it unasked.
- Accepting writes only to a row that still has no category.
- Matching shares its rule with bill payees. That rule now keeps vowel signs and accents, or different words in Hindi or Marathi could have matched.

### Checks
- `flutter analyze`: no issues. `flutter test --timeout 20s`: 712 passed, 3 skipped, as they need the private Quanto file. Formatting is clean.
- Worked by hand: 30,000 left on day 15 of 31, 7,500 of everyday spending so far, so 500 a day. Less an overdue bill of 1,000 today, one of 2,000 on the 15th, a trip of 6,000 over three days, and 4,000 for a goal on the last day: 9,000. Each of the 18 points is checked.
- Tested: a picked category is never replaced, in the sheet or by accepting; a bank message has no category until the tick, also when it was opened and saved.
- Every older figure on Analytics is the same for data from schema 5 to 14. The tests that compare whole tabs now leave out the new card.
- The app builds, unsigned, as a release for the phone.
- Rendered with invented data: Analytics (above and below zero), Activity and the add sheet, in dark on an iPhone 15, in light on an SE, and at 1.35x text on the SE in both. No overflow. These renders use a real font and draw emoji as boxes.
- **Not run on a simulator or phone.** Not seen: the tick on a trip's page beside Take out, and VoiceOver on the card.

### What to verify on the device
1. Back up first, then install in place. Every figure is as before.
2. Analytics: Until salary day is on top. It starts at what Budget says is left, and has a dot on each bill still to pay.
3. Add an expense and type a shop's name you have used: its category is selected, "Suggested". Pick another: that one stays.
4. A new bank SMS from a known payee: it arrives without a category, with a suggestion. Tap the tick.
5. With two or more: Accept all.

### Open issues
- Installed on the iPhone 15 on 2026-12-31 (`3265628`, schema 15 as before), in place with `devicectl`, after a new backup by Rupesh. It was not opened from here, and the data was not read or copied. Rupesh opened it and confirmed the same day that the figures are right and that it is working. They did not say which of the steps above they tried. The profiles were not renewed.
- One large purchase raises the everyday pace for the rest of the month, as the spec counts every debit that is in no bill and no trip.
- Accepting has no Undo; the category can be changed by opening the row (backlog).
- Still open from before: a goal, a transfer to one and the Goal widget (Phase 29), a ticked bill's bank message and the new month's message (Phase 28), Back Tap (Phase 27), a trip joined by a real bank message (Phase 26), a bill paid by one (Phase 25) and Phase 19's own checks. The profiles expire on 2027-01-07 at 15:31 IST.

## Phase 29: Goals (2026-12-31)

Status: built on branch `phase-29-goals` (from `main`), not merged or pushed. SPEC 5.33. On the iPhone since 2026-12-31.

### What was built
- **Goals** on the Plan page: + → Goal, with name, emoji, colour, target, what is already saved, an amount for every month, the savings account it is kept in and the salary account that pays. The sheet says how many months it takes. Archive, and delete with Undo, which keeps the transfers.
- **Transfers** have a goal chip when either account keeps a goal, and their row names it.
- **Set aside and safe to spend** include what is still to transfer this month. A planned transfer lowers "left" and "set aside" together.
- **Accounts:** each goal with a bar under its account, and a line in red when they add up to more than the balance.
- **Should I buy it?** says Wait, "It would delay New laptop", when only the goals are in the way. After a Not now, Make it a goal. Skipped items on the waiting list have Move to goal, which opens a transfer filled in.
- **Trips** paid by savings can start their budget at what a goal has saved.
- **Goal widget**, small, with a ring.
- **Exports:** JSON and backup, a Goal column in Excel's transfers, and a list of goals in the AI report. CSV is unchanged.
- **Data:** schema 15 adds `goals`, and `goal_id` to `transfers`. The sums are in `lib/domain/goals.dart`.

### Decisions
- **What the target lacks is taken from before this month's transfers.** Read literally, the spec would release the rest of the last stretch as soon as part of it was paid: with 2,000 to go, paying 1,200 must leave 800 set aside, not nothing.
- Only transfers from the salary account that pays for the goal count as paid. Money taken back out does not undo a payment.
- The widget shows the goal closest to its target, as nothing in the spec picks one. A goal of the default account is one it pays for or keeps.
- A trip keeps no link to the goal its budget came from: the spec gives `events` no such column.
- Make it a goal proposes a tenth of the salary a month, in whole hundreds of rupees and never more than the price. The goal takes the item's place on the waiting list; Undo swaps them back.
- "Would delay" has no date of its own, as next month's plan sets the same money aside again.
- A goal with transfers cannot move to another savings account, or they would stop counting. A transfer moved to other accounts leaves its goal.
- With no savings account the goal sheet offers to add one.
- An account that keeps or pays for a goal can be archived but not deleted, as with bills.
- Settings → Bills, loans and trips is now "Bills, trips and goals".

### Checks
- `flutter analyze`: no issues. `flutter test --timeout 20s`: 682 passed, 3 skipped, as they need the private Quanto file. Formatting is clean.
- Worked by hand: 50,000 salary, 5,000 spent and 10,000 planned is 35,000 safe. Transferring 4,000 and then 6,000 leaves it at 35,000; 1,000 more takes 1,000 off it. Spending, balances and the combined total do not change with a goal.
- `test/fixtures/schema_14.sql` was recorded from the Phase 28 build before any change, and showed the same amounts as schema 13. After the upgrade every amount is the same, for both accounts. Backups from schema 5 to 14 restore.
- Swift: 17 tests passed on an iOS simulator, 2 of them new. The app builds for the simulator and, unsigned, as a release for the phone.
- Rendered with invented data: Accounts, Budget, Plan, the goal sheet, the waiting list, the goal picker and the transfer sheet, in dark on an iPhone 15, in light on an SE, and at 1.35x text on the SE. No overflow. These renders use a real font, which the tests' own is not, and draw emoji as boxes.
- **Run on a simulator** (iPhone 18 Pro, iOS 27.2) over the Phase 28 build: its sample data upgraded in place, and Budget, Plan and the Goal widget showed two invented goals correctly. The goals were put in the database directly; making one by hand was only done in the widget tests.
- **Not run on a phone.** Not seen: the widget reached, without a goal, or with very long names, and the emoji keyboard on the goal sheet.

### What to verify on the device
1. Back up first, then install in place. Every figure and tab is as before; Settings has "Bills, trips and goals".
2. Plan → + → Goal. Safe to spend drops by the monthly amount, and the savings account has the goal under it on Accounts.
3. Transfer to that account and set the goal chip. Safe to spend does not move, and the goal's bar does.
4. For a transfer that came as a bank message: Mark as transfer, then open it and set the chip.
5. Check something a little above safe to spend: "It would delay" your goal. Then something far above it: Make it a goal, and Undo.
6. Delete the goal: the transfers are still there. Undo brings it back.
7. Add the Goal widget.

### Open issues
- Installed on the iPhone 15 on 2026-12-31 (`8ce0861`, schema 15), in place with `devicectl`, after a new backup by Rupesh. The phone was locked, so it was not opened from here; the data was not read or copied. Rupesh opened it and confirmed the same day that the figures are right after the upgrade. Not yet confirmed on the phone: a goal, a transfer to one, and the Goal widget. The profiles were renewed and expire on 2027-01-07 at 15:31 IST.
- After moving the old profiles aside, delete `build/ios/iphoneos` and `build/ios/Release-iphoneos` before building. Otherwise the widget and the Share Extension get the new profile without being signed again, and `codesign --verify --deep --strict` fails.
- "Move to goal" can be used twice for one item, and a goal cannot be picked while marking a message as a transfer (backlog).
- The simulator now also has a sample savings account, two sample goals and the Goal widget.
- Still open from before: a ticked bill's bank message and the new month's message (Phase 28), Back Tap (Phase 27), a trip joined by a real bank message (Phase 26), a bill paid by one (Phase 25) and Phase 19's own checks.

## Phase 28: New widgets (2026-12-31)

Status: built on branch `phase-28-widgets` (from `phase-27-buy-check`), not merged or pushed. SPEC 5.32. On the iPhone since 2026-12-31.

### What was built
- **Safe to spend**, small and medium: the amount, a day, days to the salary day, and a blue level; medium adds set aside and Add expense. "Short by ₹X" in red.
- **Coming up**, medium: three bills with a circle each, and the sum before the salary day. A tap on a circle marks the bill as paid without opening Paisa.
- **Trip**, small and medium: left, a day, day N of M and the line of money left; medium adds better or over plan. The next trip shows its days to go.
- **Waiting list**, small: what Paisa asks about next. A tap opens it.
- **Lock screen**: round, rectangular and the line above the clock.
- **By the day:** one timeline entry a day, so the figures change at midnight without Paisa. From the first day of the new period they say "Open Paisa for the new month".
- **Data:** no schema change. `widget_summary.json` gains fields and `inbox.jsonl` the `bill_paid` line. The sums are in `ios/PaisaWidget/Plan.swift`, the views in `PlanWidgets.swift`.

### Decisions
- **The unread inbox line is the tick.** Nothing else is stored, so a redraw cannot lose it and a second tap finds it. The bill stays ticked until midnight, then makes room for the next.
- A tick also answers "Did this pay a bill?" when exactly one bank message is waiting for that month, and teaches the payee. Otherwise there would be two entries. With two such messages Paisa goes on asking.
- After a tick, a bank message from a payee the bill does not know yet is still asked about, as in Phase 25. Yes makes them one entry.
- `set_aside_changes` was not in the spec. A trip that ends gives back what it did not use the next day, and without this the daily amount would be wrong that morning.
- `trips` is a list and holds what was left by day, not one `trip` with its spending. The next trip can begin before Paisa is opened, and refunds need no second sum in Swift.
- Bills due after the period have a calendar and no circle, as the Plan page does not offer to pay them either.
- The new fields are read apart from the old ones, so nothing in them can blank the four older widgets.
- The new widgets use the same dark card, in light and dark, as the older ones.
- The round one rounds down, so it never shows more than there is.

### Checks
- `flutter analyze`: no issues. `flutter test --timeout 20s`: 649 passed, 3 skipped, as they need the private Quanto file.
- Swift: 15 tests passed on an iOS simulator, 7 of them new. The app builds for the simulator and, unsigned, as a release for the phone, with the widget extension and no new target.
- Worked by hand, in Dart and in Swift from the same file: 76,454.33 left less 48,300 set aside is 28,154.33 safe, 1,407 a day on 8 January and 1,481 on the 9th. A trip that ends on the 12th gives back 3,800, so 2,130 a day on the 13th, and 31,954 on the last day.
- A tick read twice, for a month paid or skipped, or for a bill archived, deleted or finished adds nothing. With its bank message before or after it there is one entry.
- **Run on a simulator** (iPhone 18 Pro, iOS 27.2) with invented data: every new widget in every size on the home and lock screens; short, nothing planned, a savings account, an old file, after the period's end, and very long names and amounts. Two taps on a circle wrote one line with Paisa closed. Opened then, Paisa had one expense, still one after the same line was read again, and one after its bank message.
- The four older widgets in all their sizes were compared with the Phase 27 build on the same file: the same picture, apart from differences of one step in 255.
- **Not run on a phone.** Not seen anywhere: a real midnight passing (tested on the timeline's entries), amounts hidden on a locked phone, and the tinted and clear home-screen styles.
- **The tick could not be seen to appear at once.** On the simulator a tapped circle goes dim and stays so until the screen is touched again, though the line is written. Apple's own Reminders widget does the same there, so it seems to be the simulator. Check it on the phone.

### What to verify on the device
1. Back up first, then install in place and open Paisa once. The older widgets look as before.
2. Add Safe to spend, Coming up, Trip and Waiting list to the home screen, and the three on the lock screen. The figures agree with Budget and Plan.
3. Tap a circle on Coming up for a bill just paid: it is ticked at once. Open Paisa: one expense, and the bill is paid.
4. When that bill's bank SMS arrives there is still one entry, or a question if its payee is new.
5. Next morning, before opening Paisa: "a day" has changed and there is one day less.
6. On the salary day, before opening Paisa: "Open Paisa for the new month", without an amount.
7. Settings → Face ID & Passcode → turn off Lock Screen Widgets, or lock the phone: see which amounts are hidden.

### Open issues
- Installed on the iPhone 15 on 2026-12-31 (`1b7f2aa`, schema 14 as before), in place with `devicectl`, after a new backup by Rupesh. The phone was locked, so it was not opened from here; the data was not read or copied. Rupesh confirmed the same day that the figures are right and that a circle on Coming up ticks at once. Not yet confirmed on the phone: the daily amount the next morning, the new month's message, a ticked bill's bank message, and amounts hidden while locked. The profiles were not renewed.
- A bill whose amount varies and that knows no payee can still end as two entries if the bank's amount is not the estimate, as when it is paid from the Plan page (Phase 25).
- A bank message that arrives while Paisa is closed is in no widget until it is opened (SPEC 6).
- The older widgets do not count a ticked bill until Paisa is opened (backlog).
- Still open from before: Back Tap (Phase 27), a trip joined by a real bank message (Phase 26), a bill paid by one (Phase 25) and Phase 19's own checks. The profiles expire on 2027-01-06 at 00:45 IST.

## Phase 27: Should I buy it? (2026-12-31)

Status: built on branch `phase-27-buy-check` (from `phase-26-trips`), not merged or pushed. SPEC 5.31. On the iPhone since 2026-12-31.

### What was built
- **The check:** name, price, category, want or need. It answers Not now, Wait, Sleep on it or Go ahead, names the rule, and lists every figure it used with a tick or a cross. The price is also given in days of salary.
- **Then:** Remind me, Skip it, and Buy anyway or I bought it. Buying opens the add sheet filled in, and the item is bought only once that is saved.
- **Waiting list** per account: Time to decide, Waiting, Skipped, and "Decided not to buy". It also has the price from which a want is slept on, ₹2,000 at first.
- **Reminders** at nine in the morning, naming the item and no amount. iOS is asked at the first Remind me.
- **Ways in:** a row on Budget and on Plan, `paisa://buy`, the App Shortcut "Should I buy it?", and the share sheet, which now asks "Bank message" or "Something to buy".
- **Data:** schema 14 adds `wishes`. It is in the JSON export and the backup. The rules are in `lib/domain/buy_check.dart`.

### Decisions
- **Reminders use our own Swift channel,** not a package. The existing channels are each a small handler in `AppDelegate.swift`; this one is the same and needs three calls to Apple's framework. A package would add a dependency and time zone data.
- A want is slept on once. On the list since an earlier day, it skips that rule, or it would never get another answer.
- Remind me uses the day in the answer. Not now, a Wait without a date and Go ahead have none, so the user picks one.
- With no salary the check offers to set it. A savings account is told to change to a salary account.
- The `wish` line also has `received_at`, which the spec's line did not, or the same product could never be shared twice.
- The share sheet now takes a bare link too, as a shop's page often shares nothing else. Paisa therefore appears in the share sheet of any web page.
- An account with something on its waiting list can be archived but not deleted, as with bills.
- Left for Phase 29: "Make it a goal", "Move to goal" and the "would delay" answer.

### Checks
- `flutter analyze`: no issues. `flutter test --timeout 20s`: 630 passed, 3 skipped, as they need the private Quanto file.
- Each rule on both sides of its limit, by hand: 50,000 salary, 5,000 spent, 10,000 of rent to pay, so 35,000 is safe. 35,000 fits and one paisa more is Not now. With 5,500 left of a 7,000 limit: 5,500 fits, 5,500.01 and 7,000 wait until the salary day, 7,000.01 waits with no date. 8,750 is a quarter, and 8,749.99 is not. 2,000 is slept on, and 1,999.99 is not.
- Checking changes no entry and no figure. Only `lib/data/nav_download.dart` can go online, as before, which a test checks.
- `test/fixtures/schema_13.sql` and what the Phase 26 build showed for it, its three trips included, were recorded before any change. After the upgrade every amount is the same, for both accounts. Backups from schema 5 to 13 restore.
- Swift: 8 tests passed on an iOS simulator. The app builds for the simulator and, unsigned, as a release for the phone, with the Share Extension.
- **Run on a simulator** (iPhone 18 Pro, iOS 27.2) with invented data: the link; the check, Set salary and Remind me with iOS's question; the reminder, which iOS held for the right day and time; tapping a notification with Paisa closed, which opened the item (a simulated one with the same content, not the scheduled one going off); the App Shortcut from the Shortcuts app with Paisa closed; and a product, a bank message and a bare link through the share sheet, each arriving as it should.
- Rendered with invented data: Budget, Plan, the waiting list, the fields and four answers, in light and dark, iPhone 15 and SE, and at 1.35x text on the SE. No overflow. Emoji are drawn as boxes in these renders.
- **Not run on a phone.** Not tried anywhere: Back Tap, Siri, a reminder going off by itself, notifications refused in iOS (only in a widget test), sharing from a real shop's app, and quick add from Shortcuts, whose line a Swift test covers.

### What to verify on the device
1. Back up first, then install in place. Every figure is as before; Budget has a new row, "Should I buy it?".
2. Check something small, something over ₹2,000 and something larger than what is safe to spend. The figures agree with Budget.
3. Tap Remind me on one and allow notifications. The next morning at nine the reminder comes, and a tap opens it.
4. Buy one: the add sheet is filled in. Close it once without saving: the item is still there.
5. Share a product from a shop's app or page → Paisa → Something to buy. It is on the waiting list, without a price.
6. Share a bank SMS → Bank message: it still becomes an entry.
7. Settings → Accessibility → Touch → Back Tap: pick the shortcut "Should I buy it?".

### Open issues
- Installed on the iPhone 15 on 2026-12-31 (`6998542`, schema 14), in place with `devicectl`, after a new backup by Rupesh. The phone was locked, so Rupesh opened it, and confirmed the same day that the figures are correct after the upgrade. The data was not read or copied. Rupesh then confirmed that the reminder and the share sheet work. Not yet confirmed on the phone: Back Tap. The profiles were not renewed and expire on 2027-01-06 at 00:45 IST.
- If Buy adds an expense by hand and its bank SMS comes later, there are two entries, as with any expense typed in (backlog).
- While a trip runs, the check does not know that the purchase would join it, so it is too strict then (backlog).
- Phase 26's trip joined by a real bank message, Phase 25's bill paid by one, and Phase 19's own checks are still open (below).

## Phase 26: Trips and events (2026-12-31)

Status: built on branch `phase-26-trips` (from `phase-25-bills`), not merged or pushed. SPEC 5.30. On the iPhone since 2026-12-31.

### What was built
- **Trips and events** on the Plan page: + → Trip or event, with name, emoji, colour, budget, dates, who pays, and the two switches. A new one offers the expenses already dated on its days.
- **Joining:** a new expense on its days joins by itself from a bank message, quick add or the add sheet, from any account. The add/edit sheet has a trip chip, and Activity shows the emoji.
- **Its own page:** left and a day, money left against an even pace, each day, where it went, entries by day with a one-tap Take out, and a summary once it has ended. Deleting keeps its expenses. Both have Undo.
- **Set aside and safe to spend** include it, shared out over a salary day. **Limits** leave it out, with "₹X on trips" on Budget, Summary and the Analytics pie.
- **Exports:** JSON, a Trip column in Excel, and the AI report. CSV is unchanged.
- **Data:** schema 13 adds `events`, and `event_id` and `event_auto` to `transactions`. The sums are in `lib/domain/events.dart`.

### Decisions
- `event_auto` was not in the spec's table. The page has to say how many expenses joined by themselves, and nothing else records it.
- Settings → Bills and loans is now "Bills, loans and trips", as it is the only way to add the first one.
- "By itself" goes by the expense's own date, so a message that arrives after the trip still joins. An imported CSV does not join.
- An expense that joined by itself leaves the trip if it is linked to a bill later, or that money would leave set aside twice. One put there by hand stays.
- A trip that a savings account pays for is listed on every salary account's Plan page, with the account's name.
- Safe to spend also shows while a trip is planned without any bill, and goes again once it has ended.
- Excel's Summary has an extra "On trips" column in months with such spending, or Remaining would not add up.
- Bars show payments only. Refunds have their own line and count in what was spent and left.

### Checks
- `flutter analyze`: no issues. `flutter test --timeout 20s`: 601 passed, 3 skipped, as they need the private Quanto file.
- `test/fixtures/schema_12.sql` and what the Phase 25 build showed for it were recorded before any change, with bills paid, skipped and archived, and a transfer and a purchase that each hold a bill's payment. After the upgrade every amount is the same, for both accounts. Backups from schema 5 to 12 restore.
- Worked by hand: ₹40,000 for 25 January to 3 February with a salary day of 28. In January 3 of 10 days, ₹12,000, less ₹6,000 of tickets: ₹6,000 set aside. From 28 January, ₹26,500 less ₹2,000: ₹24,500.
- Spending ₹6,000 and then ₹4,000 of a ₹10,000 trip leaves safe to spend at ₹35,000; ₹250 more takes ₹250 off it.
- Rendered with invented data: Activity, Budget, Summary, Analytics, Plan, the trip page, its sheets and the edit sheet, in light and dark, iPhone 15 and SE, and at 1.35x text on the SE. No overflow. Emoji are drawn as boxes in these renders. Not run on a simulator or phone.

### What to verify on the device
1. Back up first, then install in place. Every figure and tab is as before; Settings has "Bills, loans and trips".
2. Add a short trip that includes today. Safe to spend drops by its budget, less what was already spent on it.
3. When the next bank SMS arrives, the expense has the trip's emoji on Activity, and safe to spend has not moved.
4. Take it out on the trip's page, then Undo. Then clear and set the trip chip in its edit sheet.
5. Give a category a limit and spend on the trip in it: Budget says "₹X on trips" and what is left of the limit stays.
6. Delete the trip: its expenses are still on Activity. Undo brings it back.
7. Look at both charts and the emoji on the phone.

### Open issues
- Installed on the iPhone 15 on 2026-12-31 (`2d2333e`, schema 13), in place with `devicectl`, after a new backup by Rupesh. It launched and stayed open; the data was not read or copied. Rupesh checked the figures the same day and confirmed they are all correct, then that the phase works correctly. They did not say whether a real bank message has joined a trip yet. The profiles were not renewed and expire on 2027-01-06 at 00:45 IST.
- With no salary account at all, there is no Plan page and so no way to add a trip (backlog).
- Phase 25's bank message paying a bill, and Phase 19's own checks, are still open (below).

## Phase 25: Bills and safe to spend (2026-12-31)

Status: built on branch `phase-25-bills` (from `phase-25-31-spec`), not merged or pushed. SPEC 5.29. On the iPhone since 2026-12-31.

### What was built
- **Bills and loans** in Settings → Bills and loans: name, emoji, amount or estimate, due day, start, category, account, instalments left. Archive once paid, delete before that.
- **Plan page**, from there or from Budget's Set aside card. The circle on a bill adds its expense, links one already in Paisa, or skips the month; on a paid one it opens the expense or takes the link back.
- **Budget** ring in three parts with a legend, the daily amount, and the Set aside card. **Activity** has one line under the total.
- **Bank messages** pay a bill by themselves when payee and amount fit. Otherwise Paisa asks, on Activity and in Settings → Possible bill payments.
- **Exports:** both tables in JSON, set aside and safe to spend in Excel's Summary for the current month, the bills in the AI report without payees.
- **Data:** schema 12 adds `bills` and `bill_payments` and changes no other table. The sums are in `lib/domain/bills.dart` and `safe_to_spend.dart`.

### Decisions
- The first bill is added from Settings, as Budget must look as before until there is one.
- A hand-typed payment and its bank message join by themselves only when their amounts are equal and they are within 7 days. With different amounts Paisa asks, as joining would hide a second payment. Yes keeps the typed amount.
- A bill that varies with no known payee is never asked about: every payment would fit. Link its first payment by hand.
- Not this bill forgets the payee if only that payment had taught it.
- A new due day does not bring back a month from before the change.
- The payments still to ask about are ids in the `settings` table, so the tables stay as in SPEC 3.2.
- Bills can be added to salary accounts only.

### Checks
- `flutter analyze`: no issues. `flutter test --timeout 20s`: 554 passed, 3 skipped, as they need the private Quanto file.
- `test/fixtures/schema_11.sql` was recorded from the Phase 19 build before any change. After the upgrade every amount on every tab is the same, for both accounts. Backups from schema 5 to 11 restore.
- January 2027 worked by hand: salary 1,00,000, spent 12,345.67, moved out 10,000, bills 32,500, 20 days: 45,154.33 safe, 2,257 a day. Paying the rent leaves it unchanged.
- Rendered with invented data: Activity, Budget, Plan and the Add bill sheet in light and dark, iPhone 15 and SE, normal and 1.35x text. No overflow. Not run on a simulator or phone.

### What to verify on the device
1. Back up first, then install in place. Every figure and tab is as before; Settings has a new Bills and loans row.
2. Add the rent. Budget and Activity show safe to spend; check one month by hand.
3. When a bill's bank SMS arrives, answer Yes to "Did this pay a bill?". The next month links by itself.
4. Pay a bill with its circle before its SMS arrives: one entry afterwards, or a question.
5. Delete a paid bill's expense on Activity, then Undo.
6. Leave Paisa open overnight and return to it: the daily amount is the new day's.

### Open issues
- Installed on the iPhone 15 on 2026-12-31 (`634b549`, schema 12), in place with `devicectl`, after a new backup by Rupesh. It launched and stayed open; the data was not read or copied. Rupesh checked it the same day and confirmed it shows correctly. Not yet seen on the phone: a real bank message paying a bill. The profiles were not renewed and expire on 2027-01-06 at 00:45 IST.
- The payee is matched to the letter apart from case and punctuation. If a bank writes one payee in two ways, Paisa asks each time.
- Phase 19's own checks on the phone are still open (below).

## Planning: phases 25 to 31 (2026-12-31)

Documents only, on branch `phase-25-31-spec` (from `phase-19-email-alerts`), not merged or pushed. No code changed and nothing to verify on the device.

- **Added to SPEC:** bills and safe to spend (5.29), trips and events (5.30), Should I buy it? (5.31), new widgets (5.32), goals (5.33), forecast and category suggestions (5.34), insights (5.35), with their tables, shared-file fields and acceptance checks.
- **Order:** 25 to 31 come before 22, so that their tables get permanent ids once.
- **Decided while writing, for Rupesh to check:** nothing changes on screen until a first bill is added; a bill is linked by itself only when payee and amount both fit; a trip takes expenses from any account; bank messages get a suggested category but stay uncategorised until a tap; insights never say what or how much to invest.
- **Open:** Phase 19 still waits for its checks on the phone and a real HDFC email. How reminders are sent (SPEC 8).


## Phase 19: Email alerts (2026-12-30)

Status: built on branch `phase-19-email-alerts`, not merged or pushed. SPEC 5.24. **Not on the iPhone, which has Phase 18 (schema 10).** No real HDFC email has been seen, so **no email wording is confirmed.**

### What was built
- **Unparsed is read again** by itself after an update with a new format, and with Read again. A message keeps its own date and time. If its payment looks typed in by hand, Paisa asks first.
- **Emails as text:** tags, entities, invisible characters, greeting and footer are tolerated. A message is cut at 65,536 characters, between words. Every pattern part has a limit.
- **One payment by SMS and email is one entry**, in either order, also when the first was edited, deleted, or marked as a transfer or an investment. Without a shared reference both stay and Paisa asks, on Activity and in Settings → Possible duplicates.
- **Three HDFC email formats, all UNCONFIRMED** (`lib/domain/parser/templates/hdfc_email.dart`): UPI debit in two wordings and UPI credit, as read by another open-source project in 2026. They match to the letter; anything else goes to Unparsed whole.
- **Setup steps** in Settings for bank SMS and bank emails. The `Ingest bank message` action has a Kind, SMS or Email. The existing SMS automation should need no change, as SMS is the default.
- **Data:** schema 11 adds nine columns to `ingest_log`, filled from the text of existing rows, and changes no other table. Backups from schema 5 to 10 restore.

### Decisions
- What the messages said is compared, not their entries. Before, an entry whose amount was edited, or that was deleted, would have come back with its email.
- "Within a short time" (5.24) is the same date in both messages, as an email can arrive hours late.
- A message like an entry the user deleted is held back until they say, not added.
- An email that names no tracked sender is kept in Unparsed. Before, any such message was dropped without its text; an SMS still is.
- A line up to a minute older than the last one is read. Two automations at once could otherwise lose one.

### Checks
- `flutter analyze`: no issues. `flutter test --timeout 20s`: 516 passed, 3 skipped, as they need the private Quanto file.
- `test/fixtures/schema_10.sql` and what the Phase 18 build showed for it were recorded before any change. After the upgrade every amount is the same, for both accounts.
- Swift: 5 tests passed on an iOS simulator, with the intent built. The action was not run from Shortcuts.
- Hostile 64 KB texts against every pattern: each under a second.
- Rendered with invented data: every changed screen in light and dark, iPhone SE and 15, normal and 1.35x text. No overflow.

### What to verify on the device
1. Back up first (Settings → Backup), then install in place. Every figure is as before, except for messages that were waiting in Unparsed: they are added, or asked about if you typed them in.
2. Settings → Unparsed messages: the UPI credit from October is gone, or is asked about.
3. The next bank SMS still arrives with the automation as it is.
4. Set up the email automation from Settings → Set up bank emails. Note any step whose wording differs on the phone.
5. After the next HDFC email, open Paisa: it is an entry, or it is in Unparsed with its whole text. If neither, the automation handed over nothing usable.
6. A payment with both an SMS and an email is one entry.
7. If the email automation ran before this install, check Unparsed for those emails.

### Open issues
- Installed on the iPhone 15 on 2026-12-30 (`b8cf3bc`, schema 11), in place with `devicectl`, after a new backup by Rupesh. It launched and stayed open; the data was not read or copied. The SMS automation with the new Kind setting, the email automation and the figures are for Rupesh to check. The profiles were renewed and expire on 2027-01-06 at 00:45 IST.
- **Waiting for real samples:** one debit and one credit email from HDFC, with the details changed. To correct a format, change its sentence in `hdfc_email.dart` and its sample in `test/hdfc_email_test.dart`; waiting emails are then read again by themselves.
- Apple does not say what the Email automation hands over, or whether it runs on a locked iPhone. Only the phone can show it (SPEC 5.24).
- Emails the Phase 18 app reads before this install are kept only if they contain "HDFC Bank".
- Emails that are not payments stay in Unparsed, with no way to remove them (backlog).
- The bank's own notice about the SMS change has not been seen.

## Phase 18: Automatic prices (2026-12-29)

Status: built on branch `phase-18-prices` (from Phase 17), not merged or pushed. SPEC 5.23. **Not on the iPhone, which has Phase 17 (schema 9).**

### What was built
- **Sources:** AMFI's own daily file for funds. **No automatic stock prices:** NSE's terms forbid automated collection and BSE's forbid reproducing its data. Links and findings are in SPEC 5.23.
- **Setting:** Settings → Automatic prices, off by default. It says what is sent and to whom. While it is off nothing goes online.
- **Refresh:** by itself once a day at most, on opening Paisa or coming back to it, and only with a linked fund; Refresh on the Mutual funds list and in the setting.
- **Linking:** "Price from AMFI" on a fund's page: search, pick, or remove the link.
- **Prices:** pure Dart in `lib/domain/fund_prices.dart`; the download is `lib/data/nav_download.dart`, the only file that can go online, which a test checks.
- **Data:** schema 10 adds `holdings.code_name` and `holding_prices.fetched_code`, both empty for existing rows. Backups from schema 5 to 9 restore.

### Decisions
- The whole list is downloaded and searched on the phone, so not even fund codes are sent. It is kept in memory only, as AMFI's terms bar storing much of its site.
- A price typed in for the same day or later always wins.
- Fund codes typed in during Phase 17 were labelled a note, so they do not become links by themselves. The search starts with them.
- The edit sheet no longer asks for a fund code; the link replaces it. A stock keeps its symbol as a note.
- A failed automatic try counts as the day's, so a bad connection is not asked again and again. Refresh always works.
- A price more than ten times up or down from the last one is refused, and the fund says so.

### Checks
- `flutter analyze`: no issues. `flutter test --timeout 20s`: 430 passed, 36 more than Phase 17; 3 skipped, as they need the private Quanto file.
- `test/fixtures/schema_9.sql` and what the Phase 17 build showed for it were recorded before any change. After the upgrade every amount is the same: the four tabs for two months, Accounts, the savings entries, the fund list and the fund's page, for both accounts.
- Off, offline, timeout, redirect, truncated, oversized (also when compressed) and malformed answers, and the exact bytes of the request, against a local server and an invented file.
- **One live check of AMFI** with the app's own code from a script on the Mac, 2026-12-29 at about 23:20 IST: downloaded in 0.8 s, read in 0.07 s, 14,326 funds; the 247 lines left out all have a price of 0.
- Rendered with invented data: every new screen in light and dark, iPhone SE and 15, normal and 1.35x text. No overflow.
- The iOS app builds for the simulator. It was not run there or on the iPhone.

### What to verify on the device
1. Back up first (Settings → Backup), then install in place. Every figure is as before, and Settings → Automatic prices is Off.
2. Turn it on, open one fund → Price from AMFI, and pick the one on your statement (Direct or Regular, Growth or IDCW). Its price and date match the fund's own app.
3. The history shows the new price "From AMFI" and the old ones "Typed in".
4. Close and open Paisa twice: the "Last updated" time does not move the second time. Refresh moves it.
5. Flight mode → Refresh: a short message, the last good date, and no price changes.
6. Open Paisa the next day: the price is newer without doing anything.
7. Type today's price for a linked fund, then Refresh: yours stays.
8. VoiceOver on the switch, Refresh and the search results.

### Open issues
- Installed on the iPhone 15 on 2026-12-29 (`4155087`, schema 10), in place with `devicectl`, after a new backup by Rupesh. It launched and stayed open; the data was not read or copied. Rupesh checked the figures and fund prices and confirmed they look right. The profiles expire on 2027-01-05 at 23:09 IST.
- Not run on the iPhone or in the simulator, so the download has not been tried from iOS itself.
- AMFI may change the file. Paisa then says it cannot read it and prices stay as they were.
- Two funds in the list can have the same name and differ only in code and price; compare the price before picking.
- After a merger or split of a fund, its code or price can change by more than the rule allows; the fund's page then says that it has no usable price.

## Phase 17: Investments (2026-12-29)

Status: built on branch `phase-17-investments` (from `phase-16-balances`), not merged or pushed. SPEC 5.22. **Not on the iPhone, which has Phase 16 (schema 8).**

### What was built
- **Data:** schema 9 adds `holdings`, `trades` and `holding_prices` and touches nothing else. Backups from schema 5 to 8 restore.
- **Maths** (`lib/domain/holdings.dart`, pure Dart, no doubles): units, average cost, value, gain and percent, with `BigInt` inside so large figures cannot overflow. The rules are in SPEC 5.22.
- **Accounts tab:** an Investments section, a list per kind and a page per holding: Buy, Sell, Update price, edit, delete with Undo. The total includes them and names any without a price.
- **Accounts:** a purchase or sale can name an account and then works like a transfer in balances, "left this month", Activity, the savings entries, Budget, Summary and the widget's "left".
- **Mark as investment** on a bank message, for purchases and sales, with **Not an investment** to undo. With two or more accounts the button in the edit sheet is now "Mark as…", which offers transfer or investment.
- **Exports:** an Investments sheet in Excel, a section in the AI report, three tables in JSON. CSV leaves them out, and Settings says so.

### Decisions
- The starting units hold everything dated up to that moment, as a balance point does. Without this, marking an old SIP message would add its units twice.
- "Invested" on Budget and Summary: SPEC 5.22 has a purchase lower "left this month", so the line for transfers says why. No value or gain is on those tabs.
- The widget's JSON keeps its shape: `transfers_paise` now nets investments too, so its "moved out" text stays true. No Swift changed.
- Excel's month file lists holdings as they are on the export day; only purchases and sales are the month's.
- The keypad part of the transfer sheet is now `KeypadSheet`, shared with the new sheets.

### Checks
- `flutter analyze`: no issues. `flutter test --timeout 20s`: 394 passed, 42 more than Phase 16; 3 skipped, as they need the private Quanto file.
- `test/fixtures/schema_8.sql` was written by the Phase 16 build, before any change. After the upgrade every amount that build showed is the same: the four tabs for two months and both accounts (the savings account's Analytics is not compared, as its chart labels cannot be told from its amounts), the Accounts tab and the savings entries.
- A fund worked by hand with four-decimal units, two purchases and a partial sale, in the maths tests and again through the screens; the largest figures the keypad takes (`test/holdings_test.dart`, `test/investments_test.dart`).
- Rendered with invented data and San Francisco: every new screen in light and dark, iPhone SE and 15, normal and 1.35x text. No overflow.
- The iOS app builds for the simulator. It was not run there or on the iPhone.

### What to verify on the device
1. Back up first (Settings → Backup), then install in place. Every figure is as before, and the Accounts tab has an empty Investments section.
2. Add one fund with units, what you paid and today's price, from the fund's own app. Value and gain match that app to the rupee, and the total grew by the value.
3. Add a stock without a price: it is named under the total as not counted.
4. Buy with an account: that account goes down by the amount, Activity shows a neutral row, and spending does not move.
5. Open the bank message of a real SIP → Mark as… → Mark as investment. It leaves spending; then Not an investment brings it back as it was.
6. VoiceOver on a gain and on a loss; Buy and Update price with the keypad on the phone.
7. The "Spent and remaining" widget after buying from the default account.

### Open issues
- Installed on the iPhone 15 on 2026-12-29 (`d0f5340`, schema 9), in place with `devicectl`, after a new backup by Rupesh. It launched and stayed open; the data was not read or copied. Rupesh checked the figures and confirmed they look right. The profiles were renewed and expire on 2027-01-05 at 23:09 IST.
- A purchase typed in with an account and its bank message both count until the message is marked and joined. Paisa offers the match but does nothing by itself.
- A holding's name is cut in its page's title at large text; the list shows two lines of it.
- What past sales made is not shown, only the gain on what is still held.
- Automatic prices are Phase 18; Rupesh said yes to going online for them on 2026-12-29.

## Phase 16: Balances (2026-12-29)

Status: built on branch `phase-16-balances` (from `phase-15-accounts`), not merged or pushed. SPEC 5.21. **On the iPhone since 2026-12-29 (schema 8).**

### What was built
- **Data:** schema 8 adds `balance_points` and `transfers` and touches nothing else. Backups from schema 5, 6 and 7 restore.
- **Balance maths** (`lib/domain/balances.dart`, pure Dart): latest point plus everything after it, computed each time. A row dated up to and including the point's moment is already in it.
- **Savings accounts:** adding one asks for today's balance. A tap on the Accounts tab makes it current and opens its entries with the balance after each, Transfer and Set balance. Budget shows the balance too. One with no balance shows a dash and asks.
- **Transfers:** add, edit, delete with Undo. They lower or raise "left this month" on Budget, Summary, the Accounts tab and the widget, on a line of their own, and no spending or income figure.
- **Mark as transfer** at the top of a bank message's edit sheet, joining the other account's matching row; **Not a transfer** in the transfer's sheet puts the rows back.
- **Total balance** at the top of the Accounts tab, with its two parts and the name of every account it leaves out.
- **Parser:** the HDFC UPI credit, and "Avl bal". When the bank's newest figure differs from Paisa's, the account says "bank differs" and its entries offer it.
- **Duplicate check:** also compares type, bank and account digits, so both messages of an own transfer are kept.
- **Exports:** a Transfers sheet in Excel, a section in the AI report, both tables in JSON. CSV leaves transfers out, and Settings says so.

### Decisions
- A transfer keeps the rows it was marked from as JSON, so undoing restores name, category, note and message text.
- The second message of a marked transfer joins it by itself when it arrives later: same amount, right accounts, within two days, and no conflicting ref.
- Marking also offers a matching row typed in by hand, as the second bank's account is filled by hand. The match can be unticked.
- A UPI credit's party goes to the note, as for other messages.

### Checks
- `flutter analyze`: no issues. `flutter test --timeout 20s`: 352 passed, 48 of them new in this phase; 3 skipped, as they need the private Quanto file.
- `test/fixtures/schema_7.sql` was written by the Phase 15 build. After the upgrade both accounts show what that build showed on Activity and Budget, and the salary account also on Summary and Analytics.
- A savings balance worked by hand over two months with salary day 28 matches after every entry (`test/balances_test.dart`).
- Rendered with invented data: every new screen in light and dark, iPhone SE and 15, normal and 1.35x text. No overflow.
- The iOS app and widget build for the simulator. They were not run there, so the widget's new text has not been seen.

### What to verify on the device
1. Back up first (Settings → Backup), then install in place. Every Phase 15 figure is as before; the savings account shows a dash and "set balance".
2. Accounts → the savings account → Set balance: the total at the top is that plus what is left this month.
3. Transfer from salary to savings: savings goes up, "left this month" goes down by the same, the total stays the same, and Activity's spending does not move.
4. Edit a bank message that was a transfer → Mark as transfer; then open the transfer → Not a transfer. The row is back as it was.
5. The next real UPI credit lands in Activity and not in Unparsed messages.
6. The "Spent and remaining" widget after a transfer: the month's line also says how much moved, and is readable.

### Open issues
- Installed on the iPhone 15 on 2026-12-29 (`a6fa990`), in place with `devicectl`, after a new backup by Rupesh. It launched and stayed open; the data was not read or copied. Rupesh checked the figures and confirmed they look right. The profiles still expire on 2027-01-05.
- The UPI credit template was built from the wording noted in the backlog, part of which was cut there; a real one still has to confirm it. The one already in Unparsed is not read again (backlog).
- No bank but HDFC is read. The second bank's name and sample messages are still needed.
- The add sheet has no time of day, so a row for earlier today, typed after Set balance, still changes the balance. Set balance again corrects it.
- A long account name is still cut on the Accounts tab of an iPhone SE.

## Phase 15: Accounts (2026-12-29)

Status: built on branch `phase-15-accounts` (from `phase-14-polish` plus the spec commit), not merged or pushed. SPEC 5.20. **The first build (9829f26, schema 6) is on the iPhone; the second, with separate accounts (schema 7), is not installed.**

Rupesh tried the first build and asked for accounts to be fully separate, not one shared view with a filter. The second build does that and removes the first one's All accounts filter.

### What was built
- **Data:** `accounts`, and `account_id` on transactions (schema 6), then on `salary` and `budgets` (schema 7). From schema 5 or older every row goes into one "Salary account", the default. From 6 the shared salary and limits go to the default account, or to the first salary account if the default is a savings one. Backups of any of these restore.
- **One current account** (`current_account` setting), remembered across launches. `transactionsProvider`, `allTransactionsProvider`, `salaryAmountsProvider` and `budgetAmountsProvider` return only its data, so the four tabs cannot mix accounts. Only the Accounts tab, the widget and the exports read the `everyAccount…` ones.
- **Switcher:** the current account's emoji and name in the top bar of Activity, Summary, Budget and Analytics, with two or more accounts. On the Accounts tab a tap makes an account current, which is marked, and the pencil edits it.
- **Salary and limits per account.** Settings → Salary names the account. A savings account's Budget shows what was spent and its own limits, with no salary or cap.
- **Add sheet:** starts on the current account; saving to another one switches to it. Recent names and notes follow the sheet's account. Widget add links start on the default account.
- **Routing:** a bank message goes to the account with its last 4 digits, archived or not, else to the default. Quick add, the widget and CSV rows with an unknown account use the default.
- **Accounts tab:** add, edit, hold and drag to reorder; Delete for an account with no transactions, Archive for one with some, neither for the default; Make default. Giving an account digits that are on rows elsewhere offers to move those rows.
- **Exports:** account names in CSV, Excel (last column) and the AI report, which masks an account's digits if they are in its name. Excel's Summary has a section per account, and the AI report a row per account and month.

### Decisions
- Archiving or deleting the current account goes back to the default one. An archived account can still be tapped on the Accounts tab to look at its rows.
- With no salary set, a salary account shows what was spent.
- Deleting an account, which must have no transactions, also deletes its salary and limits.

### Checks
- `flutter analyze`: no issues. `flutter test`: 304 passed, 38 of them new in this phase; 3 skipped, as they need the private Quanto file.
- `test/fixtures/schema_5.sql` and `schema_6.sql` are databases the Phase 14 and first Phase 15 builds wrote, with sample rows; the second adds a savings account. Every amount Phase 14 showed on the four tabs for two months was recorded. After either upgrade the first account shows exactly those, and the savings account only its own (`test/accounts_migration_test.dart`).
- A test gives two accounts different names, amounts, categories and limits, and searches all text on the four tabs and the day sheet of each for anything of the other.
- Rendered with sample data in light and dark: both accounts on all four tabs, the switcher and the Accounts tab, on iPhone SE and 15, at normal and 1.35x text.
- The iOS app builds for the simulator. It was not run there, and this build was not run on the iPhone.

### What to verify on the device
1. Back up first (Settings → Backup), then install in place. The first account's figures are as before, less any rows of other accounts, and it has the salary and limits.
2. Switch account from the top bar of each tab, close and reopen Paisa: it is on the same account.
3. The savings account's Budget has no salary; set a limit there and check the salary account's limits did not change.
4. Add an expense to the other account with the chip: Paisa moves to that account and shows it.
5. Quick add by Back Tap lands in the default account, which the widget shows.

### Open issues
- The separate-accounts build (`ea8a3ce`, schema 7) was installed on the iPhone 15 on 2026-12-29, in place with `devicectl`, after a new backup by Rupesh. It launched and stayed open; the data was not read or copied. Rupesh checked the figures and confirmed they look right. The profiles still expire on 2027-01-05.
- The first build (schema 6) was installed on the iPhone 15 on 2026-12-29, in place with `devicectl`, with Phase 14; Rupesh made a backup first. It launched and stayed open; the data was not read or copied, so the totals are for Rupesh to check. The profiles expire on 2027-01-05.
- Which bank the second account is with. Until sample messages exist, only HDFC messages are read, and other accounts are filled by hand.
- On an iPhone SE the Accounts tab cuts a name like "Savings account" by a few letters.

## Phase 14: Polish (2026-12-29)

Status: built on branch `phase-14-polish` (from `phase-13e-fab-keyboard`, whose code is the same as `main`), not merged. A review of every screen with sample data; Rupesh agreed the ten fixes. No layout, feature or copy was redesigned.

### What was built
1. **+ button:** lists have the pill nav's height in their bottom padding again, so the last row scrolls clear. Phase 13e lost it: `MediaQuery.removeViewInsets` in the tab shell used the context above the `Scaffold`, which dropped the padding `extendBody` adds. The button also slides away while a list scrolls down (`fabTuckedProvider`) and returns on scrolling up, at the top, on a tab change, or when the list no longer scrolls.
2. **Large text:** above 1.2x, amounts go under the name (`NameAndAmounts`), the category grid has three columns, a Settings value goes under its title and the add sheet scrolls. Chart labels, calendar cells and keypad digits stop at 1.2x and tab labels are fixed, as in iOS. The delete sheet scrolls.
3. **Budget ring:** 12 pt of top padding, as a scrolling list clipped the stroke that is drawn outside the box.
4. **Light theme:** darker green and red for text (`palette.income`, `palette.debit`). Red shapes all use `AppColors.delete`.
5. **Top fade:** Activity and Summary fade out under the clock once scrolled. The clock is now dark in the light theme; it was white, as a transparent app bar counts as black.
6. **Small iPhone:** the add sheet uses 48 pt keys and keeps the category strip in view above them.
7. **Uncategorised rows:** readable text, dimmed icon.
8. **Dialogs, date pickers and the Undo bar** use the card colours and radii.
9. **Accessibility:** VoiceOver names Backspace and the decimal point and calls the keys buttons; the month caption, salary, Expense/Income control and colour swatches are at least 44 pt; swipe-back works under Reduce Motion.
10. **Allocate:** amounts at 15 pt, as on Budget.

### Checks
- `flutter analyze`: no issues. `flutter test`: 269 passed, 12 of them new (`test/polish_test.dart`).
- All screens, sheets and dialogs re-rendered with sample data: empty, normal and extreme months, light and dark, SE and Pro Max sizes, 1.35x and 2x text. No overflow left.
- iPhone 18 Pro simulator with sample data and live Liquid Glass: Activity, Summary, Budget and the add sheet. Not run on the iPhone.

### What to verify on the device
1. Scroll Activity down: the + button slides away smoothly at 60 Hz, and comes back on scrolling up.
2. Light mode: the clock is dark and readable on every tab.
3. Reduce Motion on: swipe back from Settings.
4. The keyboard over Name and Note at a larger text size.

### Open issues
- Installed on the iPhone with Phase 15 on 2026-12-29.
- The open Name/Note field is 36 pt high, and filter chips look the same height as before.

## Phase 13e: + button and the keyboard (2026-11-06)

Status: built on branch `phase-13e-fab-keyboard` (from `phase-13d-field-fixes`), not merged.

### What was built
- The tab shell's `Scaffold` no longer resizes for the keyboard, and the tabs get no bottom inset (`MediaQuery.removeViewInsets`). Before, the shell shrank its body and each tab's `Scaffold` lifted its `AddFab` by the keyboard's height, so the + button rose behind the add sheet. No tab has a text field of its own; sheets and dialogs open on the root navigator and still see the keyboard.

### Checks
- `flutter analyze`: no issues. `flutter test`: 257 passed. A new test raises a 336 pt inset under the app: without the fix the + button moved from y 460 to 124; with it, it stays.

### What to verify on the device
1. Open the add sheet, tap Name: the + button behind the sheet does not move.
2. Settings → Add tracked sender (a dialog) still rises above the keyboard.

### Open issues
- The free-team install expired on 2026-11-06 ("Paisa is no longer available"). It was re-signed from this branch and installed in place with `devicectl`, and the DB was byte-identical afterwards. Re-signed again on 2026-11-14 the same way (DB byte-identical). Re-signed again on 2026-11-22 (DB byte-identical). Re-signed again on 2026-11-29 (DB byte-identical). Re-signed again on 2026-12-07 (DB byte-identical). Re-signed again on 2026-12-14 (DB byte-identical). Re-signed early on 2026-12-16 (DB byte-identical); Xcode reuses a still-valid cached profile, so the three in ~/Library/Developer/Xcode/UserData/Provisioning Profiles were moved aside first. Re-signed again on 2026-12-23 (DB byte-identical). Re-signed early on 2026-12-26 (DB byte-identical). The profile expires 2027-01-02.

## Phase 13d: Field fixes (2026-11-06)

Status: built on branch `phase-13d-field-fixes` (from `phase-13c-keyboard-layout`), not merged. It covers Rupesh's three reports from the iPhone.

### What was built
- **No widening seen:** bringing the keyboard up blocks frames on iOS, so the 220 ms widening ran unseen. The simulator log had an 830 ms gap after the tap. Focus is now requested when the widening finishes, as in reference 28, where the keyboard starts only after the field is wide. Under Reduce Motion it is instant, as before.
- **Bounce:** the chips no longer ride the keyboard. In reference 28 the field's y is the same with the keyboard up, and the keyboard covers the keypad and half the strip. 13c lifted the chips about 30 pt. The block is now pinned above the keypad.
- **Clear button:** a ⊗ at the end of the field while it has text. It empties the field and keeps it open. It sits in the field's tap group, because `TextField` treats its suffix as outside, so the tap would otherwise close it. It is sized to the field's 36 pt, so the field does not grow.
- SPEC 5.18 updated: clear button, focus after widening, nothing moves for the keyboard. This replaces 13c's "chips ride the keyboard" and 13b's "focus in the same frame".

### Checks
- `flutter analyze`: no issues. `flutter test`: 256 passed. Updated: across a rising and falling inset, the field's y never changes. New: focus is not given 150 ms into the widening and is given after it; Clear empties the field, keeps it open and focused, and the field's height does not change.
- iOS simulator with the real keyboard, using a temporary `integration_test` (not committed) that logs every frame, plus a screen recording. On the second open the field widened over 14 frames at 16 ms, from 89 to 370 px, then the keyboard rose. The amount, keypad, strip and field kept the same y on every frame of two opens and closes. Clear worked.

### What to verify on the device
1. Tap Name: it widens, then the keyboard comes up. Nothing moves; the keyboard covers the keypad and the lower half of the strip.
2. Type, then tap ⊗: the text clears and the field stays open.
3. The first open after launching the app may show fewer frames of the widening. In the debug simulator, the first open drew 2 frames and later ones drew all 14. Check whether the release build shows this.

## Phase 13c: Keyboard layout (2026-11-06)

Status: built on branch `phase-13c-keyboard-layout` (from `phase-13b-chip-animation`), not merged. Scope: only the add/edit sheet's layout while the keyboard shows and hides.

### What was built
- Removed 13b's `AnimatedPadding`. The keyboard inset is read straight from `MediaQuery.viewInsetsOf`, which the engine already moves every frame, so nothing keeps moving after the keyboard stops.
- The sheet body is a `Stack`: the amount at a fixed 40 pt from the top, the number pad at the bottom, and the chip block (chip rows and category strip) at `max(keypad height, keyboard edge) + 8`. `SafeArea` keeps the home-indicator padding (`maintainBottomViewPadding`), so the bottom edge does not move as the keyboard rises.
- The raw SMS text under the amount is capped at 4 lines and scrolls inside itself, so it cannot run under the chips.
- SPEC 5.18 Timing now describes this, replacing the `AnimatedPadding` sentence.

### Decisions
- The chips beside the field still fade on 13b's single controller, which finishes by 150 ms. They are not on a separate 150 ms `AnimatedOpacity`, because SPEC 5.18 says one controller drives them. They stay in the tree at a fixed height either way.
- `resizeToAvoidBottomInset` does not apply: the sheet is a modal route with no Scaffold inside.
- A body shorter than 560 pt (iPhone SE, landscape) cannot fit the fixed layout, so it keeps the previous scrolling layout, with the plain inset. Marked as a `shortcut:` in the code.

### Checks
- `flutter analyze`: no issues. `flutter test`: 255 passed. A new test drives the keyboard inset up and down one frame at a time. It checks that the amount and the number pad keep the same y on every frame, that the Name field holds still until the keyboard passes the pad and then moves exactly with its edge, and that nothing moves after it stops.
- The sheet was rendered with the keyboard down and up: the amount is in the same place, and the chip block's bottom sits on the keyboard's edge (517 pt against 516 pt).
- iOS simulator (iPhone 18 Pro), real software keyboard, using a temporary `integration_test` that was not committed. It logged every frame. The amount (y 228.9) and keypad (y 576.0) did not move on show or hide. The strip stayed put until the keyboard passed the keypad, then matched `522.5 − (inset − 34 − 264)` to 0.1 pt, and stopped in the frame the keyboard stopped. The screen recording matches. The debug build drew only about 20–30 fps, so smoothness still needs the release build on the iPhone.
- Installed on the iPhone in place after copying `paisa.sqlite` to `~/Downloads/Paisa_device_backup_20261106_before_13c/`.

### What to verify on the device
1. Record keyboard show and hide at 60 fps on the iPhone 15. The amount's y is the same in every frame, and the Name field moves only while the keyboard does, stopping in the same frame.

## Phase 13b: Chip animation (2026-11-06)

Status: built on branch `phase-13b-chip-animation` (from `phase-13-name-note-quick-add`), not merged. Scope: only the Name/Note expand/collapse and the recent-values row.

### What was built
- One controller, 220 ms, `Curves.easeOutCubic`, with its flipped curve for closing, so both directions decelerate. It drives the field width, the outline's opacity, the siblings' opacity (gone by 150 ms) and the recent-values row (20 ms behind, fading and rising 6 px).
- `_MorphRow`, a small render object: the chips beside the field stay where they are and fade, and the field grows from the chip's place to the full row, over them. The row is at least 48 high, so the rows above never move.
- The field stays mounted while closing, so its outline fades out. It shows one clipped line while it moves; Note becomes multi-line only once fully open.
- Focus is requested in the same frame as the animation starts, through a `FocusNode` that attaches when the field builds.
- Keyboard: the sheet is not resized. An `AnimatedPadding` (250 ms, `Cubic(0.2, 0.8, 0.2, 1)`) adds only the part of the inset the number pad does not cover (`AmountKeypad.height`). The pad stays under the keyboard, which is what Rupesh asked for earlier.
- SPEC 5.18 has the Timing paragraph.

### Decisions
- The brief said to pad by the whole keyboard inset. That would lift the number pad above the keyboard, which goes against Rupesh's earlier request and reference 28, so only the excess is padded.
- `resizeToAvoidBottomInset` does not apply: the sheet is a modal route with no Scaffold inside, so it was never resized.
- Several items in the brief describe the 3:35 PM build, such as siblings removed from the tree and the keypad removed. They were already fixed in `6aaef0f`.

### Checks
- `flutter analyze`: no issues. `flutter test`: 254 passed, including a new test that steps open and close 16 ms at a time. It checks that the amount, date chip, account chip, Note chip and category strip do not move on any frame, and that the field width only grows on open and only shrinks on close.
- Frames rendered in a test and checked by eye: no text wraps, and the outline fades with the width.

### What to verify on the device
1. Record expand and collapse at 60 fps on the iPhone 15, and step through: only the field width and the keyboard should change much between frames. The strip rises by about 56 pt as the keyboard passes the number pad.
2. A Note with several lines collapses to one line as closing starts. That is a single-frame change in height.

### Open issues
- With the keyboard up, the amount re-centres in a slightly smaller space, so it rises by about half the strip's lift. This comes from the keyboard, not from expand/collapse.

## Phase 13: Name/note + Quick add (2026-11-06)

Status: built on branch `phase-13-name-note-quick-add`, not merged. The branch starts from `add-readme`, which is one README commit ahead of `main`. Not yet tried on the iPhone.

### What was built
- `lib/domain/row_title.dart`: `rowTitle()`, giving name, else note, else category, else Expense/Income; first line, 40 characters. Activity and the calendar day sheet (both `TransactionTile`) use it.
- Ingest: the SMS party now goes into `note`, and `counterparty` stays empty. It also handles `quick_add` lines (SPEC 3.3): `source = manual`, the line's type, `occurred_at` = `received_at`. A category that is missing or of the other type saves uncategorised.
- Schema 5: `moveSmsPartyToNote()` re-parses `raw_text`. It moves the name into the note only when the note is empty and the name still equals the parsed party.
- Sheet: Name and Note are chips. Name is on the date/type/account row and Note on the row below, with "from SMS". Tapping one grows it in place (180 ms, none under Reduce Motion) into an outlined field with recent values above it: distinct values for that type, most recent first, up to 10, filtered by prefix. The field collapses on return, on a tap outside, on a recent value, or on a category. Long-pressing a chip clears it. The amount keypad hides while the system keyboard is up. Note grows to 4 lines.
- `categories.json`: written by the app on launch and on every category change, over the `paisa/widget` channel. `widget_summary.json` and `inbox.jsonl` now use the `completeUntilFirstUserAuthentication` protection class.
- `ios/Runner/AddExpenseIntent.swift`: `AddExpenseIntent` with these steps: type, amount (zero is asked again), category list plus Skip, name, then a result card showing amount · category, the name, and "₹X left this month". It also has `CategoryEntity`/`CategoryQuery` reading `categories.json`, and `PaisaShortcuts` ("Add expense in Paisa"). `Inbox.appendQuickAdd` writes the line with millisecond time.
- Settings → Messages → Quick add: Back Tap setup steps.
- Name/Note animation matched to reference 28, checked frame by frame against the video. The chip widens leftward to full width in 200 ms (ease-out) while the chips beside it slide out left and fade. The recents cross-fade in over the row above. The outline appears and disappears at once. Closing runs in reverse in 300 ms (ease-in-out). The keyboard slides over the keypad, so the layout stays put. Chip rows are now: date, type, from SMS / account, Name / Note. The amount and chips scroll together only when the sheet is too short (landscape).

### Decisions
- Share rows are migrated too, not only `sms`: they are the same bank text and would otherwise keep the old title.
- Quick-add lines skip the stale-line check: they are user entries, not SMS. The line fingerprint still stops a crash re-read from inserting twice; the milliseconds keep two equal adds apart.
- The intent uses the step-by-step flow, not the iOS 26 interactive snippet (see BACKLOG).
- For income, "left this month" is shown unchanged, as income does not change salary minus spent.
- Quanto CSV export has only a Name column, so SMS rows now export with a blank name, as stored (SPEC 5.18).

### Checks
- `flutter analyze`: no issues. `flutter test`: 253 passed, including the migration (untouched, renamed, has note, manual), quick-add ingest, recent names, and the expanding Name chip.
- Swift `RunnerTests` on the simulator: passed, including the quick_add line shape.
- `flutter build ios --simulator`: builds with the intent.

### What to verify on the device
1. Open the app: old SMS rows you never renamed now show the party as the title, with the party in Note. Rows you renamed keep their name.
2. A new HDFC SMS: Name is empty, Note holds the party, and the row shows the party.
3. Edit a row, then tap Name: it widens from the chip as in reference 28, the keyboard covers the keypad, and the category strip stays visible. It grows in place with recent names above. Pick one: it fills and collapses, and the chip shows it. Type a letter: the row filters. Tap a category while it is open: it collapses and the category is picked.
4. Shortcuts app: "Add expense in Paisa" is listed without setup.
5. Back Tap: Settings → Accessibility → Touch → Back Tap → Double Tap → "Add expense in Paisa" (or a one-action shortcut). Lock the phone, double-tap the back: Expense/Income, amount, category, name, then the card, all without unlocking. Try one expense and one income. Try amount 0 (it should ask again), and Skip for category and for name (empty Done).
6. Open Paisa: both rows are in Activity, with the right type and category.

### Open issues and setup notes
- Install mishap: `flutter install` uninstalled the app first, wiping its data on the iPhone. A restore file was rebuilt from the Nov 1 15:40 AI export (328 rows, monthly salaries, Food and Shopping limits); it lacks times of day, raw SMS, category emojis and order. Entries after Nov 1 15:40 need re-sharing from HDFC SMS or re-entry. Install with `flutter run --release` from now on.
- Not checked yet: whether the name prompt accepts an empty Done, and what Cancel does there. The code saves with no name if the prompt fails.
- The phone must have been unlocked once since boot for the lock-screen append to work. That is the protection class.
- "Left this month" reads `widget_summary.json`, which is only as fresh as the last time the app was open, and may be for last period just after a rollover.

## Phase 12: Polish + release (2026-11-01)

Status: built on branch `phase-12-polish-release` (from `main`), not merged. Tests pass and the release build includes the extension. TestFlight is not done: it needs the paid Apple Developer Program. Rupesh asked for "Phase 0" with export/import; Phase 0 was already done, and Rupesh then chose Phase 12 and CSV import with dedup.

### What was built
- `lib/domain/quanto_csv.dart`: Quanto CSV reader and writer, and counted dedup, in pure Dart.
- `lib/features/settings/workbook.dart`: monthly Excel (Expenses, Income, Summary) and all months (one sheet per period), SPEC 5.10.
- `lib/features/settings/data_transfer.dart`: CSV, JSON, import plan and apply, backup, restore.
- `lib/features/settings/data_section.dart` and Settings: Data section (7 rows) and About.
- `ios/ShareExt/`: Share Extension, bundle ID `com.rupeshkankrej.paisa.ShareExt`. `Inbox` moved to `ios/Runner/Inbox.swift` so both targets compile it. Shared rows save with `source = share`.
- App icon: a blue-to-green ₹ on the Activity header's fade. Version 1.0.0+1. `ITSAppUsesNonExemptEncryption` is false.

- Widgets, from Rupesh's screenshot (SPEC 6 updated): a dark card of rounded tiles, in four widgets. Spent and remaining, the original, restyled (small, medium), Left this month (small, medium), Quick categories (medium), Month's expenses (medium). The JSON gains `daily_spent_paise` and `quick_categories`. New links: `paisa://add?type=income`, `paisa://add?category=<id>`, `paisa://dashboards`.
- Export for AI analysis (`ai_export.dart`, SPEC 5.10): a Markdown file with instructions, monthly totals, category spend against limits, and every transaction.

### Decisions
- CSV import was not in SPEC; added to 5.10 as Rupesh decided.
- The dedup key leaves out the category, so recategorising an imported row does not import it again. A real row with the same day, amount, type and name as an existing one is skipped; the preview shows the skipped count.
- Imported rows get 12:00, as the file has only dates. CSV export drops time, note and ref no, as the format has no columns for them. JSON and backup keep them.
- JSON leaves out `ingest_log`, which can hold unrelated message text. Backup and restore include it, so deleted SMS rows stay deleted.
- Restore upgrades and checks a temporary copy, then replaces all tables in one transaction, so a failure leaves live data as it was. Newer or non-Paisa files are refused. The confirmation offers Back up first.
- CSV names starting with `=`, `+`, `-` or `@` get a leading `'` on export, removed on import, so a bank message cannot run as a spreadsheet formula.
- Picking an export month also changes the app-wide month, as the sheet always does (SPEC 5.13).
- Excel export is in Settings only (see BACKLOG).
- The screenshot's scan and mic buttons have no features behind them, so those tiles open Activity and Analytics (see BACKLOG).
- On the widgets, + adds income and − adds an expense, read from the screenshot. Quick categories are the first four expense categories, in the Categories screen's order.
- The ring's arc shows spend against salary, as the screenshot shows only an empty track at zero spend. Red when over salary. With no salary it shows Spent, with no arc.
- Spent and remaining keeps the original kind, so one already on the home screen stays that widget and takes the new look. Rupesh asked to keep it. Left this month has a new kind, `PaisaLeftWidget`.
- The card is fixed dark in light mode too, as in the screenshot. This replaces Phase 11's translucent fill, so in the default home-screen style it is no longer see-through.
- The AI file leaves out raw SMS text, ref numbers and account numbers, but keeps names and notes, which analysis needs. It leaves the phone only where Rupesh shares it.
- The Quanto CSV is gitignored, as the repo is public and it holds real finances. Three tests use it and skip when it is missing.

### Checks
- `flutter analyze`: no issues. `flutter test`: all passed, including the real 155-row file read, rewritten and imported twice.
- Swift `RunnerTests` on the simulator: passed.
- `flutter build ios --release` signed with the free team; `ShareExt.appex` is embedded with the App Group entitlement.
- Widget layouts were rendered on the Mac from the SwiftUI views with sample data, with links stubbed out. They have not been seen through WidgetKit, on a device or with real data. The category link is covered by a widget test; `+` by a test that the sheet shows Income.
- Workbooks were checked by decoding them in tests, not opened in Excel or Numbers. The share sheet, file picker, Share Extension and icon have not been used on a device.

### What to verify on the device
1. Force-quit and open: data is intact, and the new icon shows.
2. Settings → Back up: save to Files. Do this first.
3. Import CSV: pick the Quanto file. The preview should show 155 new, minus any already there, and the new categories. Import, check May to September, then import again: 0 new.
4. Export month to Excel and all months: open in Numbers or Excel. Amounts are numbers with Indian grouping, total row bold. With salary day on, the file name has dates.
5. Export CSV and JSON: both open, and the CSV matches Quanto's columns.
6. Restore from backup with the step 2 file: the transaction count is right, and the app returns to that state. A non-backup file is refused.
8. Widgets: long-press the home screen and add all four, compared with the screenshot. Figures match the Budget tab, and adding an expense updates them. + opens the sheet on Income, − on Expense, a category tile on that category, and the other two open Activity and Analytics. Also try iOS's Clear and Tinted styles.
9. Export for AI analysis: attach the file to an AI assistant and judge the answer.
7. Select an HDFC message's text, Share → Paisa: an alert appears. Open the app: the row appears, unless its fingerprint is already logged.

### Open issues and setup notes
- TestFlight: needs a paid team in Xcode, an App Store Connect record, then `flutter build ipa`. SPEC acceptance is not met until then.
- Text with no tracked pattern shared to the extension is ignored silently (see BACKLOG).
- Importing adds new categories such as "Subscription" beside any "Subscriptions", as names must match exactly.
- This install uses one more bundle ID of the free team's weekly 10.

## Phase 11: Motion + Liquid Glass (2026-11-01)

Status: built on branch `phase-11-motion-glass` (from `main`), not merged. Tests pass. The frame budget was measured on the iPhone 15. Rupesh has not yet viewed the glass, motion or widget on the phone, so the list below is open.

### What was built
- `lib/core/theme/motion.dart`: the Reduce Motion check, `FadeSlideIn`, and iOS page transitions that collapse under it.
- `lib/app/glass.dart` and `shaders/glass.frag`: `GlassSurface` (blur about 20 px, saturation 1.3, inner highlight, edge refraction), `GlassChip`, and `showAppSheet`, which all 10 bottom sheets now use.
- Glass on the nav, FAB, settings button, Activity and Summary chips, and sheets. Flat below iOS 26, on Android and under Reduce Transparency.
- Motion: `CountUpMoney` on the Activity, Budget and Summary hero numbers, rows and tiles fading in, month swipe following the finger with the next month entering from the side.
- Rupesh found the first version clunky and the nav picker unnatural, and gave a recording (reference 27, SPEC 5.15 updated). Rebuilt from its frames:
  - Nav: `GlassLens` over the bar, driven by a quick spring in `PillNavBar`. It crosses a tab in about 100 ms, clears slowly into the pill, and the bar swells a little. Icons fill when selected. Dragging along the bar swells the lens past it, and the tab changes on release.
  - `_SlidingTabs` in `router.dart` replaces the fade: pages slide, and `StayPut` holds each page's FAB and settings button still against the slide.
  - `Entrance`: rings draw in (`SweepReveal` on Summary, the value on Budget), and bars grow on Activity and the two Analytics window cards.
  - `MonthSwipe` moves 1:1 with the finger, carries off the side and brings the next month in. Past the current period it only gives a little.
  - Sheets use an ease-out curve (320 ms up, 220 ms down).
- Analytics bars are gradients, as Rupesh asked: faint at the axis, full colour at the far end (income vs expenses, income left, day-wise). A negative income-left bar runs the other way. The legend swatches stay solid.
- Rupesh found tapping a month on the income vs expenses and income left cards did nothing. fl_chart's touch only finds bars, so labels and gaps were dead. The whole column of a month now selects it, using equal slots across the plot. The amount axis does not select.
- Activity rows match reference 01, as Rupesh asked (SPEC 5.2 updated): a soft rounded emoji tile, no time, plain debit amounts, larger and lighter day cards, and `Money.short` on rows and day totals, which drops only empty paise and never rounds. Credits stay green with a plus, uncategorised rows stay dimmed with their hint. The Analytics day sheet shares these rows; other screens keep the coloured circle.
- Haptics: FAB, Allocate Confirm, keypad arrow and Done, category Save and Add, quick add, both swipe-deletes, reorder.
- `paisa/accessibility` channel in `AppDelegate.swift`, for Reduce Transparency. It is read at launch and on resume.
- Widget: `containerBackground(.fill.tertiary)` in place of the opaque background.

### Decisions
- Flutter does not set `disableAnimations` for iOS Reduce Motion, and has no Reduce Transparency at all. So `reduceMotion` reads `accessibilityFeatures.reduceMotion` as well, and transparency has its own channel.
- SPEC 5.15's table only asks for blur, but its acceptance asks for visible refraction, so a fragment shader bends the backdrop near each surface's edge. It gets full-screen pixel coordinates, so each surface passes its position at paint time. Sheets repaint with their route animation to keep the lens in place.
- Chips only blur: they scroll without repainting, so a lens would be left behind.
- Two stacked glass layers: a sheet opened over a sheet is flat.
- The flat nav uses `surfaceRaised`, as plain `surface` matched the cards and the pill disappeared. SPEC 5.15 says `surface`.
- Pages slide without fading: an opacity layer would stop the glass inside a page seeing what is behind it.
- A month swipe does not show the neighbouring month beside the finger, as in the recording, since each screen builds only the selected month. The next month arrives as the old one leaves.
- Not copied from the recording: the FAB's expanding menu (no features behind it), the gradient behind Summary, ghosts. The ring's leading edge is straight while drawing; the recording's is round.
- Activity rows are now separate list items styled to look like one day card. A whole day card built as it scrolled in, and that dropped frames.
- `liquid_glass_native` not adopted, and not tried: the hand-built surface meets the frame budget without platform views. Native glass stays an option (see BACKLOG).
- Swipe spring-back stays Flutter's `Dismissible` motion, as it has no spring option.

### Checks
- `flutter analyze`: no issues. `flutter test`: 212 passed.
- Recording: tab change, month swipe and nav drag recorded on the simulator (debug build, dark) and compared frame by frame with reference 27. Light theme not viewed, and the month swipe's slide was not caught in the frames viewed; a test covers it. Budget and Analytics entrances were not viewed.
- iPhone 15, release build, after the rebuild: tab changes through all 5 tabs, 4 rounds, 3 runs driven by `router.go`, so the lens glide and page slide ran but no finger: 787 to 812 frames, 1 over 16 ms per run (max 26.6 ms build), most likely a first visit to a tab, not isolated. Raster max 13.2 ms. Scrolling 500 rows: 2 of 3 runs 2,867 frames, 0 over 16 ms, 1 over 8 ms. The other, first after install, had 2,019 frames, 6 over 16 ms, max 56.8 ms; not repeated, cause not isolated. Dragging the lens and month swipes were not measured.
- iPhone 15, iOS 27.2, release build, temporary entry point with 500 rows in memory, scrolled top to bottom and back 3 times over 48 s, with glass code in place. The numbers come from `addTimingsCallback`, not DevTools, as attaching to the phone failed (connection reset).
  - Before per-row items: 2,181 frames, 24 over 16 ms, build p99 17.2 ms.
  - After: 2,867 frames, 0 over 16 ms, 2 over 8 ms. Build p99 3.3 ms, max 10.3 ms. Raster p99 3.7 ms, max 8.0 ms.
- The iPhone 15 screen is 60 Hz, so SPEC's 120 Hz cannot be observed. The 8 ms budget was used as the measure, and 2 of 2,867 frames passed it.
- Simulator (iPhone 18 Pro, iOS 27.2): Activity viewed in light and dark with glass and dark with glass forced flat; month sheet in light. Refraction, nav colour change and later tint change were not all viewed together, and the flat nav fix was not viewed again. Other sheets, Summary and Budget on glass were not viewed. The simulator still has a temporary debug build and is left in dark appearance.
- Widget tests cover count-up, fade cap, pill slide, Reduce Motion, nested sheets, swipe follow, lazy rows, and the FAB haptic. Other haptics and the widget were not exercised.

### What to verify on the device
1. Force-quit and open: your rows, categories and limits are all there. Send a test SMS: it still imports.
2. Scroll Activity with rows passing under the nav and FAB: blur, colour through the glass, and bent content at their edges. Judge whether the refraction is strong enough.
3. Open the add sheet, month picker, Allocate and a keypad over Allocate: glass, then flat for the one on top. All text readable, in light and dark.
4. Side by side with reference 27: tap tabs, then drag and flick along the nav. The page slides with the FAB and settings button still, rings draw in, bars grow.
5. Swipe the Activity header, Summary donut, Budget ring and Analytics cards: content stays under the finger and carries off, the next month comes in, and past the current period it only gives a little. Vertical scrolling still works from a chart.
6. Change filter chip or month: rows fade in, staggered.
7. Feel haptics: FAB, keypad arrow, Allocate Confirm, category Add and Save, quick add, swipe-delete, reorder.
8. Settings → Accessibility → Motion → Reduce Motion, on: sheets, tabs, numbers and swipes are instant. Off again.
9. Settings → Accessibility → Display & Text Size → Reduce Transparency, on, then return to Paisa: every surface is flat and the nav is still visible. Off again.
10. Home-screen widget, in default, then Clear or Tinted (long-press the home screen → Edit → Customize): compare its look with the app. Figures and links still work.

### Open issues and setup notes
- Under iOS Reduce Motion, swipe-back on pushed pages stops working as the transition is removed, and snackbars still animate. Back buttons work.
- On the simulator, the list blurs under the status bar when scrolled, with glass on or off, and over Flutter's debug banner, so it is not `GlassSurface`. It looks like an iOS scroll-edge effect; not confirmed, and not checked on the iPhone.
- `Documents/perf.txt` on the iPhone is left from the frame test: a few log lines with no personal data, in the app's container.
- `Platform.environment['HOME']` is null in the iOS app, and profile builds were not shown to launch from `devicectl` (the blank screen had that null path as a cause). For later measurements use a release build and `path_provider`.
- Free-team install expires about 2026-11-08, counted from today's install.

## Phase 10: UI Budget, Analytics, Settings (2026-11-01)

Status: built on branch `phase-10-budget-analytics-settings` (from `main`), not merged. Tests pass and the screens were viewed on the simulator in both themes. On the iPhone 15, Rupesh reported things working correctly (2026-11-01), after the Analytics changes and the salary income change. The report did not go through the list below item by item.

### What was built
- `budget_screen.dart`: salary ring, category cards with ring icons, Add category, Allocate sheet. It replaces Home on the Budget tab; `home_screen.dart` and `month_summary_card.dart` are gone.
- `limit_sheet.dart`: per-category keypad sheet with the over-salary block. Budget, Allocate and Summary all use it, so no path can save past the salary. `amount_keypad.dart` holds the keypad and hero amount, now shared with the add sheet.
- Analytics: `periodWindow` gives the 6-period window. Income vs expenses, income left (with saved amount/percent toggle) and the calendar heatmap move together on a swipe, by `MonthSwipe(months: 6)`.
- Settings: grouped list with icon tiles, plus Appearance (System, Light, Dark).
- Light theme: `AppPalette` is a theme extension, read through `context.palette`; `AppColors` keeps only colours shared by both themes.
- From the iPhone check, Rupesh asked for these (SPEC 5.17 updated, as Rupesh decided): every Analytics card now keeps its own month in `cardMonthProvider`, so a swipe or bar tap moves only that card and never the app-wide month. A tapped bar's figures show at the top of its card. The calendar shows its month and year and opens `day_sheet.dart` on a date tap, where rows edit and swipe-delete as on Activity (shared `SwipeToDelete`, `showDeletedSnackBar`).
- Also from the iPhone check: Analytics income is the salary plus other credits (`withSalaryIncome`, SPEC 5.17). A credit tagged Salary replaces the setting for that period, so it is not counted twice. An untagged salary credit still counts twice until it is tagged. Periods before the first transaction add nothing. The Summary Income chip still lists only real credits.
- Pure helpers with tests: `limitAfterEdit`, `budgetLeft`, `canSaveLimit`, `wholePercentLabel`, `windowLabel`, `incomeLeftPercent`, `heatLevel`. No schema change: new choices are rows in `settings`.

### Decisions
- Appearance defaults to System, so a phone in light mode now opens light.
- The keypad has an Every month / <Month> only choice, to keep the default and override rule of SPEC 5.5. It starts on the month only when that month already has an override. Every month also clears that month's override.
- A blank amount removes the limit (or, for month only, falls back to the default) and can always be saved. Otherwise limits past a lowered salary could never be removed. Anything else that leaves the amount negative is blocked, as 5.16 says.
- With no salary set there is no cap to check, so limits save and the sheet says "No salary set".
- Allocate holds edits in memory: each row's cap counts edits not yet confirmed, and dismissing the sheet drops them.
- The window counts back from the current period: a swipe shifts the card's month by 6 and keeps the same slot highlighted.
- Day-wise and the budget pie are independent too, as they are cards on the same screen, and show their month. With nothing left for it to drive, the Analytics month caption is gone. Changing the month boundary returns every card to the current period.
- The day sheet lists debits only, matching the cell's total. A zero day opens with "No expenses on this day". Undo lives in the sheet, so closing the sheet makes a delete final. A saved edit moves the other tabs to that row's month, as a save anywhere does.
- The window cards replace the old 12-month chart. Day-wise, Date range and the budget pie stay below them, so 5.8 behaviour is kept (see BACKLOG).
- The Budget tab keeps the uncategorised shortcut but drops the last-5 list (see BACKLOG). Tapping "of ₹X" on the ring sets the month's salary override.
- Summary keeps its note for limits above the salary: lowering a salary can still cause it.
- Income left in percent mode dashes only the zero-income periods, per 5.17. Negative periods draw downward in red.
- Calendar weeks start on Monday, as in the reference; today's cell is outlined.
- Not added: the Monthly and All accounts chips (already in BACKLOG), reference 09 rows with no behaviour, bar glow (see BACKLOG).

### Bugs found and fixed
- Long-press on the keypad backspace never cleared the amount, in the add sheet too. The button's tooltip took the gesture. Phase 8 listed this as working, but no test covered it; one does now.
- `Money.compact` wrote large negative amounts as `₹-5000`. It now gives `-₹5k`.

### Checks
- `flutter analyze`: no issues. `flutter test`: 199 passed.
- Simulator (iPhone 18 Pro, iOS 27.2): temporary entry point with seeded data, deleted afterwards. Viewed in both themes: Budget, keypad blocked over salary, Analytics amount mode, Settings. Dark only: a window crossing a year. Light only: Allocate, percent mode, calendar, Activity, Summary. This found an overflow in the Allocate header, a blank row under the calendar and colliding axis labels, all fixed; the last two fixes were not viewed again. Real swipes and taps are covered by widget tests only. The simulator still has that temporary debug build installed.

### What to verify on the device
1. Force-quit and open: your rows, categories and limits are all there. The app follows the phone's light or dark setting.
2. Budget, side by side with references 05 and 18: ring, cards, Add category. Spend in a category and its ring icon fills. Swipe on the ring changes month.
3. Add category, with and without limits set: the Allocate sheet opens, as Rupesh asked (SPEC 5.16 updated). Tap a row, compare the keypad with reference 20.
4. Type past the salary, compare with reference 21: red "budget left", arrow and Done do nothing. Lower it and it saves.
5. Pencil, compare with references 06 and 19: tap a row, change it, the header updates. Dismiss: nothing saved. Do it again and Confirm: saved.
6. Tap "of ₹X" on the ring, set an override: the keypad's cap follows that month only. Clear it.
7. Tap a row on Summary: the same keypad, with the same block.
8. Every month against <Month> only: a month-only limit does not change other months. Clear the amount and save: the limit goes.
9. Long-press the backspace, in this keypad and the add sheet: the amount clears.
10. Analytics, compared with references 07, 08, 22 and 23: swipe each card; only that card moves, and the bar cards stop at the current window. Tap a bar: only that card's top figures change. Vertical scrolling still works when starting on a chart. The calendar shows month and year. Tap a date: its expenses and total. Tap a row to edit, swipe one to delete, then Undo.
11. Percent toggle: force-quit, it stays. A month with no income is a dashed outline.
12. Set an override below spend: the budget pie further down shows "Over salary by" and the ring. Clear it.
13. Settings, compare with reference 09. Appearance: Light, Dark, System, on every tab and sheet, looking for anything hard to read.
14. Salary day on: the window, calendar and keypad follow the period. Turn it off.

### Open issues and setup notes
- Free-team install expires about 2026-11-07.
- Colours in Summary's limit bars and note stay fixed in both themes; the yellow note has its own dark text.

## Phase 9: Categories (2026-10-31)

Status: built on branch `phase-9-categories` (from `main`), not merged. Tests pass. Rupesh reported all the device checks below passed on the iPhone 15 (2026-10-31). The later change to tapping uncategorised rows came after that report and is listed in the checks.

### What was built
- Schema v4: `categories` gains `type` and `emoji`; `icon` is dropped. Ids stay, so transactions and budgets keep their links.
- `lib/domain/categories.dart`: palette, quick adds, name clash, emoji check and filter logic, in pure Dart with tests.
- `category_picker.dart`: one grid sheet for picking and for the multi-select filter, with Expense/Income segment, pencil, Add new.
- `category_edit_sheet.dart`: new and edit, with emoji field, 42 swatches, Archive and Delete.
- `manage_categories_screen.dart`: segment, reorderable list, quick adds, New category. Reached from the pencils and Settings → Categories.
- Filter: stored in `settings`, so it survives a relaunch. It narrows the Activity list, hero and chart, and the Summary donut and rows.
- The add sheet strip follows the row's type; toggling type clears the category. Picking from the other segment of the grid flips the row's type.

### Decisions
- An existing install keeps its 8 categories and gains Salary and Investments (income). Only new installs get the full 5.14 seed. Renaming someone's categories was not safe to assume (see BACKLOG). Existing credits stay tagged as they are.
- Archived categories still give old rows their name and colour, and their spend still gets a Summary row. This closes two BACKLOG items. Their limits no longer count toward limit totals or the budget pie.
- Over salary on Summary always compares all spend with salary. With a filter on, the donut's outline and ring are hidden, as they would describe a subset.
- Tiles start all ticked under All. Unticking one makes a subset, ticking the last returns to All. All and None apply across both types. Tile taps apply at once, with no Confirm.
- A saved row outside the active filter clears the filter, as with the type chips, so it never seems to vanish.
- The Activity filter chip comes first in the row: placed after Uncategorised it was off-screen, so the total looked wrong with no visible reason.
- The Summary pencil sits outside the scrolling chips, and a "N categories" chip shows when a filter is on.
- From the iPhone check, Rupesh asked for two changes. The emoji tile now opens the emoji keyboard through a hidden native field (`paisa/emoji` in `AppDelegate.swift`). Tapping any row, categorised or not, opens the edit sheet (SPEC 5.2 and 5.14 updated, as Rupesh decided); long-press does the same. The app's date swipe stays as it is, and SPEC 5.13 and 5.17 state it: right is previous, left is next.
- SPEC 5.14 update (references 24 to 26): the edit sheet is titled "Expense category" or "Income category" with Delete and Save; swipe left on a row deletes; both go through a confirmation sheet with the transaction count. Transactions are never deleted, only moved to Uncategorised. The Archive button is gone, as 5.14 dropped it; the Archived section remains for categories already archived (see BACKLOG).
- The picker's search is gone: SPEC 5.14 and the references have none, though SPEC 5.2 still mentions it.
- Quick-add colours cycle the 5.12 palette. Palette swatches are read by eye from reference 13. Emoji for Education, Kids, Donations, Refunds and Interest are my picks, as no reference shows them.
- References: where SPEC 5.14 and the filenames disagree (see the entry below), the filenames were followed.

### Checks
- `flutter analyze`: no issues. `flutter test`: 168 passed. The emoji keyboard opening was viewed on the simulator; picking an emoji through the native field is covered by a test with a simulated channel only.
- The upgrade test builds a real v1 file and checks ids, emoji, types and colours after migrating to v4.
- Simulator (iPhone 18 Pro, iOS 27.2): temporary entry point with in-memory data, deleted afterwards. Viewed: Categories (income), grid, new sheet, palette, filter, Activity and Summary with a filter. This found the off-screen chip, invisible All/None chips and an underlined name field; the fixes were not viewed again on the simulator. Later, the swipe action, edit sheet and delete confirmation were viewed and match references 24 to 26. Reorder and completing a delete are covered by widget tests only. The simulator still has that temporary build installed.

### What to verify on the device
1. Force-quit and open: your rows, categories and limits are all there, with the same emoji and colours.
2. Settings → Categories: Expense and Income lists, side by side with references 15 and 16. Drag a handle and long-press a row to reorder; force-quit; the order stays and drives the grid and add sheet strip.
3. Quick add: + adds it and removes it from the list.
4. New category: tap the emoji tile and the emoji keyboard opens; pick one; pick a colour; Add. It appears in the add sheet strip, Summary donut (after spending in it) and the filter. A duplicate name, any case, is refused.
5. Activity and Budget: tap any row, including an uncategorised one, and the edit sheet opens. On the Categories screen, compare with references 24 to 26: tap a row, edit and Save. Swipe a row left: the confirmation shows the transaction count; Cancel keeps it. Delete one with transactions from the sheet and one by swipe: rows become uncategorised and dimmed, and totals do not change.
6. The add sheet's grid button: compare with references 11 and 14. The pencil opens Categories and back returns to the sheet.
7. Filter chip on Activity and pencil on Summary: None, tick two, chip reads "2 categories"; list, hero, chart, donut and rows narrow. Force-quit; the filter stays. All clears it.
8. Add sheet: Income shows income categories. Save a row outside the filter: the filter clears.
9. Widget figures are unchanged by a filter.

### Open issues and setup notes
- If the emoji keyboard is removed in iOS Settings, the tile falls back to the normal keyboard and letters are ignored.
- A tagged category of the other type stays on old rows and shows first in the strip when editing.
- Free-team install expires about 2026-11-07.

## Spec and design update, no phase (2026-10-31)

Status: docs only, on branch `docs-spec-design-update`, not merged. No code changed, so nothing to verify on the device.

### What changed
- SPEC section 4: Phase 9 is now Categories, Phase 10 is Budget, Analytics and Settings, Phase 11 is Motion and Liquid Glass, Phase 12 is Polish and release.
- SPEC 5.13 to 5.17 added or extended: month picker, categories, motion and Liquid Glass, per-category budgets, Analytics swipe and income-left toggle.
- SPEC 5.5: the sum of category limits can no longer exceed the period's salary.
- References 10 to 23 added and listed in `docs/design/reference/README.md`.
- The swipe direction item is removed from BACKLOG, since SPEC 5.13 now states it.

### Open issues
- `docs/design/reference/README.md` still gives Phase 9 for references 05 to 09; SPEC now builds them in Phase 10.
- SPEC 5.14 cites refs 11 and 15 for the grid and 14 and 16 for the Categories screen. The README and filenames say 11 and 14 are the grid, 15 and 16 the screen.

## Phase 8: UI Activity, Add, Summary (2026-10-31)

Status: built on branch `phase-8-ui-activity-summary` (from `phase-7-design-system`, which is not merged), not merged. Tests pass and the three screens were viewed on the simulator. Rupesh confirmed swipe works on the iPhone; the other device checks below are waiting.

### What was built
- Activity: one scrolling page with the gradient header, month caption, hero total and `DayBarChart` (`lib/features/expenses/day_bar_chart.dart`), then chips and day cards. The settings button stays put while the page scrolls under it.
- Add/Edit (`transaction_sheet.dart`, rewritten): near-full-height sheet, hero amount, backspace, reset, delete, chips, category strip with grid button, 3x4 keypad with a light arrow key. This also fixes the drag handle sitting beside the clock.
- Summary (`categories_screen.dart`, rewritten): donut with the month and total in the centre, Expenses/Income chips, rows with count, amount, % pill and budget bar.
- Spec update (5.13, reference 10): `MonthPicker` is now a "This month ▾" caption opening the Select date sheet, with year chips, a 3x4 month grid with future months disabled, the date range in salary-day mode and the swipe tip. It replaces the dropdown on every screen.
- `MonthSwipe`: a horizontal swipe changes the shared month. Right goes back, left goes forward and stops at the current period, as Rupesh asked after trying it. SPEC 5.13 and 5.17 now state this direction for all date swipes. It is on the Activity header, the Summary donut, and the Analytics day-wise and budget cards.
- Activity day bars are drawn in a gradient, as Rupesh asked.
- Pulling Activity down past the top showed the page background above the gradient (Rupesh, iPhone). The header's top colour now extends above it. Checked with a held pull-down on the simulator.
- Fixed the add button sitting under the nav on the iPhone. It read the safe area once, without subscribing, so a first frame with no inset left it 14 points too low. A test reproduced this before the fix.
- Pure helpers with tests: `MonthKey.pickerYears`, `Money.keypadPress`, `keypadText`, `keypadDisplay`; `totalsByCategory` and `percentLabel` in `lib/domain/budget.dart`. No schema change.

### Decisions
- The donut shows spend share, as reference 03 does, so slices match the % pills. SPEC 5.12 says the budget pie becomes this donut; the budget pie stays on Analytics so nothing is lost (see BACKLOG).
- Over salary on the donut: a red outline, "Over salary by", and a thin inner ring whose sweep is salary / spend.
- Summary lost the spent/salary/remaining card to match the reference. One line under the donut keeps the picture from SPEC 5.7 ("₹X left of ₹Y"). Editing the salary override is on the Budget tab only.
- Uncategorised stays the top row per SPEC 5.7, then categories by amount. Zero-spend categories stay listed so a limit can be set. The Income chip lists only categories with income, without bars or limit editing.
- Row amount and % pill are stacked, not in one line as in the reference, because paise leave a name too little room.
- Sheet icons: refresh resets the sheet to its opening values, as the reference's meaning is unknown. Delete shows only when editing from Activity and uses the same 5-second undo. The clear button deletes one digit on tap and clears all on long press.
- Chips: the reference's Personal slot is the Expense/Income toggle (SPEC 5.3). A read-only account chip shows only when a row has an account number. Note and "from SMS" are chips, since SPEC 5.3 and 5.4 keep them.
- A category picked from the grid moves to the front of the strip. A tap in the strip does not move it, so rows do not jump.
- The first validation error shows under the amount: "Enter an amount", then "Pick a category".
- Swipe covers the whole Activity header, including the caption and hero, not only the chart, to give a larger target. The minimum swipe is 32 points.
- The Analytics month-wise and date-range charts do not swipe. Month-wise already scrolls sideways and date-range has its own dates. Phase 10 replaces them with the 6-period window (5.17).
- Swiping back has no floor, and the year chips stretch to include the selected year.
- Caption wording: "This month", the month name within the current year, month and year otherwise. In salary-day mode the range stays under the caption (5.11).
- Not added: search, Monthly, All accounts and sort chips (already in BACKLOG), and the sheet's overflow menu.

### Checks
- `flutter analyze`: no issues. `flutter test`: 147 passed. The Activity picker tests caught it sitting under the transparent app bar, where it could not be tapped; fixed with `belowFloatingBar`.
- Simulator (iPhone 18 Pro, iOS 27.2): temporary entry point with in-memory data, since `simctl` cannot tap. Activity, the add sheet, and Summary in the normal and over-salary states were viewed. This found colliding day labels (fl_chart ignores `interval` on bar titles) and dim Summary amounts. Both are fixed; the label fix has a widget test, but neither fix was viewed again on the simulator. The swipe and the month sheet were then driven with synthetic touches on the simulator and viewed: September's rows and bars appeared, and the sheet matches reference 10. The edit sheet was not viewed; other gestures are covered by widget tests only. The simulator still has that temporary debug build installed.

### What to verify on the device
1. Side by side with `docs/design/reference/01` to `04` and `10`: Activity, add sheet, Summary, month sheet.
2. Force-quit and open: the + sits above the nav on every tab.
3. Swipe right on the Activity header: previous month's rows and bars. Swipe left: forward, stopping at this month. Same on the Summary donut and the Analytics day-wise and budget cards. Vertical scrolling still works when starting on the chart.
4. Tap the caption: pick another year and month. Later months cannot be tapped. With salary day on, the range shows under the grid.
5. Activity: tap to categorise, swipe to delete with Undo, chips filter, uncategorised rows dimmed.
6. +: type an amount with paise on the keypad, backspace, long-press backspace to clear. Pick a date, toggle Income, add a name and note, pick from the strip and from the grid including New category. The arrow saves.
7. Long-press an SMS row: amount and date editable, "from SMS" shows the raw text, reset restores, delete offers Undo.
8. Summary: slices and % add up, tap a row to set a limit, bar colours, yellow note, Income chip.
9. Over salary: set an override below spend on the Budget tab, see the outline, ring and red line on Summary. Clear it.
10. Widget still updates after adding from the new sheet, and `paisa://add` opens it.

### Open issues and setup notes
- The sheet's keypad has fixed-height keys. Fits on the iPhone 15; a larger accessibility text size has not been tried.
- Small slices have barely rounded corners, as the corner radius is limited by slice width.

## Phase 7: UI design system + shell (2026-10-31)

Status: built on branch `phase-7-design-system`, not merged. Tests pass and the tabs were viewed on the simulator. Rupesh reported all the device checks below passed on the iPhone 15 (2026-10-31).

### What was built
- `lib/core/theme/`: SPEC 5.12 tokens and a dark `ThemeData`. Cards, chips, FAB, sheets and dividers get their look from the theme.
- `lib/app/shell_widgets.dart`: pill nav, round settings button, `AddFab`, `HeroAmount`, `GroupedCard`, `tabAppBar`.
- Tabs: Activity (Expenses), Summary (Categories), Budget (Home), Analytics (Dashboards), Accounts (placeholder). Settings is a pushed route behind the top-left button.
- Activity: hero spend, horizontally scrolling chips, day-grouped cards with a day total. `CategoryAvatar` is now an emoji tile with a 2 px category-colour border. The month dropdown is a small caption with a chevron.
- Schema v3: existing categories move to the 5.12 colours, matched by old colour. No other data changes.

### Decisions
- The app now opens on Activity, the first tab, not Home. This and the FAB and hero below are the only additions to "no behaviour change".
- Home stands in as the Budget tab until Phase 9, so its summary, salary override and uncategorised shortcut stay reachable.
- The FAB is on every tab as SPEC asks and opens the same add sheet. After a save it moves to the row's month, as Expenses already did. The open-sheet guard moved to a provider, so a widget link cannot stack on a sheet opened from any tab.
- Not added: search, Monthly, All accounts and sort chips. They have no behaviour behind them yet (see BACKLOG). The existing four filters stay.
- Debit amounts stay red-ish per SPEC 5.2 (`AppColors.debit`), though the reference shows white. Credits use `income`.
- Icon tiles are round, per the SPEC radii table (`AppRadii.round`). The reference shows rounded squares; it is a one-line change in `CategoryAvatar`.
- Dark only until Phase 9, so the app ignores the system light setting for now.
- A day total is the day's spend, or its income with a plus if nothing was spent.
- The undo snackbar now floats above the FAB rather than lifting it, as both sit above the pill.
- Emoji come from the stored Material icon names, so no icon column changed. New categories still get the generic one.
- Left for Phase 8 and 9: Activity gradient and day-bar chart, donut, custom keypad, chart restyle, nav animation. The form inside the add sheet is only restyled.

### Checks
- `flutter analyze`: no issues. `flutter test`: 130 passed, including the FAB clearing the pill with a home-indicator inset, FAB on each tab, Settings push and back, the colour migration (a colour outside the old palette is untouched) and day totals.
- Simulator (iPhone 18 Pro, iOS 27.2): temporary entry point cycling routes, since `simctl` cannot tap. Activity, Summary, Budget, Analytics, Accounts, Settings and the add sheet were viewed. This found and fixed the FAB under the pill, an unreadable selected chip and a white progress track. Gestures are covered by widget tests only. The simulator still has that temporary debug build installed.

### What to verify on the device
Nothing outstanding. Rupesh confirmed this list:
1. Force-quit and open: opens on Activity, your data is there, categories show the new colours and emoji.
2. Side by side with `docs/design/reference/01` and `03`: nav, chips, cards, FAB.
3. Each tab switches, and the + opens the add sheet on all five. Save one from Summary.
4. Top-left button opens Settings, back returns. Salary day and senders still work.
5. Activity: tap to categorise, long-press to edit, swipe to delete, Undo above the +, chips filter, month dropdown switches, uncategorised rows dimmed.
6. Budget: salary override, uncategorised shortcut. Summary: limits, bar colours, yellow note. Analytics: all four charts, including an override below spend for the over-salary ring. Clear it.
7. Widget: spent and remaining still match, links open Expenses and the add sheet. Categories on the medium widget use the new colours.

### Open issues and setup notes
- A failing widget test that skips its teardown leaves `flutter test` idle rather than exiting: a drift stream stays open. Look at the log before assuming a real hang.
- The add sheet at full height reaches the status bar, so its drag handle sits beside the clock. Phase 8 replaces this sheet.
- The month dropdown is as wide as its longest month, so the current month sits slightly off-centre.

## Phase 6: Widget (2026-10-31)

Status: built on branch `phase-6-widget`, not merged. Tests pass. Rupesh reported all the device checks below passed on the iPhone 15 (2026-10-31), including the fix for stacked sheets.

### What was built
- `lib/domain/widget_summary.dart`: builds the SPEC 3.3 JSON, in pure Dart.
- `widgetSummaryProvider` in `lib/data/providers.dart`: rebuilds when the current period's transactions, salary, categories or the salary day change. `lib/main.dart` publishes each new value and refreshes on resume.
- `lib/widget/widget_bridge.dart` and a `paisa/widget` channel in `AppDelegate.swift`: atomic write of `widget_summary.json` to the App Group, then a `home_widget` reload.
- `ios/PaisaWidget/`: WidgetKit extension with small and medium families, App Group entitlement, bundle ID `com.rupeshkankrej.paisa.PaisaWidget`, embedded in Runner.
- Deep links: the `paisa` URL scheme and a router redirect. `paisa://expenses` opens Expenses and `paisa://add` opens the add sheet.

### Decisions
- `home_widget` can only write to UserDefaults, so the file SPEC 3.3 asks for goes over our own channel, and `home_widget` only does the reload.
- The widget is labelled with the month from the JSON, not "this month". After a month end, or while SMS rows wait for the app to open (SPEC 6), it shows the period its figures belong to.
- Swift cannot call the Dart Money helper, so the widget has its own `money()`. `₹1,23,456.00`, `-₹2,000.00` and `₹0.05` were checked by running it.
- Medium shows the top 3 categories by spend and an add link. Small shows spent, remaining and the bar only.
- With no salary set, the widget shows a dash for remaining and no bar, as on Home.
- A widget link leaves an open add or edit sheet in place. Rupesh saw this when tapping the widget with the add sheet left open: Expenses is behind the sheet. Closing it would lose typed input. A second add link no longer stacks another sheet; a test reproduced that bug before the fix.
- Budget limits are not in the summary, so a limit change does not rewrite the file. SPEC 6 lists budget changes, but nothing in the JSON depends on them.

### Checks
- `flutter analyze`: no issues. `flutter test`: 129 passed (the shell test gained the open-sheet cases), including the summary following the database and both links through the platform navigation message.
- Simulator (iPhone 18 Pro, iOS 27.2): the app wrote `widget_summary.json` with spent 4,800.50 and salary 1,00,000, matching the seeded data. `simctl openurl` stops at an "Open in Paisa?" prompt that cannot be tapped, so real URL delivery from iOS is untested. The widget UI has not been rendered anywhere yet.
- Release build signed with the free team, including the extension and its App Group.

### What to verify on the device
Nothing outstanding. Rupesh confirmed this list:
1. Long-press the home screen, add the Paisa widget, small and medium. Spent and remaining match Home.
2. Open the app, add an expense, go home: the widget figures change.
3. Tap the small widget, from both a force-quit and a running app: Expenses opens.
4. Tap "Add expense" on the medium widget, from both states: the add sheet opens. Tap the rest of the medium widget: Expenses opens. With the add sheet left open, tap "Add expense" again: closing the sheet once returns to Expenses.
5. Set a salary override below spend: remaining turns red and the bar is full. Clear it.
6. Turn on salary day: the widget month follows the period label. Turn it off.

### Open issues and setup notes
- Free-team install now expires about 2026-11-07. The widget also stops working when the install expires.
- SMS rows reach the widget only after the app next opens, as SPEC 6 expects.

## Phase 5: Dashboards (2026-10-31)

Status: built on branch `phase-5-dashboards` and merged to `main` by Rupesh (PR #7). A force-push dropped the merge from `main`; Rupesh restored it in `f7b583f`. Tests pass. Rupesh reported the device checks below passed on the iPhone 15 (2026-10-31).

### What was built
- `lib/domain/dashboards.dart`: period totals, daily and weekly buckets, daily average and budget pie slices, in pure Dart.
- `lib/features/dashboards/dashboards_screen.dart`: month-wise bars, day-wise bars with a dashed average, date-range line, budget pie with legend. Replaces the placeholder tab.
- `Money.compact` for chart axes. `Period.shortDate` is now public. `watchAllTransactions` and its provider feed the month-wise and date-range charts. `fl_chart` added. No schema change.

### Decisions
- Over-salary pie: slice angles stay budget shares in both states. The outer edge stands for total spend and the thin ring for salary. The ring radius is the square root of salary / spend, so areas compare truly and the ring stays visible at large overspends. SPEC 5.8 does not say how angles behave here.
- Slice shares follow SPEC literally: Unallocated is salary minus limits, and the uncategorised slice is added on top, so the slices can total more than the salary.
- Spend in a category with no limit has no slice (SPEC: one slice per category with a limit). It gets a legend row and counts in the over-salary total.
- Tapping a month-wise bar shows exact amounts in a line under the chart. Rupesh asked for no grey highlight on the selected month, so the line alone names it. fl_chart's tooltip disappears when the finger lifts and would show raw paise. Day-wise and date-range have no tap (see BACKLOG).
- The month-wise amount axis is on the right, beside the newest months, because the chart opens scrolled there.
- Daily average divides by the days up to today in a period in progress; otherwise a month would look cheaper early on. Past periods use all their days.
- A range of exactly 90 days is daily; 91 or more is by week. The average stays per day. The end date cannot be later than today.
- All credits count as income, as SPEC 3.2 says. The open question in SPEC 8 about refunds and transfers still stands.

- Charts have a solid line at zero, and the day-wise average is coloured and labelled "avg". Rupesh saw bars spilling below zero on Day-wise; reproduced on the simulator, nothing went below zero, but with one large day the dashed average sat just above zero and looked like the zero line.

### Checks
- `flutter analyze`: no issues. `flutter test`: 124 passed.
- Simulator (iPhone 18 Pro, iOS 27.2): temporary build opening on Dashboards, with 14 months seeded directly in the database. Day-wise average 1,006.45 = 31,200 / 31; date-range average 1,040.00 = 31,200 / 30; a 20,000 override showed "Over salary by ₹11,200.00" with the ring. Neither tapping nor the pie legend was viewed there; `simctl` cannot tap, so those are covered by widget tests only. The temporary changes and the simulator data were reverted.

### What to verify on the device
Nothing outstanding. Rupesh confirmed date and month pickers, the pie chart, tapping a month for its amounts, and Day-wise following salary-day dates. On the spillover fix, Rupesh reported "daywise is not hitting zero line", read here as bars no longer crossing it; on the simulator they end exactly on the line. Scrolling back and "Shown by week" were not named individually.
1. Dashboards tab: bars for the last 12 months. Tap a month: exact amounts appear under the chart. Drag right to scroll further back if you have older data.
2. Pick a month in the app bar: day-wise and pie change. Day-wise bars and average look right.
3. Date range: defaults to the last 30 days. Pick more than 90 days: "Shown by week".
4. Set category limits and a salary: half-spent limits are half dark, an overspent one has a red outline, the legend matches Categories.
5. Tap the salary on Home, set an override below this month's spend, return to Dashboards: "Over salary by" and the ring show. Clear the override.
6. Settings: turn on salary day. Day-wise follows the new dates. Turn it off.

### Open issues and setup notes
- Free-team install expires about 2026-11-06.
- A category limit of zero has no visible slice, only a legend row.

## Phase 4: Budgets + Home (2026-10-31)

Status: built on branch `phase-4-budgets-home`, not merged. Tests pass. Rupesh reported that all the device checks below passed on the iPhone 15 (2026-10-31).

### What was built
- `lib/core/period.dart`: `Period.forMonthKey` and `Period.containing` (SPEC 5.11). The transaction query, month picker and Expenses screen all use it. This removes the calendar-only shortcut noted in Phase 3.
- `lib/domain/budget.dart`: override-or-default, spend per category, bar level and fill, in pure Dart.
- `lib/features/home/home_screen.dart`: summary card, uncategorised count with shortcut, last 5 transactions.
- `lib/features/budgets/month_summary_card.dart`: the card shared by Home and Categories. Tapping the salary sets that month's override.
- `lib/features/budgets/categories_screen.dart`: progress bars, grey Uncategorised row, yellow note when limits exceed salary, tap to set limits.
- `lib/app/amount_dialog.dart`: one dialog for salary and limits. Blank removes the amount.
- Settings: default salary, month boundary switch, salary day. No schema change: the day is the `salary_day` row in `settings`.

### Decisions
- The selected month is now shared by Home, Expenses and Categories, in `selectedMonthProvider`. The Expenses filter is also a provider, so the Home shortcut can set it.
- Expenses gained a fourth chip, Uncategorised, so the shortcut's filter is visible and can be cleared.
- Salary day defaults to 28 when the switch is turned on (SPEC 8 open question). Turning it off forgets the day.
- Salary day 1 behaves as calendar months. By the "labelled by the month it ends in" rule, 1 Oct to 31 Oct is October.
- Changing the boundary returns the picker to the current period, because a picked month means different dates under the new rule.
- With no salary set, the card shows "Set salary", a dash for remaining and no bar, not a false negative.
- The uncategorised count includes credits, matching what the filter shows. A salary credit counts until it is categorised.
- An override or limit of zero is allowed and is different from blank.
- The card's salary tap also works on Categories, as it is the same card.

### Checks
- `flutter analyze`: no issues. `flutter test`: 97 passed.
- `period_test` walks every day of 4 years for every salary day from 1 to 31: each date falls in its period, the label is the month the period ends in, and periods have no gaps or overlaps.
- `budgets_home_test` checks Home against a month worked by hand.
- Simulator: Home viewed with seeded messages and a salary of 1,00,000 set directly in the database. Spent 4,800.50 and remaining 95,199.50 match by hand. Only Home was viewed; `simctl` cannot tap, so Categories, dialogs and Settings are covered by widget tests only.

### What to verify on the device
Nothing outstanding. Rupesh confirmed this list:
1. Settings: set a salary. Home shows spent, salary and remaining, and the sums match your own for the month.
2. Home: tap the salary and set an override. Only that month changes; blank restores the default.
3. Home: the uncategorised row opens Expenses filtered to those rows. Last 5 are newest first.
4. Set a low override so spent exceeds salary: remaining turns red, the bar is full, "Over salary by" shows.
5. Categories: tap a category and set a limit. Check green below 70%, amber from 70% to 100%, red above. Without a limit, spend only and no bar.
6. Limits adding up to more than the salary show the yellow note.
7. Settings: turn on salary day. On every tab, October 31 now falls in "November 2026", with "28 Oct – 27 Nov" under it. Turn it off and the totals return.

### Open issues and setup notes
- Free-team install expires about 2026-11-06.
- Spend in an archived category would not appear in a category row, though it still counts in the total. Archiving is not built yet (see BACKLOG).
- The selected month still does not refresh if the app stays open across a month end (see BACKLOG).

## Phase 3: Expenses screen (2026-10-31)

Status: built on branch `phase-3-expenses`, not merged. Tests pass and the list was checked on the simulator. On the iPhone, Rupesh reported that the app is working correctly and that the issues raised are resolved: the undo snackbar covering the add button, the month list, and an edited test message not importing. The cause of the missed import was not isolated. Credit messages were not tried.

### What was built
- `lib/features/expenses/expenses_screen.dart`: list grouped by day, uncategorised rows at 50% opacity with a hint, All / Expenses / Income chips, swipe-left delete with a 5-second undo, FAB. Long-press opens the edit sheet.
- `lib/features/expenses/transaction_sheet.dart`: one sheet for add and edit, with an expandable "from SMS" section showing the raw text.
- `lib/features/budgets/category_picker.dart`: grid, search and "New category". `CategoryAvatar` holds the icon-name mapping.
- `lib/app/month_picker.dart`: the dropdown Home will reuse in Phase 4.
- `MonthKey.start` and `MonthKey.range`. No schema change.
- The Expenses screen has its own `ScaffoldMessenger`, so the undo snackbar lifts the FAB. Rupesh saw it covered on the iPhone with the shell's messenger.

### Decisions
- The month picker lists at least the last 12 months, stretched to cover the oldest and newest transactions. Rupesh found that listing only months with data showed just October.
- After a save, the screen moves to the saved row's month and clears a filter that would hide it, so a saved row never seems to vanish.
- "New category" asks only for a name. The colour cycles through the seed palette and the icon is the generic one.
- A new manual row uses the chosen date with the current time. An edit keeps the original time.
- Deleting another row while an undo is showing ends the earlier undo; that delete becomes final.
- Credits show a leading `+` on the amount, so colour is not the only signal.
- `Money.tryParse` now returns null above 15 rupee digits. It used to throw or overflow, and the amount field now takes typed input.

### Checks
- `flutter analyze`: no issues. `flutter test`: 74 passed.
- Removing `persist: false` makes the snackbar test fail: Flutter otherwise keeps a snackbar with an action up indefinitely.
- Simulator (iPhone 18 Pro, iOS 27.2): messages seeded through the inbox appear grouped by day, dimmed, with long titles cut and Indian grouping. Only the list was viewed; `simctl` cannot tap, so gestures and sheets are covered by widget tests only.

### What to verify on the device
Rupesh's report did not go through this list item by item, and credit messages are still untried. A real UPI credit is known to land in Unparsed (see BACKLOG).
1. Expenses tab: real messages grouped by day, newest first, uncategorised rows dimmed.
2. Tap a row: picker opens, search filters, choosing saves and undims. "New category" creates and assigns.
3. Swipe left: red background, row goes, Undo restores it. Without Undo the snackbar goes after 5 seconds and the row stays gone after a force-quit.
4. Delete an SMS row, send the same SMS text again: it does not come back.
5. FAB: decimal keypad appears, the sheet stays above it, amount and category are required, the row saves.
6. Long-press an SMS row: amount and date editable, "from SMS" expands to the raw text.
7. Chips filter; the month dropdown switches months.

### Open issues and setup notes
- Months are calendar months only, in `watchTransactions`. Phase 4 replaces this with `Period`.
- The selected month is set when the tab is first built, so leaving the app open across a month end keeps the old month until changed.
- Free-team install expires about 2026-11-06.

## Phase 2: Parser + ingest (2026-10-31)

Status: built on branch `phase-2-parser-ingest` (from `phase-1-foundation`), not merged. Acceptance tests pass. On the iPhone, Rupesh confirmed a test SMS in the debit format raised Imported messages, and one with different wording reached Unparsed messages. Rupesh also confirmed a real HDFC message parsed correctly and an added sender survives a force-quit.

### What was built
- `lib/domain/parser/`: normaliser, SHA-256 fingerprint, date parsing and the first-match-wins parser, in pure Dart. Templates are in `templates/hdfc.dart`. The patterns run on normalised text, so a line break in the SMS is a single space. All three date formats work in both templates.
- `lib/features/ingest/ingest.dart`: the SPEC 5.1 pipeline, committing each line in its own database transaction. `inbox_reader.dart` drains the inbox on launch and resume.
- `lib/features/settings/settings_screen.dart`: list and add tracked senders, imported count, read-only Unparsed messages list.
- Schema v2: a `settings` key/value table and the seeded HDFC sender, for new databases and through a migration. `bank` columns now hold the `Bank` enum.
- Native inbox: `claim` renames `inbox.jsonl` to `inbox.jsonl.claimed` under a file lock shared with the intent, and `ack` deletes it after the database commit. This replaces the "then truncated" in SPEC 3.3: truncating could lose a line on a crash or during a concurrent write.

### Decisions
- Patterns are case-insensitive "text contains", not regex. The Shortcuts intent passes only the message text, so sender IDs cannot be matched.
- `occurred_at` is the date in the SMS plus the time of day it arrived, because the SMS has no time.
- Audit rows use `ignored`, since SPEC has no separate status: ref-guard duplicates (with `ref_no`) and stale lines (with raw text). Untracked messages are `ignored` with no text kept, as they may be private.
- A line that is not valid JSON is logged `failed` and shown under Unparsed, and later lines still import.
- The imported count and Unparsed list are in this phase because 5.1 requires the list and the Expenses screen is Phase 3.

### Checks
- `flutter analyze`: no issues. `flutter test`: 57 passed, including goldens for both 5.1 samples, duplicate delivery and the v1 to v2 migration.
- Swift `RunnerTests` on the simulator (iOS 27.2): 2 passed, including claim, retry and ack.
- Simulator, real app and method channel: a line appended to the App Group inbox became one transaction on resume; the same line delivered again added none, and the inbox file was gone after each drain.
- Release build installed on the iPhone 15 with `devicectl`. Test SMSes triggered the automation: the debit-format one raised Imported, and one with other wording appeared under Unparsed, as reported by Rupesh.

### What to verify on the device
Nothing outstanding from the Phase 2 list, except that the report did not say whether the real message was a debit or a credit. If the other type lands in Unparsed, its template needs fixing.

### Open issues and setup notes
- During testing the intent twice received text that was not the SMS: one run sent the literal words `Shortcut Input` (matched by fingerprint), and an earlier run's text is unknown. Both are `ignored` rows and do not appear in Settings. After the input pill was re-checked, a real SMS came through. The exact cause was not isolated.
- Real wording that differs from a template lands in Unparsed, not in a wrong expense.
- Any HDFC text matching the tracked pattern with no template, such as an OTP, is `failed` and its text is stored and shown under Unparsed. That follows SPEC 5.1.
- The stale-line skip follows SPEC 5.1. If the phone's clock is moved backwards, a genuine new message can be skipped. It stays in `ingest_log` as `ignored` with its raw text, but no screen shows it.
- A database error leaves the claimed file in place and retries on the next resume. A line that always throws would block the inbox; none is known.
- Transactions cannot be seen in the app until Phase 3. Imported and Unparsed are the only view for now.
- The `inbox.jsonl.lock` file in the App Group is expected and stays there.
- `xcodebuild test` shuts down the simulator afterwards, so boot it again before using `simctl`.

## Phase 1: Foundation (2026-10-31)

Status: built on branch `phase-1-foundation`, not merged. Rupesh confirmed it on the iPhone.

### What was built
- Riverpod, go_router and drift. The generated `lib/data/database.g.dart` is committed; regenerate with `dart run build_runner build`.
- `lib/data/database.dart`: all six tables from SPEC 3.2, with the 8 categories seeded when the database is created.
- `lib/core/money.dart` (`format`, `tryParse`) and `lib/core/month_key.dart` (`of`, `shift`, `label`), pure Dart with tests.
- `lib/app/`: theme (light and dark) and the five-tab shell. Categories lists the seeded rows so the database is exercised on a device; the other four tabs are placeholders.
- Removed the Phase 0 inbox screen and its test. The Swift intent, `Inbox` and the `paisa/inbox` channel are unchanged, for the Phase 2 reader.

### Additions to the SPEC 3.2 schema
- `ingest_log.raw_text` (nullable): SPEC 5.1 must show the text of failed messages, and those have no transaction row.
- `ingest_log.ref_no` (nullable): SPEC 3.2 says the log keeps it but lists no column.
- Unique indexes on `budgets` and `salary`, so a category or the salary can have only one default and one override per month.

### Checks
- `flutter analyze`: no issues. `flutter test`: 35 passed.
- Release build installed on the iPhone 15 (iOS 27.2). Rupesh confirmed the tabs switch, the 8 categories show, and a force-quit and reopen launches from the home screen with no duplicates.
- Simulator (iOS 27.2): debug build launches. The runtime was installed with `xcodebuild -downloadPlatform iOS`.

### What to verify on the device
Nothing outstanding for Phase 1.

### Open issues and setup notes
- The app no longer shows captured messages until Phase 2. The intent still appends to `inbox.jsonl`, and nothing reads or truncates it.
- Install updates with `xcrun devicectl device install app`, not `flutter install`. It installs over the app, so the data and the developer trust stay.
- Phase 2 must seed the default HDFC tracked sender (SPEC 5.1), in a migration if the database already exists on the phone. Phase 1 seeded categories only.
- SPEC mentions a settings store (5.1 last `received_at`, 5.11 month boundary), but 3.2 has no table for it. Phases 2 and 4 need to add one.
- Category icons are stored as Material icon names. The name-to-icon mapping comes with the first screen that shows them.
- Not built, as nothing uses them yet: `result types` and date helpers beyond `MonthKey` (SPEC 3.1). `Period` is Phase 4.
- App name: kept "Paisa".

## Phase 0: Capture spike (2026-10-30)

Status: acceptance passed on iPhone 15, iOS 27.2, as reported by Rupesh. Branch `phase-0-capture-spike`, not merged.

### What was built
- Empty Flutter app, iOS only, minimum iOS 17, bundle ID `com.rupeshkankrej.paisa`, signed with the free Personal Team.
- `ios/Runner/IngestBankMessageIntent.swift`: the App Intent, in the main app target, appends one JSON line to `inbox.jsonl` in App Group `group.com.rupeshkankrej.paisa`. It does not open the app.
- `lib/main.dart`: temporary screen showing the raw inbox, read over the `paisa/inbox` method channel in `AppDelegate.swift`. Replace it in Phase 1.
- `doc/` renamed to `docs/` to match CLAUDE.md and the spec.

### Automation that worked
Shortcuts → Automation → Message → Message Contains `HDFC Bank`, sender blank, Run Immediately → Ingest bank message, with the message as input.

The sender filter was not tried. A test SMS from another phone cannot come from `VM-HDFCBK`.

### Checks
- `flutter analyze`: no issues. `flutter test`: 2 passed.
- Swift `RunnerTests` (line format) passed on the iPhone.
- Rupesh confirmed on the device that the capture works ("yes it is working").

### What to verify on the device
Confirmed by Rupesh: real HDFC alerts for both money sent and money received trigger the automation and appear in the app, using the text filter. This covers real bank senders (SPEC 2.1 risk a).

Not separately confirmed:
- Whether those alerts were sorted into Transactions when they fired (SPEC 2.1 risk b).
- Whether it writes while the phone is locked. A message before the first unlock after a restart may fail, because of iOS file protection.

### Open issues and setup notes
- The free-team install expires after 7 days and the automation stops until it is re-run from Xcode. Next expiry is about 2026-11-06.
- Reinstalling with `flutter install` uninstalls first. iOS can then drop the developer trust, so redo Settings → General → VPN & Device Management → Trust.
- Use release builds. Debug builds will not launch from the home screen without a Mac attached.
- `xcodebuild test` on the device replaces the release build, so rebuild and reinstall afterwards.
- Homebrew's Flutter ships `gen_snapshot_arm64` with the macOS quarantine flag, and macOS kills it (exit -9). This was fixed by removing the flag from that one file with `xattr -d com.apple.quarantine`. A Flutter upgrade may bring it back, and 45 other Flutter files still carry the flag.
- No iOS simulator runtime is installed, so Swift tests run on the phone. Phase 1 acceptance needs a simulator, which can be added in Xcode → Settings → Components.
- The app name is still an open question in SPEC section 8. The bundle and App Group IDs use "paisa", so decide before Phase 1.
- The Phase 2 inbox reader must not lose lines appended while it reads and truncates `inbox.jsonl`.

import 'dart:convert';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../core/month_key.dart';
import '../core/period.dart';
import '../domain/balances.dart';
import '../domain/budget.dart';
import '../domain/buy_check.dart';
import '../domain/dashboards.dart';
import '../domain/forecast.dart';
import '../domain/models.dart';
import '../domain/row_title.dart';
import '../domain/safe_to_spend.dart';
import '../domain/suggestions.dart';
import '../domain/widget_summary.dart';
import '../features/bills/bill_matching.dart';
import '../features/ingest/inbox_reader.dart';
import '../features/ingest/ingest.dart';
import '../features/buying/reminders.dart';
import '../widget/widget_bridge.dart';
import 'database.dart';
import 'ledger.dart';

final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

/// Archived ones included, as old rows still need their name and colour.
final categoriesProvider = StreamProvider<List<Category>>(
  (ref) => ref.watch(databaseProvider).watchCategories(),
);

/// What a picker offers: not archived, of one type.
List<Category> pickableCategories(List<Category> all, CategoryType type) => [
  for (final c in all)
    if (c.type == type && !c.isArchived) c,
];

/// Spend per category for rows of any type; credits are left out.
Map<int?, int> spendOf(List<TransactionRow> rows) => spendByCategory(
  rows
      .where((r) => r.type == TransactionType.debit)
      .map((r) => (r.categoryId, r.amountPaise)),
);

/// The month's resolved limit of each expense category that has one, in order.
Map<int, int> expenseLimits(
  List<Category> categories,
  Map<int, Map<String?, int>> budgets,
  String month,
) => {
  for (final c in pickableCategories(categories, CategoryType.expense))
    c.id: ?resolveAmount(budgets[c.id] ?? const {}, month),
};

const appearanceKey = 'appearance';
const incomeLeftPercentKey = 'income_left_percent';

final themeModeProvider = StreamProvider<ThemeMode>(
  (ref) => ref
      .watch(databaseProvider)
      .watchSetting(appearanceKey)
      .map((name) => ThemeMode.values.asNameMap()[name] ?? ThemeMode.system),
);

final incomeLeftPercentProvider = StreamProvider<bool>(
  (ref) => ref
      .watch(databaseProvider)
      .watchSetting(incomeLeftPercentKey)
      .map((value) => value != null),
);

final categoryFilterProvider = StreamProvider<Set<int>?>(
  (ref) => ref.watch(databaseProvider).watchCategoryFilter(),
);

final trackedSendersProvider = StreamProvider<List<TrackedSender>>(
  (ref) => ref.watch(databaseProvider).watchTrackedSenders(),
);

final importedCountProvider = StreamProvider<int>(
  (ref) => ref.watch(databaseProvider).watchImportedCount(),
);

final failedMessagesProvider = StreamProvider<List<IngestLogRow>>(
  (ref) => ref.watch(databaseProvider).watchFailedMessages(),
);

/// Payments that may be in Paisa twice, for the user to say (SPEC 5.24).
final questionsProvider = StreamProvider<List<Question>>(
  (ref) => watchQuestions(ref.watch(databaseProvider)),
);

/// Bank messages that may pay a bill, for the user to say (SPEC 5.29).
final billQuestionsProvider = StreamProvider<List<BillQuestion>>(
  (ref) => watchBillQuestions(ref.watch(databaseProvider)),
);

/// Archived ones included, as their rows can still be looked at.
final accountsProvider = StreamProvider<List<Account>>(
  (ref) => ref.watch(databaseProvider).watchAccounts(),
);

final defaultAccountIdProvider = StreamProvider<int?>(
  (ref) => ref.watch(databaseProvider).watchDefaultAccountId(),
);

final _currentAccountIdProvider = StreamProvider<int?>(
  (ref) => ref.watch(databaseProvider).watchCurrentAccountId(),
);

/// The one account Activity, Summary, Budget and Analytics show (SPEC 5.20),
/// null until loaded.
final currentAccountProvider = Provider<Account?>((ref) {
  final accounts = ref.watch(accountsProvider).value ?? const <Account>[];
  final picked = ref.watch(_currentAccountIdProvider);
  final fallback = ref.watch(defaultAccountIdProvider);
  if (!picked.hasValue || !fallback.hasValue) return null;
  Account? byId(int? id) => accounts.where((a) => a.id == id).firstOrNull;
  return byId(picked.value) ?? byId(fallback.value) ?? accounts.firstOrNull;
});

List<TransactionRow> rowsOf(List<TransactionRow> rows, int accountId) => [
  for (final r in rows)
    if (r.accountId == accountId) r,
];

AsyncValue<List<TransactionRow>> _ofCurrent(
  Ref ref,
  AsyncValue<List<TransactionRow>> rows,
) {
  final id = ref.watch(currentAccountProvider.select((a) => a?.id));
  if (id != null) return rows.whenData((rows) => rowsOf(rows, id));
  return switch (ref.watch(accountsProvider)) {
    AsyncError(:final error, :final stackTrace) => AsyncError(
      error,
      stackTrace,
    ),
    _ => const AsyncLoading(),
  };
}

/// Every account's rows in a month, for the Accounts tab and the widget. The
/// other tabs must use [transactionsProvider].
final everyAccountMonthProvider = StreamProvider.autoDispose
    .family<List<TransactionRow>, String>(
      (ref, month) => ref
          .watch(databaseProvider)
          .watchTransactions(
            Period.forMonthKey(month, ref.watch(salaryDayProvider).value),
          ),
    );

/// Every account's rows; the four tabs must use [allTransactionsProvider].
final everyAccountProvider = StreamProvider<List<TransactionRow>>(
  (ref) => ref.watch(databaseProvider).watchAllTransactions(),
);

/// The current account's rows in a month.
final transactionsProvider = Provider.autoDispose
    .family<AsyncValue<List<TransactionRow>>, String>(
      (ref, month) =>
          _ofCurrent(ref, ref.watch(everyAccountMonthProvider(month))),
    );

/// The current account's rows.
final allTransactionsProvider = Provider<AsyncValue<List<TransactionRow>>>(
  (ref) => _ofCurrent(ref, ref.watch(everyAccountProvider)),
);

/// Every account's transfers.
final everyTransferProvider = StreamProvider<List<Transfer>>(
  (ref) => ref.watch(databaseProvider).watchTransfers(),
);

final _everyBalancePointProvider = StreamProvider<List<BalancePoint>>(
  (ref) => ref.watch(databaseProvider).watchBalancePoints(),
);

/// The current account's transfers in a month.
final transfersProvider = Provider.autoDispose.family<List<Transfer>, String>((
  ref,
  month,
) {
  final id = ref.watch(currentAccountProvider.select((a) => a?.id));
  final all = ref.watch(everyTransferProvider).value ?? const [];
  return transfersIn(
    transfersOf(all, id),
    Period.forMonthKey(month, ref.watch(salaryDayProvider).value),
  );
});

/// Every account's purchases and sales of investments.
final everyTradeProvider = StreamProvider<List<Trade>>(
  (ref) => ref.watch(databaseProvider).watchTrades(),
);

/// The ones the current account paid for, or was paid for, in a month.
final tradesProvider = Provider.autoDispose.family<List<Trade>, String>((
  ref,
  month,
) {
  final id = ref.watch(currentAccountProvider.select((a) => a?.id));
  final all = ref.watch(everyTradeProvider).value ?? const [];
  return tradesIn(
    tradesOf(all, id),
    Period.forMonthKey(month, ref.watch(salaryDayProvider).value),
  );
});

/// What transfers and investments moved in and out of the current account in a
/// month.
final movedTotalsProvider = Provider.autoDispose.family<MovedTotals, String>(
  (ref, month) => movedTotals(
    ref.watch(transfersProvider(month)),
    ref.watch(tradesProvider(month)),
    ref.watch(currentAccountProvider)?.id,
  ),
);

final _everyHoldingProvider = StreamProvider<List<Holding>>(
  (ref) => ref.watch(databaseProvider).watchHoldings(),
);

final _everyPriceProvider = StreamProvider<List<HoldingPrice>>(
  (ref) => ref.watch(databaseProvider).watchHoldingPrices(),
);

/// Every holding with its figures, null until loaded. For the Accounts tab
/// only: no other tab shows what investments are worth (SPEC 5.22).
final holdingsProvider = Provider<List<HoldingFigures>?>((ref) {
  final holdings = ref.watch(_everyHoldingProvider).value;
  final trades = ref.watch(everyTradeProvider).value;
  final prices = ref.watch(_everyPriceProvider).value;
  if (holdings == null || trades == null || prices == null) return null;
  return [for (final h in holdings) HoldingFigures(h, trades, prices)];
});

final _everyBillProvider = StreamProvider<List<Bill>>(
  (ref) => ref.watch(databaseProvider).watchBills(),
);

final _everyBillPaymentProvider = StreamProvider<List<BillPayment>>(
  (ref) => ref.watch(databaseProvider).watchBillPayments(),
);

/// Every account's bills, archived ones included, null until loaded.
final billsProvider = Provider<List<BillFigures>?>((ref) {
  final bills = ref.watch(_everyBillProvider).value;
  final payments = ref.watch(_everyBillPaymentProvider).value;
  if (bills == null || payments == null) return null;
  return [for (final b in bills) BillFigures(b, payments)];
});

final eventListProvider = StreamProvider<List<Event>>(
  (ref) => ref.watch(databaseProvider).watchEvents(),
);

/// Every trip and event with its transactions, null until loaded.
final eventsProvider = Provider<List<EventFigures>?>((ref) {
  final events = ref.watch(eventListProvider).value;
  if (events == null || events.isEmpty) return events == null ? null : const [];
  final rows = ref.watch(everyAccountProvider).value;
  if (rows == null) return null;
  return [for (final e in events) EventFigures(e, rows)];
});

final _everyGoalProvider = StreamProvider<List<Goal>>(
  (ref) => ref.watch(databaseProvider).watchGoals(),
);

/// Every goal with its transfers, archived ones included, null until loaded.
final goalsProvider = Provider<List<GoalFigures>?>((ref) {
  final goals = ref.watch(_everyGoalProvider).value;
  final transfers = ref.watch(everyTransferProvider).value;
  if (goals == null || transfers == null) return null;
  return [for (final g in goals) GoalFigures(g, transfers)];
});

/// The clock, for tests to set.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Now, as the app last saw it: read again on every resume.
final nowProvider = Provider<DateTime>((ref) => DateTime.now());

/// The current account's, null wherever it is not shown (SPEC 5.29).
final safeToSpendProvider = Provider.autoDispose.family<SafeToSpend?, String>((
  ref,
  month,
) {
  final account = ref.watch(currentAccountProvider)?.id;
  final bills = ref.watch(billsProvider);
  final events = ref.watch(eventsProvider);
  final goals = ref.watch(goalsProvider);
  final rows = ref.watch(transactionsProvider(month)).value;
  final salaries = ref.watch(salaryAmountsProvider).value;
  if (bills == null ||
      events == null ||
      goals == null ||
      rows == null ||
      salaries == null) {
    return null;
  }
  final today = ref.watch(nowProvider);
  final period = Period.forMonthKey(month, ref.watch(salaryDayProvider).value);
  return safeToSpend(
    left: leftThisMonth(
      resolveAmount(salaries, month),
      sumPaise(spendOf(rows).values),
      ref.watch(movedTotalsProvider(month)),
    ),
    setAside: setAsideFor(bills, events, goals, account, period, today),
    period: period,
    today: today,
  );
});

final wishesProvider = StreamProvider<List<Wish>>(
  (ref) => ref.watch(databaseProvider).watchWishes(),
);

const sleepFromKey = 'sleep_from_paise';

/// From what price a want is slept on.
final sleepFromProvider = StreamProvider<int>(
  (ref) => ref
      .watch(databaseProvider)
      .watchSetting(sleepFromKey)
      .map((v) => int.tryParse(v ?? '') ?? defaultSleepFrom),
);

/// What a purchase from an account is checked against today (SPEC 5.31).
/// [safe] is null without a salary. Unlike [safeToSpendProvider] it is there
/// with nothing planned.
typedef BuyMoney = ({
  Period period,
  int? salary,
  SafeToSpend? safe,
  int billsAside,
  // Of each goal that has something set aside.
  List<({String name, int paise})> goalsAside,
  bool knowsBills,
  Map<int, int> limits,
  Map<int?, int> limitSpend,
});

/// Null until loaded.
final buyMoneyProvider = Provider.autoDispose.family<BuyMoney?, int>((ref, id) {
  final today = ref.watch(nowProvider);
  final salaryDay = ref.watch(salaryDayProvider);
  if (!salaryDay.hasValue) return null;
  final period = Period.containing(today, salaryDay.value);
  final account = ref
      .watch(accountsProvider)
      .value
      ?.where((a) => a.id == id)
      .firstOrNull;
  final month = ref.watch(everyAccountMonthProvider(period.key)).value;
  final salaries = ref.watch(everySalaryProvider).value;
  final budgets = ref.watch(_everyBudgetProvider).value;
  final transfers = ref.watch(everyTransferProvider).value;
  final trades = ref.watch(everyTradeProvider).value;
  final categories = ref.watch(categoriesProvider).value;
  final bills = ref.watch(billsProvider);
  final events = ref.watch(eventsProvider);
  final goals = ref.watch(goalsProvider);
  if (account == null ||
      month == null ||
      salaries == null ||
      budgets == null ||
      transfers == null ||
      trades == null ||
      categories == null ||
      bills == null ||
      events == null ||
      goals == null) {
    return null;
  }
  final rows = rowsOf(month, id);
  final salary = resolveAmount(salaryOf(account, salaries), period.key);
  final outside = outsideLimits(rows, events.map((e) => e.event));
  return (
    period: period,
    salary: salary,
    safe: (salary ?? 0) == 0
        ? null
        : safeToSpend(
            left: leftThisMonth(
              salary,
              sumPaise(spendOf(rows).values),
              movedTotals(
                transfersIn(transfers, period),
                tradesIn(trades, period),
                id,
              ),
            ),
            setAside: setAsideFor(bills, events, goals, id, period, today) ?? 0,
            period: period,
            today: today,
          ),
    billsAside: setAsideFor(bills, const [], const [], id, period, today) ?? 0,
    goalsAside: [
      for (final GoalFigures(:goal, :plan) in goals)
        if (goal.fromAccountId == id && !goal.isArchived)
          if (plan.setAside(period) case final paise when paise > 0)
            (name: goal.name, paise: paise),
    ],
    knowsBills: bills.any(
      (b) => b.bill.accountId == id && b.schedule.nextMonth != null,
    ),
    limits: expenseLimits(categories, budgets[id] ?? const {}, period.key),
    limitSpend: {
      for (final MapEntry(:key, :value) in spendOf(rows).entries)
        key: value - (outside[key] ?? 0),
    },
  );
});

/// The current account's, null while loading and without a salary (SPEC 5.34).
final forecastProvider = Provider.autoDispose<Forecast?>((ref) {
  final id = ref.watch(currentAccountProvider)?.id;
  if (id == null) return null;
  final money = ref.watch(buyMoneyProvider(id));
  final safe = money?.safe;
  final rows = ref.watch(allTransactionsProvider).value;
  final bills = ref.watch(billsProvider);
  final events = ref.watch(eventsProvider);
  if (money == null ||
      safe == null ||
      rows == null ||
      bills == null ||
      events == null) {
    return null;
  }
  final period = money.period;
  final paidBills = {
    for (final b in bills)
      for (final p in b.payments) p.transactionId,
  };
  return forecast(
    left: safe.left,
    period: period,
    last: Period.forMonthKey(
      MonthKey.shift(period.key, -1),
      ref.watch(salaryDayProvider).value,
    ),
    today: ref.watch(nowProvider),
    bills: [
      for (final BillFigures(:bill, :schedule) in bills)
        if (bill.accountId == id)
          for (final month in schedule.unpaidBefore(period.end))
            (schedule.dueIn(month), bill.amountPaise),
    ],
    trips: [
      for (final e in events)
        if (e.event.accountId == id) e.plan,
    ],
    goals: sumPaise(money.goalsAside.map((g) => g.paise)),
    everyday: [
      for (final r in rows)
        if (r.type == TransactionType.debit &&
            r.eventId == null &&
            !paidBills.contains(r.id))
          (r.occurredAt, r.amountPaise),
    ],
  );
});

/// From every account's rows, as a shop is the same whichever one paid. Only
/// categories that can still be picked.
final categorySuggestionsProvider = Provider<CategorySuggestions>((ref) {
  final categories = ref.watch(categoriesProvider).value ?? const <Category>[];
  final names = {
    for (final type in TransactionType.values)
      type: {
        for (final c in pickableCategories(categories, switch (type) {
          TransactionType.debit => CategoryType.expense,
          TransactionType.credit => CategoryType.income,
        }))
          c.id: c.name,
      },
  };
  final rows =
      [
        for (final r
            in ref.watch(everyAccountProvider).value ??
                const <TransactionRow>[])
          if (names[r.type]!.containsKey(r.categoryId)) r,
      ]..sort((a, b) {
        final byTime = b.occurredAt.compareTo(a.occurredAt);
        return byTime != 0 ? byTime : b.id - a.id;
      });
  return CategorySuggestions([
    for (final r in rows)
      (
        type: r.type,
        title: rowTitle(
          name: r.counterparty,
          note: r.note,
          categoryName: names[r.type]![r.categoryId],
          type: r.type,
        ),
        category: r.categoryId!,
      ),
  ]);
});

/// The category to offer for [row], which has none; null for any other row.
Category? suggestedFor(WidgetRef ref, TransactionRow row) {
  if (row.categoryId != null) return null;
  final id = ref
      .watch(categorySuggestionsProvider)
      .categoryFor(row.type, name: row.counterparty, note: row.note);
  return (ref.watch(categoriesProvider).value ?? const <Category>[])
      .where((c) => c.id == id)
      .firstOrNull;
}

/// The reminders still to come, for iOS to show (SPEC 5.31), null until loaded.
/// All of them each time, so one that was decided or deleted, or that a restored
/// backup does not have, goes.
final remindersJsonProvider = Provider<String?>((ref) {
  final wishes = ref.watch(wishesProvider).value;
  if (wishes == null) return null;
  final now = ref.watch(nowProvider);
  final due = [
    for (final w in wishes)
      if (w.state == WishState.waiting)
        if (w.askOn case final on?)
          // At nine in the morning.
          if (DateTime(on.year, on.month, on.day, 9).isAfter(now)) (w, on),
  ]..sort((a, b) => a.$2.compareTo(b.$2));
  return jsonEncode([
    // iOS keeps no more than 64.
    for (final (w, on) in due.take(64))
      {
        'id': w.id,
        'text': '${w.emoji} ${reminderText(w.name)}',
        'year': on.year,
        'month': on.month,
        'day': on.day,
        'hour': 9,
      },
  ]);
});

final remindersPublisherProvider = Provider<Future<void> Function(String)>(
  (ref) => publishReminders,
);

/// Asks iOS for permission to remind, the first time; then only tells whether
/// it was given.
final reminderPermissionProvider = Provider<Future<bool> Function()>(
  (ref) => askToRemind,
);

/// An account's history and balance, null until loaded.
final ledgerProvider = Provider.autoDispose.family<Ledger?, int>((ref, id) {
  final account = ref
      .watch(accountsProvider)
      .value
      ?.where((a) => a.id == id)
      .firstOrNull;
  final rows = ref.watch(everyAccountProvider).value;
  final transfers = ref.watch(everyTransferProvider).value;
  final trades = ref.watch(everyTradeProvider).value;
  final points = ref.watch(_everyBalancePointProvider).value;
  if (account == null ||
      rows == null ||
      transfers == null ||
      trades == null ||
      points == null) {
    return null;
  }
  return Ledger(account, rows, transfers, trades, points);
});

final salaryDayProvider = StreamProvider<int?>(
  (ref) => ref.watch(databaseProvider).watchSalaryDay(),
);

/// Each account's salary, by account id.
final everySalaryProvider = StreamProvider<Map<int, Map<String?, int>>>(
  (ref) => ref.watch(databaseProvider).watchSalaryAmounts(),
);

/// [account]'s salary by month; a savings account has none (SPEC 5.20).
Map<String?, int> salaryOf(
  Account? account,
  Map<int, Map<String?, int>> salaries,
) => account?.kind == AccountKind.salary
    ? salaries[account!.id] ?? const {}
    : const {};

/// The current account's salary by month.
final salaryAmountsProvider = Provider<AsyncValue<Map<String?, int>>>((ref) {
  final account = ref.watch(currentAccountProvider);
  return ref
      .watch(everySalaryProvider)
      .whenData((salaries) => salaryOf(account, salaries));
});

final _everyBudgetProvider =
    StreamProvider<Map<int, Map<int, Map<String?, int>>>>(
      (ref) => ref.watch(databaseProvider).watchBudgetAmounts(),
    );

/// The current account's limits by category id and month.
final budgetAmountsProvider = Provider<AsyncValue<Map<int, Map<String?, int>>>>(
  (ref) {
    final id = ref.watch(currentAccountProvider.select((a) => a?.id));
    return ref
        .watch(_everyBudgetProvider)
        .whenData((budgets) => budgets[id] ?? const {});
  },
);

/// Null until a month is chosen, which means the current one.
final pickedMonthProvider = StateProvider<String?>((ref) => null);

/// Each Analytics card's own month, independent of the app-wide one and of the
/// other cards. Null means the current period.
final cardMonthProvider = StateProvider.family<String?, String>(
  (ref, card) => null,
);

final selectedMonthProvider = Provider<String>(
  (ref) =>
      ref.watch(pickedMonthProvider) ??
      Period.containing(DateTime.now(), ref.watch(salaryDayProvider).value).key,
);

final expenseFilterProvider = StateProvider<ExpenseFilter>(
  (ref) => ExpenseFilter.all,
);

/// Whether the + button is out of the way of a list being scrolled down.
final fabTuckedProvider = StateProvider<bool>((ref) => false);

/// Whether the buying check is up, which a second link must not stack.
final buySheetOpenProvider = StateProvider<bool>((ref) => false);

/// A second add link or FAB tap must not stack a sheet on one left open.
final transactionSheetOpenProvider = StateProvider<bool>((ref) => false);

final transactionBoundsProvider = StreamProvider<(DateTime?, DateTime?)>(
  (ref) => ref.watch(databaseProvider).watchTransactionBounds(),
);

/// Launch and resume can overlap, and two drains must not share one claimed file.
final inboxDrainProvider = Provider<Future<void> Function()>((ref) {
  Future<void>? running;
  return () =>
      running ??= drainInbox(ref.read(databaseProvider))
          .whenComplete(() => running = null);
});

/// The default account's current period as widget_summary.json, null until the data has loaded.
/// Rebuilds on any change to what it reads; the app also refreshes it on resume,
/// when the period may have rolled over.
final widgetSummaryProvider = Provider<String?>((ref) {
  final salaryDay = ref.watch(salaryDayProvider);
  if (!salaryDay.hasValue) return null;
  final now = ref.watch(clockProvider)();
  final month = Period.containing(now, salaryDay.value).key;
  final rows = ref.watch(everyAccountMonthProvider(month)).value;
  final salaries = ref.watch(everySalaryProvider).value;
  final transfers = ref.watch(everyTransferProvider).value;
  final trades = ref.watch(everyTradeProvider).value;
  final categories = ref.watch(categoriesProvider).value;
  final bills = ref.watch(billsProvider);
  final events = ref.watch(eventsProvider);
  final goals = ref.watch(goalsProvider);
  final wishes = ref.watch(wishesProvider).value;
  final defaultId = ref.watch(defaultAccountIdProvider).value;
  final account = ref
      .watch(accountsProvider)
      .value
      ?.where((a) => a.id == defaultId)
      .firstOrNull;
  if (rows == null ||
      salaries == null ||
      transfers == null ||
      trades == null ||
      categories == null ||
      bills == null ||
      events == null ||
      goals == null ||
      wishes == null ||
      account == null) {
    return null;
  }
  final debits = rowsOf(
    rows,
    account.id,
  ).where((r) => r.type == TransactionType.debit);
  final period = Period.forMonthKey(month, salaryDay.value);
  final spend = spendByCategory(
    debits.map((r) => (r.categoryId, r.amountPaise)),
  );
  final salary = resolveAmount(salaryOf(account, salaries), month);
  final moved = movedTotals(
    transfersIn(transfers, period),
    tradesIn(trades, period),
    account.id,
  );
  return widgetSummaryJson(
    month: month,
    spend: spend,
    dailySpent: [
      for (final day in dailySpend(
        debits.map((r) => (r.occurredAt, r.amountPaise)),
        period.start,
        period.end,
      ))
        day.paise,
    ],
    quickCategories: [
      for (final c in pickableCategories(
        categories,
        CategoryType.expense,
      ).take(4))
        (id: c.id, name: c.name, emoji: c.emoji),
    ],
    salary: salary,
    moved: moved,
    plan: planSummary(
      period: period,
      today: now,
      left: leftThisMonth(salary, sumPaise(spend.values), moved),
      setAsideOn: (day) =>
          setAsideFor(bills, events, goals, account.id, period, day),
      bills: [
        for (final BillFigures(:bill, :schedule) in bills)
          if (bill.accountId == account.id)
            (
              id: bill.id,
              name: bill.name,
              emoji: bill.emoji,
              paise: bill.amountPaise,
              schedule: schedule,
            ),
      ],
      trips: [
        for (final EventFigures(:event, :plan) in events)
          if (event.accountId == account.id)
            (name: event.name, emoji: event.emoji, plan: plan),
      ],
      goal: _nearestGoal([
        for (final g in goals)
          if (!g.goal.isArchived &&
              (g.goal.fromAccountId == account.id ||
                  g.goal.accountId == account.id))
            g,
      ]),
      wish: _nextWish(wishes.where((w) => w.accountId == account.id)),
    ),
    categories: {
      for (final c in categories) c.id: (name: c.name, color: c.color),
    },
    now: now,
  );
});

/// The one closest to its target, or a reached one when there is no other.
({String name, String emoji, int saved, int target})? _nearestGoal(
  List<GoalFigures> goals,
) {
  if (goals.isEmpty) return null;
  int rank(GoalFigures g) => g.plan.isReached ? -1 : g.plan.percent;
  final GoalFigures(:goal, :plan) = goals.reduce(
    (a, b) => rank(b) > rank(a) ? b : a,
  );
  return (
    name: goal.name,
    emoji: goal.emoji,
    saved: plan.saved,
    target: plan.target,
  );
}

/// The one Paisa asks about next, or the oldest one without a day yet.
({int id, String name, String emoji, int paise, DateTime? askOn})? _nextWish(
  Iterable<Wish> wishes,
) {
  final waiting = [
    for (final w in wishes)
      if (w.state == WishState.waiting) w,
  ];
  if (waiting.isEmpty) return null;
  DateTime day(Wish w) => w.askOn ?? DateTime(9999);
  final next = waiting.reduce((a, b) {
    final byDay = day(a).compareTo(day(b));
    return byDay < 0 || byDay == 0 && a.id < b.id ? a : b;
  });
  return (
    id: next.id,
    name: next.name,
    emoji: next.emoji,
    paise: next.pricePaise,
    askOn: next.askOn,
  );
}

final widgetPublisherProvider = Provider<Future<void> Function(String)>(
  (ref) => publishWidgetSummary,
);

/// categories.json for the quick-add intent (SPEC 3.3), null until loaded.
final categoriesJsonProvider = Provider<String?>((ref) {
  final categories = ref.watch(categoriesProvider).value;
  if (categories == null) return null;
  return jsonEncode([
    for (final c in categories)
      if (!c.isArchived)
        {'id': c.id, 'name': c.name, 'emoji': c.emoji, 'type': c.type.name},
  ]);
});

final categoriesPublisherProvider = Provider<Future<void> Function(String)>(
  (ref) => publishCategories,
);

/// An account's recent distinct names or notes for this type, most recent first
/// (SPEC 5.18, 5.20).
final recentTextsProvider = StreamProvider.autoDispose
    .family<List<String>, ({TransactionType type, bool notes, int? accountId})>(
      (ref, key) => ref
          .watch(databaseProvider)
          .watchRecentTexts(
            key.type,
            notes: key.notes,
            accountId: key.accountId,
          ),
    );

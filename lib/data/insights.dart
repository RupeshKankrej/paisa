import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/month_key.dart';
import '../core/period.dart';
import '../domain/balances.dart';
import '../domain/budget.dart';
import '../domain/insights.dart';
import '../domain/models.dart';
import 'database.dart';
import 'ledger.dart';
import 'providers.dart';

const hiddenInsightsKey = 'hidden_insights';
const investMonthlyKey = 'invest_monthly_paise';

/// The last period Paisa was opened in, so that a new one is noticed once.
const seenPeriodKey = 'seen_period';

/// The kinds the user found not useful.
final hiddenInsightsProvider = StreamProvider<Set<InsightKind>>(
  (ref) => ref
      .watch(databaseProvider)
      .watchSetting(hiddenInsightsKey)
      .map(
        (names) => {
          for (final name in (names ?? '').split(','))
            ?InsightKind.values.asNameMap()[name],
        },
      ),
);

Future<void> setHiddenInsights(AppDatabase db, Set<InsightKind> kinds) =>
    db.setSetting(
      hiddenInsightsKey,
      kinds.isEmpty ? null : kinds.map((k) => k.name).join(','),
    );

/// What the user wants to invest in each period, null until they say.
final investMonthlyProvider = StreamProvider<int?>(
  (ref) => ref
      .watch(databaseProvider)
      .watchSetting(investMonthlyKey)
      .map((v) => int.tryParse(v ?? '')),
);

final _seenPeriodProvider = StreamProvider<String?>(
  (ref) => ref.watch(databaseProvider).watchSetting(seenPeriodKey),
);

/// One period of an account, as Budget and Summary show it. [left] is null
/// without a salary.
typedef MonthFigures = ({
  int? salary,
  int spent,
  int? left,
  MovedTotals transfers,
  MovedTotals trades,
  Map<int?, int> byCategory,
});

/// What a finished period came to (SPEC 5.35). [toTry] is null when nothing
/// applies, and so are the changes without a full period before it.
typedef MonthReview = ({
  MonthFigures figures,
  ({int id, int by})? rose,
  ({int id, int by})? fell,
  List<Wish> decidedAgainst,
  Insight? toTry,
});

/// Works out the current account's insights and month reviews. Nothing of it is
/// stored.
class InsightData {
  InsightData({
    required this.account,
    required this.salaryDay,
    required this.today,
    required this.rows,
    required this.categories,
    required this.budgets,
    required this.salaries,
    required this.transfers,
    required this.trades,
    required List<BillFigures> bills,
    required Iterable<Event> events,
    required this.wishes,
    required this.hidden,
    required this.investMonthly,
    required this.safe,
  }) : bills = [
         for (final b in bills)
           if (b.bill.accountId == account.id) b,
       ] {
    final paidBills = {
      for (final b in bills)
        for (final p in b.payments) p.transactionId,
    };
    final outside = {
      for (final e in events)
        if (e.outsideLimits) e.id,
    };
    spending = [
      for (final r in rows)
        if (r.type == TransactionType.debit)
          (
            id: r.id,
            at: r.occurredAt,
            paise: r.amountPaise,
            category: r.categoryId,
            bill: paidBills.contains(r.id),
            trip: r.eventId != null,
            outsideLimits: outside.contains(r.eventId),
          ),
    ];
  }

  final Account account;
  final int? salaryDay;
  final DateTime today;
  final List<TransactionRow> rows;
  final List<Category> categories;
  final Map<int, Map<String?, int>> budgets;
  final Map<String?, int> salaries;

  /// Every account's, as are [trades] and [wishes].
  final List<Transfer> transfers;
  final List<Trade> trades;
  final List<BillFigures> bills;
  final List<Wish> wishes;
  final Set<InsightKind> hidden;
  final int? investMonthly;

  /// Safe to spend now, null without a salary.
  final int? safe;
  late final List<Spend> spending;

  late final period = Period.containing(today, salaryDay);
  late final _entries = [for (final r in rows) r.occurredAt];

  /// The finished periods that have entries, newest first.
  late final List<String> pastMonths = {
    for (final at in _entries)
      if (at.isBefore(period.start)) Period.containing(at, salaryDay).key,
  }.toList()..sort((a, b) => b.compareTo(a));

  List<Period>? _lasts(String month, {int count = 3}) =>
      fullPeriodsBefore(month, salaryDay, _entries, count: count);

  MonthFigures month(String key) {
    final period = Period.forMonthKey(key, salaryDay);
    final byCategory = spendOf([
      for (final r in rows)
        if (period.contains(r.occurredAt)) r,
    ]);
    final spent = sumPaise(byCategory.values);
    // A salary of 0 counts as none, as in the buying check.
    final salary = switch (resolveAmount(salaries, key)) {
      0 => null,
      final salary => salary,
    };
    final moved = transferTotals(transfersIn(transfers, period), account.id);
    final traded = tradeTotals(tradesIn(trades, period), account.id);
    return (
      salary: salary,
      spent: spent,
      left: leftThisMonth(salary, spent, addMoved(moved, traded)),
      transfers: moved,
      trades: traded,
      byCategory: byCategory,
    );
  }

  Insight? _saveMore(List<Period>? lasts) =>
      saveMoreInsight(lasts?.map((p) => month(p.key).left).toList());

  Map<int, int> _limits(String month) =>
      expenseLimits(categories, budgets, month);

  /// For the current period.
  late final List<Insight> insights = () {
    final lasts = _lasts(period.key);
    final due = spendByCategory([
      for (final b in bills)
        for (final _ in b.schedule.unpaidBefore(period.end))
          (b.bill.categoryId, b.bill.amountPaise),
    ]);
    Insight? unusual({required bool below}) => unusualInsight(
      period: period,
      today: today,
      lasts: lasts,
      spending: spending,
      below: below,
    );
    return pickInsights([
      limitInsight(
        period: period,
        today: today,
        limits: _limits(period.key),
        spending: spending,
        due: due,
      ),
      unusual(below: false),
      billUpInsight(period, [
        for (final BillFigures(:bill, :payments) in bills)
          if (!bill.amountVaries && !bill.isArchived)
            (
              id: bill.id,
              amount: bill.amountPaise,
              paid: [
                for (final p in payments)
                  if (_rowsById[p.transactionId] case final row?)
                    (
                      month: p.dueMonth,
                      at: row.occurredAt,
                      paise: row.amountPaise,
                    ),
              ],
            ),
      ]),
      smallOnesInsight(
        period: period,
        today: today,
        lasts: lasts,
        spending: spending,
      ),
      _saveMore(lasts),
      investingInsight(
        period: period,
        today: today,
        hasThreePeriods: lasts != null,
        monthly: investMonthly,
        // Whichever account paid, as the amount is the user's for all of them.
        bought: sumPaise(
          tradesIn(
            trades,
            period,
          ).where((t) => t.type == TradeType.buy).map((t) => t.amountPaise),
        ),
        safe: safe,
      ),
      unusual(below: true),
    ], hidden);
  }();

  late final _rowsById = {for (final r in rows) r.id: r};

  /// For a finished period, as it was on its last day.
  MonthReview review(String key) {
    final reviewed = Period.forMonthKey(key, salaryDay);
    final end = reviewed.end;
    final last = DateTime(end.year, end.month, end.day - 1);
    final figures = month(key);
    final changes = _lasts(key, count: 1) == null
        ? (rose: null, fell: null)
        : biggestChanges(
            month(MonthKey.shift(key, -1)).byCategory,
            figures.byCategory,
          );
    return (
      figures: figures,
      rose: changes.rose,
      fell: changes.fell,
      decidedAgainst: [
        for (final w in wishes)
          if (w.accountId == account.id &&
              w.state == WishState.skipped &&
              reviewed.contains(w.decidedAt ?? w.createdAt))
            w,
      ],
      toTry: [
        _saveMore(_lasts(MonthKey.shift(key, 1))),
        unusualInsight(
          period: reviewed,
          today: last,
          lasts: _lasts(key),
          spending: spending,
        ),
        limitInsight(
          period: reviewed,
          today: last,
          limits: _limits(key),
          spending: spending,
        ),
      ].nonNulls.where((i) => !hidden.contains(i.kind)).firstOrNull,
    );
  }
}

/// The current account's, null until loaded.
final insightDataProvider = Provider.autoDispose<InsightData?>((ref) {
  final account = ref.watch(currentAccountProvider);
  if (account == null) return null;
  final salaryDay = ref.watch(salaryDayProvider);
  final money = ref.watch(buyMoneyProvider(account.id));
  final rows = ref.watch(allTransactionsProvider).value;
  final categories = ref.watch(categoriesProvider).value;
  final budgets = ref.watch(budgetAmountsProvider).value;
  final salaries = ref.watch(salaryAmountsProvider).value;
  final transfers = ref.watch(everyTransferProvider).value;
  final trades = ref.watch(everyTradeProvider).value;
  final bills = ref.watch(billsProvider);
  final events = ref.watch(eventListProvider).value;
  final wishes = ref.watch(wishesProvider).value;
  final hidden = ref.watch(hiddenInsightsProvider).value;
  final investMonthly = ref.watch(investMonthlyProvider);
  if (!salaryDay.hasValue ||
      money == null ||
      rows == null ||
      categories == null ||
      budgets == null ||
      salaries == null ||
      transfers == null ||
      trades == null ||
      bills == null ||
      events == null ||
      wishes == null ||
      hidden == null ||
      !investMonthly.hasValue) {
    return null;
  }
  return InsightData(
    account: account,
    salaryDay: salaryDay.value,
    today: ref.watch(nowProvider),
    rows: rows,
    categories: categories,
    budgets: budgets,
    salaries: salaries,
    transfers: transfers,
    trades: trades,
    bills: bills,
    events: events,
    wishes: wishes,
    hidden: hidden,
    investMonthly: investMonthly.value,
    safe: money.safe?.safe,
  );
});

/// The current period when Paisa is first opened in it, null when it has been
/// or while a sheet is up. [review] is the one to show then: none when Paisa
/// did not know the period before, or nothing was entered in it.
final newPeriodProvider = Provider<({String key, String? review})?>((ref) {
  final salaryDay = ref.watch(salaryDayProvider);
  final seen = ref.watch(_seenPeriodProvider);
  final rows = ref.watch(allTransactionsProvider).value;
  if (!salaryDay.hasValue ||
      !seen.hasValue ||
      rows == null ||
      ref.watch(transactionSheetOpenProvider) ||
      ref.watch(buySheetOpenProvider)) {
    return null;
  }
  final key = Period.containing(ref.watch(nowProvider), salaryDay.value).key;
  if (key == seen.value) return null;
  final last = Period.forMonthKey(MonthKey.shift(key, -1), salaryDay.value);
  // Another salary day can also bring back an earlier period.
  final isLater = seen.value != null && key.compareTo(seen.value!) > 0;
  return (
    key: key,
    review: isLater && rows.any((r) => last.contains(r.occurredAt))
        ? last.key
        : null,
  );
});

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/glass.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../data/database.dart';
import '../../data/insights.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/insights.dart';
import '../../domain/models.dart';
import '../bills/bill_sheet.dart';
import '../budgets/category_picker.dart';
import '../budgets/limit_sheet.dart';
import '../dashboards/day_sheet.dart';
import '../goals/goal_sheet.dart';
import '../investments/holding_edit_sheet.dart';
import '../investments/holding_entry_sheet.dart';
import '../investments/holdings_screen.dart';
import '../settings/account_edit_sheet.dart';
import '../transfers/transfer_sheet.dart';

/// An insight in words: what stands out, the sum behind it, and what can be
/// done. [action] is null when there is nothing to open.
typedef InsightWords = ({
  Widget icon,
  String title,
  String sum,
  String? tip,
  String? action,
});

/// To a whole rupee, for a figure that is an average or an estimate.
String _about(int paise) => 'about ${Money.short((paise + 50) ~/ 100 * 100)}';

/// Where the money of a [InsightKind.saveMore] can go: the goal closest to its
/// target that still takes a larger plan, else a savings account.
({GoalFigures? goal, Account? savings}) _saveTo(
  int account,
  List<GoalFigures>? everyGoal,
  List<Account>? accounts,
) {
  final goals = [
    for (final g in everyGoal ?? const <GoalFigures>[])
      if (g.goal.fromAccountId == account &&
          !g.goal.isArchived &&
          g.plan.lacks > g.plan.planned)
        g,
  ];
  return (
    goal: goals.isEmpty
        ? null
        : goals.reduce((a, b) => b.plan.percent > a.plan.percent ? b : a),
    savings: accounts
        ?.where((a) => a.kind == AccountKind.savings && !a.isArchived)
        .firstOrNull,
  );
}

/// [insight] is about [period], which is over when [past]. Null when what it is
/// about is gone.
InsightWords? insightWords(
  WidgetRef ref,
  InsightData data,
  Insight insight, {
  required Period period,
  bool past = false,
}) {
  final Insight(:paise, :against, :soFar, :todo) = insight;
  final last = Period.shortDate(
    DateTime(period.end.year, period.end.month, period.end.day - 1),
  );
  final category = data.categories
      .where((c) => c.id == insight.subject)
      .firstOrNull;
  final byNow = past ? '' : ' by day ${period.dayNumber(data.today)}';
  final usual =
      '${Money.short(paise)}$byNow, usually '
      '${against < 100 ? 'nothing' : _about(against)}.';
  switch (insight.kind) {
    case InsightKind.limit:
      if (category == null) return null;
      final over = soFar > against;
      return (
        icon: CategoryAvatar(category),
        title: over
            ? '${category.name} ${past ? 'went' : 'is'} over its limit'
            : '${category.name} may pass its limit',
        sum: past || over
            ? '${Money.short(soFar)} spent, ${Money.short(soFar - against)} '
                  'more than its limit of ${Money.short(against)}.'
            : '${Money.short(soFar)} so far. At this pace it is '
                  '${_about(paise)} by $last, and the limit is '
                  '${Money.short(against)}.',
        tip: past || over
            ? null
            : todo > 0
            ? 'Keep it under ${Money.short(todo)} a day.'
            : 'After bills, nothing is left of it until $last.',
        action: 'See the limit',
      );
    case InsightKind.aboveUsual:
      if (category == null) return null;
      return (
        icon: CategoryAvatar(category),
        title: '${category.name} ${past ? 'was' : 'is'} above usual',
        sum: usual,
        tip: null,
        action: 'See its expenses',
      );
    case InsightKind.billUp:
      final bill = data.bills
          .where((b) => b.bill.id == insight.subject)
          .firstOrNull
          ?.bill;
      if (bill == null) return null;
      return (
        icon: RingAvatar(bill.emoji, null),
        title: '${bill.name} went up',
        sum:
            '${Money.short(paise)}, ${Money.short(paise - against)} more than '
            'the ${Money.short(against)} before.',
        tip: 'Paisa still sets aside ${Money.short(bill.amountPaise)} for it.',
        action: 'Change the bill',
      );
    case InsightKind.smallOnes:
      return (
        icon: const RingAvatar('🪙', null),
        title: '${insight.rows.length} small expenses add up',
        sum: 'Each under ₹300. $usual',
        tip: null,
        action: 'See them',
      );
    case InsightKind.saveMore:
      final to = _saveTo(
        data.account.id,
        ref.watch(goalsProvider),
        ref.watch(accountsProvider).value,
      );
      return (
        icon: const RingAvatar('💰', null),
        title: 'You could save ${Money.short(todo)} more a month',
        sum:
            'At least ${Money.short(paise)} was left in each of the last three '
            'months. This is half of it.',
        tip: null,
        action: switch (to) {
          (goal: final goal?, savings: _) => 'Plan more for ${goal.goal.name}',
          (goal: _, savings: final account?) => 'Transfer to ${account.name}',
          _ => 'Add a savings account',
        },
      );
    case InsightKind.investing:
      return (
        icon: const RingAvatar('📈', null),
        title: '${Money.short(todo)} left to invest',
        sum:
            '${Money.short(paise)} of the ${Money.short(against)} you set for '
            'a month. The rest fits in what is safe to spend.',
        tip: null,
        action: 'Add an investment',
      );
    case InsightKind.wellDone:
      if (category == null) return null;
      return (
        icon: CategoryAvatar(category),
        title: 'Well done: ${category.name} is below usual',
        sum: usual,
        tip: null,
        action: null,
      );
  }
}

/// Opens what [insight] offers. [context] and [ref] are the page's, as the
/// insight itself can be gone by the time a sheet closes.
Future<void> actOnInsight(
  BuildContext context,
  WidgetRef ref,
  InsightData data,
  Insight insight,
) async {
  switch (insight.kind) {
    case InsightKind.limit:
      await editCategoryLimit(
        context,
        ref,
        data.categories.firstWhere((c) => c.id == insight.subject),
        inMonth: data.period.key,
      );
    case InsightKind.aboveUsual || InsightKind.smallOnes:
      await showExpensesSheet(
        context,
        title: insight.kind == InsightKind.smallOnes
            ? 'Small expenses'
            : data.categories.firstWhere((c) => c.id == insight.subject).name,
        where: (r) => insight.rows.contains(r.id),
        dated: true,
      );
    case InsightKind.billUp:
      await showBillSheet(
        context,
        account: data.account.id,
        existing: data.bills.firstWhere((b) => b.bill.id == insight.subject),
        amount: insight.paise,
      );
    case InsightKind.saveMore:
      final to = _saveTo(
        data.account.id,
        ref.read(goalsProvider),
        ref.read(accountsProvider).value,
      );
      if (to.goal case final goal?) {
        await editGoal(
          context,
          ref,
          goal,
          planned: min(goal.plan.planned + insight.todo, goal.plan.lacks),
        );
      } else if (to.savings case final savings?) {
        await openTransferSheet(
          context,
          ref,
          from: data.account.id,
          to: savings.id,
          amount: insight.todo,
        );
      } else {
        await showAccountSheet(context);
      }
    case InsightKind.investing:
      await _addInvestment(context, ref);
    case InsightKind.wellDone:
      break;
  }
}

/// A purchase of one of the holdings, or of a new one. The user picks, and
/// types the amount.
Future<void> _addInvestment(BuildContext context, WidgetRef ref) async {
  final picked = await showAppSheet<({HoldingFigures? holding})>(
    context,
    useSafeArea: true,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          children: [
            // Watched here, as only the Accounts tab loads them otherwise.
            Consumer(
              builder: (_, ref, _) => Column(
                children: [
                  for (final h
                      in ref.watch(holdingsProvider) ??
                          const <HoldingFigures>[])
                    ListTile(
                      leading: RingAvatar(
                        holdingKinds[h.holding.kind]!.emoji,
                        holdingKinds[h.holding.kind]!.color,
                      ),
                      title: Text(
                        h.holding.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.of(sheet).pop((holding: h)),
                    ),
                ],
              ),
            ),
            AddRow(
              'New investment',
              onTap: () => Navigator.of(sheet).pop((holding: null)),
            ),
          ],
        ),
      ),
    ),
  );
  if (picked == null || !context.mounted) return;
  if (picked.holding case final holding?) {
    await openHoldingEntry(context, ref, holding, EntryKind.buy);
  } else {
    await showHoldingSheet(context);
  }
}

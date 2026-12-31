import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/amount_dialog.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/budget.dart';
import '../../domain/buy_check.dart';
import '../../domain/models.dart';
import '../budgets/category_picker.dart';
import '../goals/goal_sheet.dart';
import '../transfers/transfer_sheet.dart';
import 'buy_sheet.dart';

Future<void> openWaitingList(BuildContext context, int account) => Navigator.of(
  context,
  rootNavigator: true,
).push(MaterialPageRoute<void>(builder: (_) => WaitingListScreen(account)));

/// What [accountId]'s user is thinking of buying, and what they decided against
/// (SPEC 5.31). None of it is in any total.
class WaitingListScreen extends ConsumerWidget {
  const WaitingListScreen(this.accountId, {super.key});

  final int accountId;

  Future<void> _editSleepFrom(
    BuildContext context,
    WidgetRef ref,
    int from,
  ) async {
    final result = await showAmountDialog(
      context,
      title: 'Sleep on wants from',
      fields: [
        (
          label: 'Price',
          initial: from,
          helper:
              'Paisa says to sleep a night on anything you want, not need, at '
              'this price or more. Blank is ${Money.short(defaultSleepFrom)}.',
        ),
      ],
    );
    if (result == null) return;
    await ref
        .read(databaseProvider)
        .setSetting(sleepFromKey, result.single?.toString());
  }

  /// Opens a transfer of what [wish] would have cost.
  Future<void> _moveToGoal(
    BuildContext context,
    WidgetRef ref,
    Wish wish,
    List<GoalFigures> goals,
  ) async {
    final id = goals.length == 1
        ? goals.single.goal.id
        : (await showGoalPicker(context, goals: goals))?.id;
    if (id == null || !context.mounted) return;
    await openTransferSheet(
      context,
      ref,
      from: accountId,
      to: goals.firstWhere((g) => g.goal.id == id).goal.accountId,
      amount: wish.pricePaise,
      goal: id,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(wishesProvider).value;
    final accounts = ref.watch(accountsProvider).value ?? const <Account>[];
    final account = accounts.where((a) => a.id == accountId).firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          accounts.length > 1 && account != null
              ? 'Waiting list, ${account.name}'
              : 'Waiting list',
        ),
        actions: [
          IconButton(
            tooltip: 'Check something',
            icon: const Icon(Icons.add),
            onPressed: () => openBuyCheck(context, ref, account: accountId),
          ),
        ],
      ),
      body: all == null
          ? const Center(child: CircularProgressIndicator())
          : _list(context, ref, [
              for (final w in all)
                if (w.accountId == accountId) w,
            ]),
    );
  }

  Widget _list(BuildContext context, WidgetRef ref, List<Wish> wishes) {
    final today = ref.watch(nowProvider);
    final from = ref.watch(sleepFromProvider).value ?? defaultSleepFrom;
    final caption = Theme.of(context).textTheme.bodySmall;
    final waiting = wishes.where((w) => w.state == WishState.waiting);
    final skipped = [
      for (final w in wishes)
        if (w.state == WishState.skipped) w,
    ];
    final later = waiting.where((w) => !w.isDue(today)).toList()
      // Those with no day yet come first, as they wait for the user.
      ..sort(
        (a, b) => (a.askOn ?? a.createdAt).compareTo(b.askOn ?? b.createdAt),
      );
    final goals = [
      for (final g in ref.watch(goalsProvider) ?? const <GoalFigures>[])
        if (!g.goal.isArchived && g.goal.accountId != accountId) g,
    ];
    Widget row(Wish w) => ListTile(
      leading: RingAvatar(w.emoji, null),
      title: NameAndAmounts(
        name: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(w.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(
              w.state == WishState.skipped
                  ? 'Skipped ${Period.shortDate(w.decidedAt ?? w.createdAt)}'
                  : w.askOn == null
                  ? 'Not checked yet'
                  : w.isDue(today)
                  ? 'Since ${Period.shortDate(w.askOn!)}'
                  : 'Asks again on ${Period.shortDate(w.askOn!)}',
              style: caption,
            ),
          ],
        ),
        amounts: w.pricePaise == 0
            ? Text('No price', style: caption)
            : Text(Money.short(w.pricePaise)),
      ),
      onTap: () => openBuyCheck(context, ref, account: accountId, wish: w),
    );
    // The money not spent on a skipped one can go to a goal.
    Widget tile(Wish w) =>
        w.state != WishState.skipped || w.pricePaise == 0 || goals.isEmpty
        ? row(w)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              row(w),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: TextButton.icon(
                  icon: const Icon(Icons.savings_outlined, size: 18),
                  label: const Text('Move to goal'),
                  onPressed: () => _moveToGoal(context, ref, w, goals),
                ),
              ),
            ],
          );
    return ListView(
      padding: EdgeInsets.only(
        top: 8,
        bottom: MediaQuery.paddingOf(context).bottom + 32,
      ),
      children: [
        if (skipped.isNotEmpty) ...[
          Text(
            'Decided not to buy',
            textAlign: TextAlign.center,
            style: caption,
          ),
          Center(child: HeroAmount(sumPaise(skipped.map((w) => w.pricePaise)))),
        ],
        if (wishes.every((w) => w.state == WishState.bought))
          Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              spacing: 24,
              children: [
                const Text(
                  'Tempted by something? Check it against your money first, '
                  'then buy it, skip it, or have Paisa ask you again later.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 15),
                ),
                FilledButton(
                  onPressed: () =>
                      openBuyCheck(context, ref, account: accountId),
                  child: const Text('Check something'),
                ),
              ],
            ),
          ),
        for (final (title, list) in [
          ('Time to decide', waiting.where((w) => w.isDue(today)).toList()),
          ('Waiting', later),
          ('Skipped', skipped),
        ])
          if (list.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 24, 32, 8),
              child: Text(title, style: caption),
            ),
            GroupedCard(children: [for (final w in list) tile(w)]),
          ],
        const SizedBox(height: 24),
        GroupedCard(
          children: [
            ListTile(
              title: const Text('Sleep on wants from'),
              trailing: Text(Money.short(from), style: caption),
              onTap: () => _editSleepFrom(context, ref, from),
            ),
          ],
        ),
      ],
    );
  }
}

/// The way in from Budget and the Plan page, to [account]'s waiting list.
class BuyRow extends ConsumerWidget {
  const BuyRow(this.account, {super.key});

  final int account;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final today = ref.watch(nowProvider);
    final waiting = [
      for (final w in ref.watch(wishesProvider).value ?? const <Wish>[])
        if (w.accountId == account && w.state == WishState.waiting) w,
    ];
    final due = waiting.where((w) => w.isDue(today)).length;
    return GroupedCard(
      children: [
        ListTile(
          leading: const RingAvatar(defaultWishEmoji, null),
          title: const Text('Should I buy it?'),
          subtitle: Text(
            [
              if (due > 0) '$due to decide',
              if (waiting.length > due) '${waiting.length - due} waiting',
              if (waiting.isEmpty) 'Check it against your money first',
            ].join(' · '),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => openWaitingList(context, account),
        ),
      ],
    );
  }
}

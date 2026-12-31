import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/accounts.dart';
import '../../domain/balances.dart';
import '../../domain/budget.dart';
import '../../domain/models.dart';
import '../budgets/category_picker.dart';
import '../goals/goal_sheet.dart';
import '../investments/holdings_screen.dart';
import '../transfers/transfer_sheet.dart';
import 'account_edit_sheet.dart';
import 'savings_screen.dart';

/// The Accounts tab (SPEC 5.20 to 5.22), the only place with every account, the
/// investments and the total they add up to. A tap makes one current, which is what the other
/// tabs show, and opens a savings account's entries. What is left is for the
/// current month, whatever month those tabs are on.
class AccountsScreen extends ConsumerStatefulWidget {
  const AccountsScreen({super.key});

  @override
  ConsumerState<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends ConsumerState<AccountsScreen> {
  // Holds a dropped row in place until the database stream catches up.
  List<int>? _order;

  void _reorder(List<Account> rows, int from, int to) {
    HapticFeedback.selectionClick();
    final ids = [for (final a in rows) a.id];
    final id = ids.removeAt(from);
    ids.insert(to, id);
    setState(() => _order = ids);
    ref.read(databaseProvider).reorderAccounts(ids);
  }

  @override
  Widget build(BuildContext context) {
    final month = Period.containing(
      DateTime.now(),
      ref.watch(salaryDayProvider).value,
    ).key;
    return Scaffold(
      appBar: tabAppBar(title: const Text('Accounts')),
      floatingActionButton: const AddFab(),
      body: switch ((
        ref.watch(accountsProvider),
        ref.watch(everyAccountMonthProvider(month)),
      )) {
        (AsyncError(:final error), _) || (_, AsyncError(:final error)) =>
          Center(child: Text('Could not load accounts: $error')),
        (AsyncData(value: final accounts), AsyncData(value: final rows)) =>
          _list(month, accounts, rows),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }

  Widget _list(String month, List<Account> all, List<TransactionRow> rows) {
    final accounts = [
      for (final a in all)
        if (!a.isArchived) a,
    ];
    if (_order case final order?) {
      int rank(Account a) {
        final i = order.indexOf(a.id);
        return i < 0 ? order.length : i;
      }

      accounts.sort((a, b) => rank(a).compareTo(rank(b)));
    }
    final archived = all.where((a) => a.isArchived);
    final salaries = ref.watch(everySalaryProvider).value ?? const {};
    final current = ref.watch(currentAccountProvider);
    final period = Period.forMonthKey(
      month,
      ref.watch(salaryDayProvider).value,
    );
    final transfers = transfersIn(
      ref.watch(everyTransferProvider).value ?? const [],
      period,
    );
    final ledgers = {
      for (final a in all)
        if (a.kind == AccountKind.savings)
          a.id: ref.watch(ledgerProvider(a.id)),
    };
    final trades = tradesIn(
      ref.watch(everyTradeProvider).value ?? const [],
      period,
    );
    final holdings = ref.watch(holdingsProvider);
    final goals = ref.watch(goalsProvider);
    // A total of only some of it would jump as the rest loads.
    if (ledgers.values.contains(null) || holdings == null || goals == null) {
      return const Center(child: CircularProgressIndicator());
    }
    int spentIn(Account a) => sumPaise(spendOf(rowsOf(rows, a.id)).values);
    int? figure(Account a) => a.kind == AccountKind.savings
        ? ledgers[a.id]!.balance
        : leftThisMonth(
            resolveAmount(salaryOf(a, salaries), month),
            spentIn(a),
            movedTotals(transfers, trades, a.id),
          );
    Widget tile(Account a) {
      final paise = figure(a);
      final savings = a.kind == AccountKind.savings;
      return _AccountTile(
        account: a,
        current: all.length < 2 ? null : a.id == current?.id,
        paise: paise ?? (savings ? null : spentIn(a)),
        caption: savings
            ? ledgers[a.id]!.bank != null
                  ? 'bank differs'
                  : paise == null
                  ? 'set balance'
                  : 'balance'
            : paise == null
            ? 'spent this month'
            : 'left this month',
      );
    }

    // The goals kept in [a], and whether they come to more than it holds.
    List<Widget> goalLines(Account a) {
      final kept = goalsIn(goals, a.id);
      final balance = ledgers[a.id]?.balance;
      final over = balance == null
          ? 0
          : sumPaise(kept.map((g) => max(0, g.plan.saved))) - balance;
      return [
        for (final g in kept) GoalTile(g, nested: true),
        if (kept.isNotEmpty && over > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 0, 16, 12),
            child: Text(
              'These goals add up to ${Money.format(over)} more than the '
              'balance.',
              style: TextStyle(fontSize: 13, color: context.palette.debit),
            ),
          ),
      ];
    }

    final defaultId = ref.watch(defaultAccountIdProvider).value;
    final fallback = accounts.where((a) => a.id == defaultId).firstOrNull;
    final caption = Theme.of(context).textTheme.bodySmall;
    final total = CombinedTotal([
      for (final a in all)
        (
          name: a.name,
          kind: a.kind,
          isArchived: a.isArchived,
          paise: figure(a),
        ),
    ], holdings: sumOf(holdings));
    return ListView(
      padding: listClearance(context).copyWith(top: 8),
      children: [
        _Total(total),
        if (accounts.length > 1)
          Center(
            child: ActionChip(
              avatar: const Icon(Icons.sync_alt, size: 18),
              label: const Text('Transfer'),
              onPressed: () => openTransferSheet(
                context,
                ref,
                from: accounts.first.id,
                to: accounts[1].id,
              ),
            ),
          ),
        // Told apart only once there is something to tell them apart from.
        if (holdings.isEmpty)
          const SizedBox(height: 16)
        else
          SectionHeader('Accounts', switch ((total.savings, total.left)) {
            (null, null) => null,
            (final savings, final left) => sumPaise([?savings, ?left]),
          }),
        Card(
          margin: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            children: [
              ReorderableListView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                // long-press anywhere on a row
                buildDefaultDragHandles: accounts.length > 1,
                onReorderItem: (from, to) => _reorder(accounts, from, to),
                children: [
                  for (final (i, a) in accounts.indexed)
                    Column(
                      key: ValueKey(a.id),
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (i > 0) const Divider(),
                        tile(a),
                        ...goalLines(a),
                      ],
                    ),
                ],
              ),
              const Divider(),
              AddRow('Add account', onTap: () => showAccountSheet(context)),
            ],
          ),
        ),
        if (accounts.length > 1 && fallback != null && current != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
            child: Text(
              'Tap an account to see it on the other tabs, now '
              '${current.name}. Quick adds, the widget and bank messages that '
              'match no account use ${fallback.name}. Hold and drag to '
              'reorder.',
              style: caption,
            ),
          ),
        InvestmentsSection(holdings),
        if (archived.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
            child: Text('Archived', style: caption),
          ),
          GroupedCard(children: [for (final a in archived) tile(a)]),
        ],
      ],
    );
  }
}

/// Everything the accounts and investments come to, what it is made of and what it leaves out.
class _Total extends StatelessWidget {
  const _Total(this.sum);

  final CombinedTotal sum;

  @override
  Widget build(BuildContext context) {
    final caption = Theme.of(context).textTheme.bodySmall;
    final CombinedTotal(:total, :savings, :left, :investments, :leftOut) = sum;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Column(
        spacing: 2,
        children: [
          Text('Total balance', style: caption),
          if (total != null)
            HeroAmount(total)
          else
            Text('—', style: Theme.of(context).textTheme.displayLarge),
          if (total != null)
            Text(
              [
                if (savings != null) '${Money.format(savings)} in savings',
                if (left != null) '${Money.format(left)} left this month',
                if (investments != null)
                  '${Money.format(investments)} in investments',
              ].join(' + '),
              key: const Key('total-parts'),
              textAlign: TextAlign.center,
              style: caption,
            ),
          if (leftOut.isNotEmpty)
            Text(
              'Not counted: ${leftOut.join(', ')}',
              key: const Key('total-left-out'),
              textAlign: TextAlign.center,
              style: caption,
            ),
        ],
      ),
    );
  }
}

class _AccountTile extends ConsumerWidget {
  const _AccountTile({
    required this.account,
    required this.current,
    required this.paise,
    required this.caption,
  });

  final Account account;

  /// Whether the other tabs show it; null with nothing to choose between.
  final bool? current;

  /// Null for a savings account whose balance is not known.
  final int? paise;
  final String caption;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = this.current;
    final savings = account.kind == AccountKind.savings;
    void edit() => showAccountSheet(context, existing: account);
    final small = Theme.of(context).textTheme.bodySmall;
    final name = Text(
      account.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
    );
    final detail = Text(
      accountDetail(account.kind, account.last4),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: small,
    );
    final paise = this.paise;
    final amount = Text(
      paise == null ? '—' : Money.format(paise),
      style: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: (paise ?? 0) < 0
            ? context.palette.debit
            : context.palette.textPrimary,
      ),
    );
    final when = Text(caption, style: small);
    return ListTile(
      // Tight, so a name has room beside its amount and the pencil.
      contentPadding: const EdgeInsets.only(left: 16, right: 4),
      horizontalTitleGap: 8,
      selected: current ?? false,
      selectedColor: context.palette.textPrimary,
      selectedTileColor: context.palette.surfaceRaised,
      leading: Stack(
        clipBehavior: Clip.none,
        children: [
          RingAvatar(account.emoji, account.color),
          if (current ?? false)
            Positioned(
              right: -4,
              bottom: -4,
              child: Icon(
                Icons.check_circle,
                size: 20,
                color: context.palette.textPrimary,
                semanticLabel: 'Shown on the other tabs',
              ),
            ),
        ],
      ),
      trailing: IconButton(
        constraints: const BoxConstraints.tightFor(width: 44, height: 48),
        padding: EdgeInsets.zero,
        tooltip: 'Edit ${account.name}',
        icon: Icon(
          Icons.edit_outlined,
          size: 20,
          color: context.palette.textSecondary,
        ),
        onPressed: edit,
      ),
      title: PairedLines(lines: [name, detail], figures: [amount, when]),
      onTap: current == null && !savings
          ? edit
          : () {
              HapticFeedback.selectionClick();
              ref.read(databaseProvider).setCurrentAccount(account.id);
              if (!savings) return;
              // Over the tab bar, as a page of its own.
              Navigator.of(context, rootNavigator: true).push(
                MaterialPageRoute<void>(
                  builder: (_) => SavingsScreen(account.id),
                ),
              );
            },
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../domain/accounts.dart';
import '../../domain/budget.dart';
import '../budgets/category_picker.dart';
import 'account_edit_sheet.dart';

/// The Accounts tab (SPEC 5.20), the only place with every account. A tap makes
/// one current, which is what the other tabs show. Its figures are for the
/// current month, whatever month those are on.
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
    Widget tile(Account a) {
      final salary = resolveAmount(salaryOf(a, salaries), month);
      final spent = sumPaise(spendOf(rowsOf(rows, a.id)).values);
      return _AccountTile(
        account: a,
        current: all.length < 2 ? null : a.id == current?.id,
        paise: salary == null ? spent : salary - spent,
        caption: salary == null ? 'spent this month' : 'left this month',
      );
    }

    final defaultId = ref.watch(defaultAccountIdProvider).value;
    final fallback = accounts.where((a) => a.id == defaultId).firstOrNull;
    final caption = Theme.of(context).textTheme.bodySmall;
    return ListView(
      padding: listClearance(context).copyWith(top: 8),
      children: [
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
                      children: [if (i > 0) const Divider(), tile(a)],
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
  final int paise;
  final String caption;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = this.current;
    void edit() => showAccountSheet(context, existing: account);
    final small = Theme.of(context).textTheme.bodySmall;
    final name = Text(
      account.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final detail = Text(
      accountDetail(account.kind, account.last4),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: small,
    );
    final amount = Text(
      Money.format(paise),
      style: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: paise < 0 ? context.palette.debit : context.palette.textPrimary,
      ),
    );
    final when = Text(caption, style: small);
    return ListTile(
      // Tight, so a name has room beside its amount and the pencil.
      contentPadding: const EdgeInsets.only(left: 16, right: 4),
      horizontalTitleGap: 12,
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
      // Paired by line, as the caption is wider than most amounts and would take
      // that width from the name.
      title: largeText(context)
          ? NameAndAmounts(
              name: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [name, detail],
              ),
              amounts: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                spacing: 2,
                children: [amount, when],
              ),
            )
          : Column(
              spacing: 2,
              children: [
                Row(
                  spacing: 8,
                  children: [
                    Expanded(child: name),
                    amount,
                  ],
                ),
                Row(
                  spacing: 8,
                  children: [
                    Expanded(child: detail),
                    when,
                  ],
                ),
              ],
            ),
      onTap: current == null
          ? edit
          : () {
              HapticFeedback.selectionClick();
              ref.read(databaseProvider).setCurrentAccount(account.id);
            },
    );
  }
}

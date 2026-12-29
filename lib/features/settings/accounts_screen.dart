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
import '../../domain/models.dart';
import '../budgets/category_picker.dart';
import 'account_edit_sheet.dart';

/// The Accounts tab (SPEC 5.20). Its figures are for the current month, whatever
/// month the other tabs are on.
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
        ref.watch(transactionsProvider(month)),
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
    final salary = resolveAmount(
      ref.watch(salaryAmountsProvider).value ?? const {},
      month,
    );
    int spentOf(Iterable<TransactionRow> rows) =>
        sumPaise(spendOf(rows.toList()).values);
    final left = salary == null
        ? null
        : salary - spentOf(salaryRows(rows, all));
    // The salary is one figure for all of them (SPEC 5.20), so each shows the
    // same amount, and must not look like it has that much to itself.
    final shared =
        accounts.where((a) => a.kind == AccountKind.salary).length > 1;
    Widget tile(Account a) {
      final showLeft = a.kind == AccountKind.salary && left != null;
      return _AccountTile(
        account: a,
        paise: showLeft
            ? left
            : spentOf(rows.where((r) => r.accountId == a.id)),
        caption: !showLeft
            ? 'spent this month'
            : shared
            ? 'left, shared'
            : 'left this month',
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
        if (accounts.length > 1 && fallback != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
            child: Text(
              'New entries, and bank messages that match no account, go to '
              '${fallback.name}. Hold and drag to reorder.',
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

class _AccountTile extends StatelessWidget {
  const _AccountTile({
    required this.account,
    required this.paise,
    required this.caption,
  });

  final Account account;
  final int paise;
  final String caption;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return ListTile(
      leading: RingAvatar(account.emoji, account.color),
      title: NameAndAmounts(
        name: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 2,
          children: [
            Text(account.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(
              accountDetail(account.kind, account.last4),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: small,
            ),
          ],
        ),
        amounts: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          spacing: 2,
          children: [
            Text(
              Money.format(paise),
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w500,
                color: paise < 0
                    ? context.palette.debit
                    : context.palette.textPrimary,
              ),
            ),
            Text(caption, style: small),
          ],
        ),
      ),
      onTap: () => showAccountSheet(context, existing: account),
    );
  }
}

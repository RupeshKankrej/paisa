import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/amount_dialog.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../expenses/entries.dart';
import '../expenses/expenses_screen.dart';
import '../expenses/transaction_sheet.dart';
import '../investments/holding_entry_sheet.dart';
import '../transfers/transfer_sheet.dart';

/// Set balance (SPEC 5.21): a new starting point from now on.
Future<void> askForBalance(
  BuildContext context,
  WidgetRef ref,
  Ledger ledger,
) async {
  final now = ledger.balance;
  final result = await showAmountDialog(
    context,
    title: 'Set balance',
    fields: [
      (
        label: 'Balance today',
        initial: null,
        helper: now == null
            ? 'What ${ledger.account.name} holds now. Entries up to now are '
                  'already in it.'
            : 'Paisa has ${Money.format(now)}. Entries up to now are already '
                  'in the new figure.',
      ),
    ],
  );
  if (result?.single case final paise?) {
    await ref
        .read(databaseProvider)
        .setBalance(ledger.account.id, paise, DateTime.now());
  }
}

/// A savings account's balance and every entry with the balance after it.
class SavingsScreen extends ConsumerStatefulWidget {
  const SavingsScreen(this.accountId, {super.key});

  final int accountId;

  @override
  ConsumerState<SavingsScreen> createState() => _SavingsScreenState();
}

class _SavingsScreenState extends ConsumerState<SavingsScreen>
    with EntryDeletion {
  /// Into this account, as the sketch has it, from the first other one.
  void _transfer(List<Account> others) => openTransferSheet(
    context,
    ref,
    from: others.first.id,
    to: widget.accountId,
  );

  @override
  Widget build(BuildContext context) {
    final ledger = ref.watch(ledgerProvider(widget.accountId));
    return ScaffoldMessenger(
      key: messenger,
      child: Scaffold(
        appBar: AppBar(title: Text(ledger?.account.name ?? '')),
        body: ledger == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.paddingOf(context).bottom + 32,
                ),
                children: [..._header(ledger), ..._entries(ledger)],
              ),
      ),
    );
  }

  List<Widget> _header(Ledger ledger) {
    final balance = ledger.balance;
    final bank = ledger.bank;
    final others = [
      for (final a in ref.watch(accountsProvider).value ?? const <Account>[])
        if (a.id != widget.accountId && !a.isArchived) a,
    ];
    final caption = Theme.of(context).textTheme.bodySmall;
    return [
      const SizedBox(height: 8),
      Text('Balance today', textAlign: TextAlign.center, style: caption),
      if (balance != null)
        Center(child: HeroAmount(balance))
      else
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 8, 32, 8),
          child: Text(
            'Not known yet. Set what this account holds today, and Paisa '
            'keeps it up to date from there.',
            textAlign: TextAlign.center,
            style: TextStyle(color: context.palette.textPrimary, fontSize: 15),
          ),
        ),
      const SizedBox(height: 8),
      Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        children: [
          if (others.isNotEmpty)
            ActionChip(
              avatar: const Icon(Icons.sync_alt, size: 18),
              label: const Text('Transfer'),
              onPressed: () => _transfer(others),
            ),
          ActionChip(
            avatar: const Icon(Icons.tune, size: 18),
            label: const Text('Set balance'),
            onPressed: () => askForBalance(context, ref, ledger),
          ),
        ],
      ),
      if (bank != null)
        Card(
          margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                Text(
                  'Your bank said ${Money.format(bank.stated)} in its message '
                  'of ${Period.shortDate(bank.at)}. '
                  '${bank.computed == null ? 'Paisa has no balance yet.' : 'Paisa had ${Money.format(bank.computed!)} then.'}',
                  style: const TextStyle(fontSize: 15),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(44),
                  ),
                  onPressed: () {
                    HapticFeedback.mediumImpact();
                    ref
                        .read(databaseProvider)
                        .setBalance(widget.accountId, bank.stated, bank.at);
                  },
                  child: const Text("Use the bank's balance"),
                ),
              ],
            ),
          ),
        ),
    ];
  }

  List<Widget> _entries(Ledger ledger) {
    final entries = [
      for (final e in ledger.entries)
        if (!isDismissed(e.entry)) e,
    ];
    if (entries.isEmpty) {
      return const [
        Padding(
          padding: EdgeInsets.all(48),
          child: Text('No entries yet', textAlign: TextAlign.center),
        ),
      ];
    }
    final categories = {
      for (final c in ref.watch(categoriesProvider).value ?? const <Category>[])
        c.id: c,
    };
    final first = ledger.entries.lastWhere(
      (e) => e.entry is BalancePoint,
      orElse: () => ledger.entries.last,
    );
    return dayCards(
      context,
      entries,
      at: (e) => e.at,
      keyOf: (e) => entryKey(e.entry),
      tile: (line) {
        final entry = line.entry;
        void delete() => deleteEntry(entry);
        final under = switch (line.balance) {
          null => null, // before the first balance, so not known
          final paise => Money.short(paise),
        };
        return SwipeToDelete(
          key: ValueKey(entryKey(entry)),
          onDismissed: delete,
          child: switch (entry) {
            final TransactionRow r => TransactionTile(
              row: r,
              category: categories[r.categoryId],
              under: under,
              onTap: () => openTransactionSheet(context, ref, r, delete),
              onLongPress: () => openTransactionSheet(context, ref, r, delete),
            ),
            final Transfer t => TransferTile(
              t,
              account: widget.accountId,
              under: under,
              onTap: () => openTransferSheet(
                context,
                ref,
                existing: t,
                onDelete: delete,
              ),
            ),
            final Trade t => TradeTile(
              t,
              under: under,
              onTap: () => openTradeSheet(context, ref, t, delete),
            ),
            _ => NeutralTile(
              emoji: '🏁',
              title: entry == first.entry ? 'Starting balance' : 'Balance set',
              detail: 'Counted from here',
              amount: Money.short(line.balance!),
            ),
          },
        );
      },
    );
  }
}

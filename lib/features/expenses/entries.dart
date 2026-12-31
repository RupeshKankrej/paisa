import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/theme/motion.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/models.dart';
import '../../domain/parser/parser.dart';
import 'expenses_screen.dart';

/// Tells entries of different kinds with one id apart.
Object entryKey(Object entry) => switch (entry) {
  final TransactionRow r => ('row', r.id),
  final Transfer t => ('transfer', t.id),
  final BalancePoint p => ('point', p.id),
  final Trade t => ('trade', t.id),
  final HoldingPrice p => ('price', p.id),
  final Holding h => ('holding', h.id),
  _ => throw ArgumentError.value(entry),
};

extension BankMessage on TransactionRow {
  /// What the bank wrote, as it can be read: an email can come with its tags.
  String? get messageText =>
      rawText == null || source != TransactionSource.email
      ? rawText
      : messageWords(rawText!);

  String get messageLabel => switch (source) {
    TransactionSource.sms => 'from SMS',
    TransactionSource.email => 'from email',
    // Shared, or joined to an entry typed in by hand.
    TransactionSource.share || TransactionSource.manual => 'from the bank',
  };
}

/// Swipe-delete with Undo for a list of anything [entryKey] knows. The page wraps itself in a ScaffoldMessenger with [messenger].
mixin EntryDeletion<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  // A dismissed row must leave the tree at once, before the database stream
  // catches up, or Dismissible throws.
  final _dismissed = <Object>{};

  final messenger = GlobalKey<ScaffoldMessengerState>();

  bool isDismissed(Object entry) => _dismissed.contains(entryKey(entry));

  Future<void> deleteEntry(Object entry) async {
    final key = entryKey(entry);
    setState(() => _dismissed.add(key));
    final db = ref.read(databaseProvider);
    final Future<void> Function() undo;
    switch (entry) {
      case final TransactionRow r:
        final payment = await db.deleteTransaction(r.id);
        undo = () => db.restoreTransaction(r, payment);
      case final Transfer t:
        await db.deleteTransfer(t.id);
        undo = () => db.restoreTransfer(t);
      case final BalancePoint p:
        await db.deleteBalancePoint(p.id);
        undo = () => db.restoreBalancePoint(p);
      case final Trade t:
        try {
          await db.deleteTrade(t);
        } on HoldingException catch (e) {
          // It is still there, but the swiped row has to go first.
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted) return;
          setState(() => _dismissed.remove(key));
          return _say(SnackBar(content: Text(e.message)));
        }
        undo = () => db.restoreTrade(t);
      case final HoldingPrice p:
        await db.deletePrice(p.id);
        undo = () => db.restorePrice(p);
      case final Holding h:
        final gone = await db.deleteHolding(h.id);
        undo = () => db.restoreHolding(gone);
      default:
        return;
    }
    if (!mounted) return;
    _say(
      SnackBar(
        content: const Text('Deleted'),
        duration: const Duration(seconds: 5),
        persist: false, // an action otherwise keeps it up indefinitely
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            try {
              await undo();
            } on HoldingException catch (e) {
              // Something entered since rules it out.
              if (mounted) _say(SnackBar(content: Text(e.message)));
              return;
            }
            if (mounted) setState(() => _dismissed.remove(key));
          },
        ),
      ),
    );
  }

  void _say(SnackBar message) => messenger.currentState!
    ..clearSnackBars()
    ..showSnackBar(message);
}

/// [entries], newest first, as one card per day under its date. Meant to be
/// spread into a ListView, so only days near the screen are built.
List<Widget> dayCards<T>(
  BuildContext context,
  List<T> entries, {
  required DateTime Function(T) at,
  required Object Function(T) keyOf,
  required Widget Function(T) tile,
  String Function(List<T>)? total,
}) {
  final days = <List<T>>[];
  for (final entry in entries) {
    if (days.isEmpty || !DateUtils.isSameDay(at(days.last.first), at(entry))) {
      days.add([]);
    }
    days.last.add(entry);
  }
  final caption = Theme.of(context).textTheme.bodySmall;
  var index = 0;
  return [
    for (final day in days) ...[
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Row(
          spacing: 8,
          children: [
            Expanded(child: Text(dayLabel(at(day.first)), style: caption)),
            if (total != null)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * 0.6,
                ),
                child: Text(
                  total(day),
                  textAlign: TextAlign.end,
                  style: caption,
                ),
              ),
          ],
        ),
      ),
      // One list item per row, not per day: building a busy day's whole card
      // as it scrolled in dropped frames on the iPhone 15.
      for (final (i, entry) in day.indexed)
        Card(
          key: ValueKey(keyOf(entry)),
          margin: const EdgeInsets.symmetric(horizontal: 16),
          // Raised in dark, as in reference 01; light's surface is already
          // clear of the page.
          color: Theme.of(context).brightness == Brightness.dark
              ? context.palette.surfaceRaised
              : null,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(
              top: i == 0
                  ? const Radius.circular(AppRadii.dayCard)
                  : Radius.zero,
              bottom: i == day.length - 1
                  ? const Radius.circular(AppRadii.dayCard)
                  : Radius.zero,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (i > 0)
                Divider(
                  color: context.palette.textPrimary.withValues(alpha: 0.06),
                ),
              FadeSlideIn(index: index++, child: tile(entry)),
            ],
          ),
        ),
    ],
  ];
}

/// A row that is neither spending nor income: a transfer or a balance that was
/// set. [under] is a line below the amount.
class NeutralTile extends StatelessWidget {
  const NeutralTile({
    super.key,
    required this.emoji,
    required this.title,
    required this.detail,
    required this.amount,
    this.under,
    this.onTap,
  });

  final String emoji;
  final String title;
  final String detail;
  final String amount;
  final String? under;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
    horizontalTitleGap: 13,
    minTileHeight: 57,
    leading: Container(
      width: 36,
      height: 36,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: context.palette.textPrimary.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(AppRadii.iconTile),
      ),
      child: Text(
        emoji,
        style: const TextStyle(fontSize: 20),
        semanticsLabel: '',
      ),
    ),
    title: NameAndAmounts(
      name: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _text(context),
          ),
          Text(
            detail,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      amounts: AmountOver(Text(amount, style: _text(context)), under: under),
    ),
    onTap: onTap,
  );

  static TextStyle _text(BuildContext context) => TextStyle(
    fontSize: 17,
    fontWeight: FontWeight.w400,
    color: context.palette.textPrimary,
  );
}

/// A row's amount, over a small line such as the balance after it.
class AmountOver extends StatelessWidget {
  const AmountOver(this.amount, {super.key, required this.under});

  final Widget amount;
  final String? under;

  @override
  Widget build(BuildContext context) => under == null
      ? amount
      : Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            amount,
            Text(under!, style: Theme.of(context).textTheme.bodySmall),
          ],
        );
}

/// [account]'s side of a transfer. Neither green nor counted: it is not income.
class TransferTile extends ConsumerWidget {
  const TransferTile(
    this.transfer, {
    super.key,
    required this.account,
    required this.onTap,
    this.under,
  });

  final Transfer transfer;
  final int account;
  final VoidCallback onTap;
  final String? under;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final out = transfer.fromAccount == account;
    final other = out ? transfer.toAccount : transfer.fromAccount;
    final name = (ref.watch(accountsProvider).value ?? const <Account>[])
        .where((a) => a.id == other)
        .firstOrNull
        ?.name;
    final goal = (ref.watch(goalsProvider) ?? const [])
        .where((g) => g.goal.id == transfer.goalId)
        .firstOrNull
        ?.goal
        .name;
    final note = transfer.note?.split('\n').first;
    return NeutralTile(
      emoji: '🔁',
      title: '${out ? 'To' : 'From'} ${name ?? 'another account'}',
      detail: ['Transfer', ?goal, ?note].join(' · '),
      amount: '${out ? '-' : '+'}${Money.short(transfer.amountPaise)}',
      under: under,
      onTap: onTap,
    );
  }
}

/// [trade] as the account that paid for it, or was paid, shows it. Neutral, as
/// a transfer is: money invested is not spent.
class TradeTile extends ConsumerWidget {
  const TradeTile(this.trade, {super.key, required this.onTap, this.under});

  final Trade trade;
  final VoidCallback onTap;
  final String? under;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = ref
        .watch(holdingsProvider)
        ?.where((h) => h.holding.id == trade.holdingId)
        .firstOrNull
        ?.holding
        .name;
    final out = trade.effect < 0;
    return NeutralTile(
      emoji: '📈',
      title: name ?? 'Investment',
      detail: 'Investment · ${out ? 'bought' : 'sold'}',
      amount: '${out ? '-' : '+'}${Money.short(trade.amountPaise)}',
      under: under,
      onTap: onTap,
    );
  }
}

/// What a salary account's transfers and investments did to "left this month",
/// on a line of its own as it is not spending (SPEC 5.21, 5.22). Nothing when
/// there were none.
class MovedLine extends ConsumerWidget {
  const MovedLine(this.month, {super.key});

  final String month;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(currentAccountProvider)?.id;
    final moved = transferTotals(ref.watch(transfersProvider(month)), account);
    final traded = tradeTotals(ref.watch(tradesProvider(month)), account);
    final parts = [
      if (moved.out > 0) '${Money.format(moved.out)} transferred out',
      if (moved.into > 0) '${Money.format(moved.into)} transferred in',
      if (traded.out > 0) '${Money.format(traded.out)} invested',
      if (traded.into > 0) '${Money.format(traded.into)} from investments',
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Text(
        parts.join(' · '),
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
}

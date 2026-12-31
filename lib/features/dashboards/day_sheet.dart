import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../domain/budget.dart';
import '../../domain/models.dart';
import '../expenses/entries.dart';
import '../expenses/expenses_screen.dart';
import '../expenses/transaction_sheet.dart';
import '../../app/glass.dart';

/// One day's expenses, from a tap on the Analytics calendar. Rows edit and
/// swipe-delete as on Activity.
Future<void> showDaySheet(BuildContext context, DateTime day) =>
    showExpensesSheet(
      context,
      title: dayLabel(day),
      where: (r) => DateUtils.isSameDay(r.occurredAt, day),
      none: 'No expenses on this day',
    );

/// Those of the current account's expenses that [where] picks. [dated] adds
/// its day to each row.
Future<void> showExpensesSheet(
  BuildContext context, {
  required String title,
  required bool Function(TransactionRow) where,
  String none = 'No expenses',
  bool dated = false,
}) => showAppSheet<void>(
  context,
  useSafeArea: true,
  color: context.palette.bg, // so the card stands out on it
  builder: (_) => _ExpensesSheet(title, where, none, dated),
);

class _ExpensesSheet extends ConsumerStatefulWidget {
  const _ExpensesSheet(this.title, this.where, this.none, this.dated);

  final String title;
  final bool Function(TransactionRow) where;
  final String none;
  final bool dated;

  @override
  ConsumerState<_ExpensesSheet> createState() => _ExpensesSheetState();
}

class _ExpensesSheetState extends ConsumerState<_ExpensesSheet>
    with EntryDeletion {
  @override
  Widget build(BuildContext context) {
    final categories = {
      for (final c in ref.watch(categoriesProvider).value ?? const <Category>[])
        c.id: c,
    };
    final rows = [
      for (final r
          in ref.watch(allTransactionsProvider).value ??
              const <TransactionRow>[])
        if (r.type == TransactionType.debit &&
            !isDismissed(r) &&
            widget.where(r))
          r,
    ]..sort((a, b) => b.occurredAt.compareTo(a.occurredAt));
    final caption = Theme.of(context).textTheme.bodySmall;
    return FractionallySizedBox(
      heightFactor: 0.9,
      // Its own, as the app's messenger would show the Undo behind this sheet.
      child: ScaffoldMessenger(
        key: messenger,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: IconButton(
                  tooltip: 'Close',
                  style: IconButton.styleFrom(
                    backgroundColor: context.palette.surface,
                  ),
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                widget.title,
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(child: Text('Total amount', style: caption)),
                  Text(
                    Money.format(-sumPaise(rows.map((r) => r.amountPaise))),
                    key: const Key('day-total'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (rows.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(48),
                  child: Text(widget.none, textAlign: TextAlign.center),
                )
              else
                GroupedCard(
                  margin: EdgeInsets.zero,
                  children: [
                    for (final row in rows)
                      SwipeToDelete(
                        key: ValueKey(row.id),
                        onDismissed: () => deleteEntry(row),
                        child: TransactionTile(
                          row: row,
                          category: categories[row.categoryId],
                          under: widget.dated
                              ? Period.shortDate(row.occurredAt)
                              : null,
                          onTap: () => openTransactionSheet(
                            context,
                            ref,
                            row,
                            () => deleteEntry(row),
                          ),
                          onLongPress: () => openTransactionSheet(
                            context,
                            ref,
                            row,
                            () => deleteEntry(row),
                          ),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

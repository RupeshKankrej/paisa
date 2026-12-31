import 'package:flutter/foundation.dart' show mergeSort;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/month_picker.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../domain/budget.dart';
import '../../domain/categories.dart';
import '../../domain/models.dart';
import '../../domain/row_title.dart';
import '../budgets/category_picker.dart';
import '../../domain/safe_to_spend.dart';
import '../ingest/messages_screen.dart';
import '../investments/holding_entry_sheet.dart';
import '../transfers/transfer_sheet.dart';
import 'day_bar_chart.dart';
import 'entries.dart';
import 'transaction_sheet.dart';
import '../../app/glass.dart';
import '../../core/theme/motion.dart';

import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

const _filters = [
  ('All', ExpenseFilter.all),
  ('Expenses', ExpenseFilter.expenses),
  ('Income', ExpenseFilter.income),
  ('Uncategorised', ExpenseFilter.uncategorised),
];

class ExpensesScreen extends ConsumerStatefulWidget {
  const ExpensesScreen({
    super.key,
    this.addRequest,
    this.addIncome = false,
    this.addCategory,
  });

  /// A new value opens the add sheet (the widget's add link).
  final String? addRequest;

  /// What that sheet starts on, for the widget's + and category buttons.
  final bool addIncome;
  final int? addCategory;

  @override
  ConsumerState<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends ConsumerState<ExpensesScreen>
    with EntryDeletion {
  @override
  void initState() {
    super.initState();
    if (widget.addRequest != null) _openSheetAfterFrame();
  }

  @override
  void didUpdateWidget(ExpensesScreen old) {
    super.didUpdateWidget(old);
    if (widget.addRequest != null && widget.addRequest != old.addRequest) {
      _openSheetAfterFrame();
    }
  }

  void _openSheetAfterFrame() =>
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        // The widget's copy of the categories can be older than the database.
        final wanted = widget.addCategory;
        final db = ref.read(databaseProvider);
        final categories = wanted == null
            ? const <Category>[]
            : await db.watchCategories().first;
        // The widget shows the default account, so its links add there.
        final account = await db.defaultAccountId();
        if (!mounted) return;
        openTransactionSheet(
          context,
          ref,
          null,
          null,
          widget.addIncome ? TransactionType.credit : null,
          categories.any((c) => c.id == wanted) ? wanted : null,
          account,
        );
      });

  @override
  Widget build(BuildContext context) {
    final categories = {
      for (final c in ref.watch(categoriesProvider).value ?? const <Category>[])
        c.id: c,
    };
    final selected = ref.watch(expenseFilterProvider);
    final month = ref.watch(selectedMonthProvider);
    final transactions = ref.watch(transactionsProvider(month));
    final categoryFilter = ref.watch(categoryFilterProvider).value;
    List<TransactionRow> narrowed(List<TransactionRow> rows) => [
      for (final r in rows)
        if (filterMatches(categoryFilter, r.categoryId)) r,
    ];
    final rows = narrowed(transactions.value ?? const []);
    // Transfers and investments have no type or category, so any filter hides
    // them.
    final moves = selected == ExpenseFilter.all && categoryFilter == null
        ? <Object>[
            ...ref.watch(transfersProvider(month)),
            ...ref.watch(tradesProvider(month)),
          ]
        : const <Object>[];
    // Its own messenger, because the tab shell's outer Scaffold would otherwise
    // show the snackbar over this Scaffold's FAB instead of lifting it.
    return ScaffoldMessenger(
      key: messenger,
      child: Scaffold(
        appBar: floatingTabAppBar(top: context.palette.heroTop),
        extendBodyBehindAppBar: true,
        floatingActionButton: const AddFab(),
        body: ListView(
          padding: listClearance(context),
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                // Fills the gap above the header when iOS bounces the list.
                Positioned(
                  key: Key('header-overscroll-fill'),
                  left: 0,
                  right: 0,
                  top: -2000,
                  height: 2000,
                  child: ColoredBox(color: context.palette.heroTop),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [context.palette.heroTop, context.palette.bg],
                    ),
                  ),
                  child: Padding(
                    padding: EdgeInsets.only(top: belowFloatingBar(context)),
                    // Inside the gradient, so only the figures follow a swipe.
                    child: MonthSwipe(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Center(child: MonthPicker()),
                          Center(
                            child: HeroAmount(sumPaise(spendOf(rows).values)),
                          ),
                          if (ref.watch(safeToSpendProvider(month))
                              case final safe?)
                            _SafeLine(safe),
                          const SizedBox(height: 16),
                          DayBarChart(
                            rows: rows,
                            period: Period.forMonthKey(
                              month,
                              ref.watch(salaryDayProvider).value,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                spacing: 8,
                children: [
                  // First, so an active filter is never scrolled out of sight.
                  GlassChip(
                    child: ChoiceChip(
                      label: Text(filterLabel(categoryFilter)),
                      selected: categoryFilter != null,
                      onSelected: (_) =>
                          showCategoryFilter(context, CategoryType.expense),
                    ),
                  ),
                  for (final (label, filter) in _filters)
                    GlassChip(
                      child: ChoiceChip(
                        label: Text(label),
                        selected: selected == filter,
                        onSelected: (_) =>
                            ref.read(expenseFilterProvider.notifier).state =
                                filter,
                      ),
                    ),
                ],
              ),
            ),
            const QuestionsNotice(),
            // Spread into the ListView, so only days near the screen are built.
            ...transactions.when(
              loading: () => const [
                Padding(
                  padding: EdgeInsets.all(48),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ],
              error: (error, _) => [
                Padding(
                  padding: const EdgeInsets.all(48),
                  child: Center(
                    child: Text('Could not load transactions: $error'),
                  ),
                ),
              ],
              data: (rows) =>
                  _list(narrowed(rows), moves, categories, selected),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _list(
    List<TransactionRow> rows,
    List<Object> moves,
    Map<int, Category> categories,
    ExpenseFilter filter,
  ) {
    DateTime at(Object entry) => switch (entry) {
      final TransactionRow r => r.occurredAt,
      final Trade t => t.occurredAt,
      _ => (entry as Transfer).occurredAt,
    };
    final visible = <Object>[
      ...rows.where((r) => filter.matches(r.type, r.categoryId)),
      ...moves,
    ].where((e) => !isDismissed(e)).toList();
    if (visible.isEmpty) {
      return const [
        Padding(
          padding: EdgeInsets.all(48),
          child: Center(child: Text('Nothing here for this month')),
        ),
      ];
    }
    if (moves.isNotEmpty) {
      // Rows come sorted; mergeSort keeps their order where times are equal.
      mergeSort(visible, compare: (a, b) => at(b).compareTo(at(a)));
    }
    final account = ref.watch(currentAccountProvider)?.id;
    final events = {
      for (final e in ref.watch(eventListProvider).value ?? const <Event>[])
        e.id: e,
    };
    final suggested = {
      for (final r in visible.whereType<TransactionRow>())
        r.id: ?suggestedFor(ref, r)?.id,
    };
    final cards = dayCards(
      context,
      visible,
      at: at,
      keyOf: entryKey,
      total: (day) => dayTotal([...day.whereType<TransactionRow>()]),
      tile: (entry) {
        void delete() => deleteEntry(entry);
        void open() => switch (entry) {
          final TransactionRow r => openTransactionSheet(
            context,
            ref,
            r,
            delete,
          ),
          final Trade t => openTradeSheet(context, ref, t, delete),
          _ => openTransferSheet(
            context,
            ref,
            existing: entry as Transfer,
            onDelete: delete,
          ),
        };
        return SwipeToDelete(
          key: ValueKey(entryKey(entry)),
          onDismissed: delete,
          child: switch (entry) {
            final TransactionRow r => TransactionTile(
              row: r,
              category: categories[r.categoryId],
              event: events[r.eventId],
              onTap: open,
              onLongPress: open,
            ),
            final Trade t => TradeTile(t, onTap: open),
            _ => TransferTile(
              entry as Transfer,
              account: account!,
              onTap: open,
            ),
          },
        );
      },
    );
    return [if (suggested.length > 1) _AcceptAll(suggested), ...cards];
  }
}

/// Accepts the suggestion of every row in the list below, by row id.
class _AcceptAll extends ConsumerWidget {
  const _AcceptAll(this.suggested);

  final Map<int, int> suggested;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: GroupedCard(
      children: [
        ListTile(
          title: Text('${suggested.length} suggested categories'),
          trailing: TextButton(
            onPressed: () {
              HapticFeedback.mediumImpact();
              ref.read(databaseProvider).acceptCategories(suggested);
            },
            child: const Text('Accept all'),
          ),
        ),
      ],
    ),
  );
}

/// Under the month's total, and opens Budget (SPEC 5.29).
class _SafeLine extends StatelessWidget {
  const _SafeLine(this.safe);

  final SafeToSpend safe;

  @override
  Widget build(BuildContext context) {
    final aDay = safe.aDay;
    return Center(
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.chip),
        onTap: () => context.go('/budget'),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Center(
            widthFactor: 1,
            child: Text(
              aDay == null
                  ? 'Short by ${Money.format(-safe.safe)}'
                  : 'Safe to spend · ${Money.short(aDay)} a day',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                color: aDay == null
                    ? context.palette.debit
                    : context.palette.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The red swipe-left delete on a transaction row. The caller must drop the row
/// from its list at once, before the database stream catches up, or Dismissible
/// throws.
class SwipeToDelete extends StatelessWidget {
  const SwipeToDelete({
    required super.key,
    required this.onDismissed,
    required this.child,
  });

  final VoidCallback onDismissed;
  final Widget child;

  @override
  Widget build(BuildContext context) => Dismissible(
    key: key!,
    direction: DismissDirection.endToStart,
    movementDuration: context.motion(),
    // Null removes the row without the collapse animation.
    resizeDuration: context.reduceMotion
        ? null
        : const Duration(milliseconds: 300),
    background: Container(
      color: AppColors.delete,
      alignment: Alignment.centerRight,
      padding: const EdgeInsets.only(right: 24),
      child: const Icon(Icons.delete, color: Colors.white),
    ),
    onDismissed: (_) {
      HapticFeedback.mediumImpact();
      onDismissed();
    },
    child: child,
  );
}

const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

/// 'Monday, 28 Sep'.
String dayLabel(DateTime day) =>
    '${_weekdays[day.weekday - 1]}, ${Period.shortDate(day)}';

/// A day's spend, or its income with a plus when nothing was spent. Blank for a
/// day with only transfers or investments.
String dayTotal(List<TransactionRow> rows) {
  if (rows.isEmpty) return '';
  final spent = sumPaise(spendOf(rows).values);
  if (spent > 0) return Money.short(spent);
  return '+${Money.short(sumPaise(rows.map((r) => r.amountPaise)))}';
}

class TransactionTile extends ConsumerWidget {
  const TransactionTile({
    super.key,
    required this.row,
    required this.category,
    required this.onTap,
    required this.onLongPress,
    this.under,
    this.event,
  });

  /// A small line below the amount.
  final String? under;

  /// The trip it is part of, shown by its emoji.
  final Event? event;
  final TransactionRow row;
  final Category? category;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final suggested = suggestedFor(ref, row);
    final uncategorised = row.categoryId == null;
    final credit = row.type == TransactionType.credit;
    final palette = context.palette;
    // Dimmed, but still readable: half opacity left the hint at 2:1.
    final text = TextStyle(
      fontSize: 17,
      fontWeight: FontWeight.w400,
      color: uncategorised ? palette.textSecondary : palette.textPrimary,
    );
    return ListTile(
      // The tick has room of its own around it.
      contentPadding: EdgeInsets.only(
        left: 12,
        right: suggested == null ? 12 : 0,
      ),
      horizontalTitleGap: 13,
      minTileHeight: 57,
      leading: Opacity(
        opacity: uncategorised ? 0.5 : 1,
        child: CategoryAvatar(category ?? suggested, plain: true),
      ),
      title: NameAndAmounts(
        name: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              spacing: 6,
              children: [
                Flexible(
                  child: Text(
                    rowTitle(
                      name: row.counterparty,
                      note: row.note,
                      categoryName: category?.name,
                      type: row.type,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text,
                  ),
                ),
                if (event case final event?)
                  Text(
                    event.emoji,
                    semanticsLabel: event.name,
                    style: const TextStyle(fontSize: 15),
                  ),
              ],
            ),
            if (uncategorised)
              Text(
                suggested == null
                    ? 'Tap to categorise'
                    : 'Suggested: ${suggested.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
        ),
        amounts: AmountOver(
          Text(
            '${credit ? '+' : ''}${Money.short(row.amountPaise)}',
            style: credit ? text.copyWith(color: palette.income) : text,
          ),
          under: under,
        ),
      ),
      trailing: suggested == null
          ? null
          : IconButton(
              tooltip: 'Accept ${suggested.name}',
              icon: const Icon(Icons.check),
              onPressed: () {
                HapticFeedback.lightImpact();
                ref.read(databaseProvider).acceptCategories({
                  row.id: suggested.id,
                });
              },
            ),
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}

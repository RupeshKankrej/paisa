import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/month_picker.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../domain/budget.dart';
import '../../domain/categories.dart';
import '../../domain/models.dart';
import '../settings/account_picker.dart';
import 'category_picker.dart';
import 'limit_sheet.dart';
import '../../app/glass.dart';
import '../../core/theme/motion.dart';

const _levelColors = {
  BudgetLevel.under: Colors.green,
  BudgetLevel.near: Colors.amber,
  BudgetLevel.over: AppColors.delete,
};

/// The Summary tab: a donut of the month's spend or income, and its categories.
class CategoriesScreen extends ConsumerStatefulWidget {
  const CategoriesScreen({super.key});

  @override
  ConsumerState<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends ConsumerState<CategoriesScreen> {
  var _type = TransactionType.debit;

  void _openFilter() => showCategoryFilter(
    context,
    _type == TransactionType.debit ? CategoryType.expense : CategoryType.income,
  );

  @override
  Widget build(BuildContext context) {
    final month = ref.watch(selectedMonthProvider);
    final categories = ref.watch(categoriesProvider);
    final transactions = ref.watch(transactionsProvider(month));
    final accounts = ref.watch(accountsProvider);
    return Scaffold(
      appBar: floatingTabAppBar(),
      extendBodyBehindAppBar: true,
      floatingActionButton: const AddFab(),
      body: switch ((categories, transactions, accounts)) {
        (AsyncError(:final error), _, _) ||
        (_, AsyncError(:final error), _) ||
        (
          _,
          _,
          AsyncError(:final error),
        ) => Center(child: Text('Could not load categories: $error')),
        (
          AsyncData(value: final categories),
          AsyncData(value: final rows),
          AsyncData(value: final accounts),
        ) =>
          _list(month, categories, rows, accounts),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }

  Widget _list(
    String month,
    List<Category> categories,
    List<TransactionRow> rows,
    List<Account> accounts,
  ) {
    final expenses = _type == TransactionType.debit;
    final budgets = ref.watch(budgetAmountsProvider).value ?? const {};
    final salary = resolveAmount(
      ref.watch(salaryAmountsProvider).value ?? const {},
      month,
    );
    final filter = ref.watch(categoryFilterProvider).value;
    final account = ref.watch(filteredAccountProvider);
    final totals = totalsByCategory(
      rows
          .where(
            (r) =>
                r.type == _type &&
                filterMatches(filter, r.categoryId) &&
                (account == null || r.accountId == account.id),
          )
          .map((r) => (r.categoryId, r.amountPaise)),
    );
    final total = sumPaise(totals.values.map((t) => t.paise));
    // The salary and limits compare with all the salary accounts' spend, whatever
    // the filters narrow the donut to. They say nothing about a savings account.
    final salarySpend = spendOf(salaryRows(rows, accounts));
    final spent = sumPaise(salarySpend.values);
    final measured = expenses && account?.kind != AccountKind.savings;
    final limits = sumPaise(
      categories
          .where((c) => !c.isArchived)
          .map((c) => resolveAmount(budgets[c.id] ?? const {}, month) ?? 0),
    );
    int paiseOf(Category c) => totals[c.id]?.paise ?? 0;
    final shown =
        [
          // SPEC 5.7 wants a row per category, so a limit can be set before spending.
          for (final c in categories)
            if (paiseOf(c) > 0 ||
                (expenses &&
                    c.type == CategoryType.expense &&
                    !c.isArchived &&
                    filterMatches(filter, c.id)))
              c,
        ]..sort((a, b) {
          final byAmount = paiseOf(b).compareTo(paiseOf(a));
          return byAmount != 0 ? byAmount : a.sortOrder.compareTo(b.sortOrder);
        });
    final uncategorised = totals[null];
    final over = measured && salary != null && spent > salary;
    final captionStyle = Theme.of(context).textTheme.bodySmall;
    return ListView(
      padding: listClearance(context),
      children: [
        SizedBox(height: belowFloatingBar(context)),
        MonthSwipe(
          child: _Donut(
            slices: [
              if (uncategorised != null) (Colors.grey, uncategorised.paise),
              for (final c in shown)
                if (paiseOf(c) > 0) (Color(c.color), paiseOf(c)),
            ],
            total: total,
            salaryShare: over && filter == null && account == null
                ? salary / spent
                : null,
          ),
        ),
        if (measured && salary != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              over
                  ? 'Over salary by ${Money.format(spent - salary)}'
                  : '${Money.format(salary - spent)} left of '
                        '${Money.format(salary)}',
              textAlign: TextAlign.center,
              style: over
                  ? captionStyle?.copyWith(color: context.palette.debit)
                  : captionStyle,
            ),
          ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.only(right: 16),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    spacing: 8,
                    children: [
                      for (final (label, type) in const [
                        ('Expenses', TransactionType.debit),
                        ('Income', TransactionType.credit),
                      ])
                        GlassChip(
                          child: ChoiceChip(
                            label: Text(label),
                            selected: _type == type,
                            onSelected: (_) => setState(() => _type = type),
                          ),
                        ),
                      if (ref.watch(severalAccountsProvider))
                        const AccountFilterChip(),
                      if (filter != null)
                        GlassChip(
                          child: ChoiceChip(
                            label: Text(filterLabel(filter)),
                            selected: true,
                            onSelected: (_) => _openFilter(),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              // Outside the scroll, so it stays reachable when chips are added.
              IconButton(
                tooltip: 'Filter categories',
                style: IconButton.styleFrom(
                  backgroundColor: context.palette.surface,
                ),
                icon: const Icon(Icons.edit, size: 18),
                onPressed: _openFilter,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (measured && salary != null && limits > salary)
          Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.yellow.shade200,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              'Category limits add up to ${Money.format(limits)}, '
              'more than the salary by ${Money.format(limits - salary)}.',
              style: const TextStyle(color: Colors.black87),
            ),
          ),
        if (uncategorised == null && shown.isEmpty)
          const Padding(
            padding: EdgeInsets.all(48),
            child: Center(child: Text('Nothing here for this month')),
          )
        else
          GroupedCard(
            children: [
              if (uncategorised != null)
                _CategoryTile(
                  avatar: const CategoryAvatar(null),
                  name: 'Uncategorised',
                  count: uncategorised.count,
                  amount: uncategorised.paise,
                  total: total,
                ),
              for (final category in shown)
                _CategoryTile(
                  avatar: CategoryAvatar(category),
                  name: category.name,
                  count: totals[category.id]?.count ?? 0,
                  amount: paiseOf(category),
                  total: total,
                  limit: measured
                      ? resolveAmount(budgets[category.id] ?? const {}, month)
                      : null,
                  limitSpent: salarySpend[category.id] ?? 0,
                  onTap: expenses
                      ? () => editCategoryLimit(context, ref, category)
                      : null,
                ),
            ],
          ),
      ],
    );
  }
}

/// Spend share by category with the month and total in the centre. [salaryShare]
/// is set only when spend is past the salary: a red outline, and a thin inner
/// ring whose sweep is the salary's share of the spend (SPEC 5.8, 5.12).
class _Donut extends StatelessWidget {
  const _Donut({required this.slices, required this.total, this.salaryShare});

  static const _hole = 120.0;
  static const _band = 24.0;
  static const _size = (_hole + _band) * 2;

  final List<(Color, int)> slices;
  final int total;
  final double? salaryShare;

  @override
  Widget build(BuildContext context) {
    PieChartSectionData section(Color color, double value) =>
        PieChartSectionData(
          value: value,
          color: color,
          radius: _band,
          showTitle: false,
          cornerRadius: 6,
        );
    return SizedBox(
      height: _size + 8,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox.square(
            dimension: _size,
            // Draws itself on entering the tab; a month change only recolours.
            child: Entrance(
              duration: const Duration(milliseconds: 650),
              child: PieChart(
                duration: context.motion(const Duration(milliseconds: 250)),
                PieChartData(
                  centerSpaceRadius: _hole,
                  sectionsSpace: slices.length > 1 ? 6 : 0,
                  startDegreeOffset: -90,
                  pieTouchData: PieTouchData(enabled: false),
                  sections: slices.isEmpty
                      ? [section(context.palette.surfaceRaised, 1)]
                      : [
                          for (final (color, paise) in slices)
                            section(color, paise.toDouble()),
                        ],
                ),
              ),
              builder: (_, progress, child) =>
                  SweepReveal(progress: progress, child: child!),
            ),
          ),
          if (salaryShare != null) ...[
            IgnorePointer(
              child: Container(
                key: const Key('over-salary-outline'),
                width: _size + 8,
                height: _size + 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.delete, width: 2),
                ),
              ),
            ),
            SizedBox.square(
              key: const Key('salary-ring'),
              dimension: _hole * 2 - 12,
              child: CircularProgressIndicator(
                value: salaryShare,
                strokeWidth: 2,
                color: context.palette.textPrimary,
                backgroundColor: Colors.transparent,
              ),
            ),
          ],
          SizedBox(
            width: _hole * 2 - 32,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const FittedBox(fit: BoxFit.scaleDown, child: MonthPicker()),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: CountUpMoney(
                    total,
                    style: Theme.of(context).textTheme.displaySmall,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CategoryTile extends StatelessWidget {
  const _CategoryTile({
    required this.avatar,
    required this.name,
    required this.count,
    required this.amount,
    required this.total,
    this.limit,
    this.limitSpent = 0,
    this.onTap,
  });

  final Widget avatar;
  final String name;
  final int count;
  final int amount;
  final int total;
  final int? limit;

  /// What counts towards [limit]: the salary accounts' part of [amount].
  final int limitSpent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final limit = this.limit;
    return ListTile(
      leading: avatar,
      title: NameAndAmounts(
        name: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 4,
          children: [
            Row(
              spacing: 8,
              children: [
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Pill('$count'),
              ],
            ),
            if (limit != null) ...[
              LinearProgressIndicator(
                value: spentFraction(limitSpent, limit),
                color: _levelColors[budgetLevel(limitSpent, limit)],
              ),
              Text(
                // Said only where it is not the amount beside it.
                '${limitSpent == amount ? '' : '${Money.format(limitSpent)} '}'
                'of ${Money.format(limit)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
        // Stacked, as paise-precise amounts leave a name too little room in one line.
        amounts: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          spacing: 4,
          children: [
            Text(
              Money.format(amount),
              style: TextStyle(
                color: context.palette.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
            ),
            Pill(percentLabel(amount, total)),
          ],
        ),
      ),
      onTap: onTap,
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/month_key.dart';
import '../../core/period.dart';
import '../../data/database.dart';
import '../../data/insights.dart';
import '../../domain/budget.dart';
import '../budgets/category_picker.dart';
import 'insight_actions.dart';
import 'insights_screen.dart';

Future<void> _open(BuildContext context, Widget page) => Navigator.of(
  context,
  rootNavigator: true,
).push(MaterialPageRoute<void>(builder: (_) => page));

Future<void> openReview(BuildContext context, String month) =>
    _open(context, ReviewScreen(month));

Future<void> openReviews(BuildContext context) =>
    _open(context, const _ReviewsScreen());

/// Every finished period with entries. Their reviews are worked out again from
/// the data when opened.
class _ReviewsScreen extends ConsumerWidget {
  const _ReviewsScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(insightDataProvider);
    final months = data?.pastMonths;
    return Scaffold(
      appBar: AppBar(title: Text(insightsTitle('Month reviews', ref))),
      body: months == null
          ? const Center(child: CircularProgressIndicator())
          : months.isEmpty
          ? const Center(child: Text('No finished month yet'))
          : ListView.builder(
              itemCount: months.length,
              itemBuilder: (context, i) => ListTile(
                title: Text(MonthKey.label(months[i])),
                subtitle: Text(
                  Period.forMonthKey(months[i], data!.salaryDay).rangeLabel,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => openReview(context, months[i]),
              ),
            ),
    );
  }
}

/// How a finished [month] went (SPEC 5.35).
class ReviewScreen extends ConsumerWidget {
  const ReviewScreen(this.month, {super.key});

  final String month;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(insightDataProvider);
    return Scaffold(
      appBar: AppBar(title: Text(insightsTitle(MonthKey.label(month), ref))),
      body: data == null
          ? const Center(child: CircularProgressIndicator())
          : _list(context, ref, data),
    );
  }

  Widget _list(BuildContext context, WidgetRef ref, InsightData data) {
    final review = data.review(month);
    final MonthFigures(
      :salary,
      :spent,
      :left,
      :transfers,
      :trades,
      :byCategory,
    ) = review.figures;
    final period = Period.forMonthKey(month, data.salaryDay);
    final before = MonthKey.label(MonthKey.shift(month, -1)).split(' ').first;
    final caption = Theme.of(context).textTheme.bodySmall;
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(32, 24, 32, 8),
      child: Text(text, style: caption),
    );
    Widget figure(String label, int paise) => ListTile(
      title: NameAndAmounts(
        name: Text(label),
        amounts: Text(Money.format(paise)),
      ),
    );
    Widget? change(({int id, int by})? change) {
      final category = data.categories
          .where((c) => c.id == change?.id)
          .firstOrNull;
      if (change == null || category == null) return null;
      final (:id, :by) = change;
      final now = byCategory[id] ?? 0;
      return _Change(
        category: category,
        text:
            '${Money.short(by.abs())} ${by > 0 ? 'more' : 'less'} than '
            '$before',
        figures: '${Money.short(now - by)} → ${Money.short(now)}',
      );
    }

    final changes = [?change(review.rose), ?change(review.fell)];
    final against = review.decidedAgainst;
    final toTry = review.toTry;
    final words = toTry == null
        ? null
        : insightWords(ref, data, toTry, period: period, past: true);
    return ListView(
      padding: EdgeInsets.only(
        top: 8,
        bottom: MediaQuery.paddingOf(context).bottom + 32,
      ),
      children: [
        Text(period.rangeLabel, textAlign: TextAlign.center, style: caption),
        const SizedBox(height: 8),
        Text(
          left == null
              ? 'Spent'
              : left < 0
              ? 'Over salary by'
              : 'Left',
          textAlign: TextAlign.center,
          style: caption,
        ),
        Center(child: HeroAmount(left?.abs() ?? spent)),
        const SizedBox(height: 16),
        GroupedCard(
          children: [
            if (salary != null) figure('Salary', salary),
            figure('Spent', spent),
            for (final (label, paise) in [
              ('Transferred out', transfers.out),
              ('Transferred in', transfers.into),
              ('Invested', trades.out),
              ('From investments', trades.into),
            ])
              if (paise > 0) figure(label, paise),
          ],
        ),
        if (changes.isNotEmpty) ...[
          heading('Changed most'),
          GroupedCard(children: changes),
        ],
        if (against.isNotEmpty) ...[
          heading('Decided not to buy'),
          GroupedCard(
            children: [
              for (final w in against)
                ListTile(
                  leading: RingAvatar(w.emoji, null),
                  title: NameAndAmounts(
                    name: Text(
                      w.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    amounts: w.pricePaise == 0
                        ? Text('No price', style: caption)
                        : Text(Money.short(w.pricePaise)),
                  ),
                ),
              if (against.length > 1)
                figure('Together', sumPaise(against.map((w) => w.pricePaise))),
            ],
          ),
        ],
        if (toTry != null && words != null) ...[
          heading('One thing to try'),
          GroupedCard(
            children: [
              InsightTile((
                icon: words.icon,
                title: words.title,
                sum: words.sum,
                // The button does not say what it opens.
                tip: words.action,
                action: 'Do this',
              ), onAction: () => actOnInsight(context, ref, data, toTry)),
            ],
          ),
        ],
      ],
    );
  }
}

class _Change extends StatelessWidget {
  const _Change({
    required this.category,
    required this.text,
    required this.figures,
  });

  final Category category;
  final String text;
  final String figures;

  @override
  Widget build(BuildContext context) {
    final caption = Theme.of(context).textTheme.bodySmall;
    return ListTile(
      leading: CategoryAvatar(category),
      title: Text(category.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text('$text\n$figures', style: caption),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/amount_dialog.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/theme/tokens.dart';
import '../../data/insights.dart';
import '../../data/providers.dart';
import '../../domain/insights.dart';
import 'insight_actions.dart';
import 'review_screen.dart';

const _kindNames = {
  InsightKind.limit: 'Limits',
  InsightKind.aboveUsual: 'Above usual',
  InsightKind.billUp: 'Bills that went up',
  InsightKind.smallOnes: 'Small expenses',
  InsightKind.saveMore: 'Save more',
  InsightKind.investing: 'Investing',
  InsightKind.wellDone: 'Well done',
};

Future<void> openInsights(BuildContext context) => Navigator.of(
  context,
  rootNavigator: true,
).push(MaterialPageRoute<void>(builder: (_) => const InsightsScreen()));

/// 'Insights', and whose when there are several accounts.
String insightsTitle(String title, WidgetRef ref) {
  final account = ref.watch(currentAccountProvider);
  final several = (ref.watch(accountsProvider).value?.length ?? 0) > 1;
  return several && account != null ? '$title, ${account.name}' : title;
}

/// The first insight and how many there are, on Summary. Nothing for another
/// [month] than the current one, or without any.
class InsightCard extends ConsumerWidget {
  const InsightCard(this.month, {super.key});

  final String month;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(insightDataProvider);
    final first = data?.insights.firstOrNull;
    if (data == null || first == null || data.period.key != month) {
      return const SizedBox.shrink();
    }
    final words = insightWords(ref, data, first, period: data.period);
    if (words == null) return const SizedBox.shrink();
    final caption = Theme.of(context).textTheme.bodySmall;
    final count = data.insights.length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: GroupedCard(
        key: const Key('insight-card'),
        children: [
          ListTile(
            leading: words.icon,
            title: Text(words.title),
            subtitle: Text(
              '${words.sum}\n${count == 1 ? '1 insight' : '$count insights'}',
              style: caption,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => openInsights(context),
          ),
        ],
      ),
    );
  }
}

/// What stands out in the current period of the account the tabs show, the
/// kinds the user hid, and the way to earlier month reviews (SPEC 5.35).
class InsightsScreen extends ConsumerWidget {
  const InsightsScreen({super.key});

  Future<void> _editMonthly(
    BuildContext context,
    WidgetRef ref,
    int? current,
  ) async {
    final db = ref.read(databaseProvider);
    final result = await showAmountDialog(
      context,
      title: 'To invest every month',
      fields: [
        (
          label: 'Amount',
          initial: current,
          helper:
              'Paisa tells you when less was bought past the middle of the '
              'month and the rest is safe to spend. Blank turns it off.',
        ),
      ],
    );
    if (result == null) return;
    final paise = result.single ?? 0;
    await db.setSetting(investMonthlyKey, paise == 0 ? null : '$paise');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(insightDataProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(insightsTitle('Insights', ref)),
        actions: [
          IconButton(
            tooltip: 'Month reviews',
            icon: const Icon(Icons.history),
            onPressed: () => openReviews(context),
          ),
        ],
      ),
      body: data == null
          ? const Center(child: CircularProgressIndicator())
          : _list(context, ref, data),
    );
  }

  Widget _list(BuildContext context, WidgetRef ref, InsightData data) {
    final db = ref.read(databaseProvider);
    final caption = Theme.of(context).textTheme.bodySmall;
    final monthly = data.investMonthly;
    return ListView(
      padding: EdgeInsets.only(
        top: 8,
        bottom: MediaQuery.paddingOf(context).bottom + 32,
      ),
      children: [
        if (data.insights.isEmpty)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Text(
              'Nothing stands out right now.',
              textAlign: TextAlign.center,
            ),
          ),
        for (final insight in data.insights)
          if (insightWords(ref, data, insight, period: data.period)
              case final words?)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: GroupedCard(
                children: [
                  InsightTile(
                    words,
                    onAction: () => actOnInsight(context, ref, data, insight),
                    onHide: () =>
                        setHiddenInsights(db, {...data.hidden, insight.kind}),
                  ),
                ],
              ),
            ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            '"Usual" is the average of the last three months up to the same '
            'day, without bills and trips, and needs three full months. '
            'Worked out on this phone; nothing is sent.',
            style: caption,
          ),
        ),
        if (data.hidden.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 24, 32, 8),
            child: Text('Not useful', style: caption),
          ),
          GroupedCard(
            children: [
              for (final kind in InsightKind.values)
                if (data.hidden.contains(kind))
                  ListTile(
                    title: Text(_kindNames[kind]!),
                    trailing: TextButton(
                      onPressed: () =>
                          setHiddenInsights(db, data.hidden.difference({kind})),
                      child: const Text('Bring back'),
                    ),
                  ),
            ],
          ),
        ],
        const SizedBox(height: 24),
        GroupedCard(
          children: [
            ListTile(
              title: const Text('To invest every month'),
              trailing: Text(
                monthly == null ? 'Not set' : Money.short(monthly),
                style: caption,
              ),
              onTap: () => _editMonthly(context, ref, monthly),
            ),
          ],
        ),
      ],
    );
  }
}

/// An insight with its figures and its buttons, or a small cross where it
/// offers nothing.
class InsightTile extends StatelessWidget {
  const InsightTile(this.words, {super.key, this.onAction, this.onHide});

  final InsightWords words;
  final VoidCallback? onAction;
  final VoidCallback? onHide;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: words.icon,
          title: Text(words.title),
          subtitle: Text.rich(
            TextSpan(
              text: words.sum,
              children: [
                if (words.tip case final tip?)
                  TextSpan(
                    text: '\n$tip',
                    style: TextStyle(color: context.palette.textPrimary),
                  ),
              ],
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          trailing: words.action == null && onHide != null
              ? IconButton(
                  tooltip: 'Not useful',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: onHide,
                )
              : null,
        ),
        if (words.action case final action?)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Wrap(
              alignment: WrapAlignment.end,
              children: [
                if (onHide != null)
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: context.palette.textSecondary,
                    ),
                    onPressed: onHide,
                    child: const Text('Not useful'),
                  ),
                TextButton(onPressed: onAction, child: Text(action)),
              ],
            ),
          ),
      ],
    ),
  );
}

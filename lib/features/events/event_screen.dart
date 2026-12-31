import 'dart:math';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/glass.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/motion.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../domain/budget.dart';
import '../../domain/events.dart';
import '../../domain/models.dart';
import '../../domain/row_title.dart';
import '../budgets/category_picker.dart';
import '../expenses/entries.dart';
import '../expenses/expenses_screen.dart';
import '../expenses/transaction_sheet.dart';
import 'event_sheet.dart';

export 'event_sheet.dart' show eventDates;

Future<void> openEvent(BuildContext context, int id) => Navigator.of(
  context,
  rootNavigator: true,
).push(MaterialPageRoute<void>(builder: (_) => EventScreen(id)));

/// Makes an event, offers the expenses already dated on its days, then opens it.
Future<void> addEvent(BuildContext context, WidgetRef ref, int account) async {
  final made = await showEventSheet(context, account: account);
  if (made == null || !context.mounted) return;
  final db = ref.read(databaseProvider);
  final event = await (db.select(
    db.events,
  )..where((e) => e.id.equals(made.id))).getSingle();
  final bills = {
    for (final p in await db.select(db.billPayments).get()) p.transactionId,
  };
  final inside = [
    for (final r in await db.select(db.transactions).get())
      if (r.type == TransactionType.debit &&
          r.eventId == null &&
          event.runsOn(r.occurredAt) &&
          !bills.contains(r.id))
        r.id,
  ];
  if (!context.mounted) return;
  if (inside.isNotEmpty) await _pickExpenses(context, event, only: {...inside});
  if (context.mounted) await openEvent(context, event.id);
}

Future<void> _pickExpenses(
  BuildContext context,
  Event event, {
  Set<int>? only,
}) => showAppSheet<void>(
  context,
  useSafeArea: true,
  color: context.palette.bg,
  builder: (_) => _PickSheet(event, only),
);

/// A trip or event (SPEC 5.30). The one page that shows rows of several
/// accounts together, so a row from another account than the payer names it.
class EventScreen extends ConsumerWidget {
  const EventScreen(this.id, {super.key});

  final int id;

  Future<void> _edit(BuildContext context, WidgetRef ref, Event event) async {
    final db = ref.read(databaseProvider);
    final messenger = ScaffoldMessenger.of(context);
    final result = await showEventSheet(
      context,
      account: event.accountId,
      existing: event,
    );
    final rows = result?.deleted;
    if (rows == null) return;
    if (context.mounted) Navigator.of(context).pop();
    _undoable(
      messenger,
      '${event.name} deleted. Its expenses are kept.',
      () => db.restoreEvent(event, rows),
    );
  }

  static void _undoable(
    ScaffoldMessengerState messenger,
    String text,
    Future<void> Function() undo,
  ) => messenger
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        duration: const Duration(seconds: 5),
        persist: false, // an action otherwise keeps it up indefinitely
        action: SnackBarAction(label: 'Undo', onPressed: undo),
      ),
    );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final figures = ref
        .watch(eventsProvider)
        ?.where((e) => e.event.id == id)
        .firstOrNull;
    // Null while loading, and for a moment once it is deleted.
    if (figures == null) return Scaffold(appBar: AppBar());
    final (event, plan) = (figures.event, figures.plan);
    final today = ref.watch(nowProvider);
    final phase = plan.phase(today);
    final categories = {
      for (final c in ref.watch(categoriesProvider).value ?? const <Category>[])
        c.id: c,
    };
    final accounts = {
      for (final a in ref.watch(accountsProvider).value ?? const <Account>[])
        a.id: a.name,
    };
    final rows = [...figures.rows]
      ..sort((a, b) => b.occurredAt.compareTo(a.occurredAt));
    return Scaffold(
      appBar: AppBar(
        title: Text('${event.emoji}  ${event.name}'),
        actions: [
          IconButton(
            tooltip: 'Edit',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () => _edit(context, ref, event),
          ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.only(
          bottom: MediaQuery.paddingOf(context).bottom + 32,
        ),
        children: [
          _Header(event, plan, today),
          if (phase == EventPhase.ended && plan.moves.isNotEmpty)
            _Summary(plan, categories, figures.rows),
          if (phase != EventPhase.before) _MoneyLeft(plan, today),
          if (plan.days.any((d) => d.paise > 0) ||
              plan.paidBefore > 0 ||
              plan.paidAfter > 0)
            _EachDay(plan),
          if (rows.isNotEmpty) _WhereItWent(figures.rows, categories, plan),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: GroupedCard(
              margin: EdgeInsets.zero,
              children: [
                AddRow(
                  phase == EventPhase.ended
                      ? 'Add expenses'
                      : 'Add earlier expenses',
                  onTap: () => _pickExpenses(context, event),
                ),
              ],
            ),
          ),
          ...dayCards(
            context,
            rows,
            at: (r) => r.occurredAt,
            keyOf: entryKey,
            total: (day) {
              final joined = day.where((r) => r.eventAuto).length;
              return [
                if (joined > 0)
                  '$joined added by ${joined == 1 ? 'itself' : 'themselves'}',
                dayTotal(day),
              ].join(' · ');
            },
            tile: (r) {
              // Not openTransactionSheet: it would move the tabs to the row's
              // month and account.
              void open() => showTransactionSheet(context, existing: r);
              return Row(
                children: [
                  Expanded(
                    child: TransactionTile(
                      row: r,
                      category: categories[r.categoryId],
                      under: r.accountId == event.accountId
                          ? null
                          : accounts[r.accountId],
                      onTap: open,
                      onLongPress: open,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Take out',
                    icon: Icon(
                      Icons.remove_circle_outline,
                      size: 20,
                      color: context.palette.textSecondary,
                    ),
                    onPressed: () async {
                      HapticFeedback.lightImpact();
                      final db = ref.read(databaseProvider);
                      final messenger = ScaffoldMessenger.of(context);
                      await db.takeOutOfEvent(r.id);
                      _undoable(
                        messenger,
                        'Taken out. The expense is kept.',
                        () => db.putBackInEvent(r),
                      );
                    },
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.event, this.plan, this.today);

  final Event event;
  final EventPlan plan;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final caption = Theme.of(context).textTheme.bodySmall;
    final (left, toGo) = (plan.left, plan.daysToGo(today));
    final (above, amount, below) = switch (plan.phase(today)) {
      EventPhase.before => (
        toGo == 1 ? '1 day to go' : '$toGo days to go',
        plan.spent,
        'spent so far of ${Money.format(plan.budget)}',
      ),
      EventPhase.running => (
        '${left < 0 ? 'Over budget' : 'Left'} · '
            'day ${plan.dayNumber(today)} of ${plan.length}',
        left,
        '${Money.format(plan.spent)} spent of ${Money.format(plan.budget)}',
      ),
      EventPhase.ended => (
        'Total',
        plan.spent,
        left == 0
            ? 'On its budget of ${Money.format(plan.budget)}'
            : '${Money.format(left.abs())} ${left < 0 ? 'over' : 'under'} its '
                  'budget of ${Money.format(plan.budget)}',
      ),
    };
    final running = plan.phase(today) == EventPhase.running;
    final days = running ? plan.daysLeft(today) : 0;
    final alert = left < 0 ? context.palette.debit : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        spacing: 2,
        children: [
          Text(eventDates(event), style: caption),
          Text(above, style: caption, textAlign: TextAlign.center),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: CountUpMoney(
              amount,
              style: Theme.of(context).textTheme.displayLarge
                  ?.copyWith(color: running ? alert : null),
            ),
          ),
          if (running)
            if (plan.aDay(today) case final aDay?)
              Text(
                '${Money.short(aDay)} a day, $days '
                '${days == 1 ? 'day' : 'days'} left',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 15),
              ),
          Text(
            below,
            textAlign: TextAlign.center,
            style: caption?.copyWith(color: running ? null : alert),
          ),
        ],
      ),
    );
  }
}

class _ChartCard extends StatelessWidget {
  const _ChartCard({required this.title, required this.children, this.detail});

  final String title;
  final Widget? detail;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.bodySmall),
              ?detail,
            ],
          ),
          ...children,
        ],
      ),
    ),
  );
}

const _headline = TextStyle(fontSize: 17, fontWeight: FontWeight.w600);

/// Every how many days a label fits under a chart of [days].
int _labelStep(int days) => (days / 6).ceil();

FlTitlesData _axes(
  BuildContext context, {
  required double interval,
  required String Function(int index) day,
}) {
  final style = Theme.of(context).textTheme.bodySmall;
  Widget text(String label) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Text(label, textScaler: chartTextScaler(context), style: style),
  );
  return FlTitlesData(
    topTitles: const AxisTitles(),
    rightTitles: const AxisTitles(),
    leftTitles: AxisTitles(
      sideTitles: SideTitles(
        showTitles: true,
        reservedSize: 48,
        interval: interval,
        getTitlesWidget: (value, meta) =>
            // The ends of the axis are not round figures.
            value == meta.max && value % interval != 0 ||
                value == meta.min && value % interval != 0
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(right: 6),
                child: text(Money.compact(value.round())),
              ),
      ),
    ),
    bottomTitles: AxisTitles(
      sideTitles: SideTitles(
        showTitles: true,
        reservedSize: 28,
        interval: 1,
        getTitlesWidget: (value, meta) => value != value.roundToDouble()
            ? const SizedBox.shrink()
            : SideTitleWidget(meta: meta, child: text(day(value.round()))),
      ),
    ),
  );
}

/// 1, 2 or 5 times a power of ten, so that about three steps fit in [span].
double _roundStep(double span) {
  var step = 100.0; // a rupee
  while (true) {
    for (final times in const [1, 2, 5]) {
      if (step * times * 3 >= span) return step * times;
    }
    step *= 10;
  }
}

FlGridData _grid(BuildContext context, double interval) => FlGridData(
  drawVerticalLine: false,
  horizontalInterval: interval,
  getDrawingHorizontalLine: (value) => FlLine(
    strokeWidth: 1,
    color: context.palette.textPrimary.withValues(
      alpha: value == 0 ? 0.3 : 0.08,
    ),
  ),
);

/// What was left at the end of each day, against an even pace.
class _MoneyLeft extends StatelessWidget {
  const _MoneyLeft(this.plan, this.today);

  final EventPlan plan;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final left = plan.leftByDay(today);
    final below = left.last < 0;
    final ahead = plan.aheadOfPace(today);
    final heading = ahead == 0
        ? 'On plan'
        : '${Money.short(ahead.abs())} '
              '${ahead > 0 ? 'better than' : 'over'} plan';
    final color = below ? palette.debit : palette.income;
    final top = max(1, max(left.reduce(max), plan.pace(0))).toDouble();
    final bottom = min(0, left.reduce(min)).toDouble();
    final step = _roundStep(top - bottom);
    final every = _labelStep(plan.length);
    LineChartBarData line(
      List<FlSpot> spots,
      Color color, {
      bool plan = false,
    }) => LineChartBarData(
      spots: spots,
      color: color,
      barWidth: 2,
      dashArray: plan ? const [6, 4] : null,
      dotData: FlDotData(
        show: !plan,
        checkToShowDot: (spot, _) => spot == spots.last,
      ),
    );
    return _ChartCard(
      title: 'Money left',
      detail: Text(
        heading,
        style: _headline.copyWith(color: below ? palette.debit : null),
      ),
      children: [
        Semantics(
          label: '${Money.format(left.last)} left',
          child: ExcludeSemantics(
            child: SizedBox(
              height: 180,
              child: LineChart(
                duration: context.motion(const Duration(milliseconds: 150)),
                LineChartData(
                  minX: 0,
                  maxX: plan.length.toDouble(),
                  minY: bottom,
                  maxY: top,
                  borderData: FlBorderData(show: false),
                  gridData: _grid(context, step),
                  // The built-in tooltip would show raw paise.
                  lineTouchData: const LineTouchData(enabled: false),
                  titlesData: _axes(
                    context,
                    interval: step,
                    // The end of day i; zero is when it began.
                    day: (i) => i == 0 || (i - 1) % every != 0
                        ? ''
                        : '${plan.days[i - 1].start.day}',
                  ),
                  lineBarsData: [
                    line(
                      [
                        FlSpot(0, plan.pace(0).toDouble()),
                        FlSpot(plan.length.toDouble(), 0),
                      ],
                      palette.textSecondary,
                      plan: true,
                    ),
                    line([
                      for (final (i, paise) in left.indexed)
                        FlSpot(i.toDouble(), paise.toDouble()),
                    ], color),
                  ],
                ),
              ),
            ),
          ),
        ),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            for (final (width, count, color, label) in [
              (16.0, 1, color, 'Left'),
              (4.0, 3, palette.textSecondary, 'Even pace'),
            ])
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 2,
                children: [
                  for (var i = 0; i < count; i++)
                    Container(width: width, height: 2, color: color),
                  const SizedBox(width: 4),
                  Text(label, style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
          ],
        ),
      ],
    );
  }
}

class _EachDay extends StatelessWidget {
  const _EachDay(this.plan);

  final EventPlan plan;

  @override
  Widget build(BuildContext context) {
    final days = plan.days;
    final peak = days.map((d) => d.paise).reduce(max);
    final step = _roundStep(peak.toDouble());
    final every = _labelStep(days.length);
    return _ChartCard(
      title: 'Each day',
      children: [
        if (peak > 0)
          Semantics(
            label: [
              for (final d in days)
                if (d.paise > 0)
                  '${Period.shortDate(d.start)}: ${Money.format(d.paise)}',
            ].join(', '),
            child: ExcludeSemantics(
              child: SizedBox(
                height: 140,
                child: BarChart(
                  duration: context.motion(const Duration(milliseconds: 150)),
                  BarChartData(
                    minY: 0,
                    maxY: peak.toDouble(),
                    alignment: BarChartAlignment.spaceAround,
                    borderData: FlBorderData(show: false),
                    gridData: _grid(context, step),
                    barTouchData: BarTouchData(enabled: false),
                    titlesData: _axes(
                      context,
                      interval: step,
                      day: (i) => i % every == 0 ? '${days[i].start.day}' : '',
                    ),
                    barGroups: [
                      for (final (i, day) in days.indexed)
                        BarChartGroupData(
                          x: i,
                          barRods: [
                            BarChartRodData(
                              toY: day.paise.toDouble(),
                              color: AppColors.expense,
                              // Thinner than its share of a small iPhone.
                              width: (160 / days.length).clamp(1, 20),
                              borderRadius: BorderRadius.vertical(
                                top: Radius.circular(days.length > 40 ? 1 : 4),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        for (final (paise, side) in [
          (plan.paidBefore, 'before'),
          (plan.paidAfter, 'after'),
        ])
          if (paise > 0) Text('${Money.short(paise)} $side the trip'),
      ],
    );
  }
}

/// Payments per category, the largest first.
List<MapEntry<int?, int>> _byCategory(List<TransactionRow> rows) =>
    spendOf(rows).entries.toList()..sort((a, b) => b.value.compareTo(a.value));

String _categoryName(Map<int, Category> categories, int? id) =>
    categories[id]?.name ?? 'Uncategorised';

class _WhereItWent extends StatelessWidget {
  const _WhereItWent(this.rows, this.categories, this.plan);

  final List<TransactionRow> rows;
  final Map<int, Category> categories;
  final EventPlan plan;

  @override
  Widget build(BuildContext context) {
    final spend = _byCategory(rows);
    final total = sumPaise(spend.map((e) => e.value));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 24, 32, 8),
          child: Text(
            'Where it went',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        GroupedCard(
          children: [
            for (final MapEntry(key: id, value: paise) in spend)
              ListTile(
                leading: CategoryAvatar(categories[id]),
                title: NameAndAmounts(
                  name: Text(
                    _categoryName(categories, id),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  amounts: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    spacing: 4,
                    children: [
                      Text(Money.short(paise)),
                      Pill(wholePercentLabel(paise, total)),
                    ],
                  ),
                ),
              ),
            if (plan.refunds > 0)
              ListTile(
                leading: const RingAvatar('↩️', null),
                title: NameAndAmounts(
                  name: const Text('Refunds'),
                  amounts: Text(
                    '+${Money.short(plan.refunds)}',
                    style: TextStyle(color: context.palette.income),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// How it went, once it has ended.
class _Summary extends StatelessWidget {
  const _Summary(this.plan, this.categories, this.rows);

  final EventPlan plan;
  final Map<int, Category> categories;
  final List<TransactionRow> rows;

  @override
  Widget build(BuildContext context) {
    final top = _byCategory(rows).firstOrNull;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: GroupedCard(
        children: [
          for (final (label, detail, paise) in [
            ('Average day', '${plan.length} days', plan.averageDay),
            if (plan.biggestDay case final day?)
              ('Biggest day', dayLabel(day.start), day.paise),
            if (top != null)
              ('Top category', _categoryName(categories, top.key), top.value),
          ])
            ListTile(
              title: NameAndAmounts(
                name: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label),
                    Text(detail, style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
                amounts: Text(Money.short(paise)),
              ),
            ),
        ],
      ),
    );
  }
}

/// Transactions in no event, to add to [event]. With [only] these are the ones
/// already dated inside it, all picked.
class _PickSheet extends ConsumerStatefulWidget {
  const _PickSheet(this.event, this.only);

  final Event event;
  final Set<int>? only;

  @override
  ConsumerState<_PickSheet> createState() => _PickSheetState();
}

class _PickSheetState extends ConsumerState<_PickSheet> {
  late final _picked = {...?widget.only};
  var _saving = false; // a second tap during the pop would close the page below

  Future<void> _add() async {
    HapticFeedback.mediumImpact();
    setState(() => _saving = true);
    await ref.read(databaseProvider).addToEvent(_picked, widget.event.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final only = widget.only;
    final categories = {
      for (final c in ref.watch(categoriesProvider).value ?? const <Category>[])
        c.id: c,
    };
    final accounts = {
      for (final a in ref.watch(accountsProvider).value ?? const <Account>[])
        a.id: a.name,
    };
    final rows = [
      for (final r
          in ref.watch(everyAccountProvider).value ?? const <TransactionRow>[])
        if (r.eventId == null && (only == null || only.contains(r.id))) r,
    ]..sort((a, b) => b.occurredAt.compareTo(a.occurredAt));
    final caption = Theme.of(context).textTheme.bodySmall;
    final year = ref.watch(nowProvider).year;
    return FractionallySizedBox(
      heightFactor: 0.9,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              only == null
                  ? 'Add to ${widget.event.name}'
                  : 'Already spent on these days',
              textAlign: TextAlign.center,
              style: _headline,
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? const Center(child: Text('Nothing to add'))
                : ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, i) {
                      final r = rows[i];
                      final at = r.occurredAt;
                      return CheckboxListTile(
                        key: ValueKey(r.id),
                        value: _picked.contains(r.id),
                        onChanged: (on) => setState(
                          () => on! ? _picked.add(r.id) : _picked.remove(r.id),
                        ),
                        secondary: CategoryAvatar(categories[r.categoryId]),
                        title: NameAndAmounts(
                          name: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                rowTitle(
                                  name: r.counterparty,
                                  note: r.note,
                                  categoryName: categories[r.categoryId]?.name,
                                  type: r.type,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                [
                                  Period.shortDate(at) +
                                      (at.year == year ? '' : ' ${at.year}'),
                                  if (r.accountId != widget.event.accountId)
                                    ?accounts[r.accountId],
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: caption,
                              ),
                            ],
                          ),
                          amounts: Text(
                            (r.type == TransactionType.credit ? '+' : '') +
                                Money.short(r.amountPaise),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            minimum: const EdgeInsets.only(bottom: 16),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Row(
                spacing: 8,
                children: [
                  if (only != null)
                    Expanded(
                      child: TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Not now'),
                      ),
                    ),
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                      ),
                      onPressed: _picked.isEmpty || _saving ? null : _add,
                      child: Text(
                        _picked.isEmpty ? 'Add' : 'Add ${_picked.length}',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

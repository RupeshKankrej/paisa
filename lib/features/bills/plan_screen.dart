import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/glass.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/events.dart';
import '../../domain/goals.dart';
import '../../domain/models.dart';
import '../../domain/row_title.dart';
import '../budgets/category_picker.dart';
import '../buying/waiting_list_screen.dart';
import '../events/event_screen.dart';
import '../expenses/transaction_sheet.dart';
import '../goals/goal_sheet.dart';
import 'bill_sheet.dart';

Future<void> openPlan(BuildContext context, int account) => Navigator.of(
  context,
  rootNavigator: true,
).push(MaterialPageRoute<void>(builder: (_) => PlanScreen(account)));

/// One account's bills: those before the salary day, then the rest (SPEC 5.29),
/// then its goals (5.33), trips and events (5.30). Those trips a savings account
/// pays for are here too, as that has no Plan page.
class PlanScreen extends ConsumerWidget {
  const PlanScreen(this.accountId, {super.key});

  final int accountId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bills = ref.watch(billsProvider);
    final events = ref.watch(eventsProvider);
    final goals = ref.watch(goalsProvider);
    final rows = ref.watch(everyAccountProvider).value;
    final accounts = ref.watch(accountsProvider).value ?? const <Account>[];
    final account = accounts.where((a) => a.id == accountId).firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          accounts.length > 1 && account != null
              ? 'Plan, ${account.name}'
              : 'Plan',
        ),
        actions: [
          IconButton(
            tooltip: 'Add to plan',
            icon: const Icon(Icons.add),
            onPressed: () => _add(context, ref),
          ),
        ],
      ),
      body: bills == null || events == null || goals == null || rows == null
          ? const Center(child: CircularProgressIndicator())
          : _list(
              context,
              ref,
              [
                for (final b in bills)
                  if (b.bill.accountId == accountId) b,
              ],
              [
                for (final e in events)
                  if (e.event.accountId == accountId ||
                      accounts.any(
                        (a) =>
                            a.id == e.event.accountId &&
                            a.kind == AccountKind.savings,
                      ))
                    e,
              ],
              [
                for (final g in goals)
                  if (g.goal.fromAccountId == accountId) g,
              ],
              rows,
            ),
    );
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final add = await showAppSheet<Future<void> Function()>(
      context,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            children: [
              for (final (emoji, label, detail, add) in [
                (
                  '🧾',
                  'Bill or loan',
                  'Due every month',
                  () => showBillSheet(context, account: accountId),
                ),
                (
                  '🧳',
                  'Trip or event',
                  'A budget with dates',
                  () => addEvent(context, ref, accountId),
                ),
                (
                  '🎯',
                  'Goal',
                  'Something to save for',
                  () => showGoalSheet(context, account: accountId),
                ),
              ])
                ListTile(
                  leading: RingAvatar(emoji, null),
                  title: Text(label),
                  subtitle: Text(
                    detail,
                    style: Theme.of(sheet).textTheme.bodySmall,
                  ),
                  onTap: () => Navigator.of(sheet).pop(add),
                ),
            ],
          ),
        ),
      ),
    );
    if (add != null && context.mounted) await add();
  }

  Widget _list(
    BuildContext context,
    WidgetRef ref,
    List<BillFigures> bills,
    List<EventFigures> events,
    List<GoalFigures> goals,
    List<TransactionRow> rows,
  ) {
    if (bills.isEmpty && events.isEmpty && goals.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(
            spacing: 24,
            children: [
              const Text(
                'Add rent, electricity, a loan, a trip or something to save '
                'for, and Paisa sets the money aside until it is paid. Budget '
                'then shows what is safe to spend.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 15),
              ),
              FilledButton(
                onPressed: () => showBillSheet(context, account: accountId),
                child: const Text('Add bill'),
              ),
              OutlinedButton(
                onPressed: () => addEvent(context, ref, accountId),
                child: const Text('Add trip or event'),
              ),
              OutlinedButton(
                onPressed: () => showGoalSheet(context, account: accountId),
                child: const Text('Add goal'),
              ),
              BuyRow(accountId),
            ],
          ),
        ),
      );
    }
    final today = ref.watch(nowProvider);
    final period = Period.containing(today, ref.watch(salaryDayProvider).value);
    final lines = planLines(bills, period, {for (final r in rows) r.id: r});
    final shown = {for (final l in lines) l.figures.bill.id};
    final before = lines.where((l) => l.due.isBefore(period.end)).toList();
    // Paid early, for the next period.
    final after = lines.where((l) => !l.due.isBefore(period.end)).toList();
    final rest = bills.where((b) => !shown.contains(b.bill.id));
    final later = rest.where((b) => !b.bill.isArchived).toList();
    final archived = rest.where((b) => b.bill.isArchived).toList();
    final next = Period.shortDate(period.end);
    bool ended(EventFigures e) => e.plan.phase(today) == EventPhase.ended;
    final past = events.where(ended).toList().reversed;
    final trips = events.where((e) => !ended(e));
    final caption = Theme.of(context).textTheme.bodySmall;
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(32, 24, 32, 8),
      child: Text(text, style: caption),
    );
    Widget bill(BillFigures b) => ListTile(
      leading: RingAvatar(b.bill.emoji, null),
      title: NameAndAmounts(
        name: _Name(b.bill.name, _later(b)),
        amounts: Text(Money.short(b.bill.amountPaise)),
      ),
      onTap: () => showBillSheet(context, account: accountId, existing: b),
    );
    String note(GoalPlan plan) {
      final aside = plan.setAside(period);
      return plan.isReached
          ? 'Reached'
          : plan.planned == 0
          ? 'Nothing planned'
          : aside > 0
          ? '${Money.short(aside)} to transfer before $next'
          : 'Transferred until $next';
    }

    return ListView(
      padding: EdgeInsets.only(
        bottom: MediaQuery.paddingOf(context).bottom + 32,
      ),
      children: [
        const SizedBox(height: 8),
        Text('Set aside', textAlign: TextAlign.center, style: caption),
        Center(
          child: HeroAmount(
            setAsideFor(bills, events, goals, accountId, period, today) ?? 0,
          ),
        ),
        heading('Before $next'),
        if (before.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 32, vertical: 8),
            child: Text('Nothing due'),
          )
        else
          GroupedCard(
            children: [for (final l in before) _PlanTile(l, today: today)],
          ),
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: GroupedCard(
            children: [
              ListTile(
                leading: const RingAvatar('💰', null),
                title: Text(
                  ref.watch(salaryDayProvider).value == null
                      ? 'Next month starts'
                      : 'Salary day',
                ),
                trailing: Text(next, style: caption),
              ),
            ],
          ),
        ),
        if (after.isNotEmpty) ...[
          heading('Paid early'),
          GroupedCard(
            children: [for (final l in after) _PlanTile(l, today: today)],
          ),
        ],
        if (later.isNotEmpty) ...[
          heading('Later'),
          GroupedCard(children: [for (final b in later) bill(b)]),
        ],
        if (archived.isNotEmpty) ...[
          heading('Archived'),
          GroupedCard(children: [for (final b in archived) bill(b)]),
        ],
        for (final (title, isArchived) in [
          ('Goals', false),
          ('Archived goals', true),
        ])
          if (goals.where((g) => g.goal.isArchived == isArchived).toList()
              case final list when list.isNotEmpty) ...[
            heading(title),
            GroupedCard(
              children: [
                for (final g in list)
                  GoalTile(g, note: isArchived ? null : note(g.plan)),
              ],
            ),
          ],
        for (final (title, list) in [
          ('Trips and events', trips),
          ('Past trips and events', past),
        ])
          if (list.isNotEmpty) ...[
            heading(title),
            GroupedCard(
              children: [
                for (final e in list) _EventTile(e, today, page: accountId),
              ],
            ),
          ],
        const SizedBox(height: 24),
        BuyRow(accountId),
      ],
    );
  }

  static String _later(BillFigures b) {
    if (b.bill.isArchived) return 'Nothing more due';
    final month = b.schedule.nextMonth;
    if (month == null) return 'Finished';
    return [
      'Next due ${Period.shortDate(b.schedule.dueIn(month))}',
      ?_instalments(b),
    ].join(' · ');
  }
}

String? _instalments(BillFigures b) => switch (b.schedule.instalmentsLeft) {
  null => null,
  1 => '1 instalment left',
  final left => '$left instalments left',
};

class _Name extends StatelessWidget {
  const _Name(this.name, this.detail, {this.alert = false});

  final String name;
  final String detail;
  final bool alert;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      Text(
        detail,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: alert ? context.palette.debit : null),
      ),
    ],
  );
}

class _EventTile extends ConsumerWidget {
  const _EventTile(this.figures, this.today, {required this.page});

  final EventFigures figures;
  final DateTime today;

  /// The account whose Plan page this is on.
  final int page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (event, plan) = (figures.event, figures.plan);
    final payer = event.accountId == page
        ? null
        : (ref.watch(accountsProvider).value ?? const <Account>[])
              .where((a) => a.id == event.accountId)
              .firstOrNull
              ?.name;
    final left = plan.left;
    return ListTile(
      leading: RingAvatar(event.emoji, event.color),
      title: NameAndAmounts(
        name: _Name(
          event.name,
          [
            eventDates(event),
            if (plan.phase(today) == EventPhase.running)
              'day ${plan.dayNumber(today)} of ${plan.length}',
            ?payer,
          ].join(' · '),
        ),
        amounts: Text(
          left < 0 ? '${Money.short(-left)} over' : '${Money.short(left)} left',
          style: left < 0 ? TextStyle(color: context.palette.debit) : null,
        ),
      ),
      onTap: () => openEvent(context, event.id),
    );
  }
}

/// One month of a bill. Its circle settles it; the rest of the row edits it.
class _PlanTile extends ConsumerWidget {
  const _PlanTile(this.line, {required this.today});

  final PlanLine line;
  final DateTime today;

  Bill get _bill => line.figures.bill;

  Future<void> _openCircle(BuildContext context, WidgetRef ref) async {
    HapticFeedback.lightImpact();
    final db = ref.read(databaseProvider);
    final payment = line.payment;
    final row = line.row;
    final choices = <(IconData, String, String, Future<void> Function())>[
      if (payment == null) ...[
        (
          Icons.add,
          'Add its expense',
          'Filled in, for you to check',
          () => openTransactionSheet(
            context,
            ref,
            null,
            null,
            null,
            null,
            null,
            (bill: _bill, month: line.month),
          ),
        ),
        (
          Icons.link,
          'Link an expense',
          'One that is already in Paisa',
          () async {
            final id = await showAppSheet<int>(
              context,
              useSafeArea: true,
              builder: (_) => _LinkSheet(line),
            );
            if (id != null) {
              await db.linkPayment(_bill.id, line.month, id, byUser: true);
            }
          },
        ),
        (
          Icons.redo,
          'Skip this month',
          'Nothing is due and no expense is made',
          () => db.skipBill(_bill.id, line.month),
        ),
      ] else if (row == null)
        (
          Icons.undo,
          'Do not skip',
          'It is due again',
          () => db.unlinkPayment(payment),
        )
      else ...[
        (
          Icons.receipt_long_outlined,
          'See its expense',
          rowTitle(name: row.counterparty, note: row.note, type: row.type),
          () => openTransactionSheet(context, ref, row),
        ),
        (
          Icons.link_off,
          'Not this bill',
          'The bill is due again, and the expense stays',
          () => db.unlinkPayment(payment),
        ),
      ],
    ];
    final picked = await showAppSheet<Future<void> Function()>(
      context,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            children: [
              for (final (icon, label, detail, action) in choices)
                ListTile(
                  leading: Icon(icon),
                  title: Text(label),
                  subtitle: Text(
                    detail,
                    style: Theme.of(sheet).textTheme.bodySmall,
                  ),
                  onTap: () => Navigator.of(sheet).pop(action),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked != null && context.mounted) await picked();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settled = line.payment != null;
    final paid = line.row != null;
    final overdue = !settled && line.due.isBefore(DateUtils.dateOnly(today));
    final detail = [
      Period.shortDate(line.due),
      if (paid) 'Paid' else if (settled) 'Skipped' else if (overdue) 'Overdue',
      if (!settled && _bill.amountVaries) 'Estimate',
      ?_instalments(line.figures),
    ].join(' · ');
    return ListTile(
      contentPadding: const EdgeInsets.only(left: 4, right: 16),
      horizontalTitleGap: 4,
      leading: IconButton(
        tooltip: paid
            ? '${_bill.name}, paid'
            : settled
            ? '${_bill.name}, skipped'
            : 'Pay ${_bill.name}',
        icon: Icon(
          paid
              ? Icons.check_circle
              : settled
              ? Icons.remove_circle_outline
              : Icons.radio_button_unchecked,
          size: 28,
          color: paid ? context.palette.income : context.palette.textSecondary,
        ),
        onPressed: () => _openCircle(context, ref),
      ),
      title: NameAndAmounts(
        name: _Name('${_bill.emoji}  ${_bill.name}', detail, alert: overdue),
        amounts: Text(
          settled && !paid
              ? '—'
              : Money.short(line.row?.amountPaise ?? _bill.amountPaise),
        ),
      ),
      onTap: () => showBillSheet(
        context,
        account: _bill.accountId,
        existing: line.figures,
      ),
    );
  }
}

/// The account's expenses that pay no bill yet, those of the bill's amount
/// first. Returns the one tapped.
class _LinkSheet extends ConsumerWidget {
  const _LinkSheet(this.line);

  final PlanLine line;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bill = line.figures.bill;
    final taken = {
      for (final b in ref.watch(billsProvider) ?? const <BillFigures>[])
        for (final p in b.payments) p.transactionId,
    };
    final categories = {
      for (final c in ref.watch(categoriesProvider).value ?? const <Category>[])
        c.id: c,
    };
    // Or since the period began, for one paid well before its day.
    final early = DateTime(line.due.year, line.due.month, line.due.day - 10);
    final start = Period.containing(
      ref.watch(nowProvider),
      ref.watch(salaryDayProvider).value,
    ).start;
    final from = start.isBefore(early) ? start : early;
    bool fits(TransactionRow r) => r.amountPaise == bill.amountPaise;
    final rows =
        [
          for (final r
              in ref.watch(everyAccountProvider).value ??
                  const <TransactionRow>[])
            if (r.accountId == bill.accountId &&
                r.type == TransactionType.debit &&
                !taken.contains(r.id) &&
                !r.occurredAt.isBefore(from))
              r,
        ]..sort(
          (a, b) => fits(a) != fits(b)
              ? (fits(a) ? -1 : 1)
              : b.occurredAt.compareTo(a.occurredAt),
        );
    return SafeArea(
      child: rows.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                'No expense since ${Period.shortDate(from)} to link.',
                textAlign: TextAlign.center,
              ),
            )
          : ListView.builder(
              shrinkWrap: true,
              itemCount: rows.length,
              itemBuilder: (context, i) {
                final r = rows[i];
                return ListTile(
                  leading: CategoryAvatar(categories[r.categoryId]),
                  title: NameAndAmounts(
                    name: _Name(
                      rowTitle(
                        name: r.counterparty,
                        note: r.note,
                        categoryName: categories[r.categoryId]?.name,
                        type: r.type,
                      ),
                      Period.shortDate(r.occurredAt),
                    ),
                    amounts: Text(Money.short(r.amountPaise)),
                  ),
                  onTap: () => Navigator.of(context).pop(r.id),
                );
              },
            ),
    );
  }
}

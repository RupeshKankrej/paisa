import '../../core/money.dart';
import '../../core/period.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/accounts.dart';
import '../../domain/budget.dart';
import '../../domain/models.dart';
import '../../domain/quanto_csv.dart';
import 'workbook.dart';

const _prompt = '''
# Paisa: my spending data

You are helping me understand my personal finances. Use only the data below, and
say so when it cannot answer something. Please give me:

1. A short summary of where my money goes and how that has changed over time.
2. The categories and months that stand out, with the figures behind them.
3. Recurring payments and habits you can see in the transactions.
4. How I am doing against my salary and category limits.
5. Three specific changes that would save the most, each with an estimated
   monthly amount in rupees.

Ask me anything you need to know before drawing a conclusion you are unsure of.

## How to read this data

- Amounts are Indian rupees, as plain numbers.
- `expense` is money out and `income` is money in.
- "Salary setting" is the monthly salary I entered. "Income received" is what was
  recorded as coming in, so it can include that same salary; do not add them.
- Accounts are separate. Salary and limits belong to one account; a savings account
  has no salary. Compare spending only with its own account's salary and limits.
- Uncategorised rows are real spending that I have not tagged yet.
- Transfers between my own accounts are listed on their own. They are neither
  spending nor income, but one out of a salary account does lower what is left of
  that month's salary.
- Investments are listed on their own. I typed in the units; a price is one I
  typed in or, for a mutual fund, one AMFI published. Buying and selling them is
  neither spending nor income either, but a purchase from a salary account lowers
  what is left of that month's salary. They are here to complete the picture; I
  am not asking for investment advice.
''';

String _rupees(int paise) =>
    '${paise < 0 ? '-' : ''}${Money.keypadText(paise.abs())}';

String _plain(String figure) => figure.replaceAll(RegExp('[₹,]'), '');

/// Everything an AI needs to analyse the finances, as one Markdown file to paste
/// or attach. Raw message text, ref and account numbers add nothing to an
/// analysis, so they stay out of a file that leaves for another company.
String aiReport(WorkbookData data, DateTime now) {
  final names = {for (final c in data.categories) c.id: c.name};
  final accounts = {for (final a in data.accounts) a.id: _accountName(a)};
  final rows = data.rows.toList()
    ..sort((a, b) => a.occurredAt.compareTo(b.occurredAt));
  final byMonth = <String, List<int>>{};
  for (final (i, r) in rows.indexed) {
    (byMonth[Period.containing(r.occurredAt, data.salaryDay).key] ??= []).add(
      i,
    );
  }
  final months = byMonth.keys.toList()..sort();

  final out = StringBuffer(_prompt)
    ..writeln()
    ..writeln('## Overview')
    ..writeln()
    ..writeln('- Exported: ${_date(now)}')
    ..writeln('- Transactions: ${rows.length}')
    ..writeln(
      '- Months run ${data.salaryDay == null ? 'by calendar' : 'from salary day '
                '${data.salaryDay}, named after the month they end in'}',
    )
    ..writeln()
    ..writeln('## Accounts')
    ..writeln()
    ..writeln('| Account | Kind |')
    ..writeln('| --- | --- |');
  for (final a in data.accounts) {
    out.writeln('| ${_cell(_accountName(a))} | ${kindLabel(a.kind)} |');
  }
  out
    ..writeln()
    ..writeln('## Months')
    ..writeln()
    ..writeln(
      '| Month | Account | Salary setting | Income received | Spent '
      '| Transactions |',
    )
    ..writeln('| --- | --- | --- | --- | --- | --- |');
  // Each account's rows in each month it has any.
  final parts = [
    for (final month in months)
      for (final a in data.accounts)
        (
          month: month,
          account: a,
          rows: rowsOf([for (final i in byMonth[month]!) rows[i]], a.id),
        ),
  ].where((p) => p.rows.isNotEmpty).toList();
  for (final (:month, :account, rows: inMonth) in parts) {
    int total(TransactionType type) => sumPaise(
      inMonth.where((r) => r.type == type).map((r) => r.amountPaise),
    );
    final salary = resolveAmount(salaryOf(account, data.salaries), month);
    final setting = account.kind == AccountKind.savings
        ? 'none'
        : salary == null
        ? 'not set'
        : _rupees(salary);
    out.writeln(
      '| $month | ${_cell(_accountName(account))} | $setting '
      '| ${_rupees(total(TransactionType.credit))} '
      '| ${_rupees(total(TransactionType.debit))} | ${inMonth.length} |',
    );
  }

  out
    ..writeln()
    ..writeln('## Spending by category and month')
    ..writeln()
    ..writeln('| Month | Account | Category | Spent | Limit |')
    ..writeln('| --- | --- | --- | --- | --- |');
  for (final (:month, :account, rows: inMonth) in parts) {
    final sorted = spendOf(inMonth).entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final MapEntry(key: id, value: paise) in sorted) {
      final limit = resolveAmount(
        data.budgets[account.id]?[id] ?? const {},
        month,
      );
      out.writeln(
        '| $month | ${_cell(_accountName(account))} '
        '| ${_cell(names[id] ?? 'Uncategorised')} | ${_rupees(paise)} '
        '| ${limit == null ? 'none' : _rupees(limit)} |',
      );
    }
  }

  final trips = {for (final e in data.events) e.event.id: e.event.name};
  final tripColumn = trips.isEmpty ? '' : ',trip';
  out
    ..writeln()
    ..writeln('## All transactions')
    ..writeln()
    ..writeln('```csv')
    ..writeln('date,type,amount,category,account,name,note$tripColumn');
  for (final r in rows) {
    out.writeln(
      [
        _date(r.occurredAt),
        r.type == TransactionType.debit ? 'expense' : 'income',
        _rupees(r.amountPaise),
        names[r.categoryId] ?? 'Uncategorised',
        accounts[r.accountId] ?? '',
        r.counterparty ?? '',
        r.note ?? '',
        if (trips.isNotEmpty) trips[r.eventId] ?? '',
      ].map(csvField).join(','),
    );
  }
  out.writeln('```');

  final goals = {for (final g in data.goals) g.goal.id: g.goal.name};
  if (data.transfers.isNotEmpty) {
    out
      ..writeln()
      ..writeln('## Transfers between my accounts')
      ..writeln()
      ..writeln('```csv')
      ..writeln('date,amount,from,to,note${goals.isEmpty ? '' : ',goal'}');
    final transfers = data.transfers.toList()
      ..sort((a, b) => a.occurredAt.compareTo(b.occurredAt));
    for (final t in transfers) {
      out.writeln(
        [
          _date(t.occurredAt),
          _rupees(t.amountPaise),
          accounts[t.fromAccount] ?? '',
          accounts[t.toAccount] ?? '',
          t.note ?? '',
          if (goals.isNotEmpty) goals[t.goalId] ?? '',
        ].map(csvField).join(','),
      );
    }
    out.writeln('```');
  }

  if (data.bills.isNotEmpty) {
    out
      ..writeln()
      ..writeln('## Bills and loans')
      ..writeln()
      ..writeln(
        'Due every month. A paid one is already in the transactions above, so '
        'do not add these to the spending.',
      )
      ..writeln()
      ..writeln(
        '| Bill | Account | Category | Amount | Due day | Instalments left '
        '| Next due |',
      )
      ..writeln('| --- | --- | --- | --- | --- | --- | --- |');
    for (final b in data.bills) {
      final next = b.schedule.nextMonth;
      out.writeln(
        '| ${_cell(b.bill.name)} '
        '| ${_cell(accounts[b.bill.accountId] ?? '')} '
        '| ${_cell(names[b.bill.categoryId] ?? 'none')} '
        '| ${b.bill.amountVaries ? 'about ' : ''}'
        '${_rupees(b.bill.amountPaise)} '
        '| ${b.bill.dueDay} '
        '| ${b.schedule.instalmentsLeft ?? 'not a loan'} '
        '| ${b.bill.isArchived
            ? 'archived'
            : next == null
            ? 'finished'
            : _date(b.schedule.dueIn(next))} |',
      );
    }
  }

  if (data.events.isNotEmpty) {
    out
      ..writeln()
      ..writeln('## Trips and events')
      ..writeln()
      ..writeln(
        'Each has its own budget. What was spent, less refunds, is already in '
        'the transactions above, under the "trip" column. Where limits do not '
        'count it, take it off a category before comparing with its limit.',
      )
      ..writeln()
      ..writeln(
        '| Trip or event | Paid by | First day | Last day | Budget | Spent '
        '| Counts in limits |',
      )
      ..writeln('| --- | --- | --- | --- | --- | --- | --- |');
    for (final e in data.events) {
      out.writeln(
        '| ${_cell(e.event.name)} '
        '| ${_cell(accounts[e.event.accountId] ?? '')} '
        '| ${_date(e.plan.start)} | ${_date(e.plan.end)} '
        '| ${_rupees(e.event.budgetPaise)} | ${_rupees(e.plan.spent)} '
        '| ${e.event.outsideLimits ? 'no' : 'yes'} |',
      );
    }
  }

  if (data.goals.isNotEmpty) {
    out
      ..writeln()
      ..writeln('## Savings goals')
      ..writeln()
      ..writeln(
        'Each is kept in a savings account and fed by the transfers above that '
        'name it. What is saved is part of that account, not extra money.',
      )
      ..writeln()
      ..writeln(
        '| Goal | Kept in | Paid by | Target | Saved | Planned a month '
        '| State |',
      )
      ..writeln('| --- | --- | --- | --- | --- | --- | --- |');
    for (final GoalFigures(:goal, :plan) in data.goals) {
      out.writeln(
        '| ${_cell(goal.name)} '
        '| ${_cell(accounts[goal.accountId] ?? '')} '
        '| ${_cell(accounts[goal.fromAccountId] ?? '')} '
        '| ${_rupees(plan.target)} | ${_rupees(plan.saved)} '
        '| ${_rupees(plan.planned)} '
        '| ${goal.isArchived
            ? 'archived'
            : plan.isReached
            ? 'reached'
            : 'saving'} |',
      );
    }
  }

  if (data.holdings.isNotEmpty) {
    out
      ..writeln()
      ..writeln('## Investments')
      ..writeln()
      ..writeln(
        '| Holding | Kind | Units | Invested | Price | Price date | Value '
        '| Gain or loss |',
      )
      ..writeln('| --- | --- | --- | --- | --- | --- | --- | --- |');
    for (final h in data.holdings) {
      final (price, value, gain) = (h.price, h.value, h.gain);
      out.writeln(
        '| ${_cell(h.holding.name)} '
        '| ${h.holding.kind == HoldingKind.fund ? 'mutual fund' : 'stock'} '
        '| ${_plain(Money.units(h.position.units))} '
        '| ${_rupees(h.position.invested)} '
        '| ${price == null ? 'not set' : _plain(Money.price(price.priceE4))} '
        '| ${price == null ? '' : _date(price.at)} '
        '| ${value == null ? 'not known' : _rupees(value)} '
        '| ${gain == null ? 'not known' : _rupees(gain)} |',
      );
    }
    final trades = [
      for (final h in data.holdings)
        for (final t in h.trades) (name: h.holding.name, trade: t),
    ]..sort((a, b) => a.trade.occurredAt.compareTo(b.trade.occurredAt));
    if (trades.isNotEmpty) {
      out
        ..writeln()
        ..writeln('```csv')
        ..writeln('date,entry,holding,units,amount,account');
      for (final (:name, trade: t) in trades) {
        out.writeln(
          [
            _date(t.occurredAt),
            tradeLabels[t.type]!.toLowerCase(),
            name,
            _plain(Money.units(t.unitsE4)),
            _rupees(t.amountPaise),
            accounts[t.accountId] ?? '',
          ].map(csvField).join(','),
        );
      }
      out.writeln('```');
    }
  }
  return out.toString();
}

// The user may have named an account after its number, which must not leave.
String _accountName(Account a) => switch (a.last4) {
  final digits? => a.name.replaceAll(digits, '••••'),
  null => a.name,
};

String _date(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

// A category name is user text, and a pipe would break the table's columns.
String _cell(String text) => text.replaceAll('|', r'\|');

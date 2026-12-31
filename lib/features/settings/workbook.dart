import 'package:excel/excel.dart';

import '../../core/period.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/balances.dart';
import '../../domain/budget.dart';
import '../../domain/holdings.dart';
import '../../domain/models.dart';
import '../../domain/safe_to_spend.dart';

/// What a workbook is made from; every list is the whole table.
typedef WorkbookData = ({
  List<TransactionRow> rows,
  List<Transfer> transfers,
  List<HoldingFigures> holdings,
  List<BillFigures> bills,
  List<EventFigures> events,
  List<GoalFigures> goals,
  List<Category> categories,
  List<Account> accounts,
  Map<int, Map<int, Map<String?, int>>> budgets, // by account, then category
  Map<int, Map<String?, int>> salaries, // by account
  int? salaryDay,
});

// Indian grouping (SPEC 4.1): Excel formats have no lakh mode, so it goes by size.
final _indian = CustomNumericNumFormat(
  formatCode:
      r'[>=10000000]##\,##\,##\,##0.00;[>=100000]##\,##\,##0.00;##,##0.00',
);
const _bold = true;

/// `Paisa_2026-10.xlsx`, or its real dates in salary-day mode (SPEC 5.10).
String workbookFileName(String month, int? salaryDay) {
  if (salaryDay == null || salaryDay == 1) return 'Paisa_$month.xlsx';
  final period = Period.forMonthKey(month, salaryDay);
  final last = period.end.subtract(const Duration(hours: 12));
  return 'Paisa_${_isoDate(period.start)}_${_isoDate(last)}.xlsx';
}

/// The Expenses, Income and Summary sheets of SPEC 5.10 for one period, and
/// Transfers when it has any. Investments has what is held now, whatever the
/// period, then the period's purchases and sales.
List<int> monthWorkbook(WorkbookData data, String month, {DateTime? now}) {
  final excel = Excel.createExcel();
  final rows = _rowsIn(data, month);
  final first = excel.getDefaultSheet()!;
  excel.rename(first, 'Expenses');
  _writeRows(excel['Expenses'], data, rows, TransactionType.debit);
  _writeRows(excel['Income'], data, rows, TransactionType.credit);
  _writeSummary(excel['Summary'], data, month, rows, now ?? DateTime.now());
  final transfers = _transfersIn(data, month);
  if (transfers.isNotEmpty) {
    _writeTransfers(excel['Transfers'], data, transfers);
  }
  _writeInvestments(excel, data, _tradesIn(data, month));
  return excel.encode()!;
}

/// One sheet per period with data, oldest first, stacking the same three parts,
/// then Investments with every purchase and sale.
List<int> allMonthsWorkbook(WorkbookData data, {DateTime? now}) {
  final excel = Excel.createExcel();
  final first = excel.getDefaultSheet()!;
  final months = {
    for (final r in data.rows)
      Period.containing(r.occurredAt, data.salaryDay).key,
    for (final t in data.transfers)
      Period.containing(t.occurredAt, data.salaryDay).key,
    // One with no account changed no month.
    for (final t in _trades(data))
      if (t.accountId != null)
        Period.containing(t.occurredAt, data.salaryDay).key,
  }.toList()..sort();
  if (months.isEmpty) {
    excel[first].appendRow([TextCellValue('No transactions')]);
    _writeInvestments(excel, data, _trades(data));
    return excel.encode()!;
  }
  excel.rename(first, months.first);
  for (final month in months) {
    final sheet = excel[month];
    final rows = _rowsIn(data, month);
    sheet.appendRow([TextCellValue('Expenses')]);
    _writeRows(sheet, data, rows, TransactionType.debit);
    sheet.appendRow([TextCellValue('')]);
    sheet.appendRow([TextCellValue('Income')]);
    _writeRows(sheet, data, rows, TransactionType.credit);
    sheet.appendRow([TextCellValue('')]);
    final transfers = _transfersIn(data, month);
    if (transfers.isNotEmpty) {
      sheet.appendRow([TextCellValue('Transfers')]);
      _writeTransfers(sheet, data, transfers);
      sheet.appendRow([TextCellValue('')]);
    }
    _writeSummary(sheet, data, month, rows, now ?? DateTime.now());
  }
  _writeInvestments(excel, data, _trades(data));
  return excel.encode()!;
}

List<TransactionRow> _rowsIn(WorkbookData data, String month) {
  final period = Period.forMonthKey(month, data.salaryDay);
  return [
    for (final r in data.rows)
      if (!r.occurredAt.isBefore(period.start) &&
          r.occurredAt.isBefore(period.end))
        r,
  ]..sort((a, b) => a.occurredAt.compareTo(b.occurredAt));
}

List<Transfer> _transfersIn(WorkbookData data, String month) =>
    transfersIn(data.transfers, Period.forMonthKey(month, data.salaryDay))
      ..sort((a, b) => a.occurredAt.compareTo(b.occurredAt));

Iterable<Trade> _trades(WorkbookData data) =>
    data.holdings.expand((h) => h.trades);

List<Trade> _tradesIn(WorkbookData data, String month) =>
    tradesIn(_trades(data), Period.forMonthKey(month, data.salaryDay));

const tradeLabels = {
  TradeType.opening: 'Starting units',
  TradeType.buy: 'Bought',
  TradeType.sell: 'Sold',
};

/// Every holding as it is now, then [trades], on a sheet of their own as they
/// are neither spending nor income (SPEC 5.22). Nothing without a holding.
void _writeInvestments(Excel excel, WorkbookData data, Iterable<Trade> trades) {
  if (data.holdings.isEmpty) return;
  final sheet = excel['Investments'];
  final accounts = {for (final a in data.accounts) a.id: a.name};
  final names = {for (final h in data.holdings) h.holding.id: h.holding.name};
  _appendBold(sheet, [
    for (final title in [
      'Holding',
      'Kind',
      'Units',
      'Invested',
      'Price',
      'Price date',
      'Value',
      'Gain or loss',
      '%',
    ])
      TextCellValue(title),
  ]);
  for (final h in data.holdings) {
    final (price, value, gain) = (h.price, h.value, h.gain);
    final invested = h.position.invested;
    final percent = gain == null ? null : gainPercent(gain, invested);
    sheet.appendRow([
      TextCellValue(h.holding.name),
      TextCellValue(
        h.holding.kind == HoldingKind.fund ? 'Mutual fund' : 'Stock',
      ),
      DoubleCellValue(h.position.units / 10000),
      DoubleCellValue(invested / 100),
      if (price == null) null else DoubleCellValue(price.priceE4 / 10000),
      if (price == null)
        TextCellValue('No price')
      else
        DateCellValue(
          year: price.at.year,
          month: price.at.month,
          day: price.at.day,
        ),
      if (value == null) null else DoubleCellValue(value / 100),
      if (gain == null) null else DoubleCellValue(gain / 100),
      if (percent != null) DoubleCellValue(percent / 10000),
    ]);
    final row = sheet.maxRows - 1;
    for (final col in [3, 6, 7]) {
      _formatAmountCell(sheet, row, col);
    }
    if (percent != null) _formatPercentCell(sheet, row, 8);
  }
  final sorted = trades.toList()
    ..sort((a, b) => a.occurredAt.compareTo(b.occurredAt));
  if (sorted.isNotEmpty) {
    sheet.appendRow([TextCellValue('')]);
    _appendBold(sheet, [
      for (final title in [
        'Holding',
        'Entry',
        'Units',
        'Amount',
        'Date',
        'Account',
      ])
        TextCellValue(title),
    ]);
    for (final t in sorted) {
      final at = t.occurredAt;
      sheet.appendRow([
        TextCellValue(names[t.holdingId] ?? ''),
        TextCellValue(tradeLabels[t.type]!),
        DoubleCellValue(t.unitsE4 / 10000),
        DoubleCellValue(t.amountPaise / 100),
        DateCellValue(year: at.year, month: at.month, day: at.day),
        TextCellValue(accounts[t.accountId] ?? ''),
      ]);
      _formatAmountCell(sheet, sheet.maxRows - 1, 3);
    }
  }
  sheet.setColumnWidth(0, 36);
}

/// Apart from expenses and income, as they are neither (SPEC 5.21).
void _writeTransfers(Sheet sheet, WorkbookData data, List<Transfer> transfers) {
  final accounts = {for (final a in data.accounts) a.id: a.name};
  final goals = {for (final g in data.goals) g.goal.id: g.goal.name};
  _appendBold(sheet, [
    for (final title in [
      'Date',
      'Time',
      'From',
      'To',
      'Amount',
      'Note',
      'Goal',
    ])
      TextCellValue(title),
  ]);
  for (final t in transfers) {
    final at = t.occurredAt;
    sheet.appendRow([
      DateCellValue(year: at.year, month: at.month, day: at.day),
      TimeCellValue(hour: at.hour, minute: at.minute),
      TextCellValue(accounts[t.fromAccount] ?? ''),
      TextCellValue(accounts[t.toAccount] ?? ''),
      DoubleCellValue(t.amountPaise / 100),
      TextCellValue(t.note ?? ''),
      TextCellValue(goals[t.goalId] ?? ''),
    ]);
    _formatAmountCell(sheet, sheet.maxRows - 1, 4);
  }
  sheet.setColumnWidth(2, 36);
  sheet.setColumnWidth(3, 18);
}

void _writeRows(
  Sheet sheet,
  WorkbookData data,
  List<TransactionRow> rows,
  TransactionType type,
) {
  final names = {for (final c in data.categories) c.id: c.name};
  final accounts = {for (final a in data.accounts) a.id: a.name};
  final events = {for (final e in data.events) e.event.id: e.event.name};
  final picked = rows.where((r) => r.type == type).toList();
  _appendBold(sheet, [
    TextCellValue('Date'),
    TextCellValue('Time'),
    TextCellValue('Counterparty'),
    TextCellValue('Category'),
    TextCellValue('Amount'),
    TextCellValue('Source'),
    TextCellValue('Note'),
    TextCellValue('Ref no'),
    TextCellValue('Account'),
    TextCellValue('Trip'),
  ]);
  for (final r in picked) {
    final at = r.occurredAt;
    sheet.appendRow([
      DateCellValue(year: at.year, month: at.month, day: at.day),
      TimeCellValue(hour: at.hour, minute: at.minute),
      TextCellValue(r.counterparty ?? ''),
      TextCellValue(names[r.categoryId] ?? 'Uncategorised'),
      DoubleCellValue(r.amountPaise / 100),
      TextCellValue(switch (r.source) {
        TransactionSource.sms => 'SMS',
        TransactionSource.manual => 'Manual',
        TransactionSource.share => 'Share',
        TransactionSource.email => 'Email',
      }),
      TextCellValue(r.note ?? ''),
      TextCellValue(r.refNo ?? ''),
      TextCellValue(accounts[r.accountId] ?? ''),
      TextCellValue(events[r.eventId] ?? ''),
    ]);
    _formatAmountCell(sheet, sheet.maxRows - 1, 4);
  }
  _appendBold(sheet, [
    TextCellValue('Total'),
    null,
    null,
    null,
    DoubleCellValue(sumPaise(picked.map((r) => r.amountPaise)) / 100),
  ]);
  _formatAmountCell(sheet, sheet.maxRows - 1, 4, bold: true);
  sheet.setColumnWidth(2, 36);
  sheet.setColumnWidth(3, 18);
}

void _writeSummary(
  Sheet sheet,
  WorkbookData data,
  String month,
  List<TransactionRow> rows,
  DateTime now,
) {
  final used = {
    for (final r in rows) r.accountId,
    for (final t in _transfersIn(data, month)) ...[t.fromAccount, t.toAccount],
    for (final t in _tradesIn(data, month)) ?t.accountId,
  };
  final accounts = [
    for (final a in data.accounts)
      if (!a.isArchived || used.contains(a.id)) a,
  ];
  for (final (i, a) in accounts.indexed) {
    if (accounts.length > 1) {
      if (i > 0) sheet.appendRow([TextCellValue('')]);
      _appendBold(sheet, [TextCellValue(a.name)]);
    }
    _writeAccountSummary(sheet, data, month, a, rowsOf(rows, a.id), now);
  }
}

/// One account's salary and limits, never mixed with another's (SPEC 5.20).
void _writeAccountSummary(
  Sheet sheet,
  WorkbookData data,
  String month,
  Account account,
  List<TransactionRow> rows,
  DateTime now,
) {
  final spend = spendOf(rows);
  final spent = sumPaise(spend.values);
  final outside = outsideLimits(rows, data.events.map((e) => e.event));
  final budgets = data.budgets[account.id] ?? const {};
  final salary = resolveAmount(salaryOf(account, data.salaries), month);

  void amountRow(String label, int? paise) {
    sheet.appendRow([
      TextCellValue(label),
      if (paise != null) DoubleCellValue(paise / 100),
    ]);
    if (paise != null) _formatAmountCell(sheet, sheet.maxRows - 1, 1);
  }

  final hasSalary = account.kind == AccountKind.salary;
  if (hasSalary) amountRow('Salary', salary);
  amountRow('Total spent', spent);
  final transfers = transferTotals(_transfersIn(data, month), account.id);
  if (transfers.out > 0) amountRow('Transferred out', transfers.out);
  if (transfers.into > 0) amountRow('Transferred in', transfers.into);
  final trades = tradeTotals(_tradesIn(data, month), account.id);
  if (trades.out > 0) amountRow('Invested', trades.out);
  if (trades.into > 0) amountRow('From investments', trades.into);
  if (hasSalary) {
    final moved = addMoved(transfers, trades);
    final left = leftThisMonth(salary, spent, moved);
    amountRow('Remaining', left);
    // Only the month it is now has something to set aside (SPEC 5.29).
    final period = Period.forMonthKey(month, data.salaryDay);
    final safe = safeToSpend(
      left: left,
      setAside: setAsideFor(
        data.bills,
        data.events,
        data.goals,
        account.id,
        period,
        now,
      ),
      period: period,
      today: now,
    );
    if (safe != null) {
      amountRow('Set aside', safe.setAside);
      amountRow('Safe to spend', safe.safe);
    }
  }
  sheet.appendRow([TextCellValue('')]);
  _appendBold(sheet, [
    TextCellValue('Category'),
    TextCellValue('Limit'),
    TextCellValue('Spent'),
    TextCellValue('Remaining'),
    TextCellValue('% used'),
    if (outside.isNotEmpty) TextCellValue('On trips'),
  ]);

  // What was spent on trips is in Spent, but the limit does not count it.
  void categoryRow(String name, int? limit, int spent, int trips) {
    sheet.appendRow([
      TextCellValue(name),
      if (limit == null) null else DoubleCellValue(limit / 100),
      DoubleCellValue(spent / 100),
      if (limit == null)
        null
      else
        DoubleCellValue((limit - spent + trips) / 100),
      if (limit != null && limit > 0)
        DoubleCellValue((spent - trips) / limit)
      else if (trips > 0)
        null,
      if (trips > 0) DoubleCellValue(trips / 100),
    ]);
    final row = sheet.maxRows - 1;
    if (limit != null) {
      _formatAmountCell(sheet, row, 1);
      _formatAmountCell(sheet, row, 3);
      if (limit > 0) _formatPercentCell(sheet, row, 4);
    }
    _formatAmountCell(sheet, row, 2);
    if (trips > 0) _formatAmountCell(sheet, row, 5);
  }

  if (spend[null] case final paise? when paise > 0) {
    categoryRow('Uncategorised', null, paise, outside[null] ?? 0);
  }
  for (final c in data.categories) {
    final spentHere = spend[c.id];
    final listed = c.type == CategoryType.expense && !c.isArchived;
    if (!listed && spentHere == null) continue;
    final limit = resolveAmount(budgets[c.id] ?? const {}, month);
    categoryRow(c.name, limit, spentHere ?? 0, outside[c.id] ?? 0);
  }
}

void _appendBold(Sheet sheet, List<CellValue?> cells) {
  sheet.appendRow(cells);
  final row = sheet.maxRows - 1;
  for (var col = 0; col < cells.length; col++) {
    if (cells[col] == null) continue;
    sheet
        .cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row))
        .cellStyle = CellStyle(
      bold: _bold,
    );
  }
}

void _formatAmountCell(Sheet sheet, int row, int col, {bool bold = false}) {
  sheet
      .cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row))
      .cellStyle = CellStyle(
    bold: bold,
    numberFormat: _indian,
  );
}

void _formatPercentCell(Sheet sheet, int row, int col) {
  sheet
      .cell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row))
      .cellStyle = CellStyle(
    numberFormat: NumFormat.standard_10,
  );
}

String _isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

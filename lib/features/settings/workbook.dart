import 'package:excel/excel.dart';

import '../../core/period.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/balances.dart';
import '../../domain/budget.dart';
import '../../domain/models.dart';

/// What a workbook is made from; every list is the whole table.
typedef WorkbookData = ({
  List<TransactionRow> rows,
  List<Transfer> transfers,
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
/// Transfers when it has any.
List<int> monthWorkbook(WorkbookData data, String month) {
  final excel = Excel.createExcel();
  final rows = _rowsIn(data, month);
  final first = excel.getDefaultSheet()!;
  excel.rename(first, 'Expenses');
  _writeRows(excel['Expenses'], data, rows, TransactionType.debit);
  _writeRows(excel['Income'], data, rows, TransactionType.credit);
  _writeSummary(excel['Summary'], data, month, rows);
  final transfers = _transfersIn(data, month);
  if (transfers.isNotEmpty) {
    _writeTransfers(excel['Transfers'], data, transfers);
  }
  return excel.encode()!;
}

/// One sheet per period with data, oldest first, stacking the same three parts.
List<int> allMonthsWorkbook(WorkbookData data) {
  final excel = Excel.createExcel();
  final first = excel.getDefaultSheet()!;
  final months = {
    for (final r in data.rows)
      Period.containing(r.occurredAt, data.salaryDay).key,
    for (final t in data.transfers)
      Period.containing(t.occurredAt, data.salaryDay).key,
  }.toList()..sort();
  if (months.isEmpty) {
    excel[first].appendRow([TextCellValue('No transactions')]);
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
    _writeSummary(sheet, data, month, rows);
  }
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

/// Apart from expenses and income, as they are neither (SPEC 5.21).
void _writeTransfers(Sheet sheet, WorkbookData data, List<Transfer> transfers) {
  final accounts = {for (final a in data.accounts) a.id: a.name};
  _appendBold(sheet, [
    for (final title in ['Date', 'Time', 'From', 'To', 'Amount', 'Note'])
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
      }),
      TextCellValue(r.note ?? ''),
      TextCellValue(r.refNo ?? ''),
      TextCellValue(accounts[r.accountId] ?? ''),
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
) {
  final used = {
    for (final r in rows) r.accountId,
    for (final t in _transfersIn(data, month)) ...[t.fromAccount, t.toAccount],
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
    _writeAccountSummary(sheet, data, month, a, rowsOf(rows, a.id));
  }
}

/// One account's salary and limits, never mixed with another's (SPEC 5.20).
void _writeAccountSummary(
  Sheet sheet,
  WorkbookData data,
  String month,
  Account account,
  List<TransactionRow> rows,
) {
  final spend = spendOf(rows);
  final spent = sumPaise(spend.values);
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
  if (hasSalary) {
    amountRow('Remaining', leftThisMonth(salary, spent, transfers));
  }
  sheet.appendRow([TextCellValue('')]);
  _appendBold(sheet, [
    TextCellValue('Category'),
    TextCellValue('Limit'),
    TextCellValue('Spent'),
    TextCellValue('Remaining'),
    TextCellValue('% used'),
  ]);

  void categoryRow(String name, int? limit, int spent) {
    sheet.appendRow([
      TextCellValue(name),
      if (limit == null) null else DoubleCellValue(limit / 100),
      DoubleCellValue(spent / 100),
      if (limit == null) null else DoubleCellValue((limit - spent) / 100),
      if (limit != null && limit > 0) DoubleCellValue(spent / limit),
    ]);
    final row = sheet.maxRows - 1;
    if (limit != null) {
      _formatAmountCell(sheet, row, 1);
      _formatAmountCell(sheet, row, 3);
      if (limit > 0) {
        sheet
            .cell(CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: row))
            .cellStyle = CellStyle(
          numberFormat: NumFormat.standard_10,
        );
      }
    }
    _formatAmountCell(sheet, row, 2);
  }

  if ((spend[null] ?? 0) > 0) categoryRow('Uncategorised', null, spend[null]!);
  for (final c in data.categories) {
    final spentHere = spend[c.id];
    final listed = c.type == CategoryType.expense && !c.isArchived;
    if (!listed && spentHere == null) continue;
    final limit = resolveAmount(budgets[c.id] ?? const {}, month);
    categoryRow(c.name, limit, spentHere ?? 0);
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

String _isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

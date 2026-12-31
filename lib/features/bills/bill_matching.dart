import 'package:drift/drift.dart' show Value;

import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../domain/bills.dart';
import '../../domain/models.dart';

/// The transactions the user is still to be asked about, by id.
const _askedKey = 'bill_questions';

/// A month of [bill] that a bank message may pay. [typed] is the expense already
/// entered by hand for it, which the message then joins.
typedef BillMatch = ({
  Bill bill,
  String month,
  TransactionRow? typed,
  BillFit fit,
});

/// A bank message that may pay a bill, for the user to say (SPEC 5.29).
typedef BillQuestion = ({TransactionRow row, List<BillMatch> matches});

Future<TransactionRow?> _rowOf(AppDatabase db, int id) => (db.select(
  db.transactions,
)..where((t) => t.id.equals(id))).getSingleOrNull();

/// Every bill that [row], a payment not linked to one, may pay.
Future<List<BillMatch>> _matches(AppDatabase db, TransactionRow row) async {
  if (row.type != TransactionType.debit ||
      row.rawText == null ||
      await db.paymentBy(row.id) != null) {
    return const [];
  }
  final payee = row.bankPayee;
  final found = <BillMatch>[];
  for (final figures in await db.billFigures()) {
    final (bill, schedule) = (figures.bill, figures.schedule);
    if (bill.isArchived || bill.accountId != row.accountId) continue;
    final byPayee = samePayee(bill.payee, payee);
    final fit = billFit(
      byPayee: byPayee,
      sameAmount: bill.amountPaise == row.amountPaise,
      varies: bill.amountVaries,
    );

    BillMatch? typed;
    for (final p in figures.payments) {
      if (!schedule.covers(p.dueMonth, row.occurredAt)) continue;
      final entry = p.transactionId == null
          ? null
          : await _rowOf(db, p.transactionId!);
      if (entry == null ||
          entry.rawText != null ||
          entry.source != TransactionSource.manual ||
          entry.accountId != row.accountId ||
          entry.occurredAt.difference(row.occurredAt).abs() > typedWindow) {
        continue;
      }
      // Another amount than was typed may be another payment, and joining would
      // lose it, so that is asked.
      final same = entry.amountPaise == row.amountPaise;
      if (!same && fit != BillFit.yes) continue;
      typed = (
        bill: bill,
        month: p.dueMonth,
        typed: entry,
        fit: same && byPayee ? BillFit.yes : BillFit.ask,
      );
      if (typed.fit == BillFit.yes) break;
    }
    if (typed != null) found.add(typed);
    if (typed?.fit == BillFit.yes || fit == BillFit.no) continue;
    if (schedule.monthFor(row.occurredAt) case final month?) {
      found.add((
        bill: bill,
        month: month,
        typed: null,
        fit: typed == null ? fit : BillFit.ask,
      ));
    }
  }
  return found;
}

/// Links a new bank message to the one bill it fits, or notes that the user is
/// to be asked. [id] is its transaction, which may be a transfer by now.
Future<void> offerToBills(AppDatabase db, int id) async {
  final row = await _rowOf(db, id);
  if (row == null) return;
  final matches = await _matches(db, row);
  final sure = matches.where((m) => m.fit == BillFit.yes).toList();
  if (sure.length == 1) {
    await _settle(db, row, sure.single, byUser: false);
  } else if (matches.isNotEmpty) {
    await _setAsked(db, {...await _asked(db), id});
  }
}

/// A bill ticked on the widget (SPEC 5.32): adds its expense, as the circle on
/// the Plan page does. A bank message still being asked about for that month is
/// the payment itself, and the tick is the answer. False when nothing was to be
/// done: the month is settled, or the bill deleted, archived or changed since.
Future<bool> payTickedBill(
  AppDatabase db,
  int id,
  String month,
  DateTime at,
) async {
  final figures = (await db.billFigures())
      .where((f) => f.bill.id == id)
      .firstOrNull;
  if (figures == null || !figures.schedule.isUnpaid(month)) return false;
  final bill = figures.bill;

  final asked = await _asked(db);
  final told = <int>[];
  for (final rowId in asked) {
    final row = await _rowOf(db, rowId);
    if (row == null) continue;
    if ((await _matches(
      db,
      row,
    )).any((m) => m.bill.id == id && m.month == month && m.typed == null)) {
      told.add(rowId);
    }
  }
  if (told.length == 1) {
    await db.linkPayment(id, month, told.single, byUser: true);
    await _setAsked(db, {...asked}..remove(told.single));
    return true;
  }

  // With several, Paisa goes on asking, now also whether one is this entry.
  final added = await db.addTransaction(
    TransactionsCompanion.insert(
      type: TransactionType.debit,
      amountPaise: bill.amountPaise,
      occurredAt: at,
      counterparty: Value(bill.name),
      source: TransactionSource.manual,
      categoryId: Value(bill.categoryId),
      accountId: Value(bill.accountId),
    ),
  );
  await db.linkPayment(id, month, added, byUser: true);
  return true;
}

Future<void> _settle(
  AppDatabase db,
  TransactionRow row,
  BillMatch match, {
  required bool byUser,
}) async {
  if (match.typed case final typed?) {
    await db.deleteTransaction(row.id);
    await db.joinMessage(typed, row);
  } else {
    await db.linkPayment(match.bill.id, match.month, row.id, byUser: byUser);
  }
}

Future<Set<int>> _asked(AppDatabase db) async => {
  for (final id in (await db.setting(_askedKey) ?? '').split(','))
    ?int.tryParse(id),
};

Future<void> _setAsked(AppDatabase db, Set<int> ids) =>
    db.setSetting(_askedKey, ids.isEmpty ? null : ids.join(','));

/// Two entries became one, and the one that stays is asked about instead.
Future<void> moveBillQuestion(AppDatabase db, int from, int to) async {
  final ids = await _asked(db);
  if (ids.remove(from)) await _setAsked(db, {...ids, to});
}

/// Worked out again each time, so a question whose entry is deleted, linked by
/// hand or no longer fits is not shown.
Stream<List<BillQuestion>> watchBillQuestions(AppDatabase db) => db
    .customSelect(
      // Drift shares one stream per SQL text, and 'SELECT 1' is watchQuestions'.
      'SELECT 1 AS bill_questions',
      readsFrom: {db.transactions, db.bills, db.billPayments, db.settings},
    )
    .watch()
    .asyncMap((_) async {
      final questions = <BillQuestion>[];
      for (final id in await _asked(db)) {
        final row = await _rowOf(db, id);
        if (row == null) continue;
        final matches = await _matches(db, row);
        if (matches.isNotEmpty) questions.add((row: row, matches: matches));
      }
      return questions;
    });

/// [match] is the one the user picked, or null for none of them.
Future<void> answerBillQuestion(
  AppDatabase db,
  BillQuestion question,
  BillMatch? match,
) => db.transaction(() async {
  final row = await _rowOf(db, question.row.id);
  final ids = await _asked(db);
  if (row == null || !ids.remove(row.id)) return;
  // Asked again, as either may have changed meanwhile.
  if (match != null && !(await _matches(db, row)).contains(match)) return;
  if (match != null) await _settle(db, row, match, byUser: true);
  await _setAsked(db, ids);
});

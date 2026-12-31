import 'dart:convert';

import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:excel/excel.dart' hide Border;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/app/router.dart';
import 'package:paisa/core/theme/tokens.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/ledger.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/features/bills/bill_matching.dart';
import 'package:paisa/features/bills/plan_screen.dart';
import 'package:paisa/features/ingest/ingest.dart';
import 'package:paisa/features/settings/ai_export.dart';
import 'package:paisa/features/settings/data_transfer.dart';
import 'package:paisa/features/settings/workbook.dart';
import 'package:paisa/main.dart';

/// Bills paid by bank messages and by hand (SPEC 5.29). Every name is invented.
void main() {
  late AppDatabase db;
  var minute = 0;
  final today = DateTime(2027, 1, 8, 9);

  setUp(() {
    minute = 0;
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
  });
  tearDown(() => db.close());

  Future<int> bill(
    String name,
    int paise, {
    int day = 5,
    bool varies = false,
    String? payee,
    int? instalments,
    DateTime? starts,
  }) async {
    await db.saveBill(
      BillsCompanion.insert(
        accountId: 1,
        name: name,
        emoji: '🧾',
        amountPaise: paise,
        amountVaries: Value(varies),
        dueDay: day,
        startsOn: starts ?? DateTime(2027),
        payee: Value(payee),
        instalments: Value(instalments),
      ),
    );
    return (await db.watchBills().first).last.id;
  }

  Future<void> message(
    String rupees,
    String to,
    String day, {
    String source = 'intent',
    String? ref,
  }) {
    final n = minute++;
    return ingestInbox(
      db,
      jsonEncode({
        'text':
            'Sent Rs.$rupees From HDFC Bank A/C *0000 To $to On $day '
            'Ref ${ref ?? 700000000000 + n}',
        'received_at': DateTime.utc(2027, 1, 1, 4, n).toIso8601String(),
        'source': source,
      }),
    );
  }

  Future<int> typed(int paise, DateTime at, {String name = 'My rent'}) =>
      db.addTransaction(
        TransactionsCompanion.insert(
          type: TransactionType.debit,
          amountPaise: paise,
          occurredAt: at,
          counterparty: Value(name),
          source: TransactionSource.manual,
        ),
      );

  Future<List<TransactionRow>> rows() => db.select(db.transactions).get();
  Future<List<(int, String, int?)>> paid() async => [
    for (final p in await db.watchBillPayments().first)
      (p.billId, p.dueMonth, p.transactionId),
  ];
  Future<List<BillQuestion>> asked() => watchBillQuestions(db).first;
  Future<String?> payeeOf(int id) async =>
      (await db.watchBills().first).firstWhere((b) => b.id == id).payee;

  group('a bank message', () {
    test('links by itself when payee and amount fit', () async {
      final rent = await bill('Rent', 2200000, payee: 'sample landlord');
      await message('22000.00', 'SAMPLE LANDLORD', '05/01/27');
      expect(await paid(), [(rent, '2027-01', 1)]);
      expect(await asked(), isEmpty);
      // A second one in the same month pays nothing more.
      await message('22000.00', 'SAMPLE LANDLORD', '06/01/27');
      expect(await paid(), hasLength(1));
      expect(await rows(), hasLength(2));
    });

    test('of a varying bill takes any amount, from its payee only', () async {
      final power = await bill(
        'Electricity',
        150000,
        varies: true,
        payee: 'SAMPLE POWER',
      );
      await message('900.00', 'SAMPLE BAKERY', '05/01/27');
      expect(await paid(), isEmpty);
      expect(await asked(), isEmpty);
      await message('1187.00', 'SAMPLE POWER', '06/01/27');
      expect(await paid(), [(power, '2027-01', 2)]);
    });

    test('with only the amount is asked, and Yes learns the payee', () async {
      final rent = await bill('Rent', 2200000);
      await message('22000.00', 'SAMPLE LANDLORD', '05/01/27');
      expect(await paid(), isEmpty);
      final q = (await asked()).single;
      expect(q.matches.single.month, '2027-01');
      await answerBillQuestion(db, q, q.matches.single);
      expect(await paid(), [(rent, '2027-01', 1)]);
      expect(await payeeOf(rent), 'SAMPLE LANDLORD');
      expect(await asked(), isEmpty);
      await message('22000.00', 'SAMPLE LANDLORD', '05/02/27');
      expect((await paid()).last, (rent, '2027-02', 2));
    });

    test('that fits two bills is asked, and No links nothing', () async {
      await bill('Rent', 2200000, payee: 'SAMPLE LANDLORD');
      await bill('Parking', 2200000, payee: 'SAMPLE LANDLORD');
      await message('22000.00', 'SAMPLE LANDLORD', '05/01/27');
      expect(await paid(), isEmpty);
      final q = (await asked()).single;
      expect(q.matches, hasLength(2));
      await answerBillQuestion(db, q, null);
      expect(await paid(), isEmpty);
      expect(await asked(), isEmpty);
      expect(await rows(), hasLength(1));
    });

    test('of another account, or income, pays nothing', () async {
      await bill('Rent', 2200000, payee: 'SAMPLE LANDLORD');
      final other = await db.saveAccount(
        name: 'Other',
        kind: AccountKind.salary,
        emoji: '💼',
        color: 1,
        last4: '0000',
      );
      await message('22000.00', 'SAMPLE LANDLORD', '05/01/27');
      expect((await rows()).single.accountId, other);
      expect(await paid(), isEmpty);
      expect(await asked(), isEmpty);
    });
  });

  group('a bill paid by hand, then its message', () {
    test('become one entry that keeps what was typed', () async {
      final rent = await bill('Rent', 2200000, payee: 'SAMPLE LANDLORD');
      final id = await typed(2200000, DateTime(2027, 1, 4));
      await db.linkPayment(rent, '2027-01', id, byUser: true);
      await message('22000.00', 'SAMPLE LANDLORD', '05/01/27', ref: '7');
      final row = (await rows()).single;
      expect((row.id, row.counterparty, row.refNo), (id, 'My rent', '7'));
      expect(row.occurredAt, DateTime(2027, 1, 4));
      expect(row.rawText, isNotNull);
      expect(await paid(), [(rent, '2027-01', id)]);
      // Told again by email, it is still one.
      await message(
        '22000.00',
        'SAMPLE LANDLORD',
        '05/01/27',
        ref: '7',
        source: 'share',
      );
      expect(await rows(), hasLength(1));
    });

    test(
      'are asked about when the amounts differ or the payee is new',
      () async {
        final power = await bill(
          'Electricity',
          150000,
          varies: true,
          payee: 'SAMPLE POWER',
        );
        final id = await typed(120000, DateTime(2027, 1, 4));
        await db.linkPayment(power, '2027-01', id, byUser: true);
        await message('1187.00', 'SAMPLE POWER', '05/01/27');
        expect(await rows(), hasLength(2), reason: 'nothing is lost unasked');
        final q = (await asked()).single;
        expect(q.matches.single.typed!.id, id);
        await answerBillQuestion(db, q, q.matches.single);
        expect((await rows()).single.amountPaise, 120000);
        expect(await paid(), [(power, '2027-01', id)]);

        final rent = await bill('Rent', 2200000);
        final own = await typed(2200000, DateTime(2027, 1, 5));
        await db.linkPayment(rent, '2027-01', own, byUser: true);
        expect(await payeeOf(rent), isNull, reason: 'a typed name is no payee');
        await message('22000.00', 'SAMPLE LANDLORD', '05/01/27');
        final next = (await asked()).single;
        await answerBillQuestion(db, next, next.matches.first);
        expect(await rows(), hasLength(2));
        expect(await payeeOf(rent), 'SAMPLE LANDLORD');
      },
    );

    test('a month later pay the next month', () async {
      final rent = await bill('Rent', 2200000, payee: 'SAMPLE LANDLORD');
      final id = await typed(2200000, DateTime(2027, 1, 5));
      await db.linkPayment(rent, '2027-01', id, byUser: true);
      await message('22000.00', 'SAMPLE LANDLORD', '28/01/27');
      expect((await paid()).last, (rent, '2027-02', 2));
    });
  });

  group('the bill is unpaid again, and Undo links it back, after', () {
    late int rent;
    setUp(() async {
      rent = await bill('Rent', 2200000, payee: 'SAMPLE LANDLORD');
      await message('22000.00', 'SAMPLE LANDLORD', '05/01/27');
    });

    test('deleting the expense', () async {
      final row = (await rows()).single;
      final payment = await db.deleteTransaction(row.id);
      expect(await paid(), isEmpty);
      await db.restoreTransaction(row, payment);
      expect(await paid(), [(rent, '2027-01', row.id)]);
      // Not when the bill has gone meanwhile.
      final again = await db.deleteTransaction(row.id);
      await db.deleteBill(rent);
      await db.restoreTransaction(row, again);
      expect(await rows(), [row]);
      expect(await paid(), isEmpty);
    });

    test('marking it as a transfer or an investment', () async {
      final savings = await db.saveAccount(
        name: 'Rainy day',
        kind: AccountKind.savings,
        emoji: '🏦',
        color: 1,
        last4: null,
      );
      await db.markAsTransfer((await rows()).single, savings);
      expect(await rows(), isEmpty);
      expect(await paid(), isEmpty);
      await db.unmarkTransfer((await db.watchTransfers().first).single);
      expect(await paid(), [(rent, '2027-01', (await rows()).single.id)]);

      final fund = await db.addHolding(
        name: 'Sample Index Fund',
        kind: HoldingKind.fund,
        code: null,
      );
      await db.markAsTrade((await rows()).single, fund, units: 10000);
      expect(await paid(), isEmpty);
      await db.unmarkTrade((await db.watchTrades().first).single);
      expect(await paid(), [(rent, '2027-01', (await rows()).single.id)]);
    });

    test('Not this bill, which keeps the expense and is not asked', () async {
      await db.unlinkPayment((await db.watchBillPayments().first).single);
      expect(await paid(), isEmpty);
      expect(await asked(), isEmpty);
      expect(await rows(), hasLength(1));
      expect(await payeeOf(rent), isNull, reason: 'known only from it');
    });
  });

  test('turning the expense into income unlinks it', () async {
    final rent = await bill('Rent', 2200000);
    final id = await typed(2200000, today);
    await db.linkPayment(rent, '2027-01', id, byUser: true);
    await db.updateTransaction(
      id,
      const TransactionsCompanion(type: Value(TransactionType.credit)),
    );
    expect(await paid(), isEmpty);
  });

  test('a category and an account with a bill', () async {
    final rent = await bill('Rent', 1);
    await db.saveBill(
      const BillsCompanion(categoryId: Value(1)),
      existing: (await db.watchBills().first).single,
    );
    await db.deleteCategory(1);
    expect((await db.watchBills().first).single.categoryId, isNull);
    expect(await db.countAccountEntries(1), 1);
    await db.skipBill(rent, '2027-01');
    await db.deleteBill(rent);
    expect(await db.countAccountEntries(1), 0);
  });

  /// Salary 1,00,000 from the 28th; spent 12,345.67; 10,000 moved to savings.
  Future<int> january() async {
    await db.setSalaryDay(28);
    await db.setSalary(1, null, 10000000);
    final savings = await db.saveAccount(
      name: 'Rainy day',
      kind: AccountKind.savings,
      emoji: '🏦',
      color: 1,
      last4: null,
    );
    await typed(1234567, DateTime(2027, 1, 2), name: 'Shopping');
    await db.addTransfer(
      TransfersCompanion.insert(
        fromAccount: 1,
        toAccount: savings,
        amountPaise: 1000000,
        occurredAt: DateTime(2027, 1, 1),
      ),
    );
    return savings;
  }

  /// 22,000 + 1,500 + 9,000; the gym is due on the salary day itself.
  Future<void> januaryBills() async {
    await bill('Rent', 2200000, payee: 'SAMPLE LANDLORD');
    await bill('Electricity', 150000, day: 15, varies: true);
    await bill('Car loan', 900000, day: 27, instalments: 7);
    await bill('Gym', 99900, day: 28);
  }

  Future<WorkbookData> data() async => (
    rows: await rows(),
    transfers: await db.select(db.transfers).get(),
    holdings: await db.holdingFigures(),
    bills: await db.billFigures(),
    events: await db.eventFigures(),
    goals: await db.goalFigures(),
    categories: await db.watchCategories().first,
    accounts: await db.watchAccounts().first,
    budgets: await db.watchBudgetAmounts().first,
    salaries: await db.watchSalaryAmounts().first,
    salaryDay: 28,
  );

  test('exports', () async {
    await january();
    List<String> summary(WorkbookData d, String month) => [
      for (final row in Excel.decodeBytes(
        monthWorkbook(d, month, now: today),
      )['Summary'].rows)
        '${row.first?.value} ${row.elementAtOrNull(1)?.value}',
    ];
    expect(
      summary(await data(), '2027-01').where((l) => l.startsWith('Safe')),
      isEmpty,
    );
    await januaryBills();
    expect(
      summary(await data(), '2027-01'),
      containsAll(['Set aside 32500', 'Safe to spend 45154.33']),
    );
    expect(
      summary(await data(), '2026-12').where((l) => l.startsWith('Safe')),
      isEmpty,
    );
    final report = aiReport(await data(), today);
    expect(
      report,
      contains(
        '| Car loan | Salary account | none | 9000 | 27 | 7 | 2027-01-27 |',
      ),
    );
    expect(report, isNot(contains('SAMPLE LANDLORD')));
    final json = jsonDecode(await exportJson(db, today)) as Map;
    expect(json['bills'], hasLength(4));
    expect(json['bill_payments'], isEmpty);
  });

  group('on screen', () {
    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }

    Future<void> pump(WidgetTester tester, {double textScale = 1}) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      router.go('/expenses');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            nowProvider.overrideWithValue(today),
            pickedMonthProvider.overrideWith((ref) => '2027-01'),
            inboxDrainProvider.overrideWithValue(() async {}),
            widgetPublisherProvider.overrideWithValue((_) async {}),
            categoriesPublisherProvider.overrideWithValue((_) async {}),
          ],
          child: const PaisaApp(),
        ),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      });
      await settle(tester);
    }

    testWidgets('nothing changes until there is a bill', (tester) async {
      await tester.runAsync(january);
      await pump(tester);
      expect(find.textContaining('Safe to spend'), findsNothing);
      router.go('/budget');
      await settle(tester);
      expect(find.text('₹77,654.33'), findsOneWidget);
      expect(find.text('of ₹1,00,000.00'), findsOneWidget);
      expect(find.text('Set aside'), findsNothing);
      expect(find.byKey(const Key('safe-ring')), findsNothing);
    });

    testWidgets('January worked by hand, and a paid bill keeps it', (
      tester,
    ) async {
      await tester.runAsync(january);
      await tester.runAsync(januaryBills);
      await pump(tester);
      // 45,154.33 over the 20 days from the 8th to the 27th.
      await tester.tap(find.text('Safe to spend · ₹2,257 a day'));
      await settle(tester);
      expect(find.text('₹45,154.33'), findsOneWidget);
      expect(find.text('₹2,257 a day, 20 days'), findsOneWidget);
      expect(find.text('₹77,654.33 left of ₹1,00,000.00'), findsOneWidget);
      expect(find.text('₹32,500.00'), findsOneWidget);
      expect(find.text('3 bills to pay'), findsOneWidget);

      await tester.runAsync(
        () => message('22000.00', 'SAMPLE LANDLORD', '08/01/27'),
      );
      await settle(tester);
      expect(find.text('₹45,154.33'), findsOneWidget);
      expect(find.text('₹55,654.33 left of ₹1,00,000.00'), findsOneWidget);
      expect(find.text('₹10,500.00'), findsOneWidget);
    });

    testWidgets('short says by how much, with no daily amount', (tester) async {
      await tester.runAsync(january);
      await tester.runAsync(() => bill('Big one', 8000000, day: 20));
      await pump(tester);
      final line = tester.widget<Text>(find.text('Short by ₹2,345.67'));
      expect(line.style?.color, isNot(AppPalette.dark.textPrimary));
      router.go('/budget');
      await settle(tester);
      expect(find.text('Short by ₹2,345.67'), findsWidgets);
      expect(find.textContaining('a day'), findsNothing);
      expect(find.byKey(const Key('safe-ring')), findsNothing);
    });

    testWidgets('Plan: pay with the add sheet, skip, and take both back', (
      tester,
    ) async {
      await tester.runAsync(january);
      await tester.runAsync(januaryBills);
      await pump(tester);
      openPlan(tester.element(find.byType(Scaffold).first), 1);
      await settle(tester);
      expect(find.text('5 Jan · Overdue'), findsOneWidget);
      expect(find.text('15 Jan · Estimate'), findsOneWidget);
      expect(find.text('27 Jan · 7 instalments left'), findsOneWidget);

      Future<void> choose(String circle, String choice) async {
        await tester.tap(find.byTooltip(circle));
        await settle(tester);
        await tester.tap(find.text(choice));
        await settle(tester);
      }

      await choose('Pay Car loan', 'Add its expense');
      expect(
        tester.widget<Text>(find.byKey(const Key('sheet-amount'))).data,
        '₹9,000',
      );
      await tester.tap(find.text('🏠  Housing'));
      await tester.pump();
      await tester.tap(find.byKey(const Key('key-save')));
      await settle(tester);
      expect(find.text('27 Jan · Paid · 6 instalments left'), findsOneWidget);
      final row = (await tester.runAsync(rows))!.last;
      expect((row.counterparty, row.amountPaise), ('Car loan', 900000));

      await choose('Car loan, paid', 'Not this bill');
      expect(find.text('27 Jan · 7 instalments left'), findsOneWidget);
      await choose('Pay Car loan', 'Link an expense');
      await tester.tap(find.text('Car loan').last);
      await settle(tester);
      expect(find.text('27 Jan · Paid · 6 instalments left'), findsOneWidget);

      await choose('Pay Electricity', 'Skip this month');
      expect(find.text('15 Jan · Skipped'), findsOneWidget);
      expect(find.text('₹22,000.00'), findsOneWidget); // only the rent is left
      await choose('Electricity, skipped', 'Do not skip');
      expect(find.text('15 Jan · Estimate'), findsOneWidget);
    });

    testWidgets('a loan is added, then edited by what is left', (tester) async {
      await pump(tester);
      openPlan(tester.element(find.byType(Scaffold).first), 1);
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Add bill'));
      await settle(tester);
      await tester.enterText(
        find.byKey(const Key('category-name')),
        'Phone loan',
      );
      await tester.enterText(find.byKey(const Key('bill-amount')), '2,500.50');
      await tester.enterText(find.byKey(const Key('bill-instalments')), '3');
      await tester.pump();
      final add = find.widgetWithText(FilledButton, 'Add');
      await tester.ensureVisible(add);
      await tester.tap(add);
      await settle(tester);
      expect(find.text('8 Jan · 3 instalments left'), findsOneWidget);
      // In one transaction: the page's own reads cannot run in between.
      await tester.runAsync(
        () => db.transaction(() async {
          final id = await typed(250050, today);
          await db.linkPayment(1, '2027-01', id, byUser: true);
        }),
      );
      await settle(tester);
      await tester.tap(find.text('8 Jan · Paid · 2 instalments left'));
      await settle(tester);
      final save = find.widgetWithText(FilledButton, 'Save');
      await tester.ensureVisible(save);
      expect(find.text('Archive'), findsOneWidget);
      await tester.tap(save);
      await settle(tester);
      expect(find.text('8 Jan · Paid · 2 instalments left'), findsOneWidget);
      final stored = (await tester.runAsync(() => db.watchBills().first))!;
      expect(stored.single.instalments, 3);
    });

    testWidgets('Activity asks, and the answer links', (tester) async {
      await tester.runAsync(() async {
        await bill('Rent', 2200000);
        await message('22000.00', 'SAMPLE LANDLORD', '05/01/27');
      });
      await pump(tester);
      await tester.tap(find.text('Did this pay a bill?'));
      await settle(tester);
      await tester.tap(find.text('Yes, Rent due 5 Jan'));
      await settle(tester);
      expect(await tester.runAsync(paid), [(1, '2027-01', 1)]);
      expect(find.text('No messages to check'), findsOneWidget);
    });

    testWidgets('deleting the expense on Activity, then Undo', (tester) async {
      await tester.runAsync(() async {
        final id = await bill('Rent', 2200000);
        final row = await typed(2200000, today);
        await db.linkPayment(id, '2027-01', row, byUser: true);
      });
      await pump(tester);
      await tester.drag(find.text('My rent'), const Offset(-400, 0));
      await settle(tester);
      expect(await tester.runAsync(paid), isEmpty);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(await tester.runAsync(paid), [(1, '2027-01', 1)]);
    });
  });
}

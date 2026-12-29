import 'dart:convert';

import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:excel/excel.dart' show Excel;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/app/amount_keypad.dart';
import 'package:paisa/app/router.dart';
import 'package:paisa/app/shell_widgets.dart';
import 'package:paisa/core/month_key.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/domain/quanto_csv.dart';
import 'package:paisa/features/ingest/ingest.dart';
import 'package:paisa/features/settings/ai_export.dart';
import 'package:paisa/features/settings/data_transfer.dart';
import 'package:paisa/features/settings/workbook.dart';
import 'package:paisa/main.dart';

const small = Size(375, 667), iphone15 = Size(393, 852);

void main() {
  late AppDatabase db;
  late int salary;
  final month = MonthKey.of(DateTime.now());
  final start = MonthKey.start(month);

  setUp(() async {
    router.go('/expenses');
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
    salary = (await db.defaultAccountId())!;
  });
  tearDown(() => db.close());

  Future<int> addAccount({
    String name = 'Rainy day',
    AccountKind kind = AccountKind.savings,
    String? last4 = '1111',
    bool moveRows = false,
  }) => db.saveAccount(
    name: name,
    kind: kind,
    emoji: '🏦',
    color: 0xFF4CC38A,
    last4: last4,
    moveRows: moveRows,
  );

  Future<void> add(
    int paise, {
    int? account,
    int? category = 2, // Food
    String? name,
    String? last4,
    TransactionType type = TransactionType.debit,
  }) => db.addTransaction(
    TransactionsCompanion.insert(
      type: type,
      amountPaise: paise,
      occurredAt: start.add(const Duration(hours: 9)),
      source: TransactionSource.manual,
      categoryId: Value(category),
      counterparty: Value(name),
      accountLast4: Value(last4),
      bank: Value(last4 == null ? null : Bank.hdfc),
      accountId: Value.absentIfNull(account),
    ),
  );

  // Not the stream: its first event never comes under a widget test's clock.
  Future<List<Account>> stored() async =>
      (await db.select(db.accounts).get())
        ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  Future<List<int?>> accountIds() async => [
    for (final r in await db.select(db.transactions).get()) r.accountId,
  ];

  group('which account a row gets', () {
    String sms(String last4, int ref) => jsonEncode({
      'text':
          'Sent Rs.120.00 From HDFC Bank A/C *$last4 To SAMPLE SHOP '
          'On 30/10/26 Ref $ref',
      'received_at': '2026-10-30T09:00:0${ref % 10}Z',
      'source': 'intent',
    });

    test('a message goes by its digits, else to the default', () async {
      final savings = await addAccount();
      await ingestInbox(db, [sms('1111', 1), sms('2222', 2)].join('\n'));
      expect(await accountIds(), [savings, salary]);
    });

    test('an archived account still gets its own messages', () async {
      final savings = await addAccount();
      await db.setAccountArchived(savings, true);
      await ingestInbox(db, sms('1111', 1));
      expect(await accountIds(), [savings]);
    });

    test('quick add and other new rows follow the default', () async {
      final savings = await addAccount();
      await db.setDefaultAccount(savings);
      await ingestInbox(
        db,
        jsonEncode({
          'source': 'quick_add',
          'received_at': '2026-10-30T09:00:00.123Z',
          'type': 'debit',
          'amount_paise': 100,
        }),
      );
      await add(5);
      expect(await accountIds(), [savings, savings]);
    });

    test('adding an account can bring over the rows with its digits', () async {
      await add(1, last4: '1111');
      await add(2, last4: '2222');
      await add(3);
      expect(await db.countRowsToMove('1111', null, null), 1);
      final savings = await addAccount(moveRows: true);
      expect(await accountIds(), [savings, salary, salary]);
      expect(await db.countRowsToMove('1111', null, savings), 0);
    });
  });

  test('the default account can be neither archived nor deleted', () async {
    await expectLater(db.setAccountArchived(salary, true), throwsStateError);
    await expectLater(db.deleteAccount(salary), throwsStateError);
    final savings = await addAccount();
    await add(1, account: savings);
    // One with transactions cannot be deleted, even past the sheet.
    await expectLater(db.deleteAccount(savings), throwsA(anything));
    await db.setDefaultAccount(savings);
    await db.setAccountArchived(salary, true);
    expect((await db.watchAccounts().first).first.isArchived, isTrue);
  });

  test('order persists', () async {
    final savings = await addAccount();
    await db.reorderAccounts([savings, salary]);
    expect((await db.watchAccounts().first).map((a) => a.id), [
      savings,
      salary,
    ]);
  });

  group('exports', () {
    test('CSV carries account names and matches them back', () async {
      final savings = await addAccount();
      await add(100, name: 'A', account: savings);
      await add(200, name: 'B');
      final csv = await exportCsv(db);
      expect(csv, contains(',A,Rainy day,Expense'));
      expect(csv, contains(',B,Salary account,Expense'));

      final other = AppDatabase(NativeDatabase.memory());
      addTearDown(other.close);
      final own = await other.saveAccount(
        name: 'RAINY DAY',
        kind: AccountKind.savings,
        emoji: '🏦',
        color: 1,
        last4: null,
      );
      final file = csv.replaceFirst('Salary account', 'Unknown bank');
      final plan = await planImport(other, parseQuantoCsv(file));
      await applyImport(other, plan.newRows);
      final rows = await other.select(other.transactions).get();
      expect(
        {for (final r in rows) r.counterparty: r.accountId},
        {'A': own, 'B': await other.defaultAccountId()},
      );
    });

    Future<WorkbookData> data() async => (
      rows: await db.select(db.transactions).get(),
      categories: await db.watchCategories().first,
      accounts: await db.watchAccounts().first,
      budgets: await db.watchBudgetAmounts().first,
      salaries: await db.watchSalaryAmounts().first,
      salaryDay: null,
    );

    test('Excel names the account and measures salary accounts only', () async {
      final savings = await addAccount();
      await add(10000);
      await add(4000, account: savings);
      await db.setSalary(null, 100000);
      await db.setBudget(2, null, 20000);
      final book = Excel.decodeBytes(monthWorkbook(await data(), month));
      expect(
        [for (final r in book['Expenses'].rows.take(3)) '${r[8]?.value}'],
        ['Account', 'Salary account', 'Rainy day'],
      );
      final summary = {
        for (final r in book['Summary'].rows)
          '${r.first?.value}': [for (final c in r.skip(1)) '${c?.value}'],
      };
      expect(summary['Total spent']!.first, '140');
      expect(summary['From savings accounts, not counted below']!.first, '40');
      expect(summary['Remaining']!.first, '900');
      expect(summary['Food']!.take(3), ['200', '100', '100']);
    });

    test('the AI report has names and kinds but never digits', () async {
      final savings = await addAccount(name: 'HDFC 1111');
      await add(10000, last4: '0000');
      await add(4000, account: savings, last4: '1111');
      await db.setSalary(null, 100000);
      final report = aiReport(await data(), DateTime(2026, 11));
      expect(report, contains('| HDFC •••• | Savings |'));
      expect(report, contains('| $month | 1000 | 0 | 140 | 100 | 2 |'));
      expect(report, contains('| $month | Food | 140 | 100 | none |'));
      expect(report, isNot(contains('1111')));
      expect(report, isNot(contains('0000')));
    });
  });

  test('the widget counts salary accounts only', () async {
    final savings = await addAccount();
    await db.setSalary(null, 100000);
    await add(10000);
    await add(4000, account: savings);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    Map<String, dynamic>? last;
    container.listen(widgetSummaryProvider, (_, json) {
      if (json != null) last = jsonDecode(json) as Map<String, dynamic>;
    }, fireImmediately: true);
    Future<void> until(bool Function() ok) async {
      for (var i = 0; i < 200 && !ok(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    await until(() => last?['remaining_paise'] == 90000);
    expect(last!['spent_paise'], 10000);
    expect(last!['remaining_paise'], 90000);
    expect((last!['daily_spent_paise'] as List).first, 10000);
    expect(last!['quick_add_counts'], isTrue);
    await db.setDefaultAccount(savings);
    await until(() => last!['quick_add_counts'] == false);
    expect(last!['quick_add_counts'], isFalse);
  });

  group('screens', () {
    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }

    Future<void> pumpApp(
      WidgetTester tester, {
      Size size = iphone15,
      double text = 1,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = text;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            inboxDrainProvider.overrideWithValue(() async {}),
            widgetPublisherProvider.overrideWithValue((_) async {}),
            categoriesPublisherProvider.overrideWithValue((_) async {}),
          ],
          child: const PaisaApp(),
        ),
      );
      await settle(tester);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      });
    }

    Future<void> tab(WidgetTester tester, String label) async {
      await tester.tap(
        find.descendant(
          of: find.byType(PillNavBar),
          matching: find.text(label),
        ),
      );
      await settle(tester);
    }

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await settle(tester);
    }

    testWidgets('one account: no chips, and its month as before', (
      tester,
    ) async {
      await db.setSalary(null, 100000);
      await add(10000);
      await pumpApp(tester);
      expect(find.text('All accounts'), findsNothing);
      await tap(tester, find.byType(FloatingActionButton));
      expect(find.widgetWithText(ActionChip, 'Salary account'), findsNothing);
      await tester.tapAt(const Offset(200, 5));
      await settle(tester);
      await tab(tester, 'Accounts');
      expect(find.text('Salary account'), findsOneWidget);
      expect(find.text('₹900.00'), findsOneWidget);
      expect(find.text('left this month'), findsOneWidget);
      expect(find.textContaining('Hold and drag'), findsNothing);
    });

    testWidgets('add a savings account, taking its rows along', (tester) async {
      await add(4000, last4: '1111');
      await pumpApp(tester);
      await tab(tester, 'Accounts');
      await tap(tester, find.text('Add account'));
      final save = find.widgetWithText(FilledButton, 'Add');
      bool enabled() => tester.widget<FilledButton>(save).onPressed != null;
      final name = find.byKey(const Key('category-name'));
      final digits = find.byKey(const Key('account-last4'));

      await tester.enterText(name, 'salary ACCOUNT');
      await tester.pump();
      expect(find.text('Already exists'), findsOneWidget);
      expect(enabled(), isFalse);
      await tester.enterText(name, 'Rainy day');
      await tester.enterText(digits, '11x');
      await tester.pump();
      expect(enabled(), isFalse, reason: 'two digits');
      await tester.enterText(digits, '1111');
      await tester.pump();
      expect(enabled(), isTrue);

      await tap(tester, save);
      expect(find.text('Move 1 transaction?'), findsOneWidget);
      await tap(tester, find.text('Move'));
      expect(find.text('Savings · A/c 1111'), findsOneWidget);
      expect(find.text('spent this month'), findsNWidgets(2)); // no salary set
      final added = (await stored()).last;
      expect(added.kind, AccountKind.savings);
      expect(await accountIds(), [added.id]);
    });

    testWidgets('digits another account has are refused', (tester) async {
      await addAccount();
      await pumpApp(tester);
      await tab(tester, 'Accounts');
      await tap(tester, find.text('Salary account'));
      await tester.enterText(find.byKey(const Key('account-last4')), '1111');
      await tester.pump();
      expect(find.text('Already on Rainy day'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
            .onPressed,
        isNull,
      );
    });

    testWidgets('delete when empty, archive when used, neither for default', (
      tester,
    ) async {
      final savings = await addAccount();
      await pumpApp(tester);
      await tab(tester, 'Accounts');
      await tap(tester, find.text('Salary account'));
      expect(find.textContaining('This is the default'), findsOneWidget);
      for (final label in ['Archive', 'Delete', 'Make default']) {
        expect(find.text(label), findsNothing);
      }
      await tester.tapAt(const Offset(200, 5));
      await settle(tester);

      await tap(tester, find.text('Rainy day'));
      expect(find.text('Delete'), findsOneWidget);
      await tester.tapAt(const Offset(200, 5));
      await settle(tester);

      await tester.runAsync(() => add(4000, account: savings));
      await settle(tester);
      await tap(tester, find.text('Rainy day'));
      expect(find.text('Delete'), findsNothing);
      await tap(tester, find.text('Archive'));
      expect(find.text('Archived'), findsOneWidget);
      await tap(tester, find.text('Rainy day'));
      await tap(tester, find.text('Unarchive'));
      expect(find.text('Archived'), findsNothing);
      await tap(tester, find.text('Rainy day'));
      await tap(tester, find.text('Make default'));
      expect(await db.defaultAccountId(), savings);
    });

    testWidgets('a held row drags to a new place', (tester) async {
      final savings = await addAccount();
      await pumpApp(tester);
      await tab(tester, 'Accounts');
      final drag = await tester.startGesture(
        tester.getCenter(find.text('Rainy day')),
      );
      await tester.pump(const Duration(milliseconds: 600));
      for (var i = 0; i < 10; i++) {
        await drag.moveBy(const Offset(0, -12));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await drag.up();
      await settle(tester);
      expect((await stored()).first.id, savings);
    });

    testWidgets('two salary accounts share what is left', (tester) async {
      final second = await addAccount(name: 'Second', kind: AccountKind.salary);
      await db.setSalary(null, 100000);
      await add(10000);
      await add(5000, account: second);
      await pumpApp(tester);
      await tab(tester, 'Accounts');
      expect(find.text('₹850.00'), findsNWidgets(2));
      expect(find.text('left, shared'), findsNWidgets(2));
    });

    testWidgets('savings spending is in Summary but not in Budget', (
      tester,
    ) async {
      final savings = await addAccount();
      await db.setSalary(null, 100000);
      await db.setBudget(2, null, 20000);
      await add(10000);
      await add(4000, account: savings);
      await pumpApp(tester);
      expect(find.text('₹140.00'), findsOneWidget, reason: 'Activity hero');

      await tab(tester, 'Budget');
      expect(find.text('₹900.00'), findsOneWidget, reason: 'the ring');
      expect(find.text('₹100.00 left'), findsOneWidget);

      await tab(tester, 'Summary');
      expect(find.text('₹900.00 left of ₹1,000.00'), findsOneWidget);
      expect(find.text('₹140.00'), findsWidgets);
      expect(find.text('₹100.00 of ₹200.00'), findsOneWidget);

      await tab(tester, 'Accounts');
      expect(find.text('₹900.00'), findsOneWidget);
      expect(find.text('₹40.00'), findsOneWidget);
    });

    testWidgets('the filter narrows Activity and Summary to an account', (
      tester,
    ) async {
      final savings = await addAccount();
      await db.setSalary(null, 100000);
      await add(10000, name: 'Lunch');
      await add(4000, name: 'Gift', account: savings);
      await pumpApp(tester);
      await tap(tester, find.widgetWithText(ChoiceChip, 'All accounts'));
      await tap(tester, find.text('Rainy day'));
      expect(find.widgetWithText(ChoiceChip, 'Rainy day'), findsOneWidget);
      expect(find.text('Gift'), findsOneWidget);
      expect(find.text('Lunch'), findsNothing);
      expect(find.text('₹40.00'), findsOneWidget, reason: 'hero');

      await tab(tester, 'Summary');
      expect(find.text('₹40.00'), findsWidgets);
      expect(find.textContaining('left of'), findsNothing);

      // A row saved into another account clears the filter, so it is seen.
      await tab(tester, 'Activity');
      await tap(tester, find.byType(FloatingActionButton));
      await tester.tap(
        find.descendant(
          of: find.byType(AmountKeypad),
          matching: find.text('7'),
        ),
      );
      await tap(tester, find.textContaining('Housing'));
      await tap(tester, find.byKey(const Key('key-save')));
      expect(find.widgetWithText(ChoiceChip, 'All accounts'), findsOneWidget);
      expect(find.text('Lunch'), findsOneWidget);
      expect((await accountIds()).last, salary);
    });

    testWidgets('the chip moves a row to another account', (tester) async {
      final savings = await addAccount();
      await add(10000, name: 'Lunch');
      await pumpApp(tester);
      await tap(tester, find.text('Lunch'));
      await tap(tester, find.widgetWithText(ActionChip, 'Salary account'));
      await tap(tester, find.text('Rainy day').last);
      expect(find.widgetWithText(ActionChip, 'Rainy day'), findsOneWidget);
      await tap(tester, find.byKey(const Key('key-save')));
      expect(await accountIds(), [savings]);
    });

    for (final (label, size, text) in [
      ('an iPhone 15', iphone15, 1.0),
      ('an iPhone SE', small, 1.0),
      ('an iPhone 15 at 1.35x', iphone15, 1.35),
      ('an iPhone SE at 1.35x', small, 1.35),
    ]) {
      testWidgets('the chip fits the add sheet on $label', (tester) async {
        await addAccount();
        await db.setSalary(null, 100000);
        await db.saveAccount(
          existing: (await stored()).first,
          name: 'An account with a very long name',
          kind: AccountKind.salary,
          emoji: '💼',
          color: 1,
          last4: '0000',
        );
        await pumpApp(tester, size: size, text: text);
        await tap(tester, find.byType(FloatingActionButton));
        final chip = find.widgetWithIcon(ActionChip, Icons.account_balance);
        await tester.ensureVisible(chip);
        await tester.pumpAndSettle();
        final amount = tester.getRect(find.byType(KeypadAmount));
        final first = tester.getRect(
          find.widgetWithText(ActionChip, 'Expense'),
        );
        expect(first.top, greaterThanOrEqualTo(amount.bottom));
        final name = tester.getRect(find.byTooltip('Name'));
        expect(name.left, greaterThanOrEqualTo(tester.getRect(chip).right));
        expect(name.right, lessThanOrEqualTo(size.width - 16));
        expect(name.width, greaterThan(80), reason: 'its label is readable');
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(200, 5));
        await settle(tester);
        await tab(tester, 'Accounts');
        await tap(tester, find.text('Rainy day'));
        expect(tester.takeException(), isNull);
      });
    }
  });
}

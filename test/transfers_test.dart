import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show DatabaseConnection, Value, driftRuntimeOptions;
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
import 'package:paisa/data/ledger.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/domain/quanto_csv.dart';
import 'package:paisa/features/ingest/ingest.dart';
import 'package:paisa/features/settings/ai_export.dart';
import 'package:paisa/features/settings/data_transfer.dart';
import 'package:paisa/features/settings/workbook.dart';
import 'package:paisa/main.dart';

const iphone15 = Size(393, 852), small = Size(375, 667);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;
  late int savings;
  const salary = 1;
  final month = MonthKey.of(DateTime.now());
  final start = MonthKey.start(month);
  DateTime at(int hour) => start.add(Duration(hours: hour));

  setUp(() async {
    router.go('/expenses');
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
    savings = await db.saveAccount(
      name: 'Rainy day',
      kind: AccountKind.savings,
      emoji: '🏦',
      color: 0xFF4CC38A,
      last4: '1111',
    );
  });
  tearDown(() => db.close());

  Future<void> add(
    int paise, {
    int account = salary,
    int hour = 9,
    String? name,
    TransactionType type = TransactionType.debit,
  }) => db.addTransaction(
    TransactionsCompanion.insert(
      type: type,
      amountPaise: paise,
      occurredAt: at(hour),
      source: TransactionSource.manual,
      categoryId: const Value(2), // Food
      counterparty: Value(name),
      accountId: Value(account),
    ),
  );

  Future<void> move(int from, int to, int paise, {int hour = 9}) =>
      db.addTransfer(
        TransfersCompanion.insert(
          fromAccount: from,
          toAccount: to,
          amountPaise: paise,
          occurredAt: at(hour),
        ),
      );

  Future<List<TransactionRow>> rows() => db.select(db.transactions).get();
  Future<List<Transfer>> transfers() => db.select(db.transfers).get();
  Future<Ledger> ledger() async => Ledger(
    (await db.select(db.accounts).get()).firstWhere((a) => a.id == savings),
    await rows(),
    await transfers(),
    await db.select(db.trades).get(),
    await db.select(db.balancePoints).get(),
  );
  Future<int?> balance() async => (await ledger()).balance;

  // A transfer of ₹2,500.50 as HDFC would report both ends of it.
  String sent({String ref = '600000000123', String day = '31/10/26'}) =>
      'Sent Rs.2500.50 From HDFC Bank A/C *0000 To RAINY DAY '
      'On $day Ref $ref';
  String received({String ref = '600000000123', String day = '31-10-26'}) =>
      'Credit Alert! Rs.2,500.50 credited to HDFC Bank A/c XX1111 on $day '
      'from VPA me@okbank (UPI $ref)';
  Future<void> ingest(String text, {String time = '10:15:30'}) => ingestInbox(
    db,
    jsonEncode({
      'text': text,
      'received_at': '2026-10-31T${time}Z',
      'source': 'intent',
    }),
  );
  Future<void> mark(TransactionRow row, int other) async =>
      db.markAsTransfer(row, other, await db.transferMatch(row, other));

  group('the balance', () {
    test('follows adding, editing and deleting, in both accounts', () async {
      await db.setBalance(savings, 100000, at(5));
      await add(1000, account: savings);
      expect(await balance(), 99000);
      await add(300, account: savings, type: TransactionType.credit);
      await add(777); // the other account's
      await move(salary, savings, 5000);
      expect(await balance(), 104300);
      await db.updateTransaction(
        1,
        const TransactionsCompanion(amountPaise: Value(4000)),
      );
      expect(await balance(), 101300);
      final transfer = (await transfers()).single;
      await db.updateTransfer(
        transfer.id,
        TransfersCompanion(
          fromAccount: Value(savings),
          toAccount: const Value(salary),
        ),
      );
      expect(await balance(), 91300);
      await db.deleteTransfer(transfer.id);
      expect(await balance(), 96300);
      await db.restoreTransfer(transfer);
      expect(await balance(), 101300);
      await db.deleteTransaction(1);
      expect(await balance(), 105300);
      // Dated before the point, it was already in it.
      await add(9999, account: savings, hour: 4);
      expect(await balance(), 105300);
      // Setting it again keeps the history.
      await db.setBalance(savings, 50000, at(20));
      final entries = (await ledger()).entries;
      expect(entries.map((e) => e.balance).toList(), [
        50000,
        105300,
        100300,
        100000,
        null,
      ]);
    });

    test('is not offered from the bank until it differs', () async {
      // Ends "Avl bal INR 2,34,567.89."
      const credit =
          'Update! INR 1,000.00 deposited in HDFC Bank A/c XX1111 on '
          '31-OCT-26 for NEFT Cr-SAMPLE0000001-SAMPLE PAYER.Avl bal '
          'INR 6,000.00.';
      await ingest(credit);
      expect(await balance(), isNull, reason: 'never set by a message');
      final offered = (await ledger()).bank!;
      expect((offered.stated, offered.computed), (600000, null));
      await db.setBalance(savings, 500000, DateTime(2026, 10, 1));
      expect(await balance(), 600000);
      expect((await ledger()).bank, isNull, reason: 'they agree');
      await add(100, account: savings); // later, so it does not matter
      expect((await ledger()).bank, isNull);
      final row = (await rows()).first;
      await db.updateTransaction(
        row.id,
        const TransactionsCompanion(amountPaise: Value(90000)),
      );
      final differs = (await ledger()).bank!;
      expect((differs.stated, differs.computed), (600000, 590000));
      await db.setBalance(savings, differs.stated, differs.at);
      expect((await ledger()).bank, isNull);
      expect(await balance(), 599900);
    });

    test('a message for digits no account has does not speak for it', () async {
      await db.setDefaultAccount(savings);
      await ingest(
        'Update! INR 1.00 deposited in HDFC Bank A/c XX2222 on 31-OCT-26 for '
        'NEFT Cr-SAMPLE.Avl bal INR 9,999.00.',
      );
      expect((await rows()).single.accountId, savings);
      expect((await ledger()).bank, isNull);
    });
  });

  group('two messages for one transfer', () {
    test('are both kept, with one ref, amount and date', () async {
      await ingest(sent());
      await ingest(received(), time: '10:15:40');
      expect((await rows()).map((r) => (r.accountId, r.type)), [
        (salary, TransactionType.debit),
        (savings, TransactionType.credit),
      ]);
    });

    test('a resent one is still a duplicate, marked or not', () async {
      await ingest(sent());
      await ingest('${sent()} Not You?');
      expect(await rows(), hasLength(1));
      await ingest(received());
      await mark((await rows()).first, savings);
      await ingest('${sent()} Call us');
      await ingest('${received()} Call us');
      expect(await rows(), isEmpty);
    });
  });

  group('marking a message', () {
    test('joins the other account\'s message, and undoes exactly', () async {
      await ingest(sent());
      await ingest(received(), time: '10:15:40');
      await db.updateTransaction(
        1,
        const TransactionsCompanion(
          counterparty: Value('Savings run'),
          categoryId: Value(2),
        ),
      );
      final before = await rows();
      // From the credit's side; the debit's moment is used.
      await mark(before.last, salary);
      expect(await rows(), isEmpty);
      final transfer = (await transfers()).single;
      expect((transfer.fromAccount, transfer.toAccount), (salary, savings));
      expect(transfer.amountPaise, 250050);
      expect(transfer.occurredAt, before.first.occurredAt);
      expect(transfer.fromRow, before.first);
      expect(transfer.toRow, before.last);

      await db.unmarkTransfer(transfer);
      expect(await transfers(), isEmpty);
      final after = await rows();
      expect([
        for (final (i, r) in after.indexed) r.copyWith(id: before[i].id),
      ], before);
    });

    test('with no match, the balance changes once', () async {
      await db.setBalance(savings, 0, DateTime(2026, 10));
      await ingest(sent());
      expect(await db.transferMatch((await rows()).single, savings), isNull);
      await mark((await rows()).single, savings);
      expect(await balance(), 250050);
      // The other side's message arrives after: it joins, not counts again.
      await ingest(received(), time: '10:20:00');
      expect(await rows(), isEmpty);
      expect((await transfers()).single.toRow, isNotNull);
      expect(await balance(), 250050);
      await db.unmarkTransfer((await transfers()).single);
      expect(await rows(), hasLength(2));
    });

    test('a different ref, amount or a far date is no match', () async {
      await ingest(sent());
      final row = (await rows()).single;
      await ingest(received(ref: '600000000999'), time: '10:15:31');
      await ingest(
        received().replaceFirst('2,500.50', '2,500.51'),
        time: '10:15:32',
      );
      await ingest(received(day: '03-11-26'), time: '10:15:33');
      expect(await db.transferMatch(row, savings), isNull);
      // Nor does a later message with another ref join it by itself.
      await db.markAsTransfer(row, savings);
      await ingest(received(ref: '600000000998'), time: '10:15:34');
      expect(await rows(), hasLength(4));
    });

    test('takes over an entry or a transfer typed in by hand', () async {
      await ingest(sent());
      final row = (await rows()).single;
      await db.addTransaction(
        TransactionsCompanion.insert(
          type: TransactionType.credit,
          amountPaise: 250050,
          occurredAt: DateTime(2026, 10, 31, 20),
          source: TransactionSource.manual,
          accountId: Value(savings),
        ),
      );
      final typed = await db.transferMatch(row, savings);
      expect(typed!.row!.source, TransactionSource.manual);

      await db.addTransfer(
        TransfersCompanion.insert(
          fromAccount: salary,
          toAccount: savings,
          amountPaise: 250050,
          occurredAt: DateTime(2026, 10, 31, 21),
        ),
      );
      await mark(row, savings); // the transfer comes first
      expect((await transfers()).single.fromRow, row);
      expect(await rows(), hasLength(1));
    });

    test('undo survives a category deleted meanwhile', () async {
      await ingest(sent());
      await db.updateTransaction(
        1,
        const TransactionsCompanion(categoryId: Value(2)),
      );
      await mark((await rows()).single, savings);
      await db.deleteCategory(2);
      await db.unmarkTransfer((await transfers()).single);
      expect((await rows()).single.categoryId, isNull);
    });
  });

  test(
    'an account with only a transfer can be archived, not deleted',
    () async {
      await db.setBalance(savings, 1, at(1));
      await move(salary, savings, 5);
      expect(await db.countAccountEntries(savings), 1);
      await expectLater(db.deleteAccount(savings), throwsA(anything));
      await db.deleteTransfer(1);
      await db.deleteAccount(savings);
      expect(await db.select(db.balancePoints).get(), isEmpty);
    },
  );

  group('exports', () {
    Future<WorkbookData> data() async => (
      rows: await rows(),
      transfers: await transfers(),
      holdings: await db.holdingFigures(),
      bills: await db.billFigures(),
      events: await db.eventFigures(),
      goals: await db.goalFigures(),
      categories: await db.watchCategories().first,
      accounts: await db.watchAccounts().first,
      budgets: await db.watchBudgetAmounts().first,
      salaries: await db.watchSalaryAmounts().first,
      salaryDay: null,
    );

    setUp(() async {
      await db.setSalary(salary, null, 100000);
      await add(10000);
      await move(salary, savings, 20000);
    });

    test('Excel lists transfers apart and counts them once', () async {
      final book = Excel.decodeBytes(monthWorkbook(await data(), month));
      List<String> sheet(String name) => [
        for (final r in book[name].rows)
          [for (final c in r) '${c?.value ?? ''}'].join('|'),
      ];
      expect(sheet('Expenses'), hasLength(3)); // header, one row, total
      expect(sheet('Expenses').last, contains('|100|'));
      expect(sheet('Income'), hasLength(2));
      expect(sheet('Transfers'), hasLength(2)); // header and one row
      expect(sheet('Transfers').last, contains('Salary account|Rainy day|200'));
      final summary = sheet('Summary');
      expect(summary, contains(startsWith('Total spent|100|')));
      expect(summary, contains(startsWith('Transferred out|200|')));
      expect(summary, contains(startsWith('Transferred in|200|')));
      expect(summary, contains(startsWith('Remaining|700|')));

      final all = Excel.decodeBytes(allMonthsWorkbook(await data()))[month];
      final cells = [for (final r in all.rows) '${r.first?.value}'];
      expect(
        cells,
        containsAllInOrder(['Expenses', 'Transfers', 'Total spent']),
      );
    });

    test('a month without transfers has no such sheet', () async {
      await db.deleteTransfer(1);
      final book = Excel.decodeBytes(monthWorkbook(await data(), month));
      expect(book.sheets.keys, isNot(contains('Transfers')));
    });

    test('the AI report leaves them out of every total', () async {
      final report = aiReport(await data(), DateTime(2026, 12, 31));
      expect(
        report,
        contains('| $month | Salary account | 1000 | 0 | 100 | 1 |'),
      );
      expect(report, contains('## Transfers between my accounts'));
      expect(report, contains('$month-01,200,Salary account,Rainy day,'));
      expect(report, isNot(contains('1111')));
    });

    test('JSON carries both tables', () async {
      await db.setBalance(savings, 5, at(1));
      final json = jsonDecode(
        await exportJson(db, DateTime(2026)),
      ) as Map<String, dynamic>;
      expect(json['schema_version'], 15);
      expect((json['transfers'] as List).single['amountPaise'], 20000);
      expect((json['balance_points'] as List).single['amountPaise'], 5);
    });

    test('CSV has none, and an older one does not bring one back', () async {
      await ingest(sent());
      final old = await exportCsv(db);
      expect(old, contains('2,500.50'));
      await mark((await rows()).last, savings);
      final csv = await exportCsv(db);
      expect(csv.trim().split('\n'), hasLength(2)); // header and the expense
      final plan = await planImport(db, parseQuantoCsv(old));
      expect(plan.newRows, isEmpty);
    });

    test('a backup restores balances, transfers and their messages', () async {
      await ingest(sent());
      await mark((await rows()).last, savings);
      await db.setBalance(savings, 777, at(1));
      final (points, moved) = (
        await db.select(db.balancePoints).get(),
        await transfers(),
      );
      final dir = Directory.systemTemp.createTempSync('paisa_backup');
      addTearDown(() => dir.deleteSync(recursive: true));
      await writeBackup(db, '${dir.path}/b.sqlite');
      final live = AppDatabase(NativeDatabase.memory());
      addTearDown(live.close);
      final work = '${dir.path}/w.sqlite';
      await prepareRestore('${dir.path}/b.sqlite', work, live.schemaVersion);
      await applyRestore(live, work);
      expect(await live.select(live.balancePoints).get(), points);
      expect(await live.select(live.transfers).get(), moved);
      await live.unmarkTransfer(moved.last);
      expect(await live.select(live.transactions).get(), hasLength(2));
    });
  });

  group('screens', () {
    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }

    late Map<String, dynamic> widget;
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
            widgetPublisherProvider.overrideWithValue(
              (json) async => widget = jsonDecode(json) as Map<String, dynamic>,
            ),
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

    Future<void> type(WidgetTester tester, String digits) async {
      for (final d in digits.split('')) {
        await tester.tap(find.byKey(Key('key-$d')));
        await tester.pump();
      }
    }

    // Not the forecast's: what is left is what it starts from.
    List<String> amounts(WidgetTester tester) => [
      for (final t in tester.widgetList<Text>(
        find.byElementPredicate(
          (e) =>
              e.widget is Text &&
              e.findAncestorWidgetOfExactType<Card>()?.key !=
                  const Key('forecast-card'),
        ),
      ))
        if (t.data case final data? when data.contains('₹')) data,
    ];

    testWidgets('a transfer lowers what is left, and no spending or income', (
      tester,
    ) async {
      await db.setSalary(salary, null, 10000000);
      await add(1000000, name: 'Lunch');
      await add(50000, name: 'Refund', type: TransactionType.credit);
      await pumpApp(tester, size: const Size(600, 5000));
      final before = <String, List<String>>{};
      for (final name in ['Activity', 'Summary', 'Analytics']) {
        await tab(tester, name);
        before[name] = amounts(tester);
      }
      expect(widget['remaining_paise'], 9000000);

      await tester.runAsync(() => move(salary, savings, 2000000));
      await settle(tester);
      await tab(tester, 'Analytics');
      expect(amounts(tester), before['Analytics']);
      await tab(tester, 'Activity');
      expect(find.text('To Rainy day'), findsOneWidget);
      expect(amounts(tester)..remove('-₹20,000'), before['Activity']);
      await tab(tester, 'Summary');
      expect(find.text('₹70,000.00 left of ₹1,00,000.00'), findsOneWidget);
      expect(find.text('₹20,000.00 transferred out'), findsOneWidget);
      expect(
        amounts(tester)..remove('₹20,000.00 transferred out'),
        before['Summary']!.map(
          (t) => t.replaceFirst('₹90,000.00 left', '₹70,000.00 left'),
        ),
      );
      await tab(tester, 'Budget');
      expect(find.text('₹70,000.00'), findsOneWidget);
      expect(find.text('₹20,000.00 transferred out'), findsOneWidget);
      await tab(tester, 'Accounts');
      expect(find.text('₹70,000.00'), findsNWidgets(2)); // its row, the total
      expect(widget['remaining_paise'], 7000000);
      expect(widget['spent_paise'], 1000000);
      expect(widget['transfers_paise'], -2000000);

      // One back in raises it, on the same line.
      await tester.runAsync(() => move(savings, salary, 500000));
      await settle(tester);
      await tab(tester, 'Budget');
      expect(find.text('₹75,000.00'), findsOneWidget);
      expect(
        find.text('₹20,000.00 transferred out · ₹5,000.00 transferred in'),
        findsOneWidget,
      );
    });

    testWidgets('filters hide transfers, and they swipe away with Undo', (
      tester,
    ) async {
      await move(salary, savings, 5000);
      await pumpApp(tester);
      final row = find.text('To Rainy day');
      expect(row, findsOneWidget);
      for (final chip in ['Expenses', 'Income']) {
        await tap(tester, find.widgetWithText(ChoiceChip, chip));
        expect(row, findsNothing, reason: chip);
      }
      await tap(tester, find.widgetWithText(ChoiceChip, 'All'));
      await tester.drag(row, const Offset(-380, 0));
      await settle(tester);
      expect(row, findsNothing);
      expect(await transfers(), isEmpty);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(row, findsOneWidget);
    });

    testWidgets('the total, what makes it up and what it leaves out', (
      tester,
    ) async {
      await db.setSalary(salary, null, 5000000);
      await add(1000000);
      await db.setBalance(savings, 30000000, at(1));
      final empty = await db.saveAccount(
        name: 'Trip',
        kind: AccountKind.savings,
        emoji: '🏦',
        color: 1,
        last4: null,
      );
      await db.saveAccount(
        name: 'Second pay',
        kind: AccountKind.salary,
        emoji: '💼',
        color: 1,
        last4: null,
      );
      await pumpApp(tester);
      await tab(tester, 'Accounts');
      expect(find.text('₹3,40,000.00'), findsOneWidget);
      String of(String key) => tester.widget<Text>(find.byKey(Key(key))).data!;
      expect(
        of('total-parts'),
        '₹3,00,000.00 in savings + ₹40,000.00 left this month',
      );
      expect(
        of('total-left-out'),
        'Not counted: Trip (no balance yet), Second pay (no salary set)',
      );
      await tester.runAsync(() => db.setBalance(empty, 100, at(1)));
      await tester.runAsync(() => db.setAccountArchived(savings, true));
      await settle(tester);
      expect(find.text('₹40,001.00'), findsOneWidget);
      expect(of('total-left-out'), contains('Rainy day (archived)'));
    });

    testWidgets('a savings account: ask, set, transfer, edit, delete', (
      tester,
    ) async {
      await add(1000, account: savings, name: 'Old');
      await pumpApp(tester);
      await tab(tester, 'Accounts');
      expect(find.text('set balance'), findsOneWidget);
      await tap(tester, find.text('Rainy day'));
      expect(find.textContaining('Not known yet'), findsOneWidget);
      expect(find.text('Old'), findsOneWidget);

      await tap(tester, find.widgetWithText(ActionChip, 'Set balance'));
      await tester.enterText(find.byType(TextFormField), '3,000');
      await tap(tester, find.text('Save'));
      expect(find.text('₹3,000.00'), findsOneWidget);
      expect(find.text('Starting balance'), findsOneWidget);
      // Entries go after the moment it was set, which is to the second.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1100)),
      );

      await tap(tester, find.widgetWithText(ActionChip, 'Transfer'));
      final sides = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(ListTile),
      );
      expect(
        tester.widgetList<ListTile>(sides).map((t) => (t.title as Text).data),
        ['Salary account', 'Rainy day'],
      );
      await tap(tester, find.byKey(const Key('key-save')));
      expect(find.text('Enter an amount'), findsOneWidget);
      await type(tester, '500');
      await tap(tester, find.byKey(const Key('key-save')));
      expect(find.text('From Salary account'), findsOneWidget);
      expect(find.text('₹3,500.00'), findsOneWidget);
      expect(find.text('₹3,500'), findsOneWidget, reason: 'after the entry');

      // Turned round, it leaves the savings account instead.
      await tap(tester, find.text('From Salary account'));
      await tap(tester, find.widgetWithText(ActionChip, 'Swap'));
      await tap(tester, find.byKey(const Key('key-save')));
      expect(find.text('To Salary account'), findsOneWidget);
      expect(find.text('₹2,500.00'), findsOneWidget);
      await tap(tester, find.text('To Salary account'));
      await tap(tester, find.byTooltip('Delete'));
      expect(find.text('₹3,000.00'), findsOneWidget);
      await tap(tester, find.text('Undo'));
      expect(find.text('₹2,500.00'), findsOneWidget);

      // It is the current account, whose Budget shows the same balance.
      await tap(tester, find.byType(BackButton));
      await tab(tester, 'Budget');
      expect(find.text('Balance today'), findsOneWidget);
      expect(find.text('₹2,500.00'), findsOneWidget);
    });

    testWidgets('mark a message from its sheet, and take it back', (
      tester,
    ) async {
      await add(1000, name: 'By hand');
      await ingest(sent());
      await ingest(received(), time: '10:15:40');
      await pumpApp(tester);
      ProviderScope.containerOf(tester.element(find.byType(PaisaApp)))
              .read(pickedMonthProvider.notifier)
              .state =
          '2026-10';
      await settle(tester);
      await tap(tester, find.text('RAINY DAY'));
      await tap(tester, find.text('Mark as…'));
      await tap(tester, find.text('Mark as transfer'));
      expect(find.text('Join the matching message'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Mark as transfer'));
      expect(find.text('To Rainy day'), findsOneWidget);
      expect(find.text('RAINY DAY'), findsNothing);
      expect(await rows(), hasLength(1));

      await tap(tester, find.text('To Rainy day'));
      await tap(tester, find.widgetWithText(ActionChip, 'from SMS'));
      expect(find.textContaining('Credit Alert!'), findsOneWidget);
      await tap(tester, find.text('Not a transfer'));
      expect(find.text('RAINY DAY'), findsOneWidget);
      expect(await rows(), hasLength(3));
    });

    testWidgets('a hand-typed row cannot be marked', (tester) async {
      await add(1000, name: 'By hand');
      await pumpApp(tester);
      await tap(tester, find.text('By hand'));
      expect(find.byType(KeypadAmount), findsOneWidget);
      expect(find.textContaining('Mark as'), findsNothing);
    });

    testWidgets('a new savings account starts from today\'s balance', (
      tester,
    ) async {
      await pumpApp(tester);
      await tab(tester, 'Accounts');
      await tap(tester, find.text('Add account'));
      await tester.enterText(find.byKey(const Key('category-name')), 'Trip');
      final field = find.byKey(const Key('account-balance'));
      expect(field, findsOneWidget);
      await tap(tester, find.text('Works month to month against a salary.'));
      expect(field, findsNothing);
      await tap(
        tester,
        find.text('Keeps a running balance that never resets.'),
      );
      await tester.enterText(field, '1.2.3');
      await tester.pump();
      final save = find.widgetWithText(FilledButton, 'Add');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.enterText(field, '2,000.50');
      await tester.pump();
      await tap(tester, save);
      expect(find.text('₹2,000.50'), findsNWidgets(2)); // its row, the total
    });

    for (final (label, size, text) in [
      ('an iPhone 15', iphone15, 1.0),
      ('an iPhone SE', small, 1.0),
      ('an iPhone 15 at 1.35x', iphone15, 1.35),
      ('an iPhone SE at 1.35x', small, 1.35),
    ]) {
      testWidgets('everything new fits on $label', (tester) async {
        await db.setSalary(salary, null, 12345600);
        await db.setBalance(savings, 2839750, at(1));
        await add(99999, account: savings, hour: 3);
        await ingest(sent());
        await move(salary, savings, 200000);
        await pumpApp(tester, size: size, text: text);
        await tap(tester, find.text('To Rainy day'));
        await tester.ensureVisible(find.byKey(const Key('transfer-note')));
        await tap(tester, find.byKey(const Key('transfer-note')));
        // Up once the field has focus, as on the phone.
        final keyboard = size == small ? 260.0 : 336.0;
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await settle(tester);
        final note = tester.getRect(find.byKey(const Key('transfer-note')));
        expect(note.bottom, lessThanOrEqualTo(size.height - keyboard));
        tester.view.resetViewInsets();
        await tap(tester, find.byTooltip('Close'));
        for (final name in ['Summary', 'Budget', 'Accounts']) {
          await tab(tester, name);
        }
        await tap(tester, find.text('Rainy day'));
        await tap(tester, find.widgetWithText(ActionChip, 'Set balance'));
        await tap(tester, find.text('Cancel'));
        expect(tester.takeException(), isNull);
      });
    }
  });
}

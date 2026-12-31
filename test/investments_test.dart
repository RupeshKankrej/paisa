import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show DatabaseConnection, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:excel/excel.dart' show Excel;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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
const fund = 'Sample Index Fund', stock = 'Sample Motors';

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

  Future<int> hold(
    String name, {
    HoldingKind kind = HoldingKind.fund,
    int units = 0,
    int invested = 0,
    int? price,
  }) => db.addHolding(
    name: name,
    kind: kind,
    code: null,
    units: units,
    invested: invested,
    price: price,
  );

  Future<void> trade(
    int holding,
    TradeType type,
    int units,
    int paise, {
    int? account,
    int hour = 9,
  }) => db.saveTrade(
    TradesCompanion.insert(
      holdingId: holding,
      type: type,
      unitsE4: units,
      amountPaise: paise,
      occurredAt: at(hour),
      accountId: Value(account),
    ),
  );

  Future<List<TransactionRow>> rows() => db.select(db.transactions).get();
  Future<List<Trade>> trades() => db.select(db.trades).get();
  Future<HoldingFigures> only() async => (await db.holdingFigures()).single;
  Future<(int, int)> held() async =>
      ((await only()).position.units, (await only()).position.invested);
  Future<int?> balance() async => Ledger(
    (await db.select(db.accounts).get()).firstWhere((a) => a.id == savings),
    await rows(),
    const [],
    await trades(),
    await db.select(db.balancePoints).get(),
  ).balance;

  // An invented SIP debit from the salary account, as HDFC would report it.
  Future<void> ingest({
    String amount = '2500.50',
    String ref = '600000000123',
    String time = '10:15:30',
  }) => ingestInbox(
    db,
    jsonEncode({
      'text':
          'Sent Rs.$amount From HDFC Bank A/C *0000 To SAMPLE FUND HOUSE '
          'On 31/10/26 Ref $ref',
      'received_at': '2026-10-31T${time}Z',
      'source': 'intent',
    }),
  );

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
    salaryDay: null,
  );

  group('purchases and sales', () {
    test('move a savings balance; the first entry moves nothing', () async {
      await db.setBalance(savings, 1000000, at(1));
      final id = await hold(fund, units: 0);
      await trade(id, TradeType.buy, 100000, 400000, account: savings);
      expect(await balance(), 600000);
      await trade(
        id,
        TradeType.sell,
        25000,
        150000,
        account: savings,
        hour: 10,
      );
      expect(await balance(), 750000);
      expect(await held(), (75000, 300000));
      await trade(id, TradeType.buy, 10000, 5, hour: 11); // no account
      expect(await balance(), 750000);
      await hold(stock, units: 10000, invested: 999);
      expect(await balance(), 750000);
      expect(await rows(), isEmpty);
    });

    test('editing and deleting an old one corrects both sides', () async {
      await db.setBalance(savings, 1000000, at(1));
      final id = await hold(fund);
      await trade(id, TradeType.buy, 100000, 400000, account: savings);
      await trade(id, TradeType.sell, 50000, 1, hour: 10);
      final buy = (await trades()).first;
      await db.saveTrade(
        const TradesCompanion(
          unitsE4: Value(200000),
          amountPaise: Value(600000),
        ),
        existing: buy,
      );
      expect(await balance(), 400000);
      expect(await held(), (150000, 450000));

      // The sale needs these units, so neither goes through.
      await expectLater(db.deleteTrade(buy), throwsA(isA<HoldingException>()));
      await expectLater(
        db.saveTrade(
          const TradesCompanion(unitsE4: Value(49999)),
          existing: buy,
        ),
        throwsA(isA<HoldingException>()),
      );
      await expectLater(
        trade(id, TradeType.sell, 150001, 1, hour: 12),
        throwsA(isA<HoldingException>()),
      );
      expect(await held(), (150000, 450000));
      expect(await trades(), hasLength(2));

      final sale = (await trades()).last;
      await db.deleteTrade(sale);
      expect(await held(), (200000, 600000));
      await db.restoreTrade(sale);
      expect(await held(), (150000, 450000));
    });

    test('the newest price by its date is the one used', () async {
      final id = await hold(fund, units: 10000, invested: 100, price: 20000);
      final now = (await only()).price!.at;
      await db.savePrice(id, 90000, now.subtract(const Duration(days: 9)));
      expect((await only()).value, 200);
      final price = (await only()).price!;
      await db.savePrice(id, 30000, price.at, existing: price);
      expect((await only()).value, 300);
      await db.deletePrice(price.id);
      expect((await only()).value, 900);
      await db.restorePrice(price);
      expect((await only()).value, 200);
    });

    test('an account a holding was paid from cannot be deleted', () async {
      final id = await hold(fund);
      await trade(id, TradeType.buy, 1, 1, account: savings);
      expect(await db.countAccountEntries(savings), 1);
      await expectLater(db.deleteAccount(savings), throwsA(anything));
    });

    test(
      'deleting a holding takes all of it, and undo brings it back',
      () async {
        await db.setBalance(savings, 1000, at(1));
        final other = await hold(stock, units: 1, invested: 1, price: 1);
        final id = await hold(fund, price: 5);
        await trade(id, TradeType.buy, 1, 400, account: savings);
        final before = (
          await trades(),
          await db.select(db.holdingPrices).get(),
        );
        final gone = await db.deleteHolding(id);
        expect((await only()).holding.id, other);
        expect(await balance(), 1000);
        await db.restoreHolding(gone);
        expect(await balance(), 600);
        expect(await trades(), before.$1);
        expect(await db.select(db.holdingPrices).get(), before.$2);
      },
    );
  });

  group('marking a message', () {
    test('takes it out of spending, and undoes exactly', () async {
      final id = await hold(fund);
      await ingest();
      await db.updateTransaction(
        1,
        const TransactionsCompanion(categoryId: Value(13)),
      );
      final row = (await rows()).single;
      await db.markAsTrade(row, id, units: 125000);
      expect(await rows(), isEmpty);
      final marked = (await trades()).single;
      expect((marked.accountId, marked.effect), (salary, -250050));
      expect(marked.occurredAt, row.occurredAt);
      expect(await held(), (125000, 250050));
      // The bank sends it again: still known.
      await ingest(time: '10:20:00');
      expect(await rows(), isEmpty);

      await db.unmarkTrade(marked);
      expect(await trades(), isEmpty);
      expect((await rows()).single.copyWith(id: row.id), row);
    });

    test('dated before the starting units, adds none', () async {
      final id = await hold(fund, units: 500000, invested: 900000);
      await ingest();
      await db.markAsTrade((await rows()).single, id);
      expect(await held(), (500000, 900000));
      expect(await rows(), isEmpty);
      expect((await trades()).last.effect, -250050);
    });

    test('joins the purchase typed in for it', () async {
      final id = await hold(fund);
      await ingest();
      final row = (await rows()).single;
      Future<void> typed(int paise, int day, {int? account}) => db.saveTrade(
        TradesCompanion.insert(
          holdingId: id,
          type: TradeType.buy,
          unitsE4: 70000,
          amountPaise: paise,
          occurredAt: DateTime(2026, 10, day, 12),
          accountId: Value(account),
        ),
      );
      await typed(250051, 31);
      await typed(250050, 20);
      await typed(250050, 31, account: savings);
      expect(await db.tradeMatch(row, id), isNull);
      await typed(250050, 30);
      final match = (await db.tradeMatch(row, id))!;
      await db.markAsTrade(row, id, match: match);
      expect(await trades(), hasLength(4));
      final joined = (await trades()).last;
      expect((joined.unitsE4, joined.accountId), (70000, salary));
      expect(joined.row, row);
      expect(
        await db.tradeMatch(row, id),
        isNull,
        reason: 'it has its message',
      );
    });

    test('is refused where a later sale needs the units', () async {
      final id = await hold(fund);
      await ingest();
      final row = (await rows()).single;
      await expectLater(
        db.markAsTrade(row, id),
        throwsA(isA<HoldingException>()),
      );
      expect(await rows(), [row], reason: 'nothing is lost');
      await db.markAsTrade(row, id, units: 10000);
      await trade(id, TradeType.sell, 10000, 5);
      await expectLater(
        db.unmarkTrade((await trades()).first),
        throwsA(isA<HoldingException>()),
      );
      expect(await rows(), isEmpty);
      expect(await trades(), hasLength(2));
    });

    test('money that came in is a sale', () async {
      final id = await hold(fund);
      await db.saveTrade(
        TradesCompanion.insert(
          holdingId: id,
          type: TradeType.buy,
          unitsE4: 10000,
          amountPaise: 100,
          occurredAt: DateTime(2026),
        ),
      );
      await db.addTransaction(
        TransactionsCompanion.insert(
          type: TransactionType.credit,
          amountPaise: 700,
          occurredAt: at(9),
          source: TransactionSource.sms,
          rawText: const Value('Sample credit'),
        ),
      );
      await db.markAsTrade((await rows()).single, id, units: 4000);
      expect((await trades()).last.type, TradeType.sell);
      expect(await held(), (6000, 60));
    });
  });

  group('exports', () {
    setUp(() async {
      await db.setSalary(salary, null, 100000);
      await db.addTransaction(
        TransactionsCompanion.insert(
          type: TransactionType.debit,
          amountPaise: 10000,
          occurredAt: at(9),
          source: TransactionSource.manual,
        ),
      );
      final id = await hold(fund);
      await trade(id, TradeType.buy, 1001234, 20000, account: salary);
      await db.savePrice(id, 25000, at(10));
      await hold(stock, kind: HoldingKind.stock, units: 10000, invested: 500);
    });

    test('Excel lists them apart, and what is left adds up', () async {
      final book = Excel.decodeBytes(monthWorkbook(await data(), month));
      List<String> sheet(String name) => [
        for (final r in book[name].rows)
          [for (final c in r) '${c?.value ?? ''}'].join('|'),
      ];
      expect(sheet('Expenses').last, contains('|100|'));
      expect(sheet('Income'), hasLength(2));
      final summary = sheet('Summary');
      expect(summary, contains(startsWith('Total spent|100|')));
      expect(summary, contains(startsWith('Invested|200|')));
      expect(summary, contains(startsWith('Remaining|700|')));
      final all = sheet('Investments');
      // 100.1234 x ₹2.50 = ₹250.31 on ₹200.00.
      expect(
        all[1],
        allOf(
          startsWith('$fund|Mutual fund|100.1234|200|2.5|'),
          contains('|250.31|50.31|0.2516'),
        ),
      );
      expect(all[2], startsWith('$stock|Stock|1|5||No price||'));
      expect(all.join('\n'), contains('$fund|Bought|100.1234|200|'));

      final months = Excel.decodeBytes(allMonthsWorkbook(await data()));
      expect(months.sheets.keys, [month, 'Investments']);
      expect('${months['Investments'].rows[1].first!.value}', fund);
    });

    test('the AI report leaves them out of every total', () async {
      final report = aiReport(await data(), DateTime(2026, 12, 31));
      expect(
        report,
        contains('| $month | Salary account | 1000 | 0 | 100 | 1 |'),
      );
      expect(
        report,
        contains(
          '| $fund | mutual fund | 100.1234 | 200 | 2.50 | $month-01 '
          '| 250.31 | 50.31 |',
        ),
      );
      expect(
        report,
        contains(
          '| $stock | stock | 1 | 5 | not set |  | not known | not known |',
        ),
      );
      expect(
        report,
        contains('$month-01,bought,$fund,100.1234,200,Salary account'),
      );
      expect(report, contains('not asking for investment advice'));
    });

    test('JSON carries all three tables', () async {
      final json = jsonDecode(
        await exportJson(db, DateTime(2026)),
      ) as Map<String, dynamic>;
      expect((json['holdings'] as List).first['name'], fund);
      expect((json['trades'] as List).first['unitsE4'], 1001234);
      expect((json['holding_prices'] as List).single['priceE4'], 25000);
    });

    test('CSV has none, and an older one brings no message back', () async {
      await ingest();
      final old = await exportCsv(db);
      await db.markAsTrade((await rows()).last, 1, units: 1);
      expect((await exportCsv(db)).trim().split('\n'), hasLength(2));
      final plan = await planImport(db, parseQuantoCsv(old));
      expect(plan.newRows, isEmpty);
    });

    test('a backup restores holdings, prices and marked messages', () async {
      await ingest();
      await db.markAsTrade((await rows()).last, 1, units: 1);
      final before = await db.holdingFigures();
      final dir = Directory.systemTemp.createTempSync('paisa_backup');
      addTearDown(() => dir.deleteSync(recursive: true));
      await writeBackup(db, '${dir.path}/b.sqlite');
      final live = AppDatabase(NativeDatabase.memory());
      addTearDown(live.close);
      final work = '${dir.path}/w.sqlite';
      await prepareRestore('${dir.path}/b.sqlite', work, live.schemaVersion);
      await applyRestore(live, work);
      final after = await live.holdingFigures();
      for (final (i, h) in after.indexed) {
        expect(h.holding, before[i].holding);
        expect(h.trades, before[i].trades);
        expect(h.prices, before[i].prices);
      }
      await live.unmarkTrade(after.first.trades.last);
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

    Future<void> save(WidgetTester tester) =>
        tap(tester, find.byKey(const Key('key-save')));

    Finder chip(String label) => find.widgetWithText(ActionChip, label);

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

    testWidgets('investing lowers what is left and nothing else', (
      tester,
    ) async {
      await db.setSalary(salary, null, 10000000);
      await db.addTransaction(
        TransactionsCompanion.insert(
          type: TransactionType.debit,
          amountPaise: 1000000,
          occurredAt: at(9),
          source: TransactionSource.manual,
          categoryId: const Value(2),
        ),
      );
      final id = await hold(fund, price: 990000);
      await pumpApp(tester, size: const Size(600, 5000));
      final before = <String, List<String>>{};
      for (final name in ['Activity', 'Summary', 'Budget', 'Analytics']) {
        await tab(tester, name);
        before[name] = amounts(tester);
      }

      await tester.runAsync(
        () => trade(id, TradeType.buy, 330000, 2000000, account: salary),
      );
      await settle(tester);
      expect(amounts(tester), before['Analytics']);
      await tab(tester, 'Activity');
      expect(find.text(fund), findsOneWidget);
      expect(amounts(tester)..remove('-₹20,000'), before['Activity']);
      // Its worth, 33 x ₹99 = ₹3,267, is on none of them.
      for (final name in ['Summary', 'Budget']) {
        await tab(tester, name);
        expect(find.text('₹20,000.00 invested'), findsOneWidget);
        expect(
          amounts(tester)..remove('₹20,000.00 invested'),
          before[name]!.map((t) => t.replaceFirst('₹90,000.00', '₹70,000.00')),
        );
      }
      expect(widget['remaining_paise'], 7000000);
      expect(widget['spent_paise'], 1000000);
      expect(widget['transfers_paise'], -2000000);
      expect(jsonEncode(widget), isNot(contains('326700')));

      // The other account sees nothing of it.
      await tester.runAsync(() => db.setCurrentAccount(savings));
      await settle(tester);
      for (final name in ['Activity', 'Summary', 'Budget']) {
        await tab(tester, name);
        expect(find.textContaining(fund), findsNothing);
        expect(find.textContaining('invested'), findsNothing);
      }
    });

    testWidgets('filters hide it in Activity; it opens, and swipes away', (
      tester,
    ) async {
      final id = await hold(fund);
      await trade(id, TradeType.buy, 10000, 5000, account: salary);
      await pumpApp(tester);
      final row = find.text(fund);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Expenses'));
      expect(row, findsNothing);
      await tap(tester, find.widgetWithText(ChoiceChip, 'All'));
      await tap(tester, row);
      expect(find.text('Edit buy'), findsOneWidget);
      await tap(tester, find.byTooltip('Close'));
      await tester.drag(row, const Offset(-380, 0));
      await settle(tester);
      expect(await trades(), isEmpty);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(row, findsOneWidget);
    });

    testWidgets('the total with and without prices', (tester) async {
      await db.setSalary(salary, null, 5000000);
      await db.setBalance(savings, 30000000, at(1));
      await pumpApp(tester);
      await tab(tester, 'Accounts');
      expect(find.text('Investments'), findsOneWidget);
      expect(find.text('₹3,50,000.00'), findsOneWidget);
      await tester.runAsync(
        () => hold(fund, units: 100000, invested: 10000000, price: 110000000),
      );
      await settle(tester);
      await tester.runAsync(
        () => hold(stock, kind: HoldingKind.stock, units: 10000, invested: 5),
      );
      await settle(tester);
      expect(find.text('₹4,60,000.00'), findsOneWidget);
      String of(String key) => tester.widget<Text>(find.byKey(Key(key))).data!;
      expect(
        of('total-parts'),
        '₹3,00,000.00 in savings + ₹50,000.00 left this month + '
        '₹1,10,000.00 in investments',
      );
      expect(of('total-left-out'), 'Not counted: $stock (no price yet)');
      expect(find.text('1 fund'), findsOneWidget);
      expect(find.text('+₹10,000.00'), findsOneWidget);
      expect(find.text('+10.00%'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Gain ₹10,000.00')), findsOneWidget);
      expect(find.textContaining('Price of '), findsOneWidget);
      expect(find.text('not counted'), findsOneWidget);
      expect(find.text('No price yet'), findsOneWidget);
    });

    testWidgets('add a fund, buy from savings, sell, and set a price', (
      tester,
    ) async {
      await db.setBalance(savings, 1000000, at(1));
      await pumpApp(tester);
      await tab(tester, 'Accounts');
      await tap(tester, find.text('Add investment'));
      final add = find.widgetWithText(FilledButton, 'Add');
      bool canAdd() => tester.widget<FilledButton>(add).onPressed != null;
      Future<void> fill(String field, String text) async {
        await tester.enterText(find.byKey(Key('holding-$field')), text);
        await tester.pump();
      }

      await fill('name', fund);
      expect(canAdd(), isTrue, reason: 'only the name is needed');
      await fill('units', '100.12345');
      expect(canAdd(), isFalse);
      await fill('units', '100.1234');
      expect(canAdd(), isFalse, reason: 'and what they cost');
      await fill('invested', '5,000');
      await tap(tester, add);
      expect(find.text('No price yet'), findsOneWidget);

      await tap(tester, find.text('Mutual funds'));
      await tap(tester, find.text(fund));
      expect(find.textContaining('not in your total'), findsOneWidget);
      await tap(tester, chip('Set price'));
      await save(tester);
      expect(find.text('Enter a price'), findsOneWidget);
      await type(tester, '61.2345');
      await save(tester);
      // 100.1234 x 61.2345 = ₹6,131.006...
      expect(find.text('₹6,131.01'), findsOneWidget);
      expect(find.text('+₹1,131.01 (+22.62%)'), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const Key('holding-price'))).data,
        startsWith('At ₹61.2345, the price of '),
      );

      // Later than the starting units, to the second.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1100)),
      );
      await tap(tester, chip('Buy'));
      await type(tester, '3000');
      await save(tester);
      expect(find.text('Enter the units'), findsOneWidget);
      await type(tester, '50.5678'); // the units are picked for typing
      expect(find.text('₹59.3263 a unit'), findsOneWidget);
      await tap(tester, find.text('No account'));
      await tap(tester, find.text('Rainy day').last);
      expect(find.text('Paid from'), findsOneWidget);
      await save(tester);
      expect(find.text('150.6912'), findsOneWidget);
      expect(find.text('₹8,000.00'), findsOneWidget);
      expect(find.text('From Rainy day'), findsOneWidget);
      expect(await balance(), 700000);

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1100)),
      );
      await tap(tester, chip('Sell'));
      expect(find.text('You hold 150.6912 units.'), findsOneWidget);
      await type(tester, '2500');
      await tap(tester, find.byKey(const Key('figure-Units')));
      await type(tester, '150.6913');
      await save(tester);
      expect(find.textContaining('More units would be sold'), findsOneWidget);
      await tester.longPress(find.byIcon(Icons.backspace_outlined).last);
      await tester.pump();
      await type(tester, '40.0001');
      await save(tester);
      expect(find.text('110.6911'), findsOneWidget);
      expect(find.text('₹5,876.45'), findsOneWidget);
      expect(find.text('₹6,778.11'), findsOneWidget);
      expect(find.text('+₹901.66 (+15.34%)'), findsOneWidget);
      expect(await balance(), 700000, reason: 'sold into no account');
    });

    testWidgets('an entry a later sale needs stays, and says why', (
      tester,
    ) async {
      final id = await hold(fund, kind: HoldingKind.stock);
      await trade(id, TradeType.buy, 20000, 500);
      await trade(id, TradeType.sell, 10000, 300, hour: 10);
      await pumpApp(tester);
      await tab(tester, 'Accounts');
      await tap(tester, find.text('Stocks'));
      await tap(tester, find.text(fund));
      await tester.ensureVisible(find.text('Bought'));
      await tester.pumpAndSettle();
      await tester.drag(find.text('Bought'), const Offset(-380, 0));
      await settle(tester);
      expect(find.textContaining('More units would be sold'), findsOneWidget);
      expect(find.text('Bought'), findsOneWidget);
      expect(await trades(), hasLength(2));
    });

    testWidgets('edit and delete a holding, with Undo', (tester) async {
      await db.setBalance(savings, 1000, at(1));
      final id = await hold(fund, price: 10000);
      await trade(id, TradeType.buy, 10000, 400, account: savings);
      await hold(stock, units: 1, invested: 1);
      await pumpApp(tester);
      await tab(tester, 'Accounts');
      await tap(tester, find.text('Mutual funds'));
      await tap(tester, find.text(fund));
      await tap(tester, find.byTooltip('Edit $fund'));
      final name = find.byKey(const Key('holding-name'));
      await tester.enterText(name, stock);
      await tester.pump();
      expect(find.text('Already exists'), findsOneWidget);
      await tester.enterText(name, 'Renamed Fund');
      await tester.pump();
      await tap(tester, find.widgetWithText(FilledButton, 'Save'));
      expect(find.text('Renamed Fund'), findsOneWidget);

      await tap(tester, find.byTooltip('Edit Renamed Fund'));
      await tap(tester, find.text('Delete'));
      expect(find.textContaining('One purchase or sale'), findsOneWidget);
      await tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Delete'),
        ),
      );
      expect(find.text('Renamed Fund'), findsNothing);
      expect(find.text(stock), findsOneWidget);
      expect(await balance(), 1000);
      await tap(tester, find.text('Undo'));
      expect(find.text('Renamed Fund'), findsOneWidget);
      expect(await balance(), 600);
    });

    testWidgets('mark a message from its sheet, and take it back', (
      tester,
    ) async {
      await hold(fund);
      await ingest();
      await pumpApp(tester);
      ProviderScope.containerOf(tester.element(find.byType(PaisaApp)))
              .read(pickedMonthProvider.notifier)
              .state =
          '2026-10';
      await settle(tester);
      await tap(tester, find.text('SAMPLE FUND HOUSE'));
      await tap(tester, find.text('Mark as…'));
      await tap(tester, find.text('Mark as investment'));
      final mark = find.widgetWithText(FilledButton, 'Mark as investment');
      await tap(tester, mark);
      expect(find.text('Enter the units'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('mark-units')), '12.5');
      await tap(tester, mark);
      expect(find.text(fund), findsOneWidget);
      expect(find.text('SAMPLE FUND HOUSE'), findsNothing);
      expect(await tester.runAsync(held), (125000, 250050));

      await tap(tester, find.text(fund));
      await tap(tester, chip('from SMS'));
      expect(find.textContaining('Sent Rs.2500.50'), findsOneWidget);
      await tap(tester, chip('Not an investment'));
      expect(find.text('SAMPLE FUND HOUSE'), findsOneWidget);
      expect(await trades(), isEmpty);
    });

    testWidgets('mark one into a holding added on the way, already in it', (
      tester,
    ) async {
      await tester.runAsync(() => db.deleteAccount(savings));
      await ingest();
      await pumpApp(tester);
      ProviderScope.containerOf(tester.element(find.byType(PaisaApp)))
              .read(pickedMonthProvider.notifier)
              .state =
          '2026-10';
      await settle(tester);
      await tap(tester, find.text('SAMPLE FUND HOUSE'));
      // With one account there is nothing else it could be.
      await tap(tester, find.text('Mark as investment'));
      await tap(tester, find.text('Add investment'));
      for (final (field, text) in [
        ('name', fund),
        ('units', '50'),
        ('invested', '9000'),
      ]) {
        await tester.enterText(find.byKey(Key('holding-$field')), text);
      }
      await tester.pump();
      await tap(tester, find.widgetWithText(FilledButton, 'Add'));
      expect(find.byKey(const Key('mark-in-opening')), findsOneWidget);
      expect(find.byKey(const Key('mark-units')), findsNothing);
      await tap(
        tester,
        find.widgetWithText(FilledButton, 'Mark as investment'),
      );
      expect(await tester.runAsync(held), (500000, 900000));
      expect(await rows(), isEmpty);
    });

    for (final (label, size, text) in [
      ('an iPhone 15', iphone15, 1.0),
      ('an iPhone SE', small, 1.0),
      ('an iPhone 15 at 1.35x', iphone15, 1.35),
      ('an iPhone SE at 1.35x', small, 1.35),
    ]) {
      testWidgets('everything new fits on $label', (tester) async {
        const long = 'Sample Flexi Cap Opportunities Fund Direct Growth';
        await db.setSalary(salary, null, 12345600);
        await db.setBalance(savings, 2839750, at(1));
        final id = await hold(long, price: 1234567);
        await trade(id, TradeType.buy, 123456789, 98765432, account: salary);
        await trade(id, TradeType.sell, 1234, 1234567, account: savings);
        await hold(stock, kind: HoldingKind.stock, units: 1, invested: 1);
        await ingest();
        await pumpApp(tester, size: size, text: text);
        // A list builds only what is near the screen.
        Future<void> scrollTo(String label) => tester.scrollUntilVisible(
          find.text(label).hitTestable(),
          150,
          scrollable: find
              .byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              )
              .hitTestable()
              .first,
        );
        await scrollTo(long);
        await tap(tester, find.text(long));
        await tap(tester, find.byTooltip('Close'));
        for (final name in ['Summary', 'Budget', 'Accounts']) {
          await tab(tester, name);
        }
        await scrollTo('Add investment');
        await tap(tester, find.text('Add investment'));
        await tap(tester, find.widgetWithText(FilledButton, 'Add'));
        await tester.binding.handlePopRoute();
        await settle(tester);
        await tap(tester, find.text('Mutual funds'));
        await tap(tester, find.text(long));
        for (final action in ['Buy', 'Sell', 'Update price']) {
          await tap(tester, chip(action));
          await type(tester, '99999999');
          await tap(tester, find.byTooltip('Close'));
        }
        await tester.fling(
          find.byType(ListView).last,
          const Offset(0, -900),
          2000,
        );
        await settle(tester);
        expect(tester.takeException(), isNull);
      });
    }
  });
}

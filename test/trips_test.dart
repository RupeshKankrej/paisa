import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show DatabaseConnection, Value, driftRuntimeOptions;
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
import 'package:paisa/features/events/event_screen.dart';
import 'package:paisa/features/ingest/ingest.dart';
import 'package:paisa/features/settings/ai_export.dart';
import 'package:paisa/features/settings/data_transfer.dart';
import 'package:paisa/features/settings/workbook.dart';
import 'package:paisa/main.dart';

const food = 2, travel = 5;

/// Trips and events (SPEC 5.30). Every name and amount is invented.
void main() {
  // prepareRestore opens a second database on purpose, on its own file.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;
  var minute = 0;
  final today = DateTime(2027, 1, 11, 9);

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

  Future<int> event(
    String name,
    DateTime first,
    DateTime last, {
    int budget = 1000000,
    int account = 1,
    bool auto = true,
    bool outside = true,
  }) => db.saveEvent(
    EventsCompanion.insert(
      accountId: account,
      name: name,
      emoji: '🏖️',
      color: 0xFF5AA9F5,
      budgetPaise: budget,
      startsOn: first,
      endsOn: last,
      autoAdd: Value(auto),
      outsideLimits: Value(outside),
    ),
  );

  /// 10 to 12 January, with ₹10,000.
  Future<int> goa({int account = 1, bool outside = true}) => event(
    'Goa trip',
    DateTime(2027, 1, 10),
    DateTime(2027, 1, 12),
    account: account,
    outside: outside,
  );

  Future<int> spend(
    int paise,
    DateTime at, {
    String name = 'Dinner',
    int account = 1,
    int category = food,
    int? event,
    TransactionType type = TransactionType.debit,
  }) => db.addTransaction(
    TransactionsCompanion.insert(
      type: type,
      amountPaise: paise,
      occurredAt: at,
      counterparty: Value(name),
      source: TransactionSource.manual,
      accountId: Value(account),
      categoryId: Value(category),
      eventId: Value(event),
    ),
  );

  Future<void> message(
    String rupees,
    String to,
    String day, {
    String source = 'intent',
  }) {
    final n = minute++;
    return ingestInbox(
      db,
      jsonEncode({
        'text':
            'Sent Rs.$rupees From HDFC Bank A/C *0000 To $to On $day '
            'Ref ${700000000000 + n}',
        'received_at': DateTime.utc(2027, 1, 11, 4, n).toIso8601String(),
        'source': source,
      }),
    );
  }

  Future<List<TransactionRow>> rows() => db.select(db.transactions).get();
  Future<List<(int?, bool)>> marks() async => [
    for (final r in await rows()) (r.eventId, r.eventAuto),
  ];
  Future<int> savings() => db.saveAccount(
    name: 'Rainy day',
    kind: AccountKind.savings,
    emoji: '🏦',
    color: 1,
    last4: null,
  );

  group('a new expense', () {
    test('joins by itself when dated on its days', () async {
      final trip = await goa();
      await message('450.00', 'SAMPLE SHACK', '10/01/27');
      await message('450.50', 'SAMPLE SHACK', '12/01/27');
      await message('99.00', 'SAMPLE SHACK', '13/01/27');
      await message('98.00', 'SAMPLE SHACK', '09/01/27');
      expect(await marks(), [
        (trip, true),
        (trip, true),
        (null, false),
        (null, false),
      ]);
    });

    test('by quick add too, but not income', () async {
      final trip = await goa();
      for (final (type, second) in [('debit', 1), ('credit', 2)]) {
        await ingestInbox(
          db,
          jsonEncode({
            'source': 'quick_add',
            'received_at': DateTime.utc(
              2027,
              1,
              11,
              5,
              0,
              second,
            ).toIso8601String(),
            'type': type,
            'amount_paise': 12000,
          }),
        );
      }
      expect(await marks(), [(trip, true), (null, false)]);
    });

    test('does not when the switch is off', () async {
      await event('Quiet', today, today, auto: false);
      await message('450.00', 'SAMPLE SHACK', '11/01/27');
      expect(await marks(), [(null, false)]);
    });

    test('does not when it pays a bill, then or later', () async {
      final trip = await goa();
      Future<void> bill(String name, String? payee) => db.saveBill(
        BillsCompanion.insert(
          accountId: 1,
          name: name,
          emoji: '🧾',
          amountPaise: 45000,
          dueDay: 11,
          startsOn: DateTime(2027),
          payee: Value(payee),
        ),
      );
      await bill('Rent', 'SAMPLE LANDLORD');
      await message('450.00', 'SAMPLE LANDLORD', '11/01/27');
      expect(await marks(), [(null, false)]);
      await db.deleteTransaction(1);
      // Only the amount fits: it joins, and Yes to the bill takes it out.
      await message('450.00', 'SOMEONE ELSE', '11/01/27');
      expect(await marks(), [(trip, true)]);
      final q = (await watchBillQuestions(db).first).single;
      await answerBillQuestion(db, q, q.matches.single);
      expect(await marks(), [(null, false)]);
      // One put there by hand stays.
      await db.unlinkPayment((await db.watchBillPayments().first).single);
      await db.addToEvent([2], trip);
      await db.linkPayment(1, '2027-01', 2, byUser: true);
      expect(await marks(), [(trip, false)]);
    });

    test('stays out once taken out', () async {
      final trip = await goa();
      await message('450.00', 'SAMPLE SHACK', '11/01/27');
      final row = (await rows()).single;
      await db.takeOutOfEvent(row.id);
      await message('10.00', 'SAMPLE SHACK', '11/01/27');
      expect(await marks(), [(null, false), (trip, true)]);
      await db.putBackInEvent(row);
      expect((await marks()).first, (trip, true));
    });
  });

  test('two that add by themselves do not overlap', () async {
    final first = await goa();
    final second = await event('Wedding', DateTime(2027, 1, 12), today);
    final apart = await event(
      'Diwali',
      DateTime(2027, 1, 13),
      DateTime(2027, 1, 14),
    );
    Future<Map<int, bool>> auto() async => {
      for (final e in await db.watchEvents().first) e.id: e.autoAdd,
    };
    expect(await auto(), {first: true, second: false, apart: true});
    // Nor by an edit, and an event is no obstacle to itself.
    Future<void> move(int id, DateTime start) async {
      final e = (await db.watchEvents().first).firstWhere((e) => e.id == id);
      await db.saveEvent(
        e.toCompanion(false).copyWith(startsOn: Value(start)),
        existing: e,
      );
    }

    await move(first, DateTime(2027, 1, 9));
    expect((await auto())[first], isTrue);
    await move(apart, DateTime(2027, 1, 12));
    expect((await auto())[apart], isFalse);
  });

  group('deleting', () {
    test('a trip deletes no expense, and Undo marks them again', () async {
      final trip = await goa();
      await spend(100, today, event: trip);
      await message('450.00', 'SAMPLE SHACK', '11/01/27');
      await spend(200, today);
      final before = await rows();
      final e = (await db.watchEvents().first).single;
      final gone = await db.deleteEvent(trip);
      expect(await db.watchEvents().first, isEmpty);
      expect(
        (await rows()).map((r) => (r.id, r.amountPaise)),
        before.map((r) => (r.id, r.amountPaise)),
      );
      expect((await marks()).toSet(), {(null, false)});
      // One deleted meanwhile, and one in another trip, are left alone.
      await db.deleteTransaction(1);
      await db.restoreEvent(e, gone);
      expect(await db.watchEvents().first, [e]);
      expect(await marks(), [(trip, true), (null, false)]);
    });

    test('an expense, then the trip, then Undo of the first', () async {
      final trip = await goa();
      final id = await spend(100, today, event: trip);
      final row = (await rows()).single;
      final payment = await db.deleteTransaction(id);
      await db.restoreTransaction(row, payment);
      expect(await marks(), [(trip, false)]);
      await db.deleteTransaction(id);
      await db.deleteEvent(trip);
      await db.restoreTransaction(row, payment);
      expect(await marks(), [(null, false)]);
    });

    test('an account with a trip is refused', () async {
      final other = await savings();
      await goa(account: other);
      expect(await db.countAccountEntries(other), 1);
      await expectLater(db.deleteAccount(other), throwsA(anything));
    });
  });

  test('a transfer or a purchase holds the trip, and gives it back', () async {
    final other = await savings();
    final fund = await db.addHolding(
      name: 'Sample Index Fund',
      kind: HoldingKind.fund,
      code: null,
    );
    final trip = await goa();
    await message('450.00', 'SAMPLE SHACK', '11/01/27');
    await db.markAsTransfer((await rows()).single, other);
    expect(await db.eventFigures().then((e) => e.single.rows), isEmpty);
    await db.unmarkTransfer((await db.watchTransfers().first).single);
    expect(await marks(), [(trip, true)]);
    await db.markAsTrade((await rows()).single, fund, units: 1);
    await db.deleteEvent(trip); // meanwhile
    await db.unmarkTrade((await db.watchTrades().first).single);
    expect(await marks(), [(null, false)]);
  });

  // The email has the day after and the same reference, so Paisa asks.
  for (final byHand in [false, true]) {
    test('two entries become one: '
        '${byHand ? 'a trip picked by hand is kept' : 'taken out stays out'}', () async {
      final trip = await goa();
      await message('450.00', 'SAMPLE SHACK', '11/01/27');
      await ingestInbox(
        db,
        jsonEncode({
          'text':
              'HDFC Bank: Rs.450.00 has been debited from account **0000 to '
              'VPA shack@sample SAMPLE SHACK on 12-01-27. Your UPI transaction '
              'reference number is 700000000000.',
          'received_at': DateTime.utc(2027, 1, 12, 5).toIso8601String(),
          'source': 'email',
        }),
      );
      expect(await marks(), [(trip, true), (trip, true)]);
      for (final r in await rows()) {
        await db.takeOutOfEvent(r.id);
        if (r.id == 2) await db.putBackInEvent(r);
      }
      if (byHand) {
        await db.takeOutOfEvent(2);
        await db.addToEvent([2], trip);
      }
      final q = (await watchQuestions(db).first).single;
      await answerQuestion(db, q, same: true);
      expect(await marks(), [(byHand ? trip : null, false)]);
    });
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

  group('exports', () {
    late int trip;
    setUp(() async {
      await db.setSalaryDay(28);
      await db.setSalary(1, null, 5000000);
      await db.setBudget(1, food, null, 100000);
      trip = await goa();
      await spend(250000, today, event: trip);
      await spend(30000, DateTime(2027, 1, 5), name: 'Lunch');
      await spend(
        50000,
        today,
        event: trip,
        type: TransactionType.credit,
        name: 'Back',
        category: 15,
      );
    });

    test('Excel names it, and keeps it out of the limit', () async {
      final book = Excel.decodeBytes(
        monthWorkbook(await data(), '2027-01', now: today),
      );
      List<String> cells(String sheet, String first) => [
        for (final row in book[sheet].rows)
          if ('${row.first?.value}' == first)
            for (final c in row) '${c?.value}',
      ];
      expect(book['Expenses'].rows.first.last!.value.toString(), 'Trip');
      expect(
        book['Expenses'].rows.map((r) => '${r.elementAtOrNull(9)?.value}'),
        containsAllInOrder(['Trip', '', 'Goa trip']),
      );
      expect(cells('Summary', 'Set aside'), containsAll(['7500']));
      expect(cells('Summary', 'Safe to spend'), containsAll(['39700']));
      expect(cells('Summary', 'Food'), [
        'Food',
        '1000',
        '2800',
        '700',
        '0.3',
        '2500',
      ]);
    });

    test('the AI report, JSON and CSV', () async {
      final report = aiReport(await data(), today);
      expect(
        report,
        contains(
          '| Goa trip | Salary account | 2027-01-10 | 2027-01-12 | 10000 '
          '| 2000 | no |',
        ),
      );
      expect(
        report,
        contains('date,type,amount,category,account,name,note,trip'),
      );
      expect(report, contains('2500,Food,Salary account,Dinner,,Goa trip'));
      final json = jsonDecode(await exportJson(db, today)) as Map;
      expect((json['events'] as List).single['name'], 'Goa trip');
      expect((json['transactions'] as List).first['eventId'], trip);
      expect(await exportCsv(db), isNot(contains('Goa')));
      // Without one, the report is as it was.
      await db.deleteEvent(trip);
      expect(
        aiReport(await data(), today).toLowerCase(),
        isNot(contains('trip')),
      );
    });

    test('a backup brings back the trip and its rows', () async {
      final dir = Directory.systemTemp.createTempSync('paisa_trip');
      addTearDown(() => dir.deleteSync(recursive: true));
      final before = (await rows(), await db.watchEvents().first);
      await writeBackup(db, '${dir.path}/b.sqlite');
      await db.deleteEvent(trip);
      await db.deleteTransaction(1);
      await goa();
      await prepareRestore(
        '${dir.path}/b.sqlite',
        '${dir.path}/w.sqlite',
        db.schemaVersion,
      );
      await applyRestore(db, '${dir.path}/w.sqlite');
      expect(await rows(), before.$1);
      expect(await db.watchEvents().first, before.$2);
    });
  });

  group('on screen', () {
    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }

    Future<ProviderContainer> pump(
      WidgetTester tester, {
      DateTime? now,
      String month = '2027-01',
      Size size = const Size(393, 852),
      double textScale = 1,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      router.go('/expenses');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            nowProvider.overrideWithValue(now ?? today),
            pickedMonthProvider.overrideWith((ref) => month),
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
      return ProviderScope.containerOf(tester.element(find.byType(PaisaApp)));
    }

    BuildContext page(WidgetTester tester) =>
        tester.element(find.byType(Scaffold).last);

    /// Salary 50,000 from the 28th, and 5,000 spent.
    Future<void> january(WidgetTester tester) => tester.runAsync(
      () => db.transaction(() async {
        await db.setSalaryDay(28);
        await db.setSalary(1, null, 5000000);
        await spend(500000, DateTime(2027, 1, 2), name: 'Shopping');
      }),
    );

    testWidgets('spending on a trip leaves safe to spend as it is, until its '
        'budget is passed', (tester) async {
      await january(tester);
      await tester.runAsync(goa);
      final container = await pump(tester);
      router.go('/budget');
      await settle(tester);
      // 50,000 - 5,000 - 10,000 over the 17 days from the 11th to the 27th.
      expect(find.text('₹35,000.00'), findsOneWidget);
      expect(find.text('₹2,058 a day, 17 days'), findsOneWidget);
      expect(find.text('1 trip'), findsOneWidget);

      int safe() => container.read(safeToSpendProvider('2027-01'))!.safe;
      await tester.runAsync(
        () => message('6000.00', 'SAMPLE HOTEL', '11/01/27'),
      );
      await settle(tester);
      expect(safe(), 3500000);
      expect(find.text('₹35,000.00'), findsOneWidget);
      expect(find.text('₹39,000.00 left of ₹50,000.00'), findsOneWidget);
      expect(find.text('₹4,000.00'), findsOneWidget);
      await tester.runAsync(
        () => message('4000.00', 'SAMPLE HOTEL', '11/01/27'),
      );
      await settle(tester);
      expect(safe(), 3500000);
      await tester.runAsync(
        () => message('250.00', 'SAMPLE HOTEL', '11/01/27'),
      );
      await settle(tester);
      expect(safe(), 3475000);
    });

    testWidgets('a trip across the salary day, by hand', (tester) async {
      await january(tester);
      await tester.runAsync(
        () => db.transaction(() async {
          final trip = await event(
            'Goa trip',
            DateTime(2027, 1, 25),
            DateTime(2027, 2, 3),
            budget: 4000000,
          );
          await spend(600000, today, name: 'Tickets', event: trip);
        }),
      );
      await pump(tester);
      router.go('/budget');
      await settle(tester);
      // 3 of its 10 days: 12,000 less 6,000. Left is 50,000 - 11,000.
      expect(find.text('₹6,000.00'), findsOneWidget);
      expect(find.text('₹33,000.00'), findsOneWidget);
    });

    testWidgets('and after the salary day', (tester) async {
      await january(tester);
      await tester.runAsync(
        () => db.transaction(() async {
          final trip = await event(
            'Goa trip',
            DateTime(2027, 1, 25),
            DateTime(2027, 2, 3),
            budget: 4000000,
          );
          await spend(600000, today, name: 'Tickets', event: trip);
          await spend(750000, DateTime(2027, 1, 27), event: trip);
          await spend(200000, DateTime(2027, 1, 28), event: trip);
        }),
      );
      await pump(tester, now: DateTime(2027, 1, 28, 12), month: '2027-02');
      router.go('/budget');
      await settle(tester);
      // 40,000 - 13,500 = 26,500, less 2,000. Left is 48,000.
      expect(find.text('₹24,500.00'), findsOneWidget);
      expect(find.text('₹23,500.00'), findsOneWidget);
    });

    testWidgets('a trip paid by savings sets nothing aside', (tester) async {
      await january(tester);
      await tester.runAsync(() async => goa(account: await savings()));
      await pump(tester);
      expect(find.textContaining('Safe to spend'), findsNothing);
      openPlan(page(tester), 1);
      await settle(tester);
      expect(
        find.text('10 Jan – 12 Jan · day 2 of 3 · Rainy day'),
        findsOneWidget,
      );
      expect(find.text('₹0.00'), findsOneWidget);
    });

    testWidgets('limits leave a trip out, and the totals do not', (
      tester,
    ) async {
      await january(tester);
      await tester.runAsync(
        () => db.transaction(() async {
          await db.setBudget(1, food, null, 700000);
          await spend(200000, today, event: await goa());
        }),
      );
      await pump(tester);
      expect(find.text('₹7,000.00'), findsOneWidget); // Activity's total
      expect(find.text('🏖️'), findsOneWidget); // on the trip's row only
      router.go('/budget');
      await settle(tester);
      expect(find.text('₹2,000.00 left'), findsOneWidget);
      expect(find.text('₹2,000.00 on trips'), findsOneWidget);
      router.go('/categories');
      await settle(tester);
      expect(find.text('₹7,000.00'), findsNWidgets(2)); // donut and Food
      expect(find.text('₹2,000.00 on trips'), findsOneWidget);
      // With the switch off it counts like any other.
      await tester.runAsync(
        () => db
            .update(db.events)
            .write(const EventsCompanion(outsideLimits: Value(false))),
      );
      await settle(tester);
      expect(find.textContaining('on trips'), findsNothing);
      router.go('/budget');
      await settle(tester);
      expect(find.text('₹0.00 left'), findsOneWidget);
    });

    testWidgets('made from Plan, it offers what is dated inside it', (
      tester,
    ) async {
      await january(tester);
      await tester.runAsync(() => spend(120000, today));
      // Flutter's own date picker has no room for the wide test font.
      await pump(tester, textScale: 0.8);
      openPlan(page(tester), 1);
      await settle(tester);
      await tester.tap(find.text('Add trip or event'));
      await settle(tester);
      await tester.enterText(
        find.byKey(const Key('category-name')),
        'Goa trip',
      );
      await tester.enterText(find.byKey(const Key('event-budget')), '10,000');
      await tester.pump();
      final add = find.widgetWithText(FilledButton, 'Add');
      expect(tester.widget<FilledButton>(add).onPressed, isNull); // no dates
      await tester.tap(find.text('Dates'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('10').first);
      await tester.tap(find.text('12').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('10 Jan – 12 Jan'), findsOneWidget);
      await tester.ensureVisible(add);
      await tester.tap(add);
      await settle(tester);
      expect(find.text('Already spent on these days'), findsOneWidget);
      expect(find.text('Shopping'), findsNothing);
      await tester.tap(find.text('Add 1'));
      await settle(tester);
      expect(find.text('Left · day 2 of 3'), findsOneWidget);
      expect(find.text('₹8,800.00'), findsOneWidget);
      expect(find.text('₹4,400 a day, 2 days left'), findsOneWidget);
      // 10,000 less 1,200, where an even pace has 3,333.33 left.
      expect(find.text('₹5,466.67 better than plan'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('Add earlier expenses'), 200);
      await tester.ensureVisible(find.text('Add earlier expenses'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add earlier expenses'));
      await settle(tester);
      await tester.tap(find.text('Shopping'));
      await tester.pump();
      await tester.tap(find.text('Add 1'));
      await settle(tester);
      expect(await tester.runAsync(marks), [(1, false), (1, false)]);
    });

    testWidgets('an overlap turns the switch off and says so', (tester) async {
      await tester.runAsync(
        () => db.transaction(() async {
          await goa();
          await event('Wedding', DateTime(2027, 1, 12), DateTime(2027, 1, 13));
        }),
      );
      await pump(tester);
      openEvent(page(tester), 2);
      await settle(tester);
      await tester.tap(find.byTooltip('Edit'));
      await settle(tester);
      expect(
        find.text('Off, as Goa trip already does on some of these days.'),
        findsOneWidget,
      );
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile).first).value,
        isFalse,
      );
    });

    testWidgets('take out with one tap, then delete, each with Undo', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final other = await savings();
        await db.transaction(() async {
          await goa();
          final id = await spend(120000, today, account: other);
          await db.joinEvent(id);
        });
      });
      await pump(tester);
      openPlan(page(tester), 1);
      await settle(tester);
      await tester.tap(find.text('Goa trip'));
      await settle(tester);
      await tester.scrollUntilVisible(find.byTooltip('Take out'), 200);
      await tester.pumpAndSettle();
      expect(find.text('1 added by itself · ₹1,200'), findsOneWidget);
      expect(find.text('Rainy day'), findsOneWidget); // not the payer
      await tester.tap(find.byTooltip('Take out'));
      await settle(tester);
      expect(await tester.runAsync(marks), [(null, false)]);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(await tester.runAsync(marks), [(1, true)]);

      await tester.tap(find.byTooltip('Edit'));
      await settle(tester);
      await tester.ensureVisible(find.text('Delete'));
      await tester.tap(find.text('Delete'));
      await settle(tester);
      expect(find.text('Goa trip'), findsNothing);
      expect(await tester.runAsync(marks), [(null, false)]);
      await tester.tap(find.text('Undo').last);
      await settle(tester);
      expect(find.text('Goa trip'), findsOneWidget);
      expect(await tester.runAsync(marks), [(1, true)]);
    });

    testWidgets('the add sheet has a trip chip, and it can be cleared', (
      tester,
    ) async {
      final now = DateTime.now(); // the sheet's own date
      await tester.runAsync(() => event('Goa trip', now, now));
      await pump(tester, now: now);
      Future<void> add({required bool out}) async {
        await tester.tap(find.byTooltip('Add transaction'));
        await settle(tester);
        await tester.tap(find.byKey(const Key('key-5')));
        await tester.tap(find.text('🍽️  Food'));
        await tester.pump();
        if (out) {
          await tester.tap(find.widgetWithText(ActionChip, 'Goa trip'));
          await settle(tester);
          await tester.tap(find.text('No trip'));
          await settle(tester);
        }
        await tester.tap(find.byKey(const Key('key-save')));
        await settle(tester);
      }

      await add(out: false);
      await add(out: true);
      expect(await tester.runAsync(marks), [(1, true), (null, false)]);
    });

    testWidgets('no chip without a trip, or away from one', (tester) async {
      await tester.runAsync(goa);
      await pump(tester, now: DateTime(2027, 3, 1));
      await tester.tap(find.byTooltip('Add transaction'));
      await settle(tester);
      expect(find.text('No trip'), findsNothing);
      expect(find.widgetWithText(ActionChip, 'Goa trip'), findsNothing);
    });

    testWidgets('before it starts, over budget, and once ended', (
      tester,
    ) async {
      await tester.runAsync(
        () => db.transaction(() async {
          final trip = await goa();
          await spend(300000, DateTime(2027, 1, 2), event: trip);
          await spend(900000, today, event: trip);
          await spend(
            50000,
            DateTime(2027, 1, 15),
            event: trip,
            type: TransactionType.credit,
            category: 15,
          );
        }),
      );
      await pump(tester, now: DateTime(2027, 1, 7, 12));
      openEvent(page(tester), 1);
      await settle(tester);
      expect(find.text('3 days to go'), findsOneWidget);
      expect(find.text('₹3,000 before the trip'), findsOneWidget);
      expect(find.text('Money left'), findsNothing);

      await pump(tester, now: today);
      openEvent(page(tester), 1);
      await settle(tester);
      expect(find.text('Over budget · day 2 of 3'), findsOneWidget);
      final amount = tester.widget<Text>(find.text('-₹1,500.00'));
      expect(amount.style?.color, AppPalette.light.debit);
      expect(find.textContaining('a day'), findsNothing);

      await pump(tester, now: DateTime(2027, 1, 20));
      openEvent(page(tester), 1);
      await settle(tester);
      expect(find.text('₹11,500.00'), findsOneWidget);
      expect(
        find.text('₹1,500.00 over its budget of ₹10,000.00'),
        findsOneWidget,
      );
      expect(find.text('₹2,833.33'), findsOneWidget); // 8,500 over 3 days
      expect(find.text('Monday, 11 Jan'), findsWidgets);
      // On its last day, before the refund came.
      expect(find.text('₹2,000 over plan'), findsOneWidget);
    });

    for (final size in const [Size(320, 568), Size(375, 667)]) {
      testWidgets('fits ${size.width} wide at 1.35x', (tester) async {
        await january(tester);
        await tester.runAsync(
          () => db.transaction(() async {
            final trip = await event(
              'A long family wedding in Thiruvananthapuram',
              DateTime(2027, 1, 10),
              DateTime(2027, 2, 12),
              budget: 1234567890,
            );
            await db.setBudget(1, food, null, 100);
            await spend(98765432, today, event: trip);
            await db.joinEvent(await spend(12345678, today));
          }),
        );
        await pump(tester, size: size, textScale: 1.35);
        for (final tab in ['/budget', '/categories']) {
          router.go(tab);
          await settle(tester);
        }
        openPlan(page(tester), 1);
        await settle(tester);
        openEvent(page(tester), 1);
        await settle(tester);
        for (var i = 0; i < 6; i++) {
          await tester.drag(find.byType(ListView).last, const Offset(0, -400));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byTooltip('Edit'));
        await settle(tester);
        expect(tester.takeException(), isNull);
      });
    }
  });
}

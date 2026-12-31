import 'dart:convert';

import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/app/router.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/features/expenses/transaction_sheet.dart';
import 'package:paisa/features/ingest/ingest.dart';
import 'package:paisa/main.dart';

/// The forecast and category suggestions (SPEC 5.34) on screen. Every name and
/// amount is invented.
void main() {
  late AppDatabase db;
  final today = DateTime(2027, 1, 11, 9);
  const food = 2, shopping = 6;

  setUp(() {
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
  });
  tearDown(() => db.close());

  Future<int> add(
    int paise, {
    String? name,
    String? note,
    int? category,
    DateTime? at,
    int? event,
    TransactionType type = TransactionType.debit,
    TransactionSource source = TransactionSource.manual,
  }) => db.addTransaction(
    TransactionsCompanion.insert(
      type: type,
      amountPaise: paise,
      occurredAt: at ?? DateTime(2027, 1, 2),
      source: source,
      counterparty: Value(name),
      note: Value(note),
      categoryId: Value(category),
      eventId: Value(event),
    ),
  );

  Future<List<int?>> categories() async => [
    for (final r in await db.select(db.transactions).get()) r.categoryId,
  ];

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pump(
    WidgetTester tester, {
    String page = '/expenses',
    DateTime? now,
  }) async {
    tester.view.physicalSize = const Size(600, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    router.go(page);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          nowProvider.overrideWithValue(now ?? today),
          pickedMonthProvider.overrideWith((ref) => '2027-01'),
          inboxDrainProvider.overrideWithValue(() async {}),
          widgetPublisherProvider.overrideWithValue((_) async {}),
          categoriesPublisherProvider.overrideWithValue((_) async {}),
          remindersPublisherProvider.overrideWithValue((_) async {}),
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

  final card = find.byKey(const Key('forecast-card'));
  Finder inCard(Object text) =>
      find.descendant(of: card, matching: find.textContaining(text as Pattern));

  group('the forecast', () {
    /// 50,000 from the 28th. By the 11th, day 15: 7,500 of everyday spending, a
    /// paid bill of 10,000 and 1,000 on a trip.
    Future<void> january() => db.transaction(() async {
      await db.setSalaryDay(28);
      await db.setSalary(1, null, 5000000);
      Future<void> bill(String name, int paise, int day) => db.saveBill(
        BillsCompanion.insert(
          accountId: 1,
          name: name,
          emoji: '🏠',
          amountPaise: paise,
          dueDay: day,
          startsOn: DateTime(2027),
        ),
      );
      await bill('Rent', 1000000, 5);
      await bill('Internet', 100000, 15);
      final rent = await add(1000000, name: 'Rent');
      await db.linkPayment(1, '2027-01', rent, byUser: true);
      final trip = await db.saveEvent(
        EventsCompanion.insert(
          accountId: 1,
          name: 'Goa',
          emoji: '🏖️',
          color: 1,
          budgetPaise: 400000,
          startsOn: DateTime(2027, 1, 20),
          endsOn: DateTime(2027, 1, 22),
        ),
      );
      await add(100000, name: 'Train', event: trip);
      await add(750000, name: 'Everything else');
    });

    testWidgets('is the first card, worked by hand', (tester) async {
      await tester.runAsync(january);
      await pump(tester, page: '/dashboards');
      // 31,500 left, less 1,000 internet, 3,000 trip and 16 days of 500.
      expect(inCard('About ₹19,500'), findsOneWidget);
      expect(inCard('left on 27 Jan'), findsOneWidget);
      expect(inCard('about ₹500 a day, as so far this month'), findsOneWidget);
      expect(inCard('Bills due'), findsOneWidget);
      expect(
        tester.getTopLeft(card).dy,
        lessThan(tester.getTopLeft(find.byType(BarChart).first).dy),
      );
      final line = tester
          .widget<LineChart>(
            find.descendant(of: card, matching: find.byType(LineChart)),
          )
          .data
          .lineBarsData
          .single;
      expect(line.spots.first.y, 3150000);
      expect(line.spots.last.y, 1950000);
      expect(
        [
          for (final s in line.spots)
            if (line.dotData.checkToShowDot(s, line)) s.x,
        ],
        [5], // the 15th
      );
    });

    testWidgets('says the first day it goes below zero', (tester) async {
      await tester.runAsync(january);
      await tester.runAsync(
        () => add(2700000, name: 'Sofa', at: DateTime(2027, 1, 10)),
      );
      await pump(tester, page: '/dashboards');
      // 4,500 left and 2,300 a day from the 12th.
      expect(inCard('Below zero on 13 Jan'), findsOneWidget);
      expect(inCard('About'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('says when there is no everyday spending to go by', (
      tester,
    ) async {
      await tester.runAsync(january);
      await pump(tester, page: '/dashboards', now: DateTime(2027, 1, 3));
      expect(inCard('Without everyday spending'), findsOneWidget);
      expect(inCard('About ₹27,500'), findsOneWidget);
    });

    testWidgets('is only for a salary account with a salary', (tester) async {
      await tester.runAsync(() => add(100));
      await pump(tester, page: '/dashboards');
      expect(card, findsNothing);
      await tester.runAsync(() => db.setSalary(1, null, 5000000));
      await settle(tester);
      expect(card, findsOneWidget);
      await tester.runAsync(
        () => db.transaction(() async {
          final id = await db.saveAccount(
            name: 'Rainy day',
            kind: AccountKind.savings,
            emoji: '🏦',
            color: 1,
            last4: null,
          );
          await db.setCurrentAccount(id);
        }),
      );
      await settle(tester);
      expect(card, findsNothing);
    });
  });

  group('a bank message', () {
    Future<void> message(String payee, String ref) => ingestInbox(
      db,
      jsonEncode({
        'text':
            'Sent Rs.320.00 From HDFC Bank A/C *0000 To $payee On 10/01/27 '
            'Ref $ref',
        'received_at': '2027-01-10T10:00:00Z',
      }),
    );

    testWidgets('gets its category from a tap on the tick, never before', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await add(100, name: 'Sample Bakery', category: food);
        await message('SAMPLE BAKERY', '600000000021');
      });
      expect(await tester.runAsync(categories), [food, null]);
      await pump(tester);
      expect(find.text('Suggested: Food'), findsOneWidget);
      expect(find.text('Accept all'), findsNothing); // only one
      expect(await tester.runAsync(categories), [food, null]);

      await tester.tap(find.byTooltip('Accept Food'));
      await settle(tester);
      expect(await tester.runAsync(categories), [food, food]);
      expect(find.text('Suggested: Food'), findsNothing);
    });

    testWidgets('opened and saved without a pick stays uncategorised', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await add(100, name: 'Sample Bakery', category: food);
        await message('SAMPLE BAKERY', '600000000021');
      });
      await pump(tester);
      await tester.tap(find.text('Suggested: Food'));
      await settle(tester);
      expect(find.textContaining('  Suggested'), findsNothing);
      await tester.tap(find.byKey(const Key('key-save')));
      await settle(tester);
      expect(await tester.runAsync(categories), [food, null]);
    });

    testWidgets('Accept all takes only the rows with a suggestion', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await add(100, name: 'Sample Bakery', category: food);
        await add(100, name: 'Sample Tailor', category: shopping);
        await message('SAMPLE BAKERY', '600000000021');
        await message('SAMPLE TAILOR', '600000000022');
        await message('SOMEONE NEW', '600000000023');
        // In another month, so not on this page.
        await add(
          100,
          note: 'SAMPLE BAKERY',
          at: DateTime(2026, 11, 1),
          source: TransactionSource.sms,
        );
      });
      await pump(tester);
      expect(find.text('Tap to categorise'), findsOneWidget);
      expect(find.text('2 suggested categories'), findsOneWidget);
      await tester.tap(find.text('Accept all'));
      await settle(tester);
      expect(await tester.runAsync(categories), [
        food,
        shopping,
        food,
        shopping,
        null,
        null,
      ]);
      expect(find.text('Accept all'), findsNothing);
    });

    test('accepting never replaces a category picked since', () async {
      final id = await add(100, name: 'Sample Bakery');
      await db.updateTransaction(
        id,
        const TransactionsCompanion(categoryId: Value(shopping)),
      );
      await db.acceptCategories({id: food});
      expect(await categories(), [shopping]);
    });

    testWidgets('an archived category is not suggested, nor one of the other '
        'type', (tester) async {
      await tester.runAsync(() async {
        await add(100, name: 'Sample Bakery', category: food);
        await message('SAMPLE BAKERY', '600000000021');
        await add(
          100,
          name: 'Sample Bakery',
          type: TransactionType.credit,
          source: TransactionSource.sms,
        );
      });
      await pump(tester);
      expect(find.text('Suggested: Food'), findsOneWidget);
      await tester.runAsync(() => db.setCategoryArchived(food, true));
      await settle(tester);
      expect(find.textContaining('Suggested'), findsNothing);
    });
  });

  group('the add sheet', () {
    Future<void> open(WidgetTester tester, {int? startCategory}) async {
      await tester.runAsync(() async {
        await add(100, name: 'Sample Bakery', category: food);
        await add(100, name: 'Sample Tailor', category: shopping);
      });
      await pump(tester);
      final context = tester.element(find.byType(Scaffold).last);
      showTransactionSheet(context, startCategory: startCategory);
      await settle(tester);
      await tester.tap(find.byKey(const Key('key-5')));
      await tester.pump();
    }

    Future<void> name(WidgetTester tester, String text) async {
      final field = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(TextField),
      );
      if (field.evaluate().isEmpty) {
        await tester.tap(find.byTooltip('Name'));
        await tester.pumpAndSettle();
      }
      await tester.enterText(field, text);
      await tester.pumpAndSettle();
    }

    Finder strip(String text) => find.descendant(
      of: find.byType(BottomSheet),
      matching: find.textContaining(text, findRichText: true),
    );

    Future<int?> saved(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('key-save')));
      await settle(tester);
      expect(find.byType(BottomSheet), findsNothing);
      return (await tester.runAsync(categories))!.last;
    }

    testWidgets('preselects the category last used for the name', (
      tester,
    ) async {
      await open(tester);
      expect(strip('Suggested'), findsNothing);
      await name(tester, 'sample bakery');
      expect(strip('Food  Suggested'), findsOneWidget);
      // It follows the name while nothing is picked.
      await name(tester, 'Sample tailor');
      expect(strip('Shopping  Suggested'), findsOneWidget);
      await name(tester, 'Sample');
      expect(strip('Suggested'), findsNothing);
      await name(tester, 'SAMPLE-BAKERY');
      expect(await saved(tester), food);
    });

    testWidgets('picking another replaces it, for good', (tester) async {
      await open(tester);
      await name(tester, 'Sample bakery');
      await tester.ensureVisible(strip('Shopping'));
      await tester.pumpAndSettle();
      await tester.tap(strip('Shopping'));
      await tester.pumpAndSettle();
      expect(strip('Suggested'), findsNothing);
      await name(tester, 'Sample Bakery');
      expect(strip('Suggested'), findsNothing);
      expect(await saved(tester), shopping);
    });

    testWidgets('never changes a category already picked', (tester) async {
      await open(tester, startCategory: shopping);
      await name(tester, 'Sample Bakery');
      expect(strip('Suggested'), findsNothing);
      expect(await saved(tester), shopping);
    });

    testWidgets('a suggestion is dropped when it turns into income', (
      tester,
    ) async {
      await open(tester);
      await name(tester, 'Sample bakery');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Expense'),
        ),
      );
      await tester.pumpAndSettle();
      expect(strip('Suggested'), findsNothing);
    });

    testWidgets('goes by a name it was opened with, and Reset brings the '
        'suggestion back', (tester) async {
      final bill = await tester.runAsync(() async {
        await add(100, name: 'Sample Bakery', category: food);
        await db.saveBill(
          BillsCompanion.insert(
            accountId: 1,
            name: 'Sample bakery',
            emoji: '🥖',
            amountPaise: 5000,
            dueDay: 15,
            startsOn: DateTime(2027),
          ),
        );
        return db.select(db.bills).getSingle();
      });
      await pump(tester);
      showTransactionSheet(
        tester.element(find.byType(Scaffold).last),
        pays: (bill: bill!, month: '2027-01'),
      );
      await settle(tester);
      expect(strip('Food  Suggested'), findsOneWidget);
      await tester.ensureVisible(strip('Shopping'));
      await tester.pumpAndSettle();
      await tester.tap(strip('Shopping'));
      await tester.tap(find.byTooltip('Reset'));
      await tester.pumpAndSettle();
      expect(strip('Food  Suggested'), findsOneWidget);
      expect(await saved(tester), food);
    });
  });
}

import 'dart:convert';

import 'package:drift/drift.dart'
    show DatabaseConnection, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/app/router.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/features/bills/plan_screen.dart';
import 'package:paisa/features/buying/waiting_list_screen.dart';
import 'package:paisa/features/ingest/ingest.dart';
import 'package:paisa/features/settings/data_transfer.dart';
import 'package:paisa/main.dart';

const food = 2, shopping = 6;

/// Should I buy it? (SPEC 5.31). Every name and amount is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;
  late List<String> published;
  late int asked;
  late bool allowed;
  final today = DateTime(2027, 1, 11, 9);

  setUp(() {
    published = [];
    asked = 0;
    allowed = true;
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
  });
  tearDown(() => db.close());

  Future<void> wish(
    String name, {
    int price = 300000,
    int account = 1,
    int? category,
    WishState state = WishState.waiting,
    DateTime? askOn,
    DateTime? created,
  }) => db.saveWish(
    WishesCompanion.insert(
      accountId: account,
      name: name,
      emoji: '🎧',
      pricePaise: price,
      categoryId: Value(category),
      state: Value(state),
      askOn: Value(askOn),
      createdAt: Value(created ?? today),
      decidedAt: Value(state == WishState.waiting ? null : today),
    ),
  );

  Future<List<Wish>> wishes() => db.select(db.wishes).get();

  Future<void> share(String text, {String at = '2027-01-11T03:00:00.123Z'}) =>
      ingestInbox(
        db,
        jsonEncode({'source': 'wish', 'text': text, 'received_at': at}),
      );

  group('a shared product', () {
    test('goes on the default account\'s list, whatever it says', () async {
      const text =
          'Sent Rs.120.00 From HDFC Bank A/C *0000 To SAMPLE SHOP On 10/01/27 '
          'Ref 600000000001';
      await share('Sample Kettle ₹999\nhttps://shop.example/1');
      await share(text);
      final [kettle, odd] = await wishes();
      expect(
        (kettle.name, kettle.accountId, kettle.pricePaise, kettle.state),
        ('Sample Kettle ₹999', 1, 0, WishState.waiting),
      );
      expect((kettle.askOn, kettle.categoryId), (null, null));
      expect(kettle.createdAt, DateTime.utc(2027, 1, 11, 3).toLocal());
      expect(odd.name, text);
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(await db.watchImportedCount().first, 0);
      // The same text as a bank message is still read as one.
      await ingestInbox(
        db,
        jsonEncode({
          'source': 'share',
          'text': text,
          'received_at': '2027-01-11T03:00:00Z',
        }),
      );
      expect(
        (await db.select(db.transactions).get()).single.amountPaise,
        12000,
      );
    });

    test('is read once after a crash, and can be shared again', () async {
      await share('Sample Kettle');
      await share('Sample Kettle');
      expect(await wishes(), hasLength(1));
      await share('Sample Kettle', at: '2027-01-12T03:00:00.123Z');
      expect(await wishes(), hasLength(2));
    });

    test('with nothing in it waits in Unparsed', () async {
      await share(' \n ');
      expect(await wishes(), isEmpty);
      expect(await db.watchFailedMessages().first, hasLength(1));
    });
  });

  test('a wish keeps its account, and leaves a deleted category', () async {
    final mine = await db.addCategory(
      name: 'Gadgets',
      type: CategoryType.expense,
      emoji: '🎧',
      color: 1,
    );
    await wish('Headphones', category: mine.id);
    await db.deleteCategory(mine.id);
    expect((await wishes()).single.categoryId, isNull);
    expect(await db.countAccountEntries(1), 1);
    final json = jsonDecode(await exportJson(db, today)) as Map;
    expect((json['wishes'] as List).single['name'], 'Headphones');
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
            pickedMonthProvider.overrideWith((ref) => '2027-01'),
            inboxDrainProvider.overrideWithValue(() async {}),
            widgetPublisherProvider.overrideWithValue((_) async {}),
            categoriesPublisherProvider.overrideWithValue((_) async {}),
            remindersPublisherProvider.overrideWithValue(
              (json) async => published.add(json),
            ),
            reminderPermissionProvider.overrideWithValue(() async {
              asked++;
              return allowed;
            }),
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

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await settle(tester);
    }

    Future<void> openLink(WidgetTester tester, String link) async {
      router.go(widgetLink(Uri.parse(link))!);
      await settle(tester);
      await settle(tester);
    }

    /// 50,000 from the 28th, 5,000 spent of which 1,500 on Shopping, whose limit
    /// is 7,000, and with [bills] 10,000 of rent to pay: 35,000 is safe.
    Future<void> january(WidgetTester tester, {bool bills = true}) =>
        tester.runAsync(
          () => db.transaction(() async {
            await db.setSalaryDay(28);
            await db.setSalary(1, null, 5000000);
            await db.setBudget(1, shopping, null, 700000);
            for (final (paise, category) in [
              (350000, food),
              (150000, shopping),
            ]) {
              await db.addTransaction(
                TransactionsCompanion.insert(
                  type: TransactionType.debit,
                  amountPaise: paise,
                  occurredAt: DateTime(2027, 1, 2),
                  source: TransactionSource.manual,
                  categoryId: Value(category),
                ),
              );
            }
            if (bills) {
              await db.saveBill(
                BillsCompanion.insert(
                  accountId: 1,
                  name: 'Rent',
                  emoji: '🏠',
                  amountPaise: 1000000,
                  dueDay: 15,
                  startsOn: DateTime(2027),
                ),
              );
            }
          }),
        );

    Future<void> check(
      WidgetTester tester,
      String price, {
      bool need = false,
      bool shop = false,
    }) async {
      await tester.enterText(
        find.byKey(const Key('category-name')),
        'Headphones',
      );
      await tester.enterText(find.byKey(const Key('buy-price')), price);
      await tester.pump();
      if (need) await tap(tester, find.text('I need it'));
      if (shop) {
        await tap(tester, find.widgetWithText(ListTile, 'Category'));
        await tap(tester, find.text('Shopping').last);
      }
      await tap(tester, find.text('Check'));
    }

    testWidgets('each answer names its rule and shows its figures', (
      tester,
    ) async {
      await january(tester);
      final container = await pump(tester);
      final safe = container.read(safeToSpendProvider('2027-01'))!;
      expect((safe.safe, safe.days), (3500000, 17));
      await openLink(tester, 'paisa://buy');

      await check(tester, '36,000');
      expect(find.text('Not now'), findsOneWidget);
      expect(find.text('₹1,000 more than is safe to spend'), findsOneWidget);
      expect(find.text('₹36,000 · 21.6 days of salary'), findsOneWidget);
      expect(find.text('Short by ₹1,000'), findsOneWidget);
      expect(find.text('No longer covered'), findsOneWidget);
      expect(find.text('Buy anyway'), findsOneWidget);
      expect(find.textContaining('knows of no bills'), findsNothing);

      await tap(tester, find.byTooltip('Change'));
      await check(tester, '6,000', shop: true);
      expect(find.text('Wait until 28 Jan'), findsOneWidget);
      expect(find.text('₹500 past your Shopping limit'), findsOneWidget);
      expect(find.text('₹5,500 of ₹7,000 now'), findsOneWidget);
      expect(find.text('Short by ₹500'), findsOneWidget);
      expect(find.text('Still covered'), findsOneWidget);
      expect(find.byIcon(Icons.close), findsNWidgets(2)); // and not slept on

      await tap(tester, find.byTooltip('Change'));
      await check(tester, '7,500');
      expect(find.text('Wait'), findsOneWidget);
      expect(find.text('More than your whole Shopping limit'), findsOneWidget);

      await tap(tester, find.byTooltip('Change'));
      await check(tester, '2,000');
      expect(find.text('Sleep on it until tomorrow'), findsOneWidget);
      expect(find.text('It is a want of ₹2,000 or more'), findsOneWidget);

      await tap(tester, find.byTooltip('Change'));
      await check(tester, '2,000', need: true);
      expect(find.text('Go ahead'), findsOneWidget);
      expect(find.text('I bought it'), findsOneWidget);
      expect(find.text('Buy anyway'), findsNothing);
      // 33,000 over 17 days.
      expect(find.text('₹1,941'), findsOneWidget);
      expect(find.text('₹2,058 now, 5% less'), findsOneWidget);

      // Checking changed nothing.
      expect(await tester.runAsync(wishes), isEmpty);
      expect(
        await tester.runAsync(() => db.select(db.transactions).get()),
        hasLength(2),
      );
      expect(container.read(safeToSpendProvider('2027-01'))!.safe, 3500000);
      expect(asked, 0);
    });

    testWidgets('a quarter off the daily amount', (tester) async {
      await january(tester);
      await pump(tester);
      await openLink(tester, 'paisa://buy');
      await check(tester, '8750');
      expect(find.text('Wait until 28 Jan'), findsOneWidget);
      expect(
        find.text('It takes 25% off what you can spend a day'),
        findsOneWidget,
      );
      await tap(tester, find.byTooltip('Change'));
      await check(tester, '8750', need: true);
      expect(find.text('Go ahead'), findsOneWidget);
      expect(
        find.text('₹2,058 now, 25% less · fine for a need'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.close), findsNothing);
    });

    testWidgets('it answers with no bills entered, and says so', (
      tester,
    ) async {
      await january(tester, bills: false);
      final container = await pump(tester);
      expect(container.read(safeToSpendProvider('2027-01')), isNull);
      await openLink(tester, 'paisa://buy');
      await check(tester, '100');
      expect(find.text('Go ahead'), findsOneWidget);
      expect(find.text('₹45,000 now'), findsOneWidget);
      expect(
        find.text('Paisa knows of no bills, so this may be too hopeful.'),
        findsOneWidget,
      );
    });

    testWidgets('without a salary it asks for one', (tester) async {
      await tester.runAsync(() => db.setSalaryDay(28));
      await pump(tester);
      await openLink(tester, 'paisa://buy');
      await check(tester, '100');
      expect(find.text('Go ahead'), findsNothing);
      await tap(tester, find.widgetWithText(FilledButton, 'Set salary'));
      await tester.enterText(find.byType(TextFormField), '50000');
      await tap(tester, find.text('Save'));
      expect(find.text('Go ahead'), findsOneWidget);
    });

    testWidgets('a savings account has none to check against', (tester) async {
      await january(tester);
      await tester.runAsync(() async {
        await db.setCurrentAccount(
          await db.saveAccount(
            name: 'Rainy day',
            kind: AccountKind.savings,
            emoji: '🏦',
            color: 1,
            last4: null,
          ),
        );
      });
      await pump(tester);
      router.go('/budget');
      await settle(tester);
      await tap(tester, find.text('Should I buy it?'));
      await tap(tester, find.text('Check something'));
      await check(tester, '100');
      expect(
        find.textContaining('Rainy day is a savings account'),
        findsOneWidget,
      );
      await tap(tester, find.widgetWithText(FilledButton, 'Change'));
      await tap(tester, find.widgetWithText(ListTile, 'Account'));
      await tap(tester, find.text('Salary account'));
      await tap(tester, find.text('Check'));
      expect(find.text('Go ahead'), findsOneWidget);
      // The link goes by the default account, not the one the tabs show.
      Navigator.of(tester.element(find.text('Go ahead'))).pop();
      await settle(tester);
      await openLink(tester, 'paisa://buy');
      await check(tester, '100');
      expect(find.text('Go ahead'), findsOneWidget);
    });

    testWidgets('Remind me asks iOS, then again on its day, once slept on', (
      tester,
    ) async {
      await january(tester);
      await pump(tester);
      expect(published, ['[]']);
      expect(asked, 0);
      await openLink(tester, 'paisa://buy');
      await check(tester, '3000');
      await tap(tester, find.text('Remind me'));
      expect(asked, 1);
      expect(find.text('Paisa asks you again on 12 Jan'), findsOneWidget);
      final saved = (await tester.runAsync(wishes))!.single;
      expect(saved.askOn, DateTime(2027, 1, 12, 12));
      expect(jsonDecode(published.last), [
        {
          'id': 1,
          'text': '🛍️ Headphones',
          'year': 2027,
          'month': 1,
          'day': 12,
          'hour': 9,
        },
      ]);
      expect(find.text('1 waiting'), findsOneWidget);

      // The next day, from the reminder.
      await tester.runAsync(
        () => db
            .update(db.wishes)
            .write(WishesCompanion(createdAt: Value(today))),
      );
      await pump(tester, now: DateTime(2027, 1, 12, 9, 30));
      expect(published.last, '[]');
      router.go('/budget');
      await settle(tester);
      expect(find.text('1 to decide'), findsOneWidget);
      await openLink(tester, 'paisa://buy?id=1');
      expect(find.text('Go ahead'), findsOneWidget);
      expect(find.text('On your list since an earlier day'), findsOneWidget);
    });

    testWidgets('refused, the list still asks', (tester) async {
      allowed = false;
      await january(tester);
      await pump(tester);
      await openLink(tester, 'paisa://buy');
      await check(tester, '3000');
      await tap(tester, find.text('Remind me'));
      expect(find.textContaining('Notifications are off'), findsOneWidget);
      expect((await tester.runAsync(wishes))!.single.askOn, isNotNull);
    });

    testWidgets('Buy anyway fills the add sheet, and only saving buys', (
      tester,
    ) async {
      await january(tester);
      await tester.runAsync(
        () => wish('Headphones', price: 600000, category: shopping),
      );
      await pump(tester);
      await openLink(tester, 'paisa://buy?id=1');
      await tap(tester, find.text('Buy anyway'));
      expect(find.text('₹6,000'), findsWidgets);
      expect(find.text('Headphones'), findsWidgets);
      await tester.tapAt(const Offset(10, 10)); // away
      await settle(tester);
      expect((await tester.runAsync(wishes))!.single.state, WishState.waiting);
      expect(find.text('Buy anyway'), findsOneWidget);
      await tap(tester, find.text('Buy anyway'));
      await tap(tester, find.byKey(const Key('key-save')));
      final bought = (await tester.runAsync(wishes))!.single;
      expect(bought.state, WishState.bought);
      expect(bought.decidedAt, isNotNull);
      final row = (await tester.runAsync(
        () => db.select(db.transactions).get(),
      ))!.last;
      expect(
        (row.amountPaise, row.counterparty, row.categoryId, row.accountId),
        (600000, 'Headphones', shopping, 1),
      );
      expect(find.text('Buy anyway'), findsNothing);
    });

    testWidgets('the list: due, waiting, skipped and their sum', (
      tester,
    ) async {
      await january(tester);
      await tester.runAsync(
        () => db.transaction(() async {
          await wish('Due lamp', askOn: DateTime(2027, 1, 11, 12));
          await wish('Later desk', askOn: DateTime(2027, 1, 28, 12));
          await wish('Shared kettle', price: 0);
          await wish('Old phone', price: 1000050, state: WishState.skipped);
          await wish('Old watch', price: 500000, state: WishState.skipped);
          await wish('Bought pen', state: WishState.bought);
        }),
      );
      final container = await pump(tester);
      openPlan(tester.element(find.byType(Scaffold).last), 1);
      await settle(tester);
      expect(find.text('1 to decide · 2 waiting'), findsOneWidget);
      await tap(tester, find.text('Should I buy it?'));
      expect(find.byType(WaitingListScreen), findsOneWidget);
      expect(find.text('Time to decide'), findsOneWidget);
      expect(find.text('Asks again on 28 Jan'), findsOneWidget);
      expect(find.text('Not checked yet'), findsOneWidget);
      expect(find.text('₹15,000.50'), findsOneWidget);
      expect(find.text('Bought pen'), findsNothing);
      expect(container.read(safeToSpendProvider('2027-01'))!.safe, 3500000);

      // One without a price opens on its fields.
      await tap(tester, find.text('Shared kettle'));
      expect(find.byKey(const Key('buy-price')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('buy-price')), '900');
      await tester.pump();
      await tap(tester, find.text('Check'));
      await tap(tester, find.text('Skip it'));
      expect(find.text('₹15,900.50'), findsOneWidget);

      await tap(tester, find.text('Later desk'));
      await tap(tester, find.byTooltip('Delete'));
      expect(find.text('Later desk'), findsNothing);
      await tap(tester, find.text('Undo'));
      expect(find.text('Later desk'), findsOneWidget);
    });

    testWidgets('the amount for sleeping on it can be changed', (tester) async {
      await january(tester);
      await pump(tester);
      openWaitingList(tester.element(find.byType(Scaffold).last), 1);
      await settle(tester);
      await tap(tester, find.text('Sleep on wants from'));
      await tester.enterText(find.byType(TextFormField), '500');
      await tap(tester, find.text('Save'));
      expect(find.text('₹500'), findsOneWidget);
      await tap(tester, find.text('Check something'));
      await check(tester, '500');
      expect(find.text('It is a want of ₹500 or more'), findsOneWidget);
    });

    testWidgets('a reminder of something decided since opens nothing', (
      tester,
    ) async {
      await tester.runAsync(() => wish('Pen', state: WishState.skipped));
      await pump(tester);
      await openLink(tester, 'paisa://buy?id=1');
      await openLink(tester, 'paisa://buy?id=9');
      expect(find.byType(BottomSheet), findsNothing);
    });

    for (final size in const [Size(320, 568), Size(375, 667)]) {
      testWidgets('fits ${size.width} wide at 1.35x', (tester) async {
        await january(tester, bills: false); // so Plan is empty
        await tester.runAsync(
          () => wish(
            'A very long name of a pair of noise cancelling headphones',
            price: 1234567890,
            category: shopping,
            askOn: today,
          ),
        );
        await pump(tester, size: size, textScale: 1.35);
        openPlan(tester.element(find.byType(Scaffold).last), 1);
        await settle(tester);
        openWaitingList(tester.element(find.byType(Scaffold).last), 1);
        await settle(tester);
        await tap(tester, find.textContaining('A very long name'));
        expect(find.text('Not now'), findsOneWidget);
        await tap(tester, find.byTooltip('Change'));
        await tap(tester, find.text('Check'));
        expect(tester.takeException(), isNull);
      });
    }
  });
}

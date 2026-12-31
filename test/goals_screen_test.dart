import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show DatabaseConnection, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:excel/excel.dart' hide Border;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/app/router.dart';
import 'package:paisa/core/theme/tokens.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/ledger.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/features/bills/plan_screen.dart';
import 'package:paisa/features/buying/waiting_list_screen.dart';
import 'package:paisa/features/events/event_sheet.dart';
import 'package:paisa/features/settings/ai_export.dart';
import 'package:paisa/features/settings/data_transfer.dart';
import 'package:paisa/features/settings/workbook.dart';
import 'package:paisa/main.dart';

/// Goals (SPEC 5.33) in the database and on screen. Every name and amount is
/// invented.
void main() {
  // prepareRestore opens a second database on purpose, on its own file.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;
  final today = DateTime(2027, 1, 11, 9);
  const savings = 2;

  // The font tests have by default is twice as wide as a real one, so nothing
  // could be said about what fits.
  setUpAll(() async {
    final fonts = Directory(
      '${Platform.environment['FLUTTER_ROOT']}'
      '/bin/cache/artifacts/material_fonts',
    );
    for (final (family, files) in [
      ('Roboto', ['Regular', 'Medium', 'Bold'].map((w) => 'Roboto-$w.ttf')),
      ('MaterialIcons', ['MaterialIcons-Regular.otf']),
    ]) {
      final loader = FontLoader(family);
      for (final file in files) {
        final bytes = File('${fonts.path}/$file').readAsBytesSync();
        loader.addFont(Future.value(ByteData.sublistView(bytes)));
      }
      await loader.load();
    }
  });

  setUp(() {
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
  });
  tearDown(() => db.close());

  Future<int> goal(
    String name, {
    int target = 5000000,
    int start = 0,
    int planned = 1000000,
    int account = savings,
    int from = 1,
  }) => db.saveGoal(
    GoalsCompanion.insert(
      accountId: account,
      fromAccountId: from,
      name: name,
      emoji: '💻',
      color: 0xFF5AA9F5,
      targetPaise: target,
      startPaise: start,
      plannedPaise: planned,
    ),
  );

  Future<void> transfer(
    int paise, {
    int from = 1,
    int to = savings,
    int? goal,
    DateTime? at,
  }) => db.addTransfer(
    TransfersCompanion.insert(
      fromAccount: from,
      toAccount: to,
      amountPaise: paise,
      occurredAt: at ?? DateTime(2027, 1, 5),
      goalId: Value(goal),
    ),
  );

  /// Salary 50,000 from the 28th, 5,000 spent, and 20,000 in savings.
  Future<void> january() => db.transaction(() async {
    await db.setSalaryDay(28);
    await db.setSalary(1, null, 5000000);
    await db.saveAccount(
      name: 'Rainy day',
      kind: AccountKind.savings,
      emoji: '🏦',
      color: 1,
      last4: null,
    );
    await db.setBalance(savings, 2000000, DateTime(2027));
    await db.addTransaction(
      TransactionsCompanion.insert(
        type: TransactionType.debit,
        amountPaise: 500000,
        occurredAt: DateTime(2027, 1, 2),
        source: TransactionSource.manual,
      ),
    );
  });

  Future<List<Transfer>> transfers() => db.select(db.transfers).get();
  Future<List<Goal>> goals() => db.select(db.goals).get();

  Future<WorkbookData> data() async => (
    rows: await db.select(db.transactions).get(),
    transfers: await transfers(),
    holdings: await db.holdingFigures(),
    bills: await db.billFigures(),
    events: await db.eventFigures(),
    goals: await db.goalFigures(),
    categories: await db.watchCategories().first,
    accounts: await db.watchAccounts().first,
    budgets: await db.watchBudgetAmounts().first,
    salaries: await db.watchSalaryAmounts().first,
    salaryDay: await db.watchSalaryDay().first,
  );

  group('in the database', () {
    setUp(january);

    test('saved counts transfers in and out of its account', () async {
      final id = await goal('New laptop', start: 100000);
      await transfer(1000000, goal: id);
      await transfer(300000, from: savings, to: 1, goal: id);
      await transfer(700000); // in no goal
      expect((await db.goalFigures()).single.plan.saved, 800000);
    });

    test('deleting keeps its transfers, and Undo marks them again', () async {
      final id = await goal('New laptop');
      final other = await goal('Bike');
      await transfer(100, goal: id);
      await transfer(200, goal: id);
      await transfer(300, goal: id);
      final gone = (await goals()).first;
      final ids = await db.deleteGoal(id);
      expect((await transfers()).map((t) => t.goalId), [null, null, null]);
      expect((await goals()).map((g) => g.name), ['Bike']);
      // Meanwhile one joins another goal and one goes.
      await db.updateTransfer(2, TransfersCompanion(goalId: Value(other)));
      await db.deleteTransfer(3);
      await db.restoreGoal(gone, ids);
      expect((await transfers()).map((t) => t.goalId), [id, other]);
      expect((await goals()).first, gone);
    });

    test('a transfer put back after its goal was deleted has none', () async {
      final id = await goal('New laptop');
      await transfer(100, goal: id);
      await transfer(200, goal: id);
      final [first, second] = await transfers();
      await db.deleteTransfer(first.id);
      await db.restoreTransfer(first);
      expect((await transfers()).first.goalId, id);
      await db.deleteTransfer(second.id);
      await db.deleteGoal(id);
      await db.restoreTransfer(second);
      expect((await transfers()).last.goalId, isNull);
    });

    test('its accounts cannot be deleted', () async {
      final spare = await db.saveAccount(
        name: 'Spare',
        kind: AccountKind.salary,
        emoji: '💼',
        color: 1,
        last4: null,
      );
      await goal('New laptop', from: spare);
      expect(await db.countAccountEntries(spare), 1);
      await expectLater(db.deleteAccount(spare), throwsException);
    });

    test('a backup and the exports carry it', () async {
      final id = await goal('New | laptop');
      await transfer(400000, goal: id);
      await transfer(100);
      final before = (await goals(), await transfers());

      final json = jsonDecode(await exportJson(db, today)) as Map;
      expect((json['goals'] as List).single['targetPaise'], 5000000);
      expect((json['transfers'] as List).first['goalId'], id);

      final report = aiReport(await data(), today);
      expect(report, contains('date,amount,from,to,note,goal'));
      expect(
        report,
        contains(
          r'| New \| laptop | Rainy day | Salary account | 50000 | 4000 '
          '| 10000 | saving |',
        ),
      );

      final book = Excel.decodeBytes(
        monthWorkbook(await data(), '2027-01', now: today),
      );
      String cell(Data? c) => '${c?.value ?? ''}';
      final sheet = book['Transfers'].rows;
      expect(cell(sheet.first[6]), 'Goal');
      expect({for (final r in sheet.skip(1)) cell(r[6])}, {'New | laptop', ''});
      final summary = {
        for (final r in book['Summary'].rows)
          if (r.length > 1) cell(r[0]): cell(r[1]),
      };
      // 50,000 - 5,000 - 4,001 left, and 6,000 still to transfer.
      expect(summary['Set aside'], '6000');
      expect(summary['Safe to spend'], '34999');

      final dir = Directory.systemTemp.createTempSync('paisa_goal');
      addTearDown(() => dir.deleteSync(recursive: true));
      await writeBackup(db, '${dir.path}/b.sqlite');
      await db.deleteGoal(id);
      await goal('Another');
      await prepareRestore(
        '${dir.path}/b.sqlite',
        '${dir.path}/w.sqlite',
        db.schemaVersion,
      );
      await applyRestore(db, '${dir.path}/w.sqlite');
      expect(await goals(), before.$1);
      expect(await transfers(), before.$2);
    });

    test('without goals the AI report is as it was', () async {
      await transfer(100);
      final report = aiReport(await data(), today);
      expect(report, contains('date,amount,from,to,note\n'));
      expect(report, isNot(contains('goal')));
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
            nowProvider.overrideWithValue(today),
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
      return ProviderScope.containerOf(tester.element(find.byType(PaisaApp)));
    }

    BuildContext page(WidgetTester tester) =>
        tester.element(find.byType(Scaffold).last);

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await settle(tester);
    }

    Future<void> type(WidgetTester tester, String key, String text) async {
      await tester.enterText(find.byKey(Key(key)), text);
      await tester.pump();
    }

    testWidgets('a transfer to a goal lowers left and set aside alike, and '
        'is in no spending figure', (tester) async {
      await tester.runAsync(january);
      await tester.runAsync(() => goal('New laptop'));
      final container = await pump(tester);
      ({int left, int aside, int safe}) now() {
        final s = container.read(safeToSpendProvider('2027-01'))!;
        return (left: s.left, aside: s.setAside, safe: s.safe);
      }

      expect(now(), (left: 4500000, aside: 1000000, safe: 3500000));
      router.go('/budget');
      await settle(tester);
      expect(find.text('1 goal'), findsOneWidget);
      expect(find.text('₹35,000.00'), findsOneWidget);

      await tester.runAsync(() => transfer(400000, goal: 1));
      await settle(tester);
      expect(now(), (left: 4100000, aside: 600000, safe: 3500000));
      await tester.runAsync(() => transfer(600000, goal: 1));
      await settle(tester);
      expect(now(), (left: 3500000, aside: 0, safe: 3500000));
      expect(find.text('No bills left to pay'), findsOneWidget);
      // More than was planned does come out of it.
      await tester.runAsync(() => transfer(100000, goal: 1));
      await settle(tester);
      expect(now(), (left: 3400000, aside: 0, safe: 3400000));

      router.go('/expenses');
      await settle(tester);
      expect(find.text('₹5,000.00'), findsOneWidget); // spent, as before
      expect(find.text('Transfer · New laptop'), findsWidgets);
    });

    testWidgets('no balance and no total changes with a goal', (tester) async {
      await tester.runAsync(january);
      await tester.runAsync(() => transfer(400000));
      await pump(tester);
      router.go('/accounts');
      await settle(tester);
      // 41,000 left and 24,000 in savings.
      void expectTotals() {
        expect(find.text('₹65,000.00'), findsOneWidget);
        expect(
          find.text('₹24,000.00 in savings + ₹41,000.00 left this month'),
          findsOneWidget,
        );
        expect(find.text('₹24,000.00'), findsOneWidget);
      }

      expectTotals();
      await tester.runAsync(
        () => db.transaction(() async {
          final id = await goal('New laptop', start: 1600000);
          await db.updateTransfer(1, TransfersCompanion(goalId: Value(id)));
        }),
      );
      await settle(tester);
      expectTotals();
      expect(find.text('₹20,000 of ₹50,000'), findsOneWidget);
      expect(find.text('40%'), findsOneWidget);
      expect(find.textContaining('more than the balance'), findsNothing);

      // Up to the balance is fine, and a paisa more is not.
      await tester.runAsync(() => goal('Bike', start: 400000));
      await settle(tester);
      expect(find.textContaining('more than the balance'), findsNothing);
      await tester.runAsync(() => goal('Lens', start: 1));
      await settle(tester);
      expect(
        find.text('These goals add up to ₹0.01 more than the balance.'),
        findsOneWidget,
      );
      expectTotals();
      await tester.runAsync(() => db.setGoalArchived(3, true));
      await settle(tester);
      expect(find.textContaining('more than the balance'), findsNothing);
      expect(find.text('Lens'), findsNothing);
    });

    testWidgets('add, edit, archive, and delete with Undo', (tester) async {
      await tester.runAsync(january);
      await pump(tester);
      openPlan(page(tester), 1);
      await settle(tester);
      await tap(tester, find.text('Add goal'));
      FilledButton add() =>
          tester.widget(find.widgetWithText(FilledButton, 'Add'));
      expect(add().onPressed, isNull);
      expect(find.text('Rainy day'), findsOneWidget);
      await type(tester, 'category-name', 'New laptop');
      await type(tester, 'goal-target', '50,000');
      expect(add().onPressed, isNotNull); // the other two can be blank
      expect(find.text('Blank keeps nothing back.'), findsOneWidget);
      await type(tester, 'goal-start', '1.2.3');
      expect(add().onPressed, isNull);
      await type(tester, 'goal-start', '8000');
      await type(tester, 'goal-planned', '10000');
      expect(find.text('Reached in 5 months at this pace.'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Add'));

      expect(find.text('New laptop'), findsOneWidget);
      expect(find.text('₹8,000 of ₹50,000'), findsOneWidget);
      expect(find.text('16%'), findsOneWidget);
      expect(find.text('₹10,000 to transfer before 28 Jan'), findsOneWidget);
      final made = (await tester.runAsync(goals))!.single;
      expect(
        (made.accountId, made.fromAccountId, made.startPaise),
        (savings, 1, 800000),
      );

      await tester.runAsync(() => transfer(1000000, goal: made.id));
      await settle(tester);
      expect(find.text('Transferred until 28 Jan'), findsOneWidget);
      await tap(tester, find.text('New laptop'));
      expect(find.text('Fixed, as it has transfers'), findsOneWidget);
      await type(tester, 'goal-target', '18000');
      expect(find.text('It is reached.'), findsOneWidget);
      await tap(tester, find.text('Save'));
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('Reached'), findsOneWidget);

      await tap(tester, find.text('New laptop'));
      await tap(tester, find.text('Archive'));
      expect(find.text('Archived goals'), findsOneWidget);
      await tap(tester, find.text('New laptop'));
      await tap(tester, find.text('Unarchive'));
      expect(find.text('Goals'), findsOneWidget);

      await tap(tester, find.text('New laptop'));
      await tap(tester, find.text('Delete'));
      expect(
        find.text('New laptop deleted. Its transfers are kept.'),
        findsOneWidget,
      );
      expect((await tester.runAsync(transfers))!.single.goalId, isNull);
      await tap(tester, find.text('Undo'));
      expect((await tester.runAsync(transfers))!.single.goalId, made.id);
      expect(find.text('₹18,000 of ₹18,000'), findsOneWidget);
    });

    testWidgets('without a savings account it asks for one', (tester) async {
      await pump(tester);
      openPlan(page(tester), 1);
      await settle(tester);
      await tap(tester, find.byTooltip('Add to plan'));
      await tap(tester, find.text('Goal'));
      expect(find.textContaining('kept in a savings account'), findsOneWidget);
      await tester.runAsync(january);
      await settle(tester);
      expect(find.byKey(const Key('goal-target')), findsOneWidget);
    });

    testWidgets('the transfer sheet has a goal chip when there is one', (
      tester,
    ) async {
      await tester.runAsync(january);
      await tester.runAsync(() => transfer(400000));
      await pump(tester);
      Finder chip(String label) => find.widgetWithText(ActionChip, label);
      Finder row() => find.text('To Rainy day');
      await tap(tester, row());
      expect(chip('Goal'), findsNothing);
      await tap(tester, find.byTooltip('Close'));
      await tester.runAsync(() => goal('New laptop'));
      await settle(tester);

      await tap(tester, row());
      await tap(tester, chip('Goal'));
      await tap(tester, find.text('New laptop'));
      expect(chip('New laptop'), findsOneWidget);
      // Turned round it is still kept in one of the two.
      await tap(tester, chip('Swap'));
      expect(chip('New laptop'), findsOneWidget);
      await tap(tester, chip('Swap'));
      await tap(tester, find.byIcon(Icons.arrow_forward));
      expect((await tester.runAsync(transfers))!.single.goalId, 1);

      await tap(tester, row());
      await tap(tester, chip('New laptop'));
      await tap(tester, find.text('No goal'));
      await tap(tester, find.byIcon(Icons.arrow_forward));
      expect((await tester.runAsync(transfers))!.single.goalId, isNull);
    });

    testWidgets('a transfer moved to other accounts leaves its goal', (
      tester,
    ) async {
      await tester.runAsync(january);
      await tester.runAsync(() async {
        await db.saveAccount(
          name: 'Second savings',
          kind: AccountKind.savings,
          emoji: '🏦',
          color: 1,
          last4: null,
        );
        await transfer(400000, goal: await goal('New laptop'));
      });
      await pump(tester);
      await tap(tester, find.text('To Rainy day'));
      await tap(tester, find.widgetWithText(ListTile, 'To'));
      await tap(tester, find.text('Second savings'));
      expect(find.widgetWithText(ActionChip, 'New laptop'), findsNothing);
      await tap(tester, find.byIcon(Icons.arrow_forward));
      final saved = (await tester.runAsync(transfers))!.single;
      expect((saved.toAccount, saved.goalId), (3, null));
    });

    testWidgets('a trip that savings pay for starts on what a goal has', (
      tester,
    ) async {
      await tester.runAsync(january);
      await tester.runAsync(() => goal('Goa trip', start: 1250050));
      await pump(tester);
      showEventSheet(page(tester), account: 1);
      await settle(tester);
      expect(find.text('Budget from a goal'), findsNothing);
      await tap(tester, find.text('Paid by'));
      await tap(tester, find.text('Rainy day').last);
      await tap(tester, find.text('Budget from a goal'));
      await tap(tester, find.text('Goa trip'));
      expect(find.text('12500.50'), findsOneWidget);
    });

    /// Safe is 35,000, with 10,000 set aside for the goal.
    Future<void> check(WidgetTester tester, String price) async {
      await type(tester, 'category-name', 'Camera');
      await type(tester, 'buy-price', price);
      await tap(tester, find.text('Check'));
    }

    testWidgets('the check waits for a goal, and Not now becomes one', (
      tester,
    ) async {
      await tester.runAsync(january);
      await tester.runAsync(() => goal('New laptop'));
      await pump(tester);
      router.go(widgetLink(Uri.parse('paisa://buy'))!);
      await settle(tester);
      await settle(tester);
      await check(tester, '45000');
      expect(find.text('Wait'), findsOneWidget);
      expect(find.text('It would delay New laptop'), findsOneWidget);
      expect(find.text('Set aside for goals'), findsOneWidget);
      expect(find.text('Set aside for trips'), findsNothing);
      expect(find.text('Make it a goal'), findsNothing);

      await tap(tester, find.byTooltip('Change'));
      await check(tester, '45000.01');
      expect(find.text('Not now'), findsOneWidget);
      await tap(tester, find.text('Make it a goal'));
      // A tenth of the salary.
      expect(find.text('5000'), findsOneWidget);
      expect(find.text('Reached in 10 months at this pace.'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Add'));
      expect(find.textContaining('Camera is a goal now'), findsOneWidget);
      final made = (await tester.runAsync(goals))!.last;
      expect(
        (made.name, made.targetPaise, made.plannedPaise),
        ('Camera', 4500001, 500000),
      );
    });

    testWidgets('one on the waiting list leaves it, and Undo brings it back', (
      tester,
    ) async {
      await tester.runAsync(january);
      await tester.runAsync(
        () => db.saveWish(
          WishesCompanion.insert(
            accountId: 1,
            name: 'Camera',
            emoji: '📷',
            pricePaise: 9000000,
          ),
        ),
      );
      await pump(tester);
      openWaitingList(page(tester), 1);
      await settle(tester);
      await tap(tester, find.text('Camera'));
      await tap(tester, find.text('Make it a goal'));
      // Dismissed, it stays an item.
      Navigator.of(tester.element(find.text('Add goal'))).pop();
      await settle(tester);
      expect(await tester.runAsync(goals), isEmpty);
      await tap(tester, find.text('Make it a goal'));
      await tap(tester, find.widgetWithText(FilledButton, 'Add'));
      expect(await tester.runAsync(goals), hasLength(1));
      expect(find.text('Camera'), findsNothing);
      await tap(tester, find.text('Undo'));
      expect(await tester.runAsync(goals), isEmpty);
      expect(find.text('Camera'), findsOneWidget);
    });

    testWidgets('a skipped item moves to a goal as a transfer', (tester) async {
      await tester.runAsync(january);
      await tester.runAsync(
        () => db.saveWish(
          WishesCompanion.insert(
            accountId: 1,
            name: 'Headphones',
            emoji: '🎧',
            pricePaise: 349900,
            state: const Value(WishState.skipped),
          ),
        ),
      );
      await pump(tester);
      openWaitingList(page(tester), 1);
      await settle(tester);
      expect(find.text('Move to goal'), findsNothing);
      await tester.runAsync(() => goal('New laptop'));
      await settle(tester);
      await tap(tester, find.text('Move to goal'));
      expect(find.widgetWithText(ActionChip, 'New laptop'), findsOneWidget);
      expect(await tester.runAsync(transfers), isEmpty);
      await tap(tester, find.byIcon(Icons.arrow_forward));
      final saved = (await tester.runAsync(transfers))!.single;
      expect(
        (saved.fromAccount, saved.toAccount, saved.amountPaise, saved.goalId),
        (1, savings, 349900, 1),
      );
    });

    for (final (label, size, scale, dark) in [
      ('an iPhone 15', const Size(393, 852), 1.0, true),
      ('an iPhone SE in light', const Size(320, 568), 1.0, false),
      ('an iPhone SE with large text', const Size(320, 568), 1.35, true),
    ]) {
      testWidgets('everything new fits on $label', (tester) async {
        await tester.runAsync(january);
        await tester.runAsync(
          () => db.transaction(() async {
            await db.setSetting(appearanceKey, dark ? 'dark' : 'light');
            final id = await goal(
              'A very long name for a goal that goes on',
              target: 12345678900,
              start: 9876543210,
              planned: 123456789,
            );
            await goal('Bike');
            await transfer(12345, goal: id);
            await db.saveWish(
              WishesCompanion.insert(
                accountId: 1,
                name: 'A long name for something that was skipped',
                emoji: '🎧',
                pricePaise: 12345678,
                state: const Value(WishState.skipped),
              ),
            );
          }),
        );
        await pump(tester, size: size, textScale: scale);
        final shots = Platform.environment['SHOTS'];
        Future<void> shot(String name) async {
          expect(tester.takeException(), isNull);
          if (shots == null) return;
          await expectLater(
            find.byType(PaisaApp),
            matchesGoldenFile('$shots/${label.replaceAll(' ', '_')}_$name.png'),
          );
        }

        expect(
          page(tester).palette.bg,
          dark ? AppPalette.dark.bg : AppPalette.light.bg,
        );
        router.go('/accounts');
        await settle(tester);
        await shot('accounts');
        router.go('/budget');
        await settle(tester);
        await shot('budget');
        openPlan(page(tester), 1);
        await settle(tester);
        await shot('plan');
        await tap(tester, find.text('Bike'));
        await shot('goal');
        await tester.ensureVisible(find.text('Archive'));
        await tester.pumpAndSettle();
        await shot('goal_end');
        Navigator.of(tester.element(find.text('Edit goal'))).pop();
        await settle(tester);
        openWaitingList(page(tester), 1);
        await settle(tester);
        await shot('waiting');
        await tap(tester, find.text('Move to goal'));
        await shot('picker');
        await tap(tester, find.textContaining('A very long name').last);
        await shot('transfer');
      });
    }
  });
}

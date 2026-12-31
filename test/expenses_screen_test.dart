import 'dart:convert';

import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/app/month_picker.dart';
import 'package:paisa/core/month_key.dart';
import 'package:paisa/core/theme/app_theme.dart';
import 'package:paisa/core/theme/tokens.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/features/expenses/day_bar_chart.dart';
import 'package:paisa/features/expenses/expenses_screen.dart';
import 'package:paisa/features/ingest/ingest.dart';

void main() {
  late AppDatabase db;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day, 10, 30);

  setUp(() {
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
  });
  tearDown(() => db.close());

  Future<void> add(
    String title, {
    int paise = 12000,
    DateTime? at,
    TransactionType type = TransactionType.debit,
    TransactionSource source = TransactionSource.sms,
    int? categoryId,
    String? rawText,
  }) => db.addTransaction(
    TransactionsCompanion.insert(
      type: type,
      amountPaise: paise,
      occurredAt: at ?? today,
      counterparty: Value(title),
      source: source,
      categoryId: Value(categoryId),
      rawText: Value(rawText),
    ),
  );

  Future<List<TransactionRow>> rows() => db.select(db.transactions).get();

  // runAsync: drift's in-memory queries need real time, not the fake test clock.
  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        // The outer Scaffold stands in for the tab shell.
        child: MaterialApp(
          theme: appTheme(),
          home: const Scaffold(body: ExpensesScreen()),
        ),
      ),
    );
    await settle(tester);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }

  Future<void> press(WidgetTester tester, String keys) async {
    for (final key in keys.split('')) {
      await tester.tap(find.byKey(Key('key-$key')));
      await tester.pump();
    }
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('key-save')));
    await settle(tester);
  }

  String sheetAmount(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('sheet-amount'))).data!;

  Future<void> pickInStrip(WidgetTester tester, String name) async {
    final item = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.textContaining(name),
    );
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pump();
  }

  testWidgets('groups by day newest first; uncategorised rows are dimmed', (
    tester,
  ) async {
    // The 2nd keeps both rows in the current month on any test date.
    final monthStart = DateTime(now.year, now.month);
    await add(
      'Older',
      at: monthStart.add(const Duration(hours: 9)),
      categoryId: 1,
    );
    await add('Newer', at: monthStart.add(const Duration(days: 1, hours: 9)));
    await add('Last month', at: monthStart.subtract(const Duration(days: 1)));
    await pumpScreen(tester);

    expect(find.text('Last month'), findsNothing);
    expect(
      tester.getTopLeft(find.text('Newer')).dy,
      lessThan(tester.getTopLeft(find.text('Older')).dy),
    );
    expect(find.textContaining('Tap to categorise'), findsOneWidget);
    Color? colour(String title) =>
        tester.widget<Text>(find.text(title)).style?.color;
    expect(colour('Newer'), AppPalette.dark.textSecondary);
    expect(colour('Older'), AppPalette.dark.textPrimary);

    await tester.tap(find.byType(MonthPicker));
    await tester.pumpAndSettle();
    final lastMonth = MonthKey.shift(MonthKey.of(now), -1);
    await tester.tap(find.text(lastMonth.substring(0, 4)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(MonthKey.label(lastMonth).substring(0, 3)));
    await settle(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('Last month'), findsOneWidget);
    expect(find.text('Newer'), findsNothing);
  });

  testWidgets('the month sheet offers 5 years and disables future months', (
    tester,
  ) async {
    await pumpScreen(tester);
    expect(find.text('This month'), findsOneWidget);
    await tester.tap(find.byType(MonthPicker));
    await tester.pumpAndSettle();
    expect(find.text('Select date'), findsOneWidget);
    expect(find.text('${now.year - 4}'), findsOneWidget);
    expect(find.text('${now.year + 1}'), findsNothing);
    expect(find.text('Swipe on any chart to change months'), findsOneWidget);

    // A disabled month ignores the tap, so the sheet stays up.
    if (now.month < 12) {
      final next = MonthKey.shift(MonthKey.of(now), 1);
      await tester.tap(find.text(MonthKey.label(next).substring(0, 3)));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
    }
  });

  testWidgets('a swipe on the header changes month, stopping at the current', (
    tester,
  ) async {
    final monthStart = DateTime(now.year, now.month);
    await add('This one', at: monthStart.add(const Duration(hours: 9)));
    await add(
      'Last one',
      paise: 7000,
      at: monthStart.subtract(const Duration(days: 1)),
    );
    await pumpScreen(tester);
    final chart = find.byType(BarChart);

    await tester.drag(chart, const Offset(-100, 0));
    await settle(tester);
    expect(find.text('This one'), findsOneWidget, reason: 'no future months');

    await tester.drag(chart, const Offset(100, 0));
    await settle(tester);
    expect(find.text('Last one'), findsOneWidget);
    expect(find.text('This one'), findsNothing);
    final data = tester.widget<BarChart>(chart).data;
    expect(data.maxY, 7000, reason: 'the bars follow the month');
    expect(find.text('This month'), findsNothing);

    await tester.drag(chart, const Offset(10, 0));
    await settle(tester);
    expect(find.text('Last one'), findsOneWidget, reason: 'too short to count');

    await tester.drag(chart, const Offset(-100, 0));
    await settle(tester);
    expect(find.text('This one'), findsOneWidget);
    expect(find.text('This month'), findsOneWidget);
  });

  testWidgets('filter chips separate expenses and income', (tester) async {
    await add('Shop');
    await add('Salary', type: TransactionType.credit);
    await pumpScreen(tester);

    final income = find.widgetWithText(ChoiceChip, 'Income');
    await tester.ensureVisible(income);
    await tester.pumpAndSettle();
    await tester.tap(income);
    await tester.pumpAndSettle();
    expect(find.text('Salary'), findsOneWidget);
    expect(find.text('Shop'), findsNothing);

    final expenses = find.widgetWithText(ChoiceChip, 'Expenses');
    await tester.ensureVisible(expenses);
    await tester.pumpAndSettle();
    await tester.tap(expenses);
    await tester.pumpAndSettle();
    expect(find.text('Salary'), findsNothing);
    expect(find.text('Shop'), findsOneWidget);
  });

  testWidgets('credit title shows the first 40 characters', (tester) async {
    final descriptor = 'N' * 60;
    await add(descriptor, type: TransactionType.credit);
    await pumpScreen(tester);
    expect(find.text('N' * 40), findsOneWidget);
  });

  testWidgets(
    'tapping an uncategorised row edits it; the grid sets a category',
    (tester) async {
      await add('Shop');
      await pumpScreen(tester);

      await tester.tap(find.text('Shop'));
      await settle(tester);
      expect(find.byKey(const Key('sheet-amount')), findsOneWidget);
      await tester.tap(find.byTooltip('All categories'));
      await settle(tester);
      await tester.tap(find.text('Transportation').last);
      await settle(tester);
      await save(tester);

      final travel = await (db.select(
        db.categories,
      )..where((c) => c.name.equals('Transportation'))).getSingle();
      expect((await rows()).single.categoryId, travel.id);
      expect(find.textContaining('Tap to categorise'), findsNothing);
    },
  );

  testWidgets('New category rejects a duplicate, then creates and assigns', (
    tester,
  ) async {
    await add('Shop');
    await pumpScreen(tester);

    final emojiCalls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('paisa/emoji');
    messenger.setMockMethodCallHandler(channel, (call) async {
      emojiCalls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<void> emojiFromIos(String text) => messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('typed', text)),
      (_) {},
    );

    await tester.tap(find.text('Shop'));
    await settle(tester);
    await tester.tap(find.byTooltip('All categories'));
    await settle(tester);
    await tester.tap(find.text('Add new'));
    await tester.pumpAndSettle();
    final addButton = find.widgetWithText(FilledButton, 'Add');
    bool enabled() => tester.widget<FilledButton>(addButton).onPressed != null;
    expect(enabled(), isFalse, reason: 'no name yet');
    await tester.enterText(find.byKey(const Key('category-name')), ' food ');
    await tester.pumpAndSettle();
    expect(find.text('Already exists'), findsOneWidget);
    expect(enabled(), isFalse);

    await tester.enterText(find.byKey(const Key('category-name')), 'Pets');
    await tester.tap(find.byKey(const Key('category-emoji')));
    await tester.pump();
    expect(emojiCalls, ['open']);
    // Letters are refused; an emoji replaces the default on the tile.
    await emojiFromIos('a');
    expect(find.text('🎯'), findsOneWidget);
    await emojiFromIos('🐶');
    await tester.pump();
    expect(find.text('🐶'), findsOneWidget);
    await tester.tap(find.byKey(const Key('category-colour')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('swatch-41')));
    await tester.pumpAndSettle();
    await tester.tap(addButton);
    await settle(tester);
    await save(tester);

    final pets = await (db.select(
      db.categories,
    )..where((c) => c.name.equals('Pets'))).getSingle();
    expect(pets.emoji, '🐶');
    expect(pets.color, 0xFFFFFFFF);
    expect((await rows()).single.categoryId, pets.id);
  });

  testWidgets('tapping a categorised row opens the edit sheet', (tester) async {
    await add('Lunch', categoryId: 1);
    await pumpScreen(tester);
    await tester.tap(find.text('Lunch'));
    await settle(tester);
    expect(find.byKey(const Key('sheet-amount')), findsOneWidget);
  });

  testWidgets('swipe deletes, undo restores the same row', (tester) async {
    await add('Shop', categoryId: 1);
    await pumpScreen(tester);
    final before = (await rows()).single;

    await tester.drag(find.text('Shop'), const Offset(-600, 0));
    await settle(tester);
    expect(await rows(), isEmpty);
    expect(find.text('Shop'), findsNothing);

    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect((await rows()).single, before);
    expect(find.text('Shop'), findsOneWidget);
  });

  testWidgets('undo snackbar goes away after 5 seconds', (tester) async {
    await add('Shop');
    await pumpScreen(tester);

    await tester.drag(find.text('Shop'), const Offset(-600, 0));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Undo'), findsOneWidget);
    await tester.pumpAndSettle(); // the timer starts once it has fully entered
    expect(
      tester.getBottomLeft(find.byType(SnackBar)).dy,
      lessThanOrEqualTo(
        tester.getTopLeft(find.byType(FloatingActionButton)).dy,
      ),
      reason: 'the snackbar must not cover the add button',
    );
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('Undo'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
    expect(await rows(), isEmpty);
  });

  testWidgets('a deleted SMS is not imported again', (tester) async {
    const text =
        'Sent Rs.120.00 From HDFC Bank A/C *4321 To SHOP '
        'On 30/10/26 Ref 600000000001';
    final line = jsonEncode({
      'text': text,
      'received_at': '2026-10-30T10:00:00+05:30',
      'source': 'intent',
    });
    await tester.runAsync(() async {
      await ingestInbox(db, line);
      await db.deleteTransaction((await rows()).single.id);
      await ingestInbox(db, line);
      expect(await rows(), isEmpty);
    });
  });

  testWidgets('manual add requires amount and category, then saves', (
    tester,
  ) async {
    await pumpScreen(tester);
    expect(find.text('Nothing here for this month'), findsOneWidget);

    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
    expect(sheetAmount(tester), '₹0');
    await save(tester);
    expect(find.text('Enter an amount'), findsOneWidget);
    await press(tester, '1250.509');
    expect(sheetAmount(tester), '₹1,250.50', reason: 'no third decimal');
    await save(tester);
    expect(find.text('Pick a category'), findsOneWidget);
    expect(await rows(), isEmpty);

    await tester.tap(find.byTooltip('Backspace'));
    await tester.pump();
    expect(sheetAmount(tester), '₹1,250.5');
    await pickInStrip(tester, 'Food');
    await tester.tap(find.byTooltip('Name'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), ' Lunch ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing, reason: 'collapsed');
    await save(tester);

    final row = (await rows()).single;
    expect(row.amountPaise, 125050);
    expect(row.type, TransactionType.debit);
    expect(row.source, TransactionSource.manual);
    expect(row.counterparty, 'Lunch');
    expect(row.note, isNull);
    expect(row.categoryId, isNotNull);
    expect(DateUtils.isSameDay(row.occurredAt, now), isTrue);
    expect(find.text('Lunch'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(TransactionTile),
        matching: find.text('₹1,250.50'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a zero amount is rejected', (tester) async {
    await pumpScreen(tester);
    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
    await press(tester, '0');
    await save(tester);
    expect(find.text('Enter an amount'), findsOneWidget);
  });

  testWidgets('the sheet fits a phone and the grid picks any category', (
    tester,
  ) async {
    await pumpScreen(tester);
    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
    expect(tester.takeException(), isNull, reason: 'no overflow');

    await tester.tap(find.byTooltip('All categories'));
    await settle(tester);
    await tester.tap(find.text('Extras').last);
    await settle(tester);
    await press(tester, '5');
    await save(tester);

    final other = await (db.select(
      db.categories,
    )..where((c) => c.name.equals('Extras'))).getSingle();
    expect((await rows()).single.categoryId, other.id);
  });

  testWidgets('adding income with the Expenses filter on still shows it', (
    tester,
  ) async {
    await pumpScreen(tester);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Expenses'));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
    await press(tester, '50');
    await tester.tap(find.text('Expense'));
    await tester.pumpAndSettle();
    await pickInStrip(tester, 'Salary');
    await save(tester);

    expect((await rows()).single.type, TransactionType.credit);
    expect(
      find.descendant(
        of: find.byType(TransactionTile),
        matching: find.text('+₹50'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('long press edits an SMS row, showing its raw text', (
    tester,
  ) async {
    const raw = 'Sent Rs.120.00 From HDFC Bank';
    await add('Shop', rawText: raw);
    await pumpScreen(tester);
    final before = (await rows()).single;

    await tester.longPress(find.text('Shop'));
    await settle(tester);
    expect(find.text('from SMS'), findsOneWidget);
    expect(find.text(raw), findsNothing);
    await tester.tap(find.text('from SMS'));
    await tester.pumpAndSettle();
    expect(find.text(raw), findsOneWidget);

    expect(sheetAmount(tester), '₹120');
    await tester.tap(find.byTooltip('Backspace'));
    await tester.pump();
    await tester.tap(find.byTooltip('Backspace'));
    await tester.pump();
    await press(tester, '50');
    expect(sheetAmount(tester), '₹150');
    await tester.tap(find.byTooltip('Reset'));
    await tester.pump();
    expect(sheetAmount(tester), '₹120');
    await tester.tap(find.byTooltip('Backspace'));
    await tester.pump();
    await tester.tap(find.byTooltip('Backspace'));
    await tester.pump();
    await press(tester, '50');
    // Uncategorised is allowed on an SMS row.
    await save(tester);

    final after = (await rows()).single;
    expect(after.amountPaise, 15000);
    expect(after.occurredAt, before.occurredAt);
    expect(after.source, TransactionSource.sms);
    expect(after.rawText, raw);
    expect(after.categoryId, isNull);
  });

  testWidgets('a manual row being edited has no SMS section', (tester) async {
    await add('Lunch', source: TransactionSource.manual, categoryId: 1);
    await pumpScreen(tester);
    await tester.longPress(find.text('Lunch'));
    await settle(tester);
    expect(find.text('from SMS'), findsNothing);
    expect(find.bySemanticsLabel('Edit transaction'), findsOneWidget);
  });

  testWidgets('delete in the edit sheet removes the row with an undo', (
    tester,
  ) async {
    await add('Lunch', categoryId: 1);
    await pumpScreen(tester);
    final before = (await rows()).single;

    await tester.longPress(find.text('Lunch'));
    await settle(tester);
    await tester.tap(find.byTooltip('Delete'));
    await settle(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(await rows(), isEmpty);

    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect((await rows()).single, before);
    expect(find.text('Lunch'), findsOneWidget);
  });

  testWidgets('the add sheet has no delete button', (tester) async {
    await pumpScreen(tester);
    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
    expect(find.byTooltip('Delete'), findsNothing);
  });

  testWidgets('the day bars cover the period and leave out credits', (
    tester,
  ) async {
    await add('Shop', paise: 5000);
    await add('Pay', paise: 900000, type: TransactionType.credit);
    await pumpScreen(tester);

    final data = tester.widget<BarChart>(find.byType(BarChart)).data;
    final last = DateTime(now.year, now.month + 1, 0).day;
    expect(data.barGroups, hasLength(last));
    expect(data.barGroups[now.day - 1].barRods.single.toY, 5000);
    expect(data.maxY, 5000, reason: 'the credit does not set the scale');
    expect(
      find.descendant(of: find.byType(DayBarChart), matching: find.text('₹50')),
      findsOneWidget,
      reason: 'the top axis label',
    );
    expect(find.text('8'), findsOneWidget, reason: 'a label every 7 days');
    expect(find.text('2'), findsNothing);
  });

  test('a day total is its spend, or its income when nothing was spent', () {
    TransactionRow row(TransactionType type, int paise) => TransactionRow(
      id: paise,
      type: type,
      amountPaise: paise,
      occurredAt: DateTime(2026, 10, 30),
      source: TransactionSource.manual,
      eventAuto: false,
      createdAt: DateTime(2026, 10, 30),
      updatedAt: DateTime(2026, 10, 30),
    );
    final debit = row(TransactionType.debit, 10000);
    final credit = row(TransactionType.credit, 5000);
    expect(dayTotal([debit, credit]), '₹100');
    expect(dayTotal([credit]), '+₹50');
  });

  testWidgets('Name expands with recent names; picking one fills it', (
    tester,
  ) async {
    await add('Chai', categoryId: 1);
    await add(
      'Lunch',
      categoryId: 1,
      at: today.subtract(const Duration(days: 1)),
    );
    await add('Pay', type: TransactionType.credit, categoryId: 1);
    await pumpScreen(tester);
    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);

    await tester.tap(find.byTooltip('Name'));
    await settle(tester);
    expect(find.byType(TextField), findsOneWidget);
    expect(
      find.byTooltip('All categories'),
      findsOneWidget,
      reason: 'strip stays',
    );
    final recent = find.byKey(const Key('recent-values'));
    expect(
      find.descendant(of: recent, matching: find.byType(ActionChip)),
      findsNWidgets(2),
      reason: 'expense names only',
    );

    await tester.enterText(find.byType(TextField), 'l');
    await tester.pump();
    expect(
      find.descendant(of: recent, matching: find.text('Chai')),
      findsNothing,
    );
    await tester.tap(find.descendant(of: recent, matching: find.text('Lunch')));
    await settle(tester);
    expect(find.byType(TextField), findsNothing);
    expect(
      find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.text('Lunch'),
          )
          .hitTestable(),
      findsOneWidget,
      reason: 'the chip shows the name',
    );
  });

  testWidgets('an SMS row with no name shows its note', (tester) async {
    await db.addTransaction(
      TransactionsCompanion.insert(
        type: TransactionType.debit,
        amountPaise: 100,
        occurredAt: today,
        note: const Value('SAMPLE ENTERPRISES'),
        source: TransactionSource.sms,
      ),
    );
    await pumpScreen(tester);
    expect(find.text('SAMPLE ENTERPRISES'), findsOneWidget);
  });

  testWidgets('Name opens and closes without moving anything around it', (
    tester,
  ) async {
    await db.addTransaction(
      TransactionsCompanion.insert(
        type: TransactionType.debit,
        amountPaise: 50000,
        occurredAt: today,
        note: const Value('SHOP'),
        accountLast4: const Value('4321'),
        categoryId: const Value(1),
        source: TransactionSource.manual,
      ),
    );
    await add('Chai', categoryId: 1);
    await pumpScreen(tester);
    await tester.tap(find.text('SHOP').first);
    await settle(tester);

    final still = {
      'amount': find.byKey(const Key('sheet-amount')),
      'date': find.byIcon(Icons.calendar_today_outlined),
      'account': find.text('A/c 4321'),
      'note': find.byIcon(Icons.notes),
      'strip': find.byTooltip('All categories'),
    };
    Map<String, Rect> rects() => {
      for (final MapEntry(:key, :value) in still.entries)
        key: tester.getRect(value.first),
    };
    final before = rects();
    double fieldWidth() => tester.getSize(find.byType(TextField)).width;

    await tester.tap(find.byTooltip('Name'));
    await tester.pump();
    expect(find.byType(TextField), findsOneWidget, reason: 'same frame');
    var last = fieldWidth();
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(rects(), before, reason: 'opening, frame $i');
      expect(fieldWidth(), greaterThanOrEqualTo(last));
      last = fieldWidth();
    }
    expect(find.byKey(const Key('recent-values')), findsOneWidget);

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    for (
      var i = 0;
      i < 16 && find.byType(TextField).evaluate().isNotEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(rects(), before, reason: 'closing, frame $i');
      if (find.byType(TextField).evaluate().isNotEmpty) {
        expect(fieldWidth(), lessThanOrEqualTo(last));
        last = fieldWidth();
      }
    }
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(rects(), before);
  });

  testWidgets('the keyboard moves nothing: it slides over the keypad', (
    tester,
  ) async {
    await add('Chai', categoryId: 1);
    await pumpScreen(tester);
    tester.view.padding = const FakeViewPadding(bottom: 34 * 3);
    tester.view.viewPadding = const FakeViewPadding(bottom: 34 * 3);
    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
    await tester.tap(find.byTooltip('Name'));
    await tester.pumpAndSettle();

    double y(Finder f) => tester.getRect(f.first).top;
    final amount = find.byKey(const Key('sheet-amount'));
    final key1 = find.byKey(const Key('key-1'));
    final field = find.byType(TextField);
    final amountY = y(amount), keyY = y(key1), fieldY = y(field);

    // Up and back down, as the engine reports it: a new inset every frame.
    final insets = [
      for (var i = 0; i <= 14; i++) 336.0 * i / 14,
      for (var i = 13; i >= 0; i--) 336.0 * i / 14,
    ];
    for (final inset in insets) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset * 3);
      await tester.pump();
      expect(y(amount), amountY, reason: 'amount at inset $inset');
      expect(y(key1), keyY, reason: 'keypad at inset $inset');
      expect(y(field), fieldY, reason: 'field at inset $inset');
    }
    // Nothing keeps moving once the keyboard stops.
    await tester.pump(const Duration(milliseconds: 300));
    expect(y(field), fieldY);
    tester.view.resetViewInsets();
    tester.view.resetPadding();
    tester.view.resetViewPadding();
  });

  testWidgets('focus waits for the field to widen; the clear button clears', (
    tester,
  ) async {
    await pumpScreen(tester);
    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
    await tester.tap(find.byTooltip('Name'));
    await tester.pump();
    bool focused() =>
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus;
    await tester.pump(const Duration(milliseconds: 150));
    expect(focused(), isFalse, reason: 'no keyboard while it widens');
    await tester.pumpAndSettle();
    expect(focused(), isTrue);

    expect(find.byTooltip('Clear'), findsNothing, reason: 'empty field');
    final before = tester.getSize(find.byType(TextField)).height;
    await tester.enterText(find.byType(TextField), 'Chai');
    await tester.pump();
    expect(tester.getSize(find.byType(TextField)).height, before);
    await tester.tap(find.byTooltip('Clear'));
    await tester.pump();
    expect(find.text('Chai'), findsNothing);
    expect(find.byType(TextField), findsOneWidget, reason: 'stays open');
    expect(focused(), isTrue);
  });
}

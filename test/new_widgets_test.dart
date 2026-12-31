import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/app/router.dart';
import 'package:paisa/core/period.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/bills.dart';
import 'package:paisa/domain/events.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/domain/safe_to_spend.dart';
import 'package:paisa/domain/widget_summary.dart';
import 'package:paisa/features/bills/bill_matching.dart';
import 'package:paisa/features/ingest/ingest.dart';

/// What the widgets of SPEC 5.32 read, and the bill ticked on one of them.
/// Every name and amount is invented.
void main() {
  late AppDatabase db;
  final today = DateTime(2027, 1, 8, 9);

  setUp(() {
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
    int account = 1,
    int? category,
  }) async {
    await db.saveBill(
      BillsCompanion.insert(
        accountId: account,
        name: name,
        emoji: '🧾',
        amountPaise: paise,
        amountVaries: Value(varies),
        dueDay: day,
        startsOn: DateTime(2027),
        payee: Value(payee),
        instalments: Value(instalments),
        categoryId: Value(category),
      ),
    );
    return (await db.watchBills().first).last.id;
  }

  Future<int> spend(int paise, DateTime at, {int? event}) => db.addTransaction(
    TransactionsCompanion.insert(
      type: TransactionType.debit,
      amountPaise: paise,
      occurredAt: at,
      source: TransactionSource.manual,
      eventId: Value(event),
    ),
  );

  Future<int> trip(String name, int budget, DateTime from, DateTime to) =>
      db.saveEvent(
        EventsCompanion.insert(
          accountId: 1,
          name: name,
          emoji: '🏖️',
          color: 0xFF5AA9F5,
          budgetPaise: budget,
          startsOn: from,
          endsOn: to,
        ),
      );

  Future<int> savings() => db.saveAccount(
    name: 'Rainy day',
    kind: AccountKind.savings,
    emoji: '🏦',
    color: 1,
    last4: null,
  );

  Future<void> wish(String name, DateTime? askOn, {int account = 1}) =>
      db.saveWish(
        WishesCompanion.insert(
          accountId: account,
          name: name,
          emoji: '🎧',
          pricePaise: 349900,
          askOn: Value(askOn),
        ),
      );

  Future<int> goal(
    String name,
    int account,
    int target, {
    int planned = 1000000,
    int start = 1000000,
  }) => db.saveGoal(
    GoalsCompanion.insert(
      accountId: account,
      fromAccountId: 1,
      name: name,
      emoji: '💻',
      color: 1,
      targetPaise: target,
      startPaise: start,
      plannedPaise: planned,
    ),
  );

  Future<Map<String, dynamic>> published({
    DateTime? at,
    bool Function(Map<String, dynamic>)? until,
  }) async {
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        clockProvider.overrideWithValue(() => at ?? today),
      ],
    );
    addTearDown(container.dispose);
    Map<String, dynamic>? last;
    container.listen(widgetSummaryProvider, (_, json) {
      if (json != null) last = jsonDecode(json) as Map<String, dynamic>;
    }, fireImmediately: true);
    for (var i = 0; i < 200; i++) {
      if (last != null && (until?.call(last!) ?? true)) return last!;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('never settled: $last');
  }

  group('widget_summary.json', () {
    /// Salary 1,00,000 from the 28th; 12,345.67 spent and 10,000 moved away.
    Future<void> january() async {
      await db.setSalaryDay(28);
      await db.setSalary(1, null, 10000000);
      final away = await savings();
      await spend(1234567, DateTime(2027, 1, 2));
      await db.addTransfer(
        TransfersCompanion.insert(
          fromAccount: 1,
          toAccount: away,
          amountPaise: 1000000,
          occurredAt: DateTime(2027, 1, 1),
        ),
      );
    }

    test('is what the Swift tests read, worked by hand', () async {
      await january();
      await bill('Rent', 2200000);
      await bill('Electricity', 150000, day: 15);
      await bill('Car loan', 900000, day: 27, instalments: 7);
      await bill('Gym', 99900, day: 28);
      final fair = await trip(
        'Sample fair',
        500000,
        DateTime(2027, 1, 6),
        DateTime(2027, 1, 12),
      );
      await trip(
        'Sample beach',
        4000000,
        DateTime(2027, 1, 25),
        DateTime(2027, 2, 3),
      );
      await spend(120000, DateTime(2027, 1, 7, 12), event: fair);
      // The 10,000 moved away is all that is planned for it this month.
      final away = (await db.watchAccounts().first).last.id;
      final laptop = await goal('Sample laptop', away, 7000000);
      await goal('Sample bike', away, 9000000, planned: 0);
      await db.updateTransfer(1, TransfersCompanion(goalId: Value(laptop)));
      await wish('Later', DateTime(2027, 1, 20, 12));
      await wish('Headphones', DateTime(2027, 1, 10, 12));
      await wish('No day yet', null);

      final json = await published();
      // 1,00,000 - 13,545.67 - 10,000 = 76,454.33 left. Set aside: 32,500 of
      // bills, 3,800 of the fair, 3 of the beach's 10 days, 12,000.
      expect(json['remaining_paise'], 7645433);
      expect(json['set_aside_paise'], 4830000);
      expect(json['safe_paise'], 2815433);
      // The fair ends on the 12th and gives its 3,800 back.
      expect(json['set_aside_changes'], [
        {'from': '2027-01-13', 'set_aside_paise': 4450000},
      ]);
      expect(json['period_end'], '2027-01-28');
      // The gym is due on the salary day itself, so it is not needed here.
      expect((json['bills'] as List).map((b) => b['name']), [
        'Rent',
        'Electricity',
        'Car loan',
      ]);
      expect((json['trips'] as List).first['left_by_day_paise'], [
        500000,
        500000,
        for (var i = 0; i < 6; i++) 380000,
      ]);
      expect(json['goal'], {
        'name': 'Sample laptop',
        'emoji': '💻',
        'saved_paise': 2000000,
        'target_paise': 7000000,
      });
      expect((json['wish'] as Map)['name'], 'Headphones');

      json.remove('updated_at'); // in UTC, and so not the same everywhere
      final file = File('test/fixtures/widget_summary.json');
      const pretty = JsonEncoder.withIndent('  ');
      if (Platform.environment['RECORD'] != null) {
        file.writeAsStringSync('${pretty.convert(json)}\n');
      }
      expect(jsonDecode(file.readAsStringSync()), json);
    });

    test(
      'safe to spend is null for savings, and with nothing planned',
      () async {
        await january();
        await bill('Rent', 2200000);
        final away = (await db.watchAccounts().first).last.id;
        await wish('Not shown', DateTime(2027, 1, 9), account: 1);
        await db.setDefaultAccount(away);
        final json = await published();
        expect(json['safe_paise'], isNull);
        expect(json['set_aside_paise'], isNull);
        expect(json['set_aside_changes'], isEmpty);
        expect(json['bills'], isEmpty);
        expect(json['wish'], isNull);
        expect(json['period_end'], '2027-01-28');

        await db.setDefaultAccount(1);
        await db.deleteBill(1);
        final none = await published(
          until: (j) => j['remaining_paise'] != null,
        );
        expect(none['safe_paise'], isNull);
        expect(none['trips'], isEmpty);
      },
    );

    test('the goal is the closest to its target that is not reached', () async {
      await january();
      final away = (await db.watchAccounts().first).last.id;
      expect((await published())['goal'], isNull);
      final done = await goal('Done', away, 1000000);
      expect(
        (await published(until: (j) => j['goal'] != null))['goal']['name'],
        'Done',
      );
      await goal('Far', away, 9000000);
      final near = await goal('Near', away, 2000000);
      await goal('Middle', away, 4000000);
      expect((await published())['goal']['name'], 'Near');
      await db.setGoalArchived(near, true);
      expect((await published())['goal']['name'], 'Middle');
      // Kept in the default account, it is that one's too.
      await db.setDefaultAccount(away);
      expect((await published())['goal']['name'], 'Middle');
      await db.deleteGoal(done);
    });

    test('follows the default account, not the one shown', () async {
      await january();
      await bill('Rent', 2200000);
      await db.setCurrentAccount((await db.watchAccounts().first).last.id);
      expect((await published())['safe_paise'], 5565433);
    });

    test('short is below zero', () async {
      await january();
      await bill('Rent', 8000000);
      expect((await published())['safe_paise'], -234567);
    });

    test('a day later gives what the timeline works out', () async {
      await january();
      await trip('Short', 100000, DateTime(2027, 1, 8), DateTime(2027, 1, 8));
      final first = await published();
      expect(first['set_aside_changes'], [
        {'from': '2027-01-09', 'set_aside_paise': null},
      ]);
      final next = await published(at: DateTime(2027, 1, 9, 0, 1));
      expect(next['set_aside_paise'], isNull);
      expect(next['trips'], isEmpty);
    });
  });

  group('the plan', () {
    final jan = Period.forMonthKey('2027-01', 28);
    Map<String, Object?> plan(
      Iterable<({int id, int paise, BillSchedule schedule})> bills,
    ) => planSummary(
      period: jan,
      today: today,
      left: null,
      setAsideOn: (_) => 0,
      bills: bills.map(
        (b) => (
          id: b.id,
          name: '${b.id}',
          emoji: '',
          paise: b.paise,
          schedule: b.schedule,
        ),
      ),
      trips: const [],
      goal: null,
      wish: null,
    );
    List<Object?> months(Map<String, Object?> plan) => [
      for (final b in plan['bills']! as List) '${b['id']} ${b['due_month']}',
    ];
    BillSchedule on(int day, {DateTime? from}) =>
        BillSchedule(dueDay: day, startsOn: from ?? DateTime(2027));

    test('names every bill of the period, and later ones up to three', () {
      expect(
        months(
          plan([
            for (var i = 1; i <= 5; i++)
              (id: i, paise: 1, schedule: on(20 - i)),
          ]),
        ),
        ['5 2027-01', '4 2027-01', '3 2027-01', '2 2027-01', '1 2027-01'],
      );
      // One of the next period, once, and an overdue month beside this one.
      expect(
        months(
          plan([
            (id: 1, paise: 1, schedule: on(28)),
            (id: 2, paise: 1, schedule: on(5, from: DateTime(2026, 12))),
          ]),
        ),
        ['2 2026-12', '2 2027-01', '1 2027-01'],
      );
      expect(months(plan([])), isEmpty);
    });
  });

  test('the examples the Swift tests repeat', () {
    SafeToSpend? on(int day) => safeToSpend(
      left: 7645433,
      setAside: day < 13 ? 4830000 : 4450000,
      period: Period.forMonthKey('2027-01', 28),
      today: DateTime(2027, 1, day, 23, 59),
    );
    expect((on(8)!.aDay, on(8)!.days), (140700, 20));
    expect((on(9)!.aDay, on(9)!.days), (148100, 19));
    expect((on(13)!.aDay, on(13)!.days), (213000, 15));
    expect((on(27)!.aDay, on(27)!.days), (3195400, 1));
    expect(on(28), isNull);
    final fair = EventPlan(
      budget: 500000,
      startsOn: DateTime(2027, 1, 6),
      endsOn: DateTime(2027, 1, 12),
      moves: [(at: DateTime(2027, 1, 7, 12), paise: 120000, refund: false)],
    );
    // An even pace is 5,000 / 7 a day.
    expect(fair.aDay(today), 76000);
    expect(fair.dayNumber(today), 3);
    expect(fair.aheadOfPace(today), 94286);
    expect(fair.aheadOfPace(DateTime(2027, 1, 6)), 71429);
    expect(fair.aheadOfPace(DateTime(2027, 1, 12)), 380000);
  });

  group('a bill ticked on the widget', () {
    String tick(int bill, String month, {int second = 0}) => jsonEncode({
      'source': 'bill_paid',
      'bill_id': bill,
      'due_month': month,
      'received_at': DateTime(2027, 1, 5, 10, 0, second).toIso8601String(),
    });
    var ref = 0;
    String message(String rupees, String to, {String on = '05/01/27'}) =>
        jsonEncode({
          'text':
              'Sent Rs.$rupees From HDFC Bank A/C *0000 To $to On $on '
              'Ref ${800000000000 + ref++}',
          'received_at': DateTime.utc(2027, 1, 5, 4, ref).toIso8601String(),
          'source': 'intent',
        });
    Future<List<TransactionRow>> rows() => db.select(db.transactions).get();
    Future<List<(int, String, int?)>> paid() async => [
      for (final p in await db.watchBillPayments().first)
        (p.billId, p.dueMonth, p.transactionId),
    ];
    Future<int> rent({String? payee = 'SAMPLE LANDLORD'}) =>
        bill('Rent', 2200000, payee: payee, category: 1);

    test('adds its expense and pays the month', () async {
      final away = await db.saveAccount(
        name: 'Other',
        kind: AccountKind.salary,
        emoji: '💼',
        color: 1,
        last4: null,
      );
      final id = await bill('Rent', 2200000, account: away, category: 1);
      // A trip that runs does not take it, as with any bill.
      await trip('Fair', 1, DateTime(2027, 1, 4), DateTime(2027, 1, 6));
      await ingestInbox(db, tick(id, '2027-01'));
      final row = (await rows()).single;
      expect(row.amountPaise, 2200000);
      expect(row.type, TransactionType.debit);
      expect(row.source, TransactionSource.manual);
      expect(row.counterparty, 'Rent');
      expect(row.categoryId, 1);
      expect(row.accountId, away);
      expect(row.occurredAt, DateTime(2027, 1, 5, 10));
      expect(row.eventId, isNull);
      expect(await paid(), [(id, '2027-01', row.id)]);
    });

    test('read again adds nothing, even once its expense is gone', () async {
      final id = await rent();
      final line = tick(id, '2027-01');
      await ingestInbox(db, '$line\n$line');
      await ingestInbox(db, line);
      expect(await rows(), hasLength(1));
      await db.deleteTransaction((await rows()).single.id);
      await ingestInbox(db, line);
      expect(await rows(), isEmpty);
      expect(await paid(), isEmpty);
    });

    test('for a month paid or skipped adds nothing', () async {
      final id = await rent();
      await ingestInbox(db, tick(id, '2027-01'));
      await ingestInbox(db, tick(id, '2027-01', second: 1));
      expect(await rows(), hasLength(1));
      await db.skipBill(id, '2027-02');
      await ingestInbox(db, tick(id, '2027-02'));
      expect(await rows(), hasLength(1));
      expect(await paid(), hasLength(2));
    });

    test('for a bill archived, deleted or finished adds nothing', () async {
      final archived = await rent();
      await db.setBillArchived(archived, true);
      final deleted = await rent();
      await db.deleteBill(deleted);
      final loan = await bill('Loan', 100, instalments: 1);
      await ingestInbox(db, tick(loan, '2027-01'));
      for (final (id, month) in [
        (archived, '2027-01'),
        (deleted, '2027-01'),
        (loan, '2027-02'),
        (await rent(), '2026-12'), // before it began
      ]) {
        await ingestInbox(db, tick(id, month));
      }
      expect(await rows(), hasLength(1));
      expect(await db.watchFailedMessages().first, isEmpty);
    });

    test('with a month that is none does not stop the inbox', () async {
      final id = await rent();
      await ingestInbox(db, '${tick(id, 'soon')}\n${tick(id, '2027-01')}');
      expect(await rows(), hasLength(1));
      expect(await db.watchFailedMessages().first, hasLength(1));
    });

    test('and then its bank message are one entry', () async {
      final id = await rent();
      await ingestInbox(
        db,
        '${tick(id, '2027-01')}\n${message('22000.00', 'SAMPLE LANDLORD')}',
      );
      final row = (await rows()).single;
      expect(row.counterparty, 'Rent');
      expect(row.rawText, isNotNull);
      expect(await paid(), [(id, '2027-01', row.id)]);
      expect(await watchBillQuestions(db).first, isEmpty);
    });

    test('after its bank message is that entry', () async {
      final id = await rent();
      await ingestInbox(
        db,
        '${message('22000.00', 'SAMPLE LANDLORD')}\n${tick(id, '2027-01')}',
      );
      expect(await paid(), [(id, '2027-01', (await rows()).single.id)]);
    });

    test('is the answer about a bank message with a new payee', () async {
      final id = await rent(payee: null);
      await ingestInbox(db, message('22000.00', 'SAMPLE LANDLORD'));
      expect(await watchBillQuestions(db).first, hasLength(1));
      await ingestInbox(db, tick(id, '2027-01'));
      expect(await paid(), [(id, '2027-01', (await rows()).single.id)]);
      expect(await watchBillQuestions(db).first, isEmpty);
      expect((await db.watchBills().first).single.payee, 'SAMPLE LANDLORD');
    });

    test('before one with a new payee is asked about, then one', () async {
      final id = await rent(payee: null);
      await ingestInbox(
        db,
        '${tick(id, '2027-01')}\n${message('22000.00', 'SAMPLE LANDLORD')}',
      );
      final q = (await watchBillQuestions(db).first).single;
      await answerBillQuestion(db, q, q.matches.first);
      expect(await rows(), hasLength(1));
      expect(await paid(), hasLength(1));
    });

    test('with two such messages goes on asking and loses neither', () async {
      final id = await rent(payee: null);
      await ingestInbox(
        db,
        '${message('22000.00', 'SAMPLE LANDLORD')}\n'
        '${message('22000.00', 'SAMPLE BAKERY', on: '04/01/27')}\n'
        '${tick(id, '2027-01')}',
      );
      expect(await rows(), hasLength(3));
      final asked = await watchBillQuestions(db).first;
      expect(asked, hasLength(2));
      await answerBillQuestion(
        db,
        asked.first,
        asked.first.matches.firstWhere((m) => m.typed != null),
      );
      expect(await rows(), hasLength(2));
      expect(await paid(), hasLength(1));
    });

    test('leaves safe to spend where it was', () async {
      await db.setSalary(1, null, 10000000);
      final id = await rent();
      final before = (await published())['safe_paise'];
      await ingestInbox(db, tick(id, '2027-01'));
      final after = await published(until: (j) => j['spent_paise'] == 2200000);
      expect((before, after['safe_paise']), (7800000, 7800000));
    });
  });

  test('a tap on them', () {
    expect(widgetLink(Uri.parse('paisa://budget')), '/budget');
  });
}

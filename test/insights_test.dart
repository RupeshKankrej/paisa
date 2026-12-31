import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/core/period.dart';
import 'package:paisa/domain/insights.dart';

/// The rules of SPEC 5.35, each on both sides of its limits. Every amount is
/// invented; those in comments are rupees.
void main() {
  // 28 December to 27 January, 31 days.
  final period = Period.forMonthKey('2027-01', 28);
  // From 28 November, 28 October and 28 September.
  final lasts = [
    for (final key in ['2026-12', '2026-11', '2026-10'])
      Period.forMonthKey(key, 28),
  ];
  const food = 2, fun = 3;
  // Day 10.
  final today = DateTime(2027, 1, 6, 9);

  var id = 0;
  setUp(() => id = 0);
  Spend spend(
    int rupees,
    DateTime at, {
    int? category = food,
    bool bill = false,
    bool trip = false,
    bool outside = false,
  }) => (
    id: ++id,
    at: at,
    paise: rupees * 100,
    category: category,
    bill: bill,
    trip: trip,
    outsideLimits: outside,
  );

  test('days of a period', () {
    expect(period.length, 31);
    expect(period.dayNumber(DateTime(2026, 12, 28)), 1);
    expect(period.dayNumber(DateTime(2027, 1, 6, 23, 59)), 10);
    expect(period.contains(DateTime(2027, 1, 27, 23, 59)), isTrue);
    expect(period.contains(DateTime(2027, 1, 28)), isFalse);
  });

  group('three full periods', () {
    final oct = DateTime(2026, 10, 15);
    final nov = DateTime(2026, 11, 15);
    final dec = DateTime(2026, 12, 15);
    List<Period>? before(List<DateTime> entries) =>
        fullPeriodsBefore('2027-01', 28, entries);

    test('are the ones just before, newest first', () {
      final found = before([DateTime(2026, 9, 28, 20), oct, nov, dec]);
      expect(found?.map((p) => p.key), ['2026-12', '2026-11', '2026-10']);
    });

    test('are not there when Paisa was first used on the second day', () {
      expect(before([DateTime(2026, 9, 29), oct, nov, dec]), isNull);
      expect(before([DateTime(2026, 9, 1), oct, nov, dec]), isNotNull);
    });

    test('each need an entry, and this one is none of them', () {
      final start = DateTime(2026, 9, 28);
      expect(before([start, nov]), isNull);
      expect(before([start, nov, today]), isNull);
      expect(before([start, dec, today]), isNull);
      expect(before([]), isNull);
    });
  });

  group('limit', () {
    Insight? of(
      List<Spend> spending, {
      int limit = 10000,
      DateTime? at,
      Map<int?, int> due = const {},
    }) => limitInsight(
      period: period,
      today: at ?? today,
      limits: {food: limit * 100},
      spending: spending,
      due: due,
    );

    test('at this pace, on both sides', () {
      // 1,000 in 10 days comes to 3,100 in 31.
      final rows = [spend(1000, DateTime(2027, 1, 2))];
      expect(of(rows, limit: 3100), isNull);
      final found = of(rows, limit: 3099)!;
      expect(found.paise, 310000);
      expect(found.against, 309900);
      expect(found.soFar, 100000);
      // 2,099 for 22 days, today included, is 95 a day.
      expect(found.todo, 9500);
    });

    test('from day 7', () {
      final rows = [spend(9000, DateTime(2026, 12, 28))];
      expect(of(rows, at: DateTime(2027, 1, 2, 23)), isNull); // day 6
      expect(of(rows, at: DateTime(2027, 1, 3)), isNotNull);
    });

    test('bills count once, paid or still to pay', () {
      // 5,000 once and 1,000 in 10 days: 8,100, not 18,600.
      final paid = [
        spend(5000, DateTime(2027, 1, 5), bill: true),
        spend(1000, DateTime(2027, 1, 2)),
      ];
      expect(of(paid, limit: 8100), isNull);
      expect(of(paid, limit: 8099)!.paise, 810000);
      final unpaid = [spend(1000, DateTime(2027, 1, 2))];
      const due = <int?, int>{food: 500000};
      expect(of(unpaid, limit: 8100, due: due), isNull);
      final found = of(unpaid, limit: 8099, due: due)!;
      expect(found.soFar, 100000);
      // 8,099 less 1,000 and 5,000 is 2,099, for 22 days.
      expect(found.todo, 9500);
    });

    test('leaves out trips kept out of the limits, and other categories', () {
      expect(
        of([
          spend(90000, DateTime(2027, 1, 2), trip: true, outside: true),
          spend(90000, DateTime(2027, 1, 2), category: fun),
          spend(90000, DateTime(2027, 1, 2), category: null),
          spend(90000, DateTime(2026, 12, 27)),
        ]),
        isNull,
      );
    });

    test('one dated ahead is counted, but not in the pace', () {
      final rows = [spend(5000, DateTime(2027, 1, 20))];
      expect(of(rows, limit: 5000), isNull);
      expect(of(rows, limit: 4999)!.paise, 500000);
    });

    test('nothing a day once it is passed', () {
      final found = of([spend(12000, DateTime(2027, 1, 2))])!;
      expect(found.soFar, 1200000);
      expect(found.todo, 0);
    });

    test('is the category that passes by most', () {
      final found = limitInsight(
        period: period,
        today: today,
        limits: {food: 300000, fun: 100000},
        spending: [
          spend(1000, DateTime(2027, 1, 2)), // 100 past
          spend(1000, DateTime(2027, 1, 2), category: fun), // 2,100 past
        ],
      );
      expect(found!.subject, fun);
    });
  });

  group('above and below usual', () {
    /// [usual] rupees in each of the last three, on their first day.
    List<Spend> before(int usual) => [
      for (final p in lasts) spend(usual, p.start),
    ];
    Insight? of(
      List<Spend> spending, {
      bool below = false,
      List<Period>? past,
      bool full = true,
    }) => unusualInsight(
      period: period,
      today: today,
      lasts: full ? past ?? lasts : null,
      spending: spending,
      below: below,
    );
    final now = DateTime(2027, 1, 2);

    test('at least 20% above', () {
      // A fifth of 5,000 is 1,000.
      expect(of([...before(5000), spend(5999, now)]), isNull);
      final found = of([...before(5000), spend(6000, now)])!;
      expect(found.kind, InsightKind.aboveUsual);
      expect(
        (found.subject, found.paise, found.against),
        (food, 600000, 500000),
      );
      expect(found.rows, {8}); // only this period's
    });

    test('and at least 500 above', () {
      expect(of([...before(1000), spend(1499, now)]), isNull);
      expect(of([...before(1000), spend(1500, now)]), isNotNull);
    });

    test('at least 20% below', () {
      expect(of([...before(5000), spend(4001, now)], below: true), isNull);
      final found = of([...before(5000), spend(4000, now)], below: true)!;
      expect(found.kind, InsightKind.wellDone);
      expect((found.paise, found.against), (400000, 500000));
    });

    test('and at least 500 below, also with nothing spent', () {
      expect(of([...before(1000), spend(501, now)], below: true), isNull);
      expect(of([...before(1000), spend(500, now)], below: true), isNotNull);
      expect(of(before(499), below: true), isNull);
      expect(of(before(500), below: true)!.paise, 0);
    });

    test('usual is the average, to the paisa', () {
      // 1,000 + 2,000 + 4,001 is 7,001, so 500 more is 2,833.67.
      final uneven = [
        for (final (i, rupees) in [1000, 2000, 4001].indexed)
          spend(rupees, lasts[i].start),
      ];
      expect(of([...uneven, spend(2833, now)]), isNull);
      expect(of([...uneven, spend(2834, now)])!.against, 233366);
    });

    test('goes up to the same day on both sides', () {
      final rows = [
        // Day 10 and day 11 of December's period.
        spend(3000, DateTime(2026, 12, 7, 23, 59)),
        spend(90000, DateTime(2026, 12, 8)),
        // Today, late, and tomorrow.
        spend(1500, DateTime(2027, 1, 6, 23)),
        spend(90000, DateTime(2027, 1, 7)),
      ];
      final found = of(rows)!;
      expect((found.paise, found.against), (150000, 100000));
    });

    test('a shorter period counts whole, and no further', () {
      // Day 31: 30 days from 28 November, and none of 28 December.
      final found = unusualInsight(
        period: period,
        today: DateTime(2027, 1, 27),
        lasts: lasts,
        spending: [
          spend(3000, DateTime(2026, 12, 27)),
          spend(5000, DateTime(2026, 12, 28)),
        ],
      )!;
      expect((found.paise, found.against), (500000, 100000));
    });

    test('leaves bills and trips out of both sides', () {
      final other = [
        for (final p in [...lasts, period]) ...[
          spend(7000, p.start, bill: true),
          spend(8000, p.start, trip: true),
        ],
      ];
      expect(of(other), isNull);
      expect(
        of([
          ...other,
          spend(50000, now, bill: true),
          spend(50000, now, trip: true),
        ]),
        isNull,
      );
      expect(
        of([
          for (final p in lasts) spend(9000, p.start, bill: true),
        ], below: true),
        isNull,
      );
    });

    test('never for what has no category, and the largest first', () {
      expect(of([spend(9000, now, category: null)]), isNull);
      expect(
        of([spend(2000, now), spend(3000, now, category: fun)])!.subject,
        fun,
      );
    });

    test('nothing without three full periods', () {
      final rows = [...before(5000), spend(60000, now)];
      expect(of(rows), isNotNull);
      expect(of(rows, full: false), isNull);
      expect(of(before(5000), below: true), isNotNull);
      expect(of(before(5000), below: true, full: false), isNull);
    });
  });

  group('a bill went up', () {
    PaidBill paid(String month, int rupees, DateTime at) =>
        (month: month, at: at, paise: rupees * 100);
    Insight? of(int now, {int before = 1000, int? amount, DateTime? at}) =>
        billUpInsight(period, [
          (
            id: 7,
            amount: (amount ?? before) * 100,
            // Not in order, as nothing says they come so.
            paid: [
              paid('2027-01', now, at ?? DateTime(2027, 1, 5)),
              paid('2026-11', 5000, DateTime(2026, 11, 5)),
              paid('2026-12', before, DateTime(2026, 12, 5)),
            ],
          ),
        ]);

    test('by at least 5%', () {
      expect(of(1049), isNull);
      final found = of(1050)!;
      expect((found.subject, found.paise, found.against), (7, 105000, 100000));
    });

    test('only when it was paid in this period', () {
      expect(of(1200, at: DateTime(2026, 12, 27)), isNull);
      expect(of(1200, at: DateTime(2026, 12, 28)), isNotNull);
    });

    test('until the bill is changed', () {
      expect(of(1200, amount: 1199), isNotNull);
      expect(of(1200, amount: 1200), isNull);
    });

    test('not with one payment or none', () {
      expect(
        billUpInsight(period, [
          (id: 1, amount: 0, paid: const []),
          (
            id: 2,
            amount: 0,
            paid: [paid('2027-01', 900, DateTime(2027, 1, 5))],
          ),
        ]),
        isNull,
      );
    });

    test('is the one that rose by most', () {
      ({int id, int amount, Iterable<PaidBill> paid}) bill(int id, int now) => (
        id: id,
        amount: 100,
        paid: [
          paid('2026-12', 1000, DateTime(2026, 12, 5)),
          paid('2027-01', now, DateTime(2027, 1, 5)),
        ],
      );
      final found = billUpInsight(period, [
        bill(1, 1100),
        bill(2, 1300),
        bill(3, 1200),
      ]);
      expect(found!.subject, 2);
    });
  });

  group('small ones', () {
    final now = DateTime(2027, 1, 2);
    Insight? of(List<Spend> spending, {bool full = true}) => smallOnesInsight(
      period: period,
      today: today,
      lasts: full ? lasts : null,
      spending: spending,
    );
    List<Spend> many(int count, int rupees, [DateTime? at]) => [
      for (var i = 0; i < count; i++)
        spend(rupees, at ?? now, category: i.isEven ? food : null),
    ];

    test('at least 10 of them', () {
      expect(of(many(9, 299)), isNull); // 2,691
      final found = of(many(10, 200))!;
      expect((found.paise, found.rows.length), (200000, 10));
    });

    test('that make 2,000 or more', () {
      expect(of([...many(9, 200), spend(199, now)]), isNull);
      expect(of([...many(9, 200), spend(200, now)]), isNotNull);
    });

    test('each under 300', () {
      expect(of(many(10, 300)), isNull);
      expect(of(many(10, 299)), isNotNull);
    });

    test('and more than usual', () {
      List<Spend> usually(int rupees) => [
        for (final p in lasts) ...many(10, rupees, p.start),
      ];
      expect(of([...usually(200), ...many(10, 200)]), isNull);
      final found = of([...usually(200), ...many(9, 200), spend(201, now)])!;
      expect((found.paise, found.against), (200100, 200000));
    });

    test('without bills and trips, and with three full periods', () {
      expect(of([...many(9, 250), spend(250, now, bill: true)]), isNull);
      expect(of([...many(9, 250), spend(250, now, trip: true)]), isNull);
      expect(of(many(10, 250), full: false), isNull);
    });
  });

  group('save more', () {
    Insight? of(List<int?>? left) =>
        saveMoreInsight(left?.map((r) => r == null ? null : r * 100).toList());

    test('half of the lowest, down to 100, from 1,000', () {
      expect(of([9000, 1999, 9000]), isNull);
      final found = of([9000, 2000, 9000])!;
      expect((found.paise, found.todo), (200000, 100000));
      expect(of([9000, 8000, 5399])!.todo, 260000); // 2,699.50
      expect(of([9000, 8000, 5400])!.todo, 270000);
    });

    test('only when each ended with money left', () {
      expect(of([90000, 90000, 0]), isNull);
      expect(of([90000, 90000, -1]), isNull);
      expect(of([90000, 90000, null]), isNull);
      expect(of(null), isNull);
    });
  });

  group('investing', () {
    Insight? of({
      DateTime? at,
      int? monthly = 5000,
      int bought = 2000,
      int? safe = 3000,
      bool full = true,
    }) => investingInsight(
      period: period,
      today: at ?? DateTime(2027, 1, 12), // day 16
      hasThreePeriods: full,
      monthly: monthly == null ? null : monthly * 100,
      bought: bought * 100,
      safe: safe == null ? null : safe * 100,
    );

    test('past the middle of the period', () {
      expect(of(at: DateTime(2027, 1, 11, 23)), isNull); // day 15 of 31
      expect(of()!.todo, 300000);
    });

    test('when the rest fits in safe to spend', () {
      expect(of(safe: 2999), isNull);
      expect(of(safe: 3000), isNotNull);
      expect(of(safe: null), isNull);
    });

    test('while less was bought than the amount the user set', () {
      expect(of(bought: 5000), isNull);
      expect(of(bought: 4999)!.todo, 100);
      expect(of(monthly: null, bought: 0), isNull);
    });

    test('with three full periods', () => expect(of(full: false), isNull));
  });

  group('what is shown', () {
    Insight of(InsightKind kind) => Insight(kind, paise: 0, against: 0);
    List<InsightKind> kinds(
      Iterable<InsightKind> found, [
      Set<InsightKind> hidden = const {},
    ]) => [for (final i in pickInsights(found.map(of), hidden)) i.kind];

    test('is in the order of the table, three and one well done', () {
      expect(kinds(InsightKind.values.reversed), [
        InsightKind.limit,
        InsightKind.aboveUsual,
        InsightKind.billUp,
        InsightKind.wellDone,
      ]);
      expect(pickInsights([null, null]), isEmpty);
    });

    test('a hidden kind makes room for the next', () {
      expect(
        kinds(InsightKind.values, {InsightKind.limit, InsightKind.wellDone}),
        [InsightKind.aboveUsual, InsightKind.billUp, InsightKind.smallOnes],
      );
    });
  });

  test('what rose and fell most', () {
    final both = biggestChanges(
      {food: 500, fun: 900, 4: 100, null: 0},
      {food: 800, fun: 100, 5: 400, null: 99999},
    );
    expect(both.rose, (id: 5, by: 400));
    expect(both.fell, (id: fun, by: -800));
    final none = biggestChanges({food: 5}, {food: 5});
    expect((none.rose, none.fell), (null, null));
  });
}

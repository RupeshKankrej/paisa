import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/core/period.dart';
import 'package:paisa/domain/events.dart';
import 'package:paisa/domain/forecast.dart';

/// Every amount is invented.
void main() {
  // 28 December to 27 January.
  final period = Period.forMonthKey('2027-01', 28);
  final last = Period.forMonthKey('2026-12', 28);

  Forecast make({
    int left = 3000000,
    DateTime? today,
    List<(DateTime, int)> bills = const [],
    List<EventPlan> trips = const [],
    int goals = 0,
    List<(DateTime, int)> everyday = const [],
    Period? of,
    Period? before,
  }) => forecast(
    left: left,
    period: of ?? period,
    last: before ?? last,
    today: today ?? DateTime(2027, 1, 11, 9),
    bills: bills,
    trips: trips,
    goals: goals,
    everyday: everyday,
  );

  test('a month worked by hand', () {
    final f = make(
      // 30,000 is left on the 11th, the 15th day, with 17 days to go.
      bills: [
        (DateTime(2027, 1, 5), 100000), // overdue: goes out today
        (DateTime(2027, 1, 15), 200000),
      ],
      trips: [
        // 6,000 for three days, 20 to 22 January: 2,000 each.
        EventPlan(
          budget: 600000,
          startsOn: DateTime(2027, 1, 20),
          endsOn: DateTime(2027, 1, 22),
        ),
      ],
      goals: 400000,
      everyday: [
        (DateTime(2026, 12, 20), 9900000), // the last period's, not used
        (DateTime(2026, 12, 28), 300000),
        (DateTime(2027, 1, 11, 8), 450000),
        (DateTime(2027, 1, 12), 9900000), // not spent yet
      ],
    );
    // 7,500 in 15 days is 500 a day, from tomorrow on.
    expect(f.aDay, 50000);
    expect(f.lastPace, isFalse);
    expect(
      [for (final paise in f.line) paise ~/ 100],
      [
        30000, // now
        29000, // the 11th, after the overdue 1,000
        28500, 28000, 27500,
        25000, // the 15th, after 2,000 and 500
        24500, 24000, 23500, 23000,
        20500, 18000, 15500, // the trip
        15000, 14500, 14000, 13500,
        9000, // the 27th, after 4,000 for the goal
      ],
    );
    expect(f.dayAt(0), DateTime(2027, 1, 11));
    expect(f.dayAt(1), DateTime(2027, 1, 11));
    expect(f.dayAt(f.line.length - 1), DateTime(2027, 1, 27));
    expect(f.billsAt, {1, 5});
    expect(f.belowOn, isNull);
    expect(f.about, 900000);
  });

  test('a trip under way goes out over the days it has left', () {
    final f = make(
      left: 1000000,
      trips: [
        // 3,000 of 4,000 left for the 11th to the 13th.
        EventPlan(
          budget: 400000,
          startsOn: DateTime(2027, 1, 10),
          endsOn: DateTime(2027, 1, 13),
          moves: [(at: DateTime(2027, 1, 10), paise: 100000, refund: false)],
        ),
        // Over: it takes nothing more.
        EventPlan(
          budget: 9900000,
          startsOn: DateTime(2027, 1, 1),
          endsOn: DateTime(2027, 1, 10),
        ),
      ],
    );
    expect(f.line.take(5), [1000000, 900000, 800000, 700000, 700000]);
  });

  test('a trip into the next period takes only its part of this one', () {
    final f = make(
      left: 1000000,
      trips: [
        // 4,000 for the 26th to the 29th, two of them in this period.
        EventPlan(
          budget: 400000,
          startsOn: DateTime(2027, 1, 26),
          endsOn: DateTime(2027, 1, 29),
        ),
      ],
    );
    expect(f.line.reversed.take(3), [800000, 900000, 1000000]);
  });

  test('parts that do not divide still add up', () {
    final f = make(
      left: 1000,
      trips: [
        EventPlan(
          budget: 1000,
          startsOn: DateTime(2027, 1, 11),
          endsOn: DateTime(2027, 1, 13),
        ),
      ],
    );
    expect(f.line.last, 0);
  });

  group('the pace', () {
    // The last period has 30 days.
    final lastSpend = (DateTime(2026, 12, 1), 3000000);
    final own = (DateTime(2026, 12, 30), 800000);

    test('is the last period\'s in the first 7 days', () {
      final f = make(
        today: DateTime(2027, 1, 3), // the 7th day
        everyday: [lastSpend, own],
      );
      expect(f.aDay, 100000);
      expect(f.lastPace, isTrue);
      expect(f.line.last, 3000000 - 24 * 100000);
    });

    test('is its own from the 8th', () {
      final f = make(today: DateTime(2027, 1, 4), everyday: [lastSpend, own]);
      expect(f.aDay, 100000);
      expect(f.lastPace, isFalse);
    });

    test('is left out with neither', () {
      final f = make(today: DateTime(2027, 1, 3), everyday: [own]);
      expect(f.aDay, isNull);
      expect(f.line.last, 3000000);
      expect(make().aDay, isNull);
    });
  });

  group('the heading', () {
    test('is rounded to 100 rupees', () {
      expect(make(left: 1234999).about, 1230000);
      expect(make(left: 1235000).about, 1240000);
      expect(make(left: 0).about, 0);
      expect(make(left: 0).belowOn, isNull);
    });

    test('is the first day below zero', () {
      final bills = [(DateTime(2027, 1, 20), 3000001)];
      expect(make(bills: bills).belowOn, DateTime(2027, 1, 20));
      expect(make(left: 3000001, bills: bills).belowOn, isNull);
      expect(make(left: -1).belowOn, DateTime(2027, 1, 11));
    });
  });

  test('on the last day everything goes out at once', () {
    final f = make(
      today: DateTime(2027, 1, 27, 22),
      bills: [(DateTime(2027, 1, 27), 100000)],
      goals: 200000,
      everyday: [(DateTime(2027, 1, 1), 3100000)],
    );
    expect(f.line, [3000000, 2700000]);
    expect(f.billsAt, {1});
  });

  test('works on calendar months', () {
    final f = make(
      of: Period.forMonthKey('2027-02', null),
      before: Period.forMonthKey('2027-01', null),
      today: DateTime(2027, 2, 1),
      everyday: [(DateTime(2027, 1, 31, 23), 3100000)],
    );
    expect(f.line.length, 29);
    expect(f.line.last, 3000000 - 27 * 100000);
  });
}

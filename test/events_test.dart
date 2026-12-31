import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/core/period.dart';
import 'package:paisa/domain/dashboards.dart';
import 'package:paisa/domain/events.dart';

void main() {
  EventMove paid(int paise, DateTime at) =>
      (at: at, paise: paise, refund: false);
  EventMove refund(int paise, DateTime at) =>
      (at: at, paise: paise, refund: true);
  final jan = Period.forMonthKey('2027-01', 28); // 28 Dec to 27 Jan
  final feb = Period.forMonthKey('2027-02', 28); // 28 Jan to 27 Feb

  /// 25 January to 3 February: 3 days before the salary day and 7 from it on.
  EventPlan goa(List<EventMove> moves, {int budget = 4000000}) => EventPlan(
    budget: budget,
    startsOn: DateTime(2027, 1, 25, 12),
    endsOn: DateTime(2027, 2, 3, 12),
    moves: moves,
  );

  group('set aside across a salary day, by hand', () {
    final tickets = paid(600000, DateTime(2027, 1, 10, 18));
    final today = DateTime(2027, 1, 10, 20);

    test('the first period keeps 3 of 10 days', () {
      // 40,000 x 3/10 = 12,000.
      expect(goa([]).setAside(jan, today), 1200000);
      // The tickets of 6,000 come out of that.
      expect(goa([tickets]).setAside(jan, today), 600000);
    });

    test('the next one keeps all that is left', () {
      // 40,000 - 6,000 - 7,500 = 26,500, for 7 of 7 days; then 2,000 spent.
      final before = [tickets, paid(750000, DateTime(2027, 1, 27, 23, 59))];
      expect(goa(before).setAside(feb, DateTime(2027, 1, 28)), 2650000);
      final after = [...before, paid(200000, DateTime(2027, 1, 28))];
      expect(goa(after).setAside(feb, DateTime(2027, 1, 28)), 2450000);
    });

    test('a third of a paisa rounds up', () {
      // 100.01 x 3/10 = 30.003.
      expect(goa([], budget: 10001).setAside(jan, today), 3001);
    });

    test('the largest amount the app takes does not overflow', () {
      // 99,99,99,99,99,99,999.99 x 3/10 = ...999.7 paise.
      expect(
        goa([], budget: 99999999999999999).setAside(jan, today),
        30000000000000000,
      );
    });
  });

  group('set aside inside one period', () {
    EventPlan trip(List<EventMove> moves) => EventPlan(
      budget: 1000000,
      startsOn: DateTime(2027, 1, 10),
      endsOn: DateTime(2027, 1, 12),
      moves: moves,
    );
    final day = DateTime(2027, 1, 11);

    test('is the budget less what was spent, until it is passed', () {
      expect(trip([]).setAside(jan, day), 1000000);
      expect(trip([paid(400000, day)]).setAside(jan, day), 600000);
      expect(trip([paid(1000000, day)]).setAside(jan, day), 0);
      expect(trip([paid(1200000, day)]).setAside(jan, day), 0);
    });

    test('leaves refunds out', () {
      final t = trip([paid(400000, day), refund(100000, day)]);
      expect(t.setAside(jan, day), 600000);
      expect(t.left, 700000);
    });

    test('is nothing once it ended, or before its period', () {
      expect(trip([]).setAside(jan, DateTime(2027, 1, 12, 23)), 1000000);
      expect(trip([]).setAside(jan, DateTime(2027, 1, 13)), 0);
      final december = Period.forMonthKey('2026-12', 28);
      expect(trip([]).setAside(december, DateTime(2026, 12, 20)), 0);
      // The next month, looked at while the trip runs.
      expect(trip([]).setAside(feb, day), 0);
    });

    test('is nothing when an earlier period spent it all', () {
      expect(
        trip([paid(1100000, DateTime(2026, 12, 20))]).setAside(jan, day),
        0,
      );
    });

    test('one that starts on the salary day belongs to the next', () {
      final t = EventPlan(
        budget: 100,
        startsOn: DateTime(2027, 1, 28),
        endsOn: DateTime(2027, 1, 29),
      );
      expect(t.setAside(jan, day), 0);
      expect(t.setAside(feb, DateTime(2027, 1, 28)), 100);
    });
  });

  group('the dashboard', () {
    // 34,000 left when it began, so an even pace is 3,400 a day.
    final trip = goa([
      paid(600000, DateTime(2027, 1, 10)),
      paid(500000, DateTime(2027, 1, 25, 9)),
      paid(100000, DateTime(2027, 1, 26, 9)),
      refund(50000, DateTime(2027, 1, 26, 20)),
    ]);
    final second = DateTime(2027, 1, 26, 22);

    test('phases and days', () {
      expect(trip.length, 10);
      expect(trip.phase(DateTime(2027, 1, 24, 23)), EventPhase.before);
      expect(trip.daysToGo(DateTime(2027, 1, 24, 23)), 1);
      expect(trip.phase(DateTime(2027, 1, 25)), EventPhase.running);
      expect(trip.phase(DateTime(2027, 2, 3, 23)), EventPhase.running);
      expect(trip.phase(DateTime(2027, 2, 4)), EventPhase.ended);
      expect((trip.dayNumber(second), trip.daysLeft(second)), (2, 9));
    });

    test('left, a day, and against an even pace', () {
      expect(trip.spent, 1150000);
      expect(trip.left, 2850000);
      expect(trip.aDay(second), 316600); // 3,166.67, whole rupees
      expect(trip.leftByDay(second), [3400000, 2900000, 2850000]);
      expect(trip.pace(0), 3400000);
      expect(trip.pace(2), 2720000);
      expect(trip.pace(10), 0);
      expect(trip.aheadOfPace(second), 130000);
      expect(trip.aheadOfPace(DateTime(2027, 1, 25, 22)), -160000);
      // Once ended it stays as on its last day, whose pace is zero.
      final later = DateTime(2027, 5);
      expect(trip.leftByDay(later), hasLength(11));
      expect(trip.aheadOfPace(later), 2850000);
    });

    test('over budget there is no daily amount', () {
      final over = goa([paid(4100000, second)]);
      expect(over.left, -100000);
      expect(over.aDay(second), isNull);
      expect(goa([paid(4100000, DateTime(2027, 1, 2))]).pace(1), 0);
    });

    test('each day, and before and after it', () {
      expect(trip.days.map((d) => d.paise).take(3), [500000, 100000, 0]);
      expect(trip.days, hasLength(10));
      expect((trip.paidBefore, trip.paidAfter), (600000, 0));
      final late = goa([paid(700, DateTime(2027, 2, 4))]);
      expect((late.paidAfter, late.spent), (700, 700));
      expect(late.biggestDay, isNull);
    });

    test('once ended', () {
      expect(trip.averageDay, 55000); // 5,500 over 10 days
      expect(trip.biggestDay!.start, DateTime(2027, 1, 25));
    });
  });

  test(
    'a limit does not count what was spent on trips, and the total does',
    () {
      final pie = budgetPie({1: 1000}, {1: 1500}, 1200, {1: 900});
      expect(pie.slices.first.spent, 600);
      expect(pie.slices.first.over, isFalse);
      expect(pie.overSalaryBy, 300);
    },
  );
}

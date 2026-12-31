import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/core/period.dart';
import 'package:paisa/domain/goals.dart';

/// Goals (SPEC 5.33), worked by hand. The period is 28 December to 27 January.
/// Amounts in paise.
void main() {
  final january = Period.forMonthKey('2027-01', 28);

  GoalPlan plan({
    int target = 5000000,
    int start = 0,
    int planned = 1000000,
    List<GoalMove> moves = const [],
  }) => GoalPlan(target: target, start: start, planned: planned, moves: moves);

  GoalMove move(int paise, {DateTime? at, bool bySalary = true}) =>
      (at: at ?? DateTime(2027, 1, 5), paise: paise, bySalary: bySalary);

  test('saved is the start, plus transfers in, less transfers out', () {
    final p = plan(start: 200000, moves: [move(1000000), move(-300000)]);
    expect((p.saved, p.lacks, p.percent), (900000, 4100000, 18));
    expect(plan(moves: [move(-1)]).percent, 0);
    expect(plan(start: 4999999).percent, 99);
    expect(plan(start: 4999999).isReached, isFalse);
    expect(plan(start: 5000000).percent, 100);
    expect(plan(start: 6000000).percent, 100);
    expect(plan(start: 6000000).lacks, 0);
  });

  group('set aside', () {
    test('is the plan, less what was transferred in this period', () {
      expect(plan().setAside(january), 1000000);
      expect(plan(moves: [move(400000)]).setAside(january), 600000);
      expect(plan(moves: [move(1000000)]).setAside(january), 0);
      expect(plan(moves: [move(1500000)]).setAside(january), 0);
      expect(plan(planned: 0).setAside(january), 0);
    });

    test('goes by the period, from its first moment to its last', () {
      for (final (at, aside) in [
        (DateTime(2026, 12, 27, 23, 59), 1000000),
        (DateTime(2026, 12, 28), 600000),
        (DateTime(2027, 1, 27, 23, 59), 600000),
        (DateTime(2027, 1, 28), 1000000),
      ]) {
        expect(plan(moves: [move(400000, at: at)]).setAside(january), aside);
      }
    });

    test('is no more than the target lacks', () {
      expect(plan(start: 4800000).setAside(january), 200000);
      expect(plan(start: 5000000).setAside(january), 0);
      expect(plan(start: 5500000).setAside(january), 0);
    });

    test('falls by just what is transferred on the last stretch', () {
      // 2,000 to go: after 1,200 of it, 800 is still kept back.
      final p = plan(start: 4800000, moves: [move(120000)]);
      expect(p.setAside(january), 80000);
      expect(plan(start: 4800000, moves: [move(200000)]).setAside(january), 0);
    });

    test('counts only what its salary account sent', () {
      expect(
        plan(moves: [move(400000, bySalary: false)]).setAside(january),
        1000000,
      );
      // Though the target then lacks less.
      expect(
        plan(
          start: 4000000,
          moves: [move(400000, bySalary: false)],
        ).setAside(january),
        600000,
      );
      // Money taken back out is not a payment.
      expect(plan(moves: [move(-400000)]).setAside(january), 1000000);
    });
  });

  test('how many periods the rest takes', () {
    expect(plan().periodsLeft, 5);
    expect(plan(planned: 999999).periodsLeft, 6);
    expect(plan(planned: 9000000).periodsLeft, 1);
    expect(plan(start: 5000000).periodsLeft, 0);
    expect(plan(planned: 0).periodsLeft, isNull);
  });

  test('a proposed plan is a tenth of the salary in whole hundreds', () {
    expect(proposedPlan(10000000, 5000000), 500000);
    expect(proposedPlan(10000000, 5599999), 550000);
    expect(proposedPlan(300000, 5000000), 300000);
    expect(proposedPlan(300000, 5000), 10000);
  });
}

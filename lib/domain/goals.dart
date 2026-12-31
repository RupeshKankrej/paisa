import 'dart:math';

import '../core/period.dart';
import 'budget.dart';

/// What a transfer did to a goal: money in is positive and money out negative.
/// [bySalary] when the salary account that pays for the goal sent it.
typedef GoalMove = ({DateTime at, int paise, bool bySalary});

/// Money being saved for something (SPEC 5.33).
class GoalPlan {
  GoalPlan({
    required this.target,
    required this.start,
    required this.planned,
    Iterable<GoalMove> moves = const [],
  }) : moves = [...moves];

  final int target;

  /// Already saved when it began.
  final int start;

  /// To transfer in each period.
  final int planned;
  final List<GoalMove> moves;

  late final int saved = start + sumPaise(moves.map((m) => m.paise));

  /// What the target still needs.
  int get lacks => max(0, target - saved);
  bool get isReached => lacks == 0;

  /// From 0 to 100, rounded down, so 100 is only for a goal that is reached.
  int get percent => saved <= 0
      ? 0
      : isReached
      ? 100
      : saved * 100 ~/ target;

  /// What the salary that pays for it keeps back in [period]. What it lacked is
  /// taken from before this period's own transfers, or one that pays only a part
  /// of the last stretch would release the rest.
  int setAside(Period period) {
    final paid = sumPaise(
      moves
          .where(
            (m) =>
                m.bySalary &&
                m.paise > 0 &&
                !m.at.isBefore(period.start) &&
                m.at.isBefore(period.end),
          )
          .map((m) => m.paise),
    );
    return max(0, min(planned, target - saved + paid) - paid);
  }

  /// How many periods the rest takes; null when nothing is planned.
  int? get periodsLeft =>
      planned == 0 ? null : (lacks + planned - 1) ~/ planned;
}

/// What to save in each period for something of [price]: a tenth of the salary
/// in whole hundreds of rupees, and never more than the price.
int proposedPlan(int price, int salary) =>
    min(price, max(10000, salary ~/ 100000 * 10000));

import 'dart:math';

import '../core/period.dart';
import 'budget.dart';
import 'dashboards.dart';
import 'fund_prices.dart' show dayOnly;

/// A payment of an event, or a refund when [refund].
typedef EventMove = ({DateTime at, int paise, bool refund});

enum EventPhase { before, running, ended }

/// A trip or event: a budget, a first and a last day, and what was spent on it
/// (SPEC 5.30).
class EventPlan {
  EventPlan({
    required this.budget,
    required DateTime startsOn,
    required DateTime endsOn,
    Iterable<EventMove> moves = const [],
  }) : start = dayOnly(startsOn),
       end = dayOnly(endsOn),
       moves = [...moves];

  final int budget;
  final DateTime start;

  /// Its last day, so inclusive.
  final DateTime end;
  final List<EventMove> moves;

  late final int length = _daysTo(start, end) + 1;

  EventPhase phase(DateTime today) => dayOnly(today).isBefore(start)
      ? EventPhase.before
      : dayOnly(today).isAfter(end)
      ? EventPhase.ended
      : EventPhase.running;

  /// Payments from [from] up to the exclusive [to]; refunds are left out.
  int _paid({DateTime? from, DateTime? to}) => sumPaise(
    moves
        .where(
          (m) =>
              !m.refund &&
              (from == null || !m.at.isBefore(from)) &&
              (to == null || m.at.isBefore(to)),
        )
        .map((m) => m.paise),
  );

  int _netBefore(DateTime day) => sumPaise(
    moves
        .where((m) => m.at.isBefore(day))
        .map((m) => m.refund ? -m.paise : m.paise),
  );

  /// What the salary that pays for it keeps back in [period], the current one.
  /// Refunds are left out here, as "left this month" does not have them either.
  int setAside(Period period, DateTime today) {
    if (phase(today) == EventPhase.ended ||
        !start.isBefore(period.end) ||
        end.isBefore(period.start)) {
      return 0;
    }
    final base = budget - _paid(to: period.start);
    if (base <= 0) return 0;
    final from = start.isBefore(period.start) ? period.start : start;
    final whole = _daysTo(from, end) + 1;
    final inside = min(whole, _daysTo(from, period.end));
    // Rounded up, and in two steps so that no amount can overflow.
    final portion =
        base ~/ whole * inside + (base % whole * inside + whole - 1) ~/ whole;
    return max(0, portion - _paid(from: period.start, to: period.end));
  }

  late final int refunds = sumPaise(
    moves.where((m) => m.refund).map((m) => m.paise),
  );
  late final int spent = _paid() - refunds;
  int get left => budget - spent;

  int daysToGo(DateTime today) => _daysTo(dayOnly(today), start);

  /// 1 on its first day.
  int dayNumber(DateTime today) => _daysTo(start, dayOnly(today)) + 1;

  /// Today included.
  int daysLeft(DateTime today) => _daysTo(dayOnly(today), end) + 1;

  /// While it runs, rounded down to a whole rupee; null once over budget.
  int? aDay(DateTime today) =>
      left < 0 ? null : left ~/ (daysLeft(today) * 100) * 100;

  /// Payments per day, and those outside its days.
  late final List<Bucket> days = dailySpend(
    moves.where((m) => !m.refund).map((m) => (m.at, m.paise)),
    start,
    _next(end),
  );
  late final int paidBefore = _paid(to: start);
  late final int paidAfter = _paid(from: _next(end));

  /// What was left when it began, then at the end of each day up to [today].
  List<int> leftByDay(DateTime today) => [
    for (var i = 0; i <= min(length, dayNumber(today)); i++)
      budget - _netBefore(DateTime(start.year, start.month, start.day + i)),
  ];

  /// An even pace: what should be left at the end of day [n], from what was
  /// left when it began down to zero on the last day.
  int pace(int n) {
    final first = max(0, budget - _netBefore(start));
    final to = length - n;
    return first ~/ length * to + first % length * to ~/ length;
  }

  /// Above zero when more is left after today, or after its last day, than at
  /// an even pace.
  int aheadOfPace(DateTime today) =>
      leftByDay(today).last - pace(min(length, dayNumber(today)));

  /// Without what came before it.
  int get averageDay => max(0, spent - _netBefore(start)) ~/ length;

  /// Null when nothing was spent on any of its days.
  Bucket? get biggestDay {
    final most = days.reduce((a, b) => b.paise > a.paise ? b : a);
    return most.paise == 0 ? null : most;
  }
}

DateTime _next(DateTime day) => DateTime(day.year, day.month, day.day + 1);

/// In UTC, where every day has 24 hours.
int _daysTo(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

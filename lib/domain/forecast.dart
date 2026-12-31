import 'dart:math';

import '../core/period.dart';
import 'budget.dart';
import 'dashboards.dart';
import 'events.dart';
import 'fund_prices.dart' show dayOnly;

/// In this many first days of a period its own pace says too little.
const _paceFromDay = 7;

/// What is left from now to the period's last day (SPEC 5.34).
class Forecast {
  const Forecast._(this.line, this.billsAt, this.aDay, this.lastPace, this._at);

  /// What is left now, then at the end of each day from today to the last.
  final List<int> line;

  /// The places in [line] of the days bills go out.
  final Set<int> billsAt;

  /// Everyday spending; null when there was none to go by.
  final int? aDay;

  /// Whether [aDay] is the last period's.
  final bool lastPace;
  final DateTime _at;

  /// The day of a place in [line]; the first two are both today.
  DateTime dayAt(int i) =>
      DateTime(_at.year, _at.month, _at.day + max(0, i - 1));

  /// The first day it is below zero, from which it never comes back.
  DateTime? get belowOn {
    final i = line.indexWhere((paise) => paise < 0);
    return i < 0 ? null : dayAt(i);
  }

  /// What would be left on the last day, to the nearest ₹100.
  int get about => (line.last + 5000) ~/ 10000 * 10000;
}

/// [today] is inside [period], and [last] is the one before it. [bills] are the
/// (due day, paise) still to pay before it ends, [trips] those its salary pays
/// for, and [goals] what they still set aside. [everyday] holds the debits of
/// both periods that belong to no bill and no trip.
Forecast forecast({
  required int left,
  required Period period,
  required Period last,
  required DateTime today,
  required Iterable<(DateTime, int)> bills,
  required Iterable<EventPlan> trips,
  required int goals,
  required Iterable<(DateTime, int)> everyday,
}) {
  final start = dayOnly(today);
  final soFar = dailySpend(
    everyday,
    period.start,
    DateTime(start.year, start.month, start.day + 1),
  );
  final lastPace = soFar.length <= _paceFromDay;
  final paceDays = lastPace
      ? dailySpend(everyday, last.start, last.end)
      : soFar;
  final paced = sumPaise(paceDays.map((d) => d.paise));

  final due = [
    for (final (on, paise) in bills) (on.isBefore(start) ? start : on, paise),
  ];
  // What goes out on each day from today on.
  final days = dailySpend(due, start, period.end);
  final out = [for (final day in days) day.paise];
  for (final trip in trips) {
    final aside = trip.setAside(period, today);
    final on = [
      for (final (i, day) in days.indexed)
        if (!day.start.isBefore(trip.start) && !day.start.isAfter(trip.end)) i,
    ];
    for (final (n, i) in on.indexed) {
      out[i] += _share(aside, n, on.length);
    }
  }
  // Today's own spending is already in what is left.
  for (var i = 1; i < out.length; i++) {
    out[i] += _share(paced, i - 1, paceDays.length);
  }
  out.last += goals;

  final line = [left];
  for (final paise in out) {
    line.add(line.last - paise);
  }
  return Forecast._(
    line,
    {
      for (final (on, _) in due)
        1 + days.indexWhere((d) => d.start == dayOnly(on)),
    },
    paced == 0 ? null : paced ~/ paceDays.length,
    lastPace,
    start,
  );
}

/// Part [n] of [paise] in [parts] equal ones, which add up to it exactly.
int _share(int paise, int n, int parts) =>
    paise * (n + 1) ~/ parts - paise * n ~/ parts;

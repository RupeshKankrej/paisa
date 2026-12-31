import 'dart:math';

import '../core/month_key.dart';
import '../core/period.dart';
import 'budget.dart';

/// The rules of SPEC 5.35, in the order they are shown.
enum InsightKind {
  limit,
  aboveUsual,
  billUp,
  smallOnes,
  saveMore,
  investing,
  wellDone,
}

/// How many are shown at most, before one [InsightKind.wellDone].
const _most = 3;

/// "Usual" is the average of this many full periods.
const _usualOver = 3;

/// In fewer days a period's own pace says too little.
const _limitFromDay = 7;

const _smallUnder = 30000;
const _smallCount = 10;
const _smallTotal = 200000;

/// How far from usual, in paise, besides a fifth of it.
const _unusual = 50000;

const _hundredRupees = 10000;
const _leastToSave = 100000;

/// A debit. One with neither [bill] nor [trip] is everyday spending.
typedef Spend = ({
  int id,
  DateTime at,
  int paise,
  int? category,
  bool bill,
  bool trip,

  /// On a trip kept out of the monthly limits.
  bool outsideLimits,
});

/// One payment of a bill, with the calendar month it was due in.
typedef PaidBill = ({String month, DateTime at, int paise});

/// Something that stands out, with the figures behind it.
class Insight {
  const Insight(
    this.kind, {
    this.subject,
    required this.paise,
    required this.against,
    this.soFar = 0,
    this.todo = 0,
    this.rows = const {},
  });

  final InsightKind kind;

  /// The category's id, or the bill's for [InsightKind.billUp].
  final int? subject;

  /// What was spent, paid or bought. For [InsightKind.limit] what the period
  /// comes to at this pace, and for [InsightKind.saveMore] the least that was
  /// left.
  final int paise;

  /// What [paise] is compared with: the limit, what is usual, what the bill was
  /// before, or the amount to invest. 0 for [InsightKind.saveMore].
  final int against;

  /// Only for [InsightKind.limit]: what counts against it already.
  final int soFar;

  /// What can be done: an amount a day, to save, or still to invest.
  final int todo;

  /// The ids of the expenses that make [paise], where they can be listed.
  final Set<int> rows;
}

/// What to show: in order, three at most and then one well done.
List<Insight> pickInsights(
  Iterable<Insight?> found, [
  Set<InsightKind> hidden = const {},
]) {
  final shown = [
    for (final i in found.nonNulls)
      if (!hidden.contains(i.kind)) i,
  ]..sort((a, b) => a.kind.index - b.kind.index);
  bool praise(Insight i) => i.kind == InsightKind.wellDone;
  return [
    ...shown.where((i) => !praise(i)).take(_most),
    ...shown.where(praise).take(1),
  ];
}

/// The [count] periods before [key], newest first. Null unless all are full:
/// each has an entry, and the first of all [entries] is no later than the first
/// day of the oldest, as Paisa was not in use for the whole of an earlier one.
List<Period>? fullPeriodsBefore(
  String key,
  int? salaryDay,
  Iterable<DateTime> entries, {
  int count = _usualOver,
}) {
  final periods = [
    for (var back = 1; back <= count; back++)
      Period.forMonthKey(MonthKey.shift(key, -back), salaryDay),
  ];
  return entries.any((at) => at.isBefore(_dayAfter(periods.last, 1))) &&
          periods.every((p) => entries.any(p.contains))
      ? periods
      : null;
}

/// Midnight after [day] of [period], and never past its end.
DateTime _dayAfter(Period period, int day) {
  final start = period.start;
  final after = DateTime(start.year, start.month, start.day + day);
  return after.isBefore(period.end) ? after : period.end;
}

/// At this pace a category passes its limit, bills counted once. [due] is what
/// each category's unpaid bills still take before [period] ends. The one that
/// passes it by most.
Insight? limitInsight({
  required Period period,
  required DateTime today,
  required Map<int, int> limits,
  required Iterable<Spend> spending,
  Map<int?, int> due = const {},
}) {
  final day = period.dayNumber(today);
  if (day < _limitFromDay) return null;
  final now = _dayAfter(period, day);
  Insight? most;
  for (final MapEntry(key: id, value: limit) in limits.entries) {
    final own = spending.where(
      (s) => s.category == id && !s.outsideLimits && period.contains(s.at),
    );
    final spent = _sum(own);
    // One dated ahead is no part of the pace, but it is known, as a bill is.
    final paced = _sum(own.where((s) => !s.bill && s.at.isBefore(now)));
    final known = spent - paced + (due[id] ?? 0);
    final comesTo = known + (paced * period.length + day - 1) ~/ day;
    if (comesTo <= limit ||
        most != null && comesTo - limit <= most.paise - most.against) {
      continue;
    }
    final free = limit - spent - (due[id] ?? 0);
    most = Insight(
      InsightKind.limit,
      subject: id,
      paise: comesTo,
      against: limit,
      soFar: spent,
      // Today included, and down to a whole rupee, as safe to spend is.
      todo: max(0, free) ~/ ((period.length - day + 1) * 100) * 100,
    );
  }
  return most;
}

/// The category furthest above what is usual by this day of the period, or
/// with [below] the one furthest below it. [lasts] are full periods.
Insight? unusualInsight({
  required Period period,
  required DateTime today,
  required List<Period>? lasts,
  required Iterable<Spend> spending,
  bool below = false,
}) {
  if (lasts == null) return null;
  final day = period.dayNumber(today);
  final everyday = [..._everyday(spending, period, day)];
  final before = spendByCategory([
    for (final last in lasts)
      for (final s in _everyday(spending, last, day)) (s.category, s.paise),
  ]);
  final now = spendByCategory(everyday.map((s) => (s.category, s.paise)));
  Insight? most;
  var furthest = 0;
  for (final id in {...now.keys, ...before.keys}.nonNulls) {
    final paise = now[id] ?? 0;
    // Both sides times the number of periods, so nothing is rounded.
    final usual = before[id] ?? 0;
    final off = (paise * lasts.length - usual) * (below ? -1 : 1);
    if (off * 5 < usual || off < _unusual * lasts.length || off <= furthest) {
      continue;
    }
    furthest = off;
    most = Insight(
      below ? InsightKind.wellDone : InsightKind.aboveUsual,
      subject: id,
      paise: paise,
      against: usual ~/ lasts.length,
      rows: {
        for (final s in everyday)
          if (s.category == id) s.id,
      },
    );
  }
  return most;
}

/// Many little expenses that make more than usual.
Insight? smallOnesInsight({
  required Period period,
  required DateTime today,
  required List<Period>? lasts,
  required Iterable<Spend> spending,
}) {
  if (lasts == null) return null;
  final day = period.dayNumber(today);
  Iterable<Spend> small(Period p) =>
      _everyday(spending, p, day).where((s) => s.paise < _smallUnder);
  final now = [...small(period)];
  final paise = _sum(now);
  final usual = sumPaise(lasts.map((p) => _sum(small(p))));
  return now.length < _smallCount ||
          paise < _smallTotal ||
          paise * lasts.length <= usual
      ? null
      : Insight(
          InsightKind.smallOnes,
          paise: paise,
          against: usual ~/ lasts.length,
          rows: {for (final s in now) s.id},
        );
}

/// A bill last paid in [period], at least 5% more than the time before. The one
/// that rose by most. Each of [bills] has its amount now and its payments; those
/// that vary are not for here.
Insight? billUpInsight(
  Period period,
  Iterable<({int id, int amount, Iterable<PaidBill> paid})> bills,
) {
  Insight? most;
  for (final (:id, :amount, :paid) in bills) {
    final [...before, last] = [
      (month: '', at: DateTime(0), paise: 0), // so there is always a last
      ...paid.toList()..sort((a, b) => a.month.compareTo(b.month)),
    ];
    if (before.length < 2 ||
        !period.contains(last.at) ||
        // Changed already: nothing is left to do.
        amount >= last.paise ||
        last.paise * 20 < before.last.paise * 21 ||
        most != null &&
            last.paise - before.last.paise <= most.paise - most.against) {
      continue;
    }
    most = Insight(
      InsightKind.billUp,
      subject: id,
      paise: last.paise,
      against: before.last.paise,
    );
  }
  return most;
}

/// [left] is what each of the last three full periods ended with, null for one
/// without a salary; [left] itself is null without three.
Insight? saveMoreInsight(List<int?>? left) {
  if (left == null || left.contains(null)) return null;
  final least = left.nonNulls.reduce(min);
  final half = least ~/ (2 * _hundredRupees) * _hundredRupees;
  return half < _leastToSave
      ? null
      : Insight(InsightKind.saveMore, paise: least, against: 0, todo: half);
}

/// Less was [bought] than the user's own [monthly] amount, and the rest fits in
/// what is [safe] to spend, null where that is not known.
Insight? investingInsight({
  required Period period,
  required DateTime today,
  required bool hasThreePeriods,
  required int? monthly,
  required int bought,
  required int? safe,
}) {
  final rest = (monthly ?? 0) - bought;
  return !hasThreePeriods ||
          rest <= 0 ||
          safe == null ||
          rest > safe ||
          period.dayNumber(today) * 2 <= period.length
      ? null
      : Insight(
          InsightKind.investing,
          paise: bought,
          against: monthly!,
          todo: rest,
        );
}

/// The category that rose most from [before] to [now], and the one that fell
/// most, each with its change. Null where none did.
({({int id, int by})? rose, ({int id, int by})? fell}) biggestChanges(
  Map<int?, int> before,
  Map<int?, int> now,
) {
  ({int id, int by})? rose, fell;
  for (final id in {...now.keys, ...before.keys}.nonNulls) {
    final by = (now[id] ?? 0) - (before[id] ?? 0);
    if (by > (rose?.by ?? 0)) rose = (id: id, by: by);
    if (by < (fell?.by ?? 0)) fell = (id: id, by: by);
  }
  return (rose: rose, fell: fell);
}

int _sum(Iterable<Spend> spending) => sumPaise(spending.map((s) => s.paise));

/// Without bills and trips, up to the end of [day] of [period].
Iterable<Spend> _everyday(Iterable<Spend> spending, Period period, int day) =>
    spending.where(
      (s) =>
          !s.bill &&
          !s.trip &&
          !s.at.isBefore(period.start) &&
          s.at.isBefore(_dayAfter(period, day)),
    );

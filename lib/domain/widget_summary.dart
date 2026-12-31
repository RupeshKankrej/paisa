import 'dart:convert';
import 'dart:math';

import '../core/period.dart';
import 'balances.dart';
import 'bills.dart';
import 'budget.dart';
import 'events.dart';
import 'fund_prices.dart' show dayOnly;
import 'safe_to_spend.dart';

const _uncategorisedColor = 0xFF9E9E9E;

/// The widget_summary.json text (SPEC 3.3). [spend] maps category id to debits,
/// null being uncategorised. Salary and remaining are null when no salary is set.
/// [plan] is [planSummary].
String widgetSummaryJson({
  required String month,
  required Map<int?, int> spend,
  required int? salary,
  required Map<int, ({String name, int color})> categories,
  required DateTime now,
  MovedTotals moved = (into: 0, out: 0),
  List<int> dailySpent = const [],
  List<({int id, String name, String emoji})> quickCategories = const [],
  Map<String, Object?> plan = const {},
}) {
  final spent = sumPaise(spend.values);
  final top = [
    for (final MapEntry(key: id, value: paise) in spend.entries)
      if (id == null)
        (name: 'Uncategorised', color: _uncategorisedColor, paise: paise)
      else if (categories[id] case final c?)
        (name: c.name, color: c.color, paise: paise),
  ]..sort((a, b) => b.paise.compareTo(a.paise));
  return jsonEncode({
    'month': month,
    'spent_paise': spent,
    'salary_paise': salary,
    'remaining_paise': leftThisMonth(salary, spent, moved),
    // Net, and negative when more went out: remaining is not salary less spent.
    // Purchases and sales of investments are in it too.
    'transfers_paise': moved.into - moved.out,
    'top_categories': [
      for (final c in top.take(3))
        {'name': c.name, 'color': c.color, 'spent_paise': c.paise},
    ],
    // One per day of the period, for the widget's bars.
    'daily_spent_paise': dailySpent,
    'quick_categories': [
      for (final c in quickCategories)
        {'id': c.id, 'name': c.name, 'emoji': c.emoji},
    ],
    ...plan,
    'updated_at': now.toUtc().toIso8601String(),
  });
}

/// How many bills Coming up shows.
const _billsShown = 3;

/// What the widgets of SPEC 5.32 read. The widget works out what changes by the
/// day; [setAsideOn] is asked here for each day to come, as a trip that ends
/// gives back what it did not use. [left] is null without a salary, [bills] and
/// [trips] are the account's own, and [trips] come by their first day.
Map<String, Object?> planSummary({
  required Period period,
  required DateTime today,
  required int? left,
  required int? Function(DateTime day) setAsideOn,
  required Iterable<
    ({int id, String name, String emoji, int paise, BillSchedule schedule})
  >
  bills,
  required Iterable<({String name, String emoji, EventPlan plan})> trips,
  required ({String name, String emoji, int saved, int target})? goal,
  required ({int id, String name, String emoji, int paise, DateTime? askOn})?
  wish,
}) {
  final safe = safeToSpend(
    left: left,
    setAside: setAsideOn(today),
    period: period,
    today: today,
  );
  final changes = <Map<String, Object?>>[];
  if (safe != null) {
    int? before = safe.setAside;
    for (var day = _next(today); day.isBefore(period.end); day = _next(day)) {
      final paise = setAsideOn(day);
      if (paise != before) {
        changes.add({'from': _date(day), 'set_aside_paise': paise});
      }
      before = paise;
    }
  }
  final due =
      [
        for (final b in bills)
          for (final month in {
            ...b.schedule.unpaidBefore(period.end),
            ?b.schedule.nextMonth,
          })
            (bill: b, month: month, on: b.schedule.dueIn(month)),
      ]..sort((a, b) {
        final byDay = a.on.compareTo(b.on);
        return byDay != 0 ? byDay : a.bill.id - b.bill.id;
      });
  // All of this period, for their sum, and the next ones to fill the widget.
  final inPeriod = due.where((d) => d.on.isBefore(period.end)).length;
  return {
    'period_end': _date(period.end),
    'safe_paise': safe?.safe,
    'set_aside_paise': safe?.setAside,
    'set_aside_changes': changes,
    'bills': [
      for (final d in due.take(max(inPeriod, _billsShown)))
        {
          'id': d.bill.id,
          'name': d.bill.name,
          'emoji': d.bill.emoji,
          'amount_paise': d.bill.paise,
          'due_on': _date(d.on),
          'due_month': d.month,
        },
    ],
    // More than one, as the next can begin before Paisa is opened again.
    'trips': [
      for (final t in trips)
        if (t.plan.phase(today) != EventPhase.ended)
          {
            'name': t.name,
            'emoji': t.emoji,
            'starts_on': _date(t.plan.start),
            'ends_on': _date(t.plan.end),
            'budget_paise': t.plan.budget,
            'left_paise': t.plan.left,
            // When it began, then at the end of each of its days.
            'left_by_day_paise': t.plan.leftByDay(t.plan.end),
          },
    ],
    'goal': goal == null
        ? null
        : {
            'name': goal.name,
            'emoji': goal.emoji,
            'saved_paise': goal.saved,
            'target_paise': goal.target,
          },
    'wish': wish == null
        ? null
        : {
            'id': wish.id,
            'name': wish.name,
            'emoji': wish.emoji,
            'price_paise': wish.paise,
            'ask_on': wish.askOn == null ? null : _date(wish.askOn!),
          },
  };
}

DateTime _next(DateTime day) => DateTime(day.year, day.month, day.day + 1);

/// '2027-01-28', a day wherever the phone is.
String _date(DateTime day) => dayOnly(day).toIso8601String().substring(0, 10);

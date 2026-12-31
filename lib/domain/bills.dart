import 'dart:math';

import '../core/month_key.dart';
import '../core/period.dart';

/// When a bill is due and what of it is settled (SPEC 5.29). Months are the
/// calendar months it is due in, as `YYYY-MM`.
class BillSchedule {
  const BillSchedule({
    required this.dueDay,
    required this.startsOn,
    this.instalments,
    this.settled = const {},
    this.isArchived = false,
  });

  final int dueDay;
  final DateTime startsOn;

  /// How many were still to pay when a loan was added; null for a plain bill.
  final int? instalments;

  /// Each month that is paid, or skipped when false.
  final Map<String, bool> settled;
  final bool isArchived;

  /// A skipped month does not lower it.
  int? get instalmentsLeft => instalments == null
      ? null
      : max(0, instalments! - settled.values.where((paid) => paid).length);

  bool get isFinished => instalmentsLeft == 0;

  /// The last day in a month without that day.
  DateTime dueIn(String month) => Period.dayIn(month, dueDay);

  /// The first one due is on or after the day it starts.
  String get firstMonth {
    final month = MonthKey.of(startsOn);
    return dueIn(month).isBefore(_day(startsOn))
        ? MonthKey.shift(month, 1)
        : month;
  }

  /// Oldest first, and without end for a bill that is not a loan.
  Iterable<String> get _unpaid sync* {
    if (isArchived) return;
    var left = instalmentsLeft;
    for (var month = firstMonth; ; month = MonthKey.shift(month, 1)) {
      if (left == 0) return;
      if (settled.containsKey(month)) continue;
      if (left != null) left--;
      yield month;
    }
  }

  String? get nextMonth => _unpaid.firstOrNull;

  /// Overdue ones too. One due on [end] itself is left to the next period.
  List<String> unpaidBefore(DateTime end) => [
    ..._unpaid.takeWhile((month) => dueIn(month).isBefore(end)),
  ];

  /// Whether [month] is one the bill has, and nothing has settled it.
  bool isUnpaid(String month) {
    final due = dueIn(month);
    return unpaidBefore(DateTime(due.year, due.month, due.day + 1))
        .contains(month);
  }

  /// From 10 days before that due day to the day before the next one.
  bool covers(String month, DateTime at) {
    final day = _day(at);
    final due = dueIn(month);
    return !day.isBefore(DateTime(due.year, due.month, due.day - 10)) &&
        day.isBefore(dueIn(MonthKey.shift(month, 1)));
  }

  /// The month a payment made at [at] is for, the oldest unpaid one if two fit.
  String? monthFor(DateTime at) =>
      unpaidBefore(DateTime(at.year, at.month, at.day + 11))
          .where((month) => covers(month, at))
          .firstOrNull;

  /// What [startsOn] becomes when only the due day changes. Once the bill has
  /// begun, its first month stays, or an old month would turn up unpaid.
  DateTime startForDay(DateTime today) =>
      settled.isEmpty && dueIn(firstMonth).isAfter(_day(today))
      ? startsOn
      : MonthKey.start(firstMonth);
}

DateTime _day(DateTime at) => DateTime(at.year, at.month, at.day);

// Accents and vowel signs are part of a word; the mark that makes a character an
// emoji is not.
final _punctuation = RegExp(
  r'[^\p{L}\p{M}\p{N}]|[\uFE00-\uFE0F\u20E3]',
  unicode: true,
);

/// A name without case, spaces or punctuation, to compare it by.
String plainName(String? name) =>
    (name ?? '').toLowerCase().replaceAll(_punctuation, '');

/// Compared without case or punctuation; an unknown payee is nobody's.
bool samePayee(String? a, String? b) =>
    plainName(a).isNotEmpty && plainName(a) == plainName(b);

/// How sure it is that a bank message pays a bill.
enum BillFit { yes, ask, no }

/// SPEC 5.29: payee and amount both, or the user is asked. A bill whose amount
/// varies takes any amount, but only from its own payee.
BillFit billFit({
  required bool byPayee,
  required bool sameAmount,
  required bool varies,
}) => byPayee && (sameAmount || varies)
    ? BillFit.yes
    : sameAmount
    ? BillFit.ask
    : BillFit.no;

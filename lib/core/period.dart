import 'dart:math';

import 'month_key.dart';

/// The dates a month key stands for (SPEC 5.11). A null [salaryDay] means
/// calendar months, and so does 1: the period then ends in the month it starts.
class Period {
  const Period._(this.key, this.start, this.end);

  final String key;

  /// Local midnight of the first day.
  final DateTime start;

  /// Local midnight after the last day, so exclusive.
  final DateTime end;

  static Period forMonthKey(String key, int? salaryDay) {
    if (salaryDay == null || salaryDay == 1) {
      return Period._(
        key,
        MonthKey.start(key),
        MonthKey.start(MonthKey.shift(key, 1)),
      );
    }
    return Period._(
      key,
      dayIn(MonthKey.shift(key, -1), salaryDay),
      dayIn(key, salaryDay),
    );
  }

  static Period containing(DateTime date, int? salaryDay) {
    final key = MonthKey.of(date);
    if (salaryDay == null || salaryDay == 1) {
      return forMonthKey(key, salaryDay);
    }
    // Labelled by the month it ends in, so from the salary day on it is the next.
    final startedHere = !date.isBefore(dayIn(key, salaryDay));
    return forMonthKey(startedHere ? MonthKey.shift(key, 1) : key, salaryDay);
  }

  /// 1 on its first day.
  int dayNumber(DateTime at) => _daysTo(at) + 1;

  /// In days.
  int get length => _daysTo(end);

  // In UTC, where every day has 24 hours.
  int _daysTo(DateTime at) => DateTime.utc(
    at.year,
    at.month,
    at.day,
  ).difference(DateTime.utc(start.year, start.month, start.day)).inDays;

  bool contains(DateTime at) => !at.isBefore(start) && at.isBefore(end);

  /// '28 Oct – 27 Nov'.
  String get rangeLabel {
    final last = end.subtract(const Duration(hours: 12));
    return '${shortDate(start)} – ${shortDate(last)}';
  }

  /// '28 Oct'.
  static String shortDate(DateTime date) =>
      '${date.day} ${MonthKey.label(MonthKey.of(date)).substring(0, 3)}';

  /// That day in the month, or its last day if the month is shorter.
  static DateTime dayIn(String key, int day) {
    final first = MonthKey.start(key);
    final length = DateTime(first.year, first.month + 1, 0).day;
    return DateTime(first.year, first.month, min(day, length));
  }
}

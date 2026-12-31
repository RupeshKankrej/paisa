import '../core/period.dart';

/// What is left this month after what is already promised (SPEC 5.29).
class SafeToSpend {
  const SafeToSpend({
    required this.left,
    required this.setAside,
    required this.days,
  });

  final int left;
  final int setAside;

  /// From today to the period's last day, today included.
  final int days;

  int get safe => left - setAside;

  /// Rounded down to a whole rupee; null when short.
  int? get aDay => safe < 0 ? null : safe ~/ (days * 100) * 100;
}

/// Null for any period but the current one, without a salary ([left] is null),
/// and with nothing planned ([setAside] is null).
SafeToSpend? safeToSpend({
  required int? left,
  required int? setAside,
  required Period period,
  required DateTime today,
}) {
  if (left == null ||
      setAside == null ||
      today.isBefore(period.start) ||
      !today.isBefore(period.end)) {
    return null;
  }
  // In UTC, where every day has 24 hours.
  DateTime day(DateTime d) => DateTime.utc(d.year, d.month, d.day);
  return SafeToSpend(
    left: left,
    setAside: setAside,
    days: day(period.end).difference(day(today)).inDays,
  );
}

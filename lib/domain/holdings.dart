import 'models.dart';

/// One entry of a holding. [units] is in ten-thousandths, as funds use up to
/// four decimals; [paise] is what was paid or received in all.
typedef TradeEntry = ({TradeType type, DateTime at, int units, int paise});

/// The opening entry holds everything up to and including its moment, as a
/// balance point does (SPEC 5.21, 5.22): a purchase or sale dated then or
/// before is already in it.
bool isInOpening(DateTime at, DateTime? opening) =>
    opening != null && !at.isAfter(opening);

/// What a holding's entries come to (SPEC 5.22): the units held and what was
/// paid for them, at average cost.
class Position {
  factory Position(Iterable<TradeEntry> entries) {
    final opening = entries
        .where((e) => e.type == TradeType.opening)
        .firstOrNull;
    final counted =
        [
          for (final (i, e) in entries.indexed)
            if (e.type != TradeType.opening && !isInOpening(e.at, opening?.at))
              (index: i, entry: e),
        ]..sort((a, b) {
          final byTime = a.entry.at.compareTo(b.entry.at);
          if (byTime != 0) return byTime;
          // Bought and sold at one moment: the units have to be there first.
          final byType = a.entry.type.index.compareTo(b.entry.type.index);
          return byType != 0 ? byType : a.index.compareTo(b.index);
        });
    var units = opening?.units ?? 0;
    // A fraction, so that many small sales cannot each round a little away.
    var cost = BigInt.from(opening?.paise ?? 0);
    var per = BigInt.one;
    String? problem;
    for (final (index: _, entry: e) in counted) {
      if (e.units <= 0) {
        problem ??= 'A purchase or sale here has no units of its own.';
        continue;
      }
      if (e.type == TradeType.buy) {
        units += e.units;
        cost += BigInt.from(e.paise) * per;
      } else if (e.units > units) {
        problem ??= 'More units would be sold than were held at that time.';
      } else {
        cost *= BigInt.from(units - e.units);
        per *= BigInt.from(units);
        units -= e.units;
        final common = cost.gcd(per);
        cost ~/= common;
        per ~/= common;
      }
    }
    return Position._(units, _divide(cost, per), problem);
  }

  const Position._(this.units, this.invested, this.problem);

  /// Held now, in ten-thousandths.
  final int units;

  /// What the units still held cost, in paise.
  final int invested;

  /// Why these entries cannot be right, null when they can.
  final String? problem;

  /// In paise, at a price in ten-thousandths of a rupee. Null without a price,
  /// as a value is never guessed; nothing held is worth nothing.
  int? value(int? price) => units == 0
      ? 0
      : price == null
      ? null
      : _divide(BigInt.from(units) * BigInt.from(price), _toPaise);

  // Ten-thousandths twice, less the hundred paise in a rupee.
  static final _toPaise = BigInt.from(1000000);
}

/// [gain] on [invested] in hundredths of a percent, null when nothing was paid.
int? gainPercent(int gain, int invested) => invested == 0
    ? null
    : _divide(BigInt.from(gain) * BigInt.from(10000), BigInt.from(invested));

/// What one unit came to, in ten-thousandths of a rupee.
int? perUnit(int paise, int units) => units == 0
    ? null
    : _divide(BigInt.from(paise) * Position._toPaise, BigInt.from(units));

/// To the nearest whole, halves away from zero.
int _divide(BigInt a, BigInt b) {
  final half = b ~/ BigInt.two;
  return ((a.isNegative ? a - half : a + half) ~/ b).toInt();
}

/// Several holdings together: those with units, and which of them have no
/// price and so are in none of the figures.
class HoldingsSum {
  HoldingsSum(
    Iterable<({String name, int units, int invested, int? value})> holdings,
  ) {
    for (final h in holdings) {
      if (h.units == 0) continue;
      count++;
      if (h.value case final worth?) {
        value = (value ?? 0) + worth;
        invested += h.invested;
      } else {
        unpriced.add(h.name);
      }
    }
  }

  var count = 0;

  /// Null when none has a price.
  int? value;

  /// Of the ones in [value].
  var invested = 0;
  final unpriced = <String>[];

  int? get gain => value == null ? null : value! - invested;
}

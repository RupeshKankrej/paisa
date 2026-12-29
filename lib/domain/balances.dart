import 'budget.dart';
import 'holdings.dart';
import 'models.dart';

/// An amount at a moment. As a move, money in is positive and money out
/// negative; as a point, it is the balance the account had then.
typedef Dated = ({DateTime at, int paise});

/// One line of an account's history. [index] is its place in the points or the
/// moves it was made from; [balance] is null before the first point.
typedef HistoryLine = ({bool isPoint, int index, int? balance});

/// Points and moves together, oldest first, with the balance after each
/// (SPEC 5.21). A point holds everything dated up to and including its moment,
/// so at the same moment the move comes first and the point wins. Of two points
/// at one moment the later in [points] wins.
List<HistoryLine> balanceHistory(List<Dated> points, List<Dated> moves) {
  final lines =
      [
        for (final (i, m) in moves.indexed)
          (at: m.at, isPoint: false, index: i),
        for (final (i, p) in points.indexed)
          (at: p.at, isPoint: true, index: i),
      ]..sort((a, b) {
        final byTime = a.at.compareTo(b.at);
        if (byTime != 0) return byTime;
        if (a.isPoint != b.isPoint) return a.isPoint ? 1 : -1;
        return a.index.compareTo(b.index);
      });
  int? balance;
  return [
    for (final (at: _, :isPoint, :index) in lines)
      (
        isPoint: isPoint,
        index: index,
        balance: balance = isPoint
            ? points[index].paise
            : balance == null
            ? null
            : balance + moves[index].paise,
      ),
  ];
}

/// The latest point plus every move after it, or null without a point: a
/// balance is never made up. No month or salary day comes into it.
int? balanceOf(List<Dated> points, List<Dated> moves) =>
    balanceHistory(points, moves).lastOrNull?.balance;

/// The newest balance the bank gave in a message, where it is not what
/// [points] and [moves] come to at that moment; null when there is nothing to
/// offer. A point set since then settles it.
({DateTime at, int stated, int? computed})? bankDifference(
  List<Dated> points,
  List<Dated> moves,
  List<Dated> stated,
) {
  if (stated.isEmpty) return null;
  final last = stated.reduce((a, b) => b.at.isBefore(a.at) ? a : b);
  if (points.any((p) => !p.at.isBefore(last.at))) return null;
  final computed = balanceOf(points, [
    for (final m in moves)
      if (!m.at.isAfter(last.at)) m,
  ]);
  return computed == last.paise
      ? null
      : (at: last.at, stated: last.paise, computed: computed);
}

/// What transfers or investments brought into an account and took out of it.
typedef MovedTotals = ({int into, int out});

MovedTotals addMoved(MovedTotals a, MovedTotals b) =>
    (into: a.into + b.into, out: a.out + b.out);

/// Salary less spending, less what was [moved] out, plus what was moved in;
/// null with no salary set.
int? leftThisMonth(int? salary, int spent, MovedTotals moved) =>
    salary == null ? null : salary - spent - moved.out + moved.into;

/// One account on the Accounts tab: [paise] is a savings account's balance or
/// what is left this month in a salary one, null where that is not known.
typedef AccountFigure = ({
  String name,
  AccountKind kind,
  bool isArchived,
  int? paise,
});

/// The combined total (SPEC 5.21), with each account and holding it leaves out
/// and why.
class CombinedTotal {
  CombinedTotal(Iterable<AccountFigure> accounts, {HoldingsSum? holdings})
    : investments = holdings?.value {
    for (final a in accounts) {
      final paise = a.paise;
      if (a.isArchived) {
        leftOut.add('${a.name} (archived)');
      } else if (paise == null) {
        leftOut.add(
          '${a.name} '
          '(${a.kind == AccountKind.savings ? 'no balance yet' : 'no salary set'})',
        );
      } else if (a.kind == AccountKind.savings) {
        savings = (savings ?? 0) + paise;
      } else {
        left = (left ?? 0) + paise;
      }
    }
    for (final name in holdings?.unpriced ?? const <String>[]) {
      leftOut.add('$name (no price yet)');
    }
  }

  /// Null when no account of that kind has a figure.
  int? savings;
  int? left;

  /// Null when no holding has a price.
  final int? investments;
  final leftOut = <String>[];

  int? get total => savings == null && left == null && investments == null
      ? null
      : sumPaise([?savings, ?left, ?investments]);
}

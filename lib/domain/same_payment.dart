import 'models.dart';

/// What a bank message says about a payment.
typedef Payment = ({
  TransactionType type,
  int paise,
  DateTime on,
  String last4,
  Bank bank,
  String? ref,
  bool isEmail,
});

enum SamePayment { yes, ask, no }

/// Whether two messages tell of one payment (SPEC 5.24).
///
/// The amount, direction and account must agree. With the same ref and date too
/// it is one, by whichever way they came. When a ref is missing, two messages
/// of one day that came by different ways may be one, which only the user can
/// say; by the same way they are two payments.
SamePayment samePayment(Payment a, Payment b) {
  if (a.type != b.type ||
      a.paise != b.paise ||
      a.last4 != b.last4 ||
      a.bank != b.bank) {
    return SamePayment.no;
  }
  final sameRef = a.ref != null && a.ref == b.ref;
  if (sameRef && a.on == b.on) return SamePayment.yes;
  if (a.isEmail == b.isEmail) return SamePayment.no;
  if (sameRef) {
    return a.on.difference(b.on).abs() <= const Duration(days: 2)
        ? SamePayment.ask
        : SamePayment.no;
  }
  return (a.ref == null || b.ref == null) && a.on == b.on
      ? SamePayment.ask
      : SamePayment.no;
}

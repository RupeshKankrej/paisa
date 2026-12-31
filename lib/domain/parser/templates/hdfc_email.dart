import '../../models.dart';
import '../template.dart';

/// UNCONFIRMED: none of these has been checked against a real email.
/// The wording is what another open-source project reads in 2026
/// (github.com/vinkamath/upi-ingestor), so it is matched to the letter: an email
/// that differs goes to Unparsed with its whole text.
///
/// To correct one, change its sentence here and its sample in
/// test/hdfc_email_test.dart. Unparsed messages are then read again by
/// themselves. Drop "UNCONFIRMED" from its line once a real email matches.
final hdfcEmailTemplates = [
  // UNCONFIRMED. UPI debit, 2026 wording.
  MessageTemplate(
    TransactionType.debit,
    r'\bRs\.'
    '$amountPattern'
    r' is debited from your account ending (?<last4>\d{4}) '
    r'towards VPA \S{1,100} \((?<party>[^()]{1,100})\) on (?<date>'
    '$datePattern'
    r')\. UPI transaction reference no\.: '
    '$upiRefPattern',
    isEmail: true,
  ),
  // UNCONFIRMED. UPI debit, older wording.
  MessageTemplate(
    TransactionType.debit,
    r'\bRs\.'
    '$amountPattern'
    r' has been debited from account \*{0,12}(?<last4>\d{4}) '
    r'to VPA (?<party>\S{1,60}@\S{1,60}(?: (?:(?!debited|credited).){1,100}?)?)'
    r' on (?<date>'
    '$datePattern'
    r')\. Your UPI transaction reference number is '
    '$upiRefPattern',
    isEmail: true,
  ),
  // UNCONFIRMED. UPI credit, 2026 wording.
  MessageTemplate(
    TransactionType.credit,
    r'\bRs\.'
    '$amountPattern'
    r' has been successfully credited to your HDFC Bank account ending in '
    r'(?<last4>\d{4})\. Transaction Details: a\. Date: (?<date>'
    '$datePattern'
    r') b\. Sender: (?<party>[^()]{1,100}) \(VPA: \S{1,100}\) '
    r'c\. UPI Reference No\.: '
    '$upiRefPattern',
    isEmail: true,
  ),
];

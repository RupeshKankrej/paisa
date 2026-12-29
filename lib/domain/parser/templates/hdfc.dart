import '../../models.dart';
import '../template.dart';

final hdfcTemplates = [
  MessageTemplate(
    TransactionType.debit,
    r'Sent Rs\.'
    '$amountPattern'
    r' From HDFC Bank A/C \*(?<last4>\d{4}) '
    r'To '
    '$partyPattern'
    r' On (?<date>'
    '$datePattern'
    r') Ref (?<ref>\d{1,30})',
  ),
  MessageTemplate(
    TransactionType.credit,
    r'INR '
    '$amountPattern'
    r' deposited in HDFC Bank A/c XX(?<last4>\d{4}) '
    r'on (?<date>'
    '$datePattern'
    r') for '
    '$partyPattern'
    r'\.Avl bal(?: INR (?<balance>[\d,]{1,20}(?:\.\d{1,2})?))?',
  ),
  MessageTemplate(
    TransactionType.credit,
    r'Rs\.'
    '$amountPattern'
    r' credited to HDFC Bank A/c XX(?<last4>\d{4}) '
    r'on (?<date>'
    '$datePattern'
    r') from (?:VPA )?'
    '$partyPattern'
    r' \(UPI\D{0,30}(?<ref>\d{1,30})\)',
  ),
];

import '../models.dart';

/// DD/MM/YY, DD-MMM-YY or DD-MM-YY (SPEC 5.1).
const datePattern = r'\d{2}[/-](?:\d{2}|[A-Z]{3})[/-]\d{2}';

/// Every part of a pattern has a limit, so that none can hang on a long email.
const amountPattern = r'(?<amount>[\d,]{1,20}\.?\d{0,4})';
const partyPattern = '(?<party>.{1,300}?)';
const upiRefPattern = r'(?<ref>\d{12})(?!\d)';

/// Named groups: amount, date, last4, party, and optionally ref and balance.
/// Patterns run on the message's words, so line breaks are single spaces.
class MessageTemplate {
  MessageTemplate(this.type, String pattern, {this.isEmail = false})
    : pattern = RegExp(pattern, caseSensitive: false);

  final TransactionType type;
  final RegExp pattern;

  /// Only an email is worded like this, however it reached Paisa.
  final bool isEmail;
}

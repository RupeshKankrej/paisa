import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../core/money.dart';
import '../models.dart';
import 'template.dart';
import 'templates/hdfc.dart';
import 'templates/hdfc_email.dart';

class ParsedMessage {
  const ParsedMessage({
    required this.type,
    required this.amountPaise,
    required this.date,
    required this.counterparty,
    required this.accountLast4,
    required this.refNo,
    this.balancePaise,
    this.isEmail = false,
  });

  final TransactionType type;
  final int amountPaise;
  final DateTime date;
  final String counterparty;
  final String accountLast4;
  final String? refNo;

  /// What the bank says the account holds after this, where it says so.
  final int? balancePaise;

  /// See [MessageTemplate.isEmail].
  final bool isEmail;
}

String normaliseMessage(String text) =>
    text.trim().replaceAll(RegExp(r'\s+'), ' ');

/// The longest text that is read. The inbox keeps no more of a message either.
const maxMessageLength = 65536;

final _invisible = RegExp(
  '[\u00AD\u034F\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u2069\uFEFF]',
);
// Letters first, so that "<" in plain text stays. Neither can run long: each
// try ends at the next "<" or ">".
final _inlineTag = RegExp(
  r'</?(?:a|b|em|font|i|span|strong|u)(?:\s[^<>]*)?>',
  caseSensitive: false,
);
final _tag = RegExp(
  r'<!--[^<>]*-->|<[/!]?[a-z][^<>]*>|<!--|-->',
  caseSensitive: false,
);
final _entity = RegExp(
  r'&(?:#(\d{1,7})|#x([0-9a-f]{1,6})|([a-z]{2,6}));',
  caseSensitive: false,
);
const _entities = {
  'nbsp': ' ',
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'zwnj': '',
  'shy': '',
};

/// The words of a message, as one line: an email can bring tags, entities and
/// invisible characters (SPEC 5.24). Not for [fingerprintOf], which must stay
/// what it was for messages already logged.
String messageWords(String text) {
  if (text.length > maxMessageLength) {
    // Between words, as half a reference number would pass for a whole one.
    final end = text.lastIndexOf(RegExp(r'\s'), maxMessageLength);
    text = end < 0 ? '' : text.substring(0, end);
  }
  final words = text
      .replaceAll(_inlineTag, '')
      .replaceAll(_tag, ' ')
      .replaceAllMapped(_entity, (m) {
        final code =
            int.tryParse(m[1] ?? '') ?? int.tryParse(m[2] ?? '', radix: 16);
        return code == null
            ? _entities[m[3]?.toLowerCase()] ?? m[0]!
            : code <= 0x10FFFF
            ? String.fromCharCode(code)
            : '';
      })
      .replaceAll(_invisible, '');
  return normaliseMessage(words);
}

String fingerprintOf(String normalised) =>
    sha256.convert(utf8.encode(normalised)).toString();

List<MessageTemplate> _templatesFor(Bank bank) => switch (bank) {
  Bank.hdfc => [...hdfcTemplates, ...hdfcEmailTemplates],
};

/// Changes when a format is added or altered, so that messages which matched
/// none are read again (SPEC 5.24).
String get formatsVersion => fingerprintOf(
  [
    for (final bank in Bank.values)
      for (final t in _templatesFor(bank))
        '${bank.name} ${t.type.name} ${t.pattern.pattern}',
  ].join('\n'),
);

/// First template that matches wins. A match with an impossible amount or date
/// returns null, so the message surfaces as failed instead of a wrong expense.
ParsedMessage? parseMessage(String message, Bank bank) {
  final words = messageWords(message);
  for (final template in _templatesFor(bank)) {
    final match = template.pattern.firstMatch(words);
    if (match == null) continue;
    // Two payments in one email: reading only the first would lose the other.
    if (template.isEmail &&
        template.pattern.allMatches(words).any((m) => m[0] != match[0])) {
      return null;
    }
    final amount = Money.tryParse(match.namedGroup('amount')!);
    final date = parseMessageDate(match.namedGroup('date')!);
    if (amount == null || date == null) return null;
    String? optional(String group) =>
        match.groupNames.contains(group) ? match.namedGroup(group) : null;
    return ParsedMessage(
      type: template.type,
      amountPaise: amount,
      date: date,
      counterparty: match.namedGroup('party')!.trim(),
      accountLast4: match.namedGroup('last4')!,
      refNo: optional('ref'),
      balancePaise: Money.tryParse(optional('balance') ?? ''),
      isEmail: template.isEmail,
    );
  }
  return null;
}

final _dateParts = RegExp(r'^(\d{2})[/-](\d{2}|[A-Za-z]{3})[/-](\d{2})$');
const _months = [
  'JAN',
  'FEB',
  'MAR',
  'APR',
  'MAY',
  'JUN',
  'JUL',
  'AUG',
  'SEP',
  'OCT',
  'NOV',
  'DEC',
];

/// Null when the date does not exist, such as 31/02/26.
DateTime? parseMessageDate(String text) {
  final match = _dateParts.firstMatch(text);
  if (match == null) return null;
  final day = int.parse(match[1]!);
  final month =
      int.tryParse(match[2]!) ?? _months.indexOf(match[2]!.toUpperCase()) + 1;
  final date = DateTime(2000 + int.parse(match[3]!), month, day);
  return date.month == month && date.day == day ? date : null;
}

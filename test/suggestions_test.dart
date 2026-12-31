import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/domain/suggestions.dart';

void main() {
  const debit = TransactionType.debit, credit = TransactionType.credit;

  test('titles match without case, spaces or punctuation', () {
    final s = CategorySuggestions([
      (type: debit, title: 'Sample Cafe', category: 1),
      (type: debit, title: "D'Souza & Sons", category: 2),
    ]);
    for (final name in ['sample cafe', 'SAMPLE-CAFE.', ' SampleCafe ']) {
      expect(s.categoryFor(debit, name: name), 1, reason: name);
    }
    expect(s.categoryFor(debit, name: 'dsouza sons'), 2);
    expect(s.categoryFor(debit, name: 'Sample Cafes'), isNull);
    expect(s.categoryFor(debit, name: 'Sample'), isNull);
  });

  test('the newest use wins, within one type', () {
    final s = CategorySuggestions([
      (type: debit, title: 'Sample Mart', category: 3),
      (type: credit, title: 'sample mart', category: 9),
      (type: debit, title: 'Sample mart', category: 1),
    ]);
    expect(s.categoryFor(debit, name: 'Sample Mart'), 3);
    expect(s.categoryFor(credit, name: 'Sample Mart'), 9);
  });

  test('the name comes before the note, as in the title', () {
    final s = CategorySuggestions([
      (type: debit, title: 'Lunch', category: 1),
      (type: debit, title: 'SAMPLE STORES', category: 2),
    ]);
    expect(s.categoryFor(debit, note: 'Sample Stores\nmore'), 2);
    expect(s.categoryFor(debit, name: ' ', note: 'Sample Stores'), 2);
    expect(s.categoryFor(debit, name: 'Lunch', note: 'Sample Stores'), 1);
    expect(s.categoryFor(debit, name: 'Else', note: 'Sample Stores'), isNull);
  });

  test('nothing to go by suggests nothing', () {
    final s = CategorySuggestions([
      (type: debit, title: 'Expense', category: 1),
      (type: debit, title: '☕️', category: 2),
    ]);
    expect(s.categoryFor(debit), isNull);
    expect(s.categoryFor(debit, name: ' ', note: ''), isNull);
    expect(s.categoryFor(debit, name: '--'), isNull);
    expect(s.categoryFor(debit, name: '✈️'), isNull);
  });

  test('vowel signs tell words apart', () {
    final s = CategorySuggestions([(type: debit, title: 'दूध', category: 1)]);
    expect(s.categoryFor(debit, name: 'दूध'), 1);
    expect(s.categoryFor(debit, name: 'दध'), isNull);
  });
}

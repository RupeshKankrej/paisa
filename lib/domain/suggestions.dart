import 'bills.dart' show plainName;
import 'models.dart';
import 'row_title.dart';

/// The category last used for each title (SPEC 5.34).
class CategorySuggestions {
  /// [used] comes newest first, each with its row's title.
  CategorySuggestions(
    Iterable<({TransactionType type, String title, int category})> used,
  ) {
    for (final u in used) {
      _last.putIfAbsent((u.type, plainName(u.title)), () => u.category);
    }
  }

  final _last = <(TransactionType, String), int>{};

  /// Null for a row without a name or a note, as its title is only "Expense".
  int? categoryFor(TransactionType type, {String? name, String? note}) {
    if ('${name ?? ''}${note ?? ''}'.trim().isEmpty) return null;
    final title = plainName(rowTitle(name: name, note: note, type: type));
    return title.isEmpty ? null : _last[(type, title)];
  }
}

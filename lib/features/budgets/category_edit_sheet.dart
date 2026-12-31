import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../domain/categories.dart';
import '../../domain/models.dart';
import '../../app/glass.dart';

// shortcut: iOS only, until Android needs its own emoji input (SPEC section 7).
const _emojiInput = MethodChannel('paisa/emoji');

Future<void> _emojiCall(String method) async {
  try {
    await _emojiInput.invokeMethod<void>(method);
  } on MissingPluginException {
    // No native side on this platform: the default emoji stays.
  }
}

/// The delete confirmation (reference 25, SPEC 5.14). True means delete.
Future<bool> confirmDeleteCategory(
  BuildContext context,
  AppDatabase db,
  Category category,
) async {
  final count = await db.countCategoryTransactions(category.id);
  if (!context.mounted) return false;
  final confirmed = await showAppSheet<bool>(
    context,
    useSafeArea: true,
    // Scrolls at large text sizes, so Cancel is never off the screen.
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            const Icon(Icons.delete_outline, size: 40),
            const Text(
              'Are you sure you want to delete this category?',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            Text(
              deleteCategoryMessage(count),
              textAlign: TextAlign.center,
              style: Theme.of(sheet).textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.delete,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(52),
              ),
              onPressed: () => Navigator.of(sheet).pop(true),
              child: const Text('Delete category'),
            ),
            SecondaryButton(
              label: 'Cancel',
              onPressed: () => Navigator.of(sheet).pop(false),
            ),
          ],
        ),
      ),
    ),
  );
  return confirmed ?? false;
}

class SecondaryButton extends StatelessWidget {
  const SecondaryButton({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
    style: FilledButton.styleFrom(
      backgroundColor: context.palette.surfaceRaised,
      foregroundColor: context.palette.textPrimary,
      minimumSize: const Size.fromHeight(52),
    ),
    onPressed: onPressed,
    child: Text(label),
  );
}

/// The name, emoji and colour of a category, an account or a bill, and the native emoji
/// keyboard behind them.
mixin LookFields<T extends StatefulWidget> on State<T> {
  final name = TextEditingController();
  late String emoji;
  late int color;
  var showPalette = false;

  @override
  void initState() {
    super.initState();
    _emojiInput.setMethodCallHandler((call) async {
      final typed = lastEmoji(call.arguments as String);
      if (call.method == 'typed' && typed != null && mounted) {
        setState(() => emoji = typed);
      }
    });
  }

  @override
  void dispose() {
    _emojiInput.setMethodCallHandler(null);
    _emojiCall('close');
    name.dispose();
    super.dispose();
  }

  void _openEmojiKeyboard() {
    FocusScope.of(context).unfocus();
    setState(() => showPalette = false);
    _emojiCall('open');
  }

  /// For any other text field on the sheet, or two keyboards compete.
  void closeEmojiKeyboard() => _emojiCall('close');

  Widget lookRow({
    required String hint,
    required bool autofocus,
    required bool taken,
    bool withColour = true,
  }) {
    final fieldShape = BoxDecoration(
      color: context.palette.surfaceRaised,
      borderRadius: BorderRadius.circular(AppRadii.chip),
    );
    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: TextField(
            key: const Key('category-name'),
            controller: name,
            autofocus: autofocus,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              hintText: hint,
              filled: true,
              fillColor: context.palette.surfaceRaised,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppRadii.chip),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppRadii.chip),
                borderSide: BorderSide(
                  color: context.palette.textPrimary,
                  width: 2,
                ),
              ),
              errorText: taken ? 'Already exists' : null,
            ),
            onTap: () {
              _emojiCall('close');
              setState(() => showPalette = false);
            },
            onChanged: (_) => setState(() {}),
          ),
        ),
        Semantics(
          button: true,
          label: 'Emoji',
          child: InkWell(
            key: const Key('category-emoji'),
            borderRadius: BorderRadius.circular(AppRadii.chip),
            onTap: _openEmojiKeyboard,
            child: Container(
              width: 56,
              height: 56,
              alignment: Alignment.center,
              decoration: fieldShape,
              child: Text(
                emoji,
                semanticsLabel: '',
                style: const TextStyle(fontSize: 24),
              ),
            ),
          ),
        ),
        if (withColour)
          Semantics(
            button: true,
            label: 'Colour',
            child: InkWell(
              key: const Key('category-colour'),
              borderRadius: BorderRadius.circular(AppRadii.chip),
              onTap: () {
                FocusScope.of(context).unfocus();
                _emojiCall('close');
                setState(() => showPalette = !showPalette);
              },
              child: Container(
                width: 56,
                height: 56,
                alignment: Alignment.center,
                decoration: fieldShape,
                child: CircleAvatar(radius: 14, backgroundColor: Color(color)),
              ),
            ),
          ),
      ],
    );
  }

  Widget swatches() => GridView.count(
    shrinkWrap: true,
    physics: const NeverScrollableScrollPhysics(),
    crossAxisCount: 7,
    mainAxisSpacing: 8,
    crossAxisSpacing: 5, // 44-point swatches on a small iPhone
    children: [
      for (final (i, swatch) in categoryPalette.indexed)
        Semantics(
          button: true,
          selected: swatch == color,
          label: 'Colour ${i + 1}',
          child: InkWell(
            key: Key('swatch-$i'),
            customBorder: const CircleBorder(),
            onTap: () => setState(() => color = swatch),
            child: Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Color(swatch),
                border: swatch == color
                    ? Border.all(color: context.palette.textPrimary, width: 3)
                    : null,
              ),
            ),
          ),
        ),
    ],
  );
}

/// New category, or edit when [existing] is set (SPEC 5.14). Returns the
/// category when one was added.
Future<Category?> showCategoryEditSheet(
  BuildContext context, {
  required CategoryType type,
  Category? existing,
}) => showAppSheet<Category>(
  context,
  builder: (_) => _CategoryEditSheet(type, existing),
);

class _CategoryEditSheet extends ConsumerStatefulWidget {
  const _CategoryEditSheet(this.type, this.existing);

  final CategoryType type;
  final Category? existing;

  @override
  ConsumerState<_CategoryEditSheet> createState() => _CategoryEditSheetState();
}

class _CategoryEditSheetState extends ConsumerState<_CategoryEditSheet>
    with LookFields {
  var _saving = false; // a second tap during the pop would close the page below

  @override
  void initState() {
    super.initState();
    name.text = widget.existing?.name ?? '';
    emoji = widget.existing?.emoji ?? defaultCategoryEmoji;
    color = widget.existing?.color ?? defaultCategoryColor;
  }

  bool get _taken {
    final all = ref.watch(categoriesProvider).value ?? const <Category>[];
    return nameTaken([
      for (final c in all)
        if (c.type == widget.type && c.id != widget.existing?.id) c.name,
    ], name.text);
  }

  Future<void> _save() async {
    HapticFeedback.mediumImpact();
    setState(() => _saving = true);
    final db = ref.read(databaseProvider);
    final existing = widget.existing;
    if (existing != null) {
      await db.updateCategory(
        existing.id,
        name: name.text,
        emoji: emoji,
        color: color,
      );
      if (mounted) Navigator.of(context).pop();
      return;
    }
    final added = await db.addCategory(
      name: name.text,
      type: widget.type,
      emoji: emoji,
      color: color,
    );
    if (mounted) Navigator.of(context).pop(added);
  }

  // Archiving is out of SPEC 5.14, but a category archived earlier needs a way back.
  Future<void> _unarchive(Category category) async {
    await ref.read(databaseProvider).setCategoryArchived(category.id, false);
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _delete(Category category) async {
    FocusScope.of(context).unfocus();
    _emojiCall('close');
    final db = ref.read(databaseProvider);
    if (!await confirmDeleteCategory(context, db, category)) return;
    await db.deleteCategory(category.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final typeName = widget.type == CategoryType.expense ? 'expense' : 'income';
    final taken = _taken;
    final canSave = name.text.trim().isNotEmpty && !taken && !_saving;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          MediaQuery.viewInsetsOf(context).bottom + 16,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [
              Text(
                existing == null
                    ? 'New $typeName category'
                    : widget.type == CategoryType.expense
                    ? 'Expense category'
                    : 'Income category',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              lookRow(
                hint: 'Category name',
                autofocus: existing == null,
                taken: taken,
              ),
              Row(
                spacing: 8,
                children: [
                  if (existing != null)
                    Expanded(
                      child: SecondaryButton(
                        label: 'Delete',
                        onPressed: () => _delete(existing),
                      ),
                    ),
                  Expanded(
                    child: FilledButton(
                      onPressed: canSave ? _save : null,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                      ),
                      child: Text(existing == null ? 'Add' : 'Save'),
                    ),
                  ),
                ],
              ),
              if (showPalette) swatches(),
              if (existing != null && existing.isArchived)
                TextButton(
                  onPressed: () => _unarchive(existing),
                  child: const Text('Unarchive'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

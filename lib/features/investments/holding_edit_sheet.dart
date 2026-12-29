import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/glass.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/theme/tokens.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/categories.dart';
import '../../domain/models.dart';
import '../budgets/category_edit_sheet.dart';

/// What [showHoldingSheet] returns when Delete was pressed; ids start at 1.
const deletedHolding = 0;

/// Adds a stock or fund, or edits [existing] (SPEC 5.22). Returns its id,
/// [deletedHolding] for the caller to delete it, or null when dismissed.
Future<int?> showHoldingSheet(
  BuildContext context, {
  HoldingFigures? existing,
  HoldingKind kind = HoldingKind.fund,
}) => showAppSheet<int>(
  context,
  useSafeArea: true,
  builder: (_) => _HoldingSheet(existing, kind),
);

class _HoldingSheet extends ConsumerStatefulWidget {
  const _HoldingSheet(this.existing, this.kind);

  final HoldingFigures? existing;
  final HoldingKind kind;

  @override
  ConsumerState<_HoldingSheet> createState() => _HoldingSheetState();
}

class _HoldingSheetState extends ConsumerState<_HoldingSheet> {
  late final _name = TextEditingController(text: widget.existing?.holding.name);
  // A linked fund's code is no use to a stock.
  late final _code = TextEditingController(
    text: widget.existing?.holding.codeName == null
        ? widget.existing?.holding.code
        : null,
  );
  final _units = TextEditingController();
  final _invested = TextEditingController();
  final _price = TextEditingController();
  late var _kind = widget.existing?.holding.kind ?? widget.kind;
  var _busy = false; // a second tap during the pop would close the page below

  @override
  void dispose() {
    for (final c in [_name, _code, _units, _invested, _price]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    HapticFeedback.mediumImpact();
    final db = ref.read(databaseProvider);
    final code = _code.text.trim();
    final existing = widget.existing?.holding;
    final int id;
    if (existing == null) {
      id = await db.addHolding(
        name: _name.text,
        kind: _kind,
        code: _kind == HoldingKind.fund || code.isEmpty ? null : code,
        units: Money.tryParseUnits(_units.text) ?? 0,
        invested: Money.tryParse(_invested.text) ?? 0,
        price: Money.tryParseUnits(_price.text),
      );
    } else {
      id = existing.id;
      await db.updateHolding(
        id,
        name: _name.text,
        kind: _kind,
        code: _kind == HoldingKind.fund
            ? existing.code
            : code.isEmpty
            ? null
            : code,
      );
    }
    if (mounted) Navigator.of(context).pop(id);
  }

  /// Asks only when an account's figures would change with it.
  Future<void> _delete(HoldingFigures h) async {
    final linked = h.trades.where((t) => t.accountId != null).length;
    if (linked > 0) {
      final sure = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Delete ${h.holding.name}?'),
          content: Text(
            '${linked == 1 ? 'One purchase or sale' : '$linked purchases and sales'} '
            'made with an account ${linked == 1 ? 'goes' : 'go'} with it, so '
            'that account goes back to what it was without '
            '${linked == 1 ? 'it' : 'them'}.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
      if (sure != true || !mounted) return;
    }
    setState(() => _busy = true);
    Navigator.of(context).pop(deletedHolding);
  }

  Widget _field(
    String key,
    TextEditingController controller,
    String hint, {
    String? prefix,
    String? helper,
    String? error,
    bool number = false,
  }) => TextField(
    key: Key('holding-$key'),
    controller: controller,
    keyboardType: number
        ? const TextInputType.numberWithOptions(decimal: true)
        : null,
    textCapitalization: number
        ? TextCapitalization.none
        : TextCapitalization.words,
    inputFormatters: [
      if (number) FilteringTextInputFormatter.allow(RegExp(r'[\d.,]')),
    ],
    decoration: InputDecoration(
      labelText: hint,
      prefixText: prefix,
      helperText: helper,
      helperMaxLines: 3,
      errorText: error,
      errorMaxLines: 2,
      filled: true,
      fillColor: context.palette.surfaceRaised,
      // Not an outline, whose label would sit across the edge.
      border: UnderlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.chip),
        borderSide: BorderSide.none,
      ),
    ),
    onChanged: (_) => setState(() {}),
  );

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final taken = nameTaken([
      for (final h in ref.watch(holdingsProvider) ?? const <HoldingFigures>[])
        if (h.holding.id != existing?.holding.id) h.holding.name,
    ], _name.text);
    final (units, invested, price) = (
      _units.text.trim(),
      _invested.text.trim(),
      _price.text.trim(),
    );
    const unreadable = 'Digits and at most four decimals';
    final unitsError = units.isEmpty
        ? (invested.isEmpty ? null : 'Enter the units this bought')
        : switch (Money.tryParseUnits(units)) {
            null => unreadable,
            0 => 'Leave this blank if you hold none yet',
            _ => null,
          };
    final investedError = invested.isEmpty
        ? (units.isEmpty ? null : 'Enter what they cost, or 0')
        : Money.tryParse(invested) == null
        ? 'Digits and at most two decimals'
        : null;
    final priceError = price.isEmpty
        ? null
        : switch (Money.tryParseUnits(price)) {
            null => unreadable,
            0 => 'Leave this blank if you do not know it',
            _ => null,
          };
    final canSave =
        _name.text.trim().isNotEmpty &&
        !taken &&
        unitsError == null &&
        investedError == null &&
        priceError == null &&
        !_busy;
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
            spacing: 12,
            children: [
              Text(
                existing == null ? 'Add investment' : 'Edit investment',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              for (final (kind, label, detail) in const [
                (
                  HoldingKind.fund,
                  'Mutual fund',
                  'One unit is priced at its NAV.',
                ),
                (HoldingKind.stock, 'Stock', 'One unit is one share.'),
              ])
                ChoiceTile(
                  label: label,
                  detail: detail,
                  selected: kind == _kind,
                  onTap: () => setState(() => _kind = kind),
                ),
              _field(
                'name',
                _name,
                'Name',
                error: taken ? 'Already exists' : null,
              ),
              if (existing == null) ...[
                _field(
                  'units',
                  _units,
                  'Units you hold',
                  number: true,
                  error: unitsError,
                  helper:
                      'All of them today, without each old purchase. Blank if '
                      'you are only starting.',
                ),
                _field(
                  'invested',
                  _invested,
                  'What you paid for them in all',
                  number: true,
                  prefix: '₹',
                  error: investedError,
                  helper: 'No account changes.',
                ),
                _field(
                  'price',
                  _price,
                  "Today's price of a unit",
                  number: true,
                  prefix: '₹',
                  error: priceError,
                  helper:
                      'Without one, this is not counted in your total balance.',
                ),
              ],
              // A fund's is set by linking it, on its own page (SPEC 5.23).
              if (_kind == HoldingKind.stock)
                _field(
                  'code',
                  _code,
                  'Stock symbol (optional)',
                  helper: 'Only a note. Stock prices are typed in.',
                ),
              Row(
                spacing: 8,
                children: [
                  if (existing != null)
                    Expanded(
                      child: SecondaryButton(
                        label: 'Delete',
                        onPressed: () {
                          if (!_busy) _delete(existing);
                        },
                      ),
                    ),
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                      ),
                      onPressed: canSave ? _save : null,
                      child: Text(existing == null ? 'Add' : 'Save'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

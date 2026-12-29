import 'package:flutter/material.dart';

import '../core/money.dart';
import '../core/theme/tokens.dart';
import 'shell_widgets.dart';

import 'package:flutter/services.dart';

/// The hero amount as typed, with a backspace that clears all on a long press.
class KeypadAmount extends StatelessWidget {
  const KeypadAmount(this.amount, {super.key, required this.onChanged});

  final String amount;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const SizedBox(width: 48), // balances the backspace
      Expanded(
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              Money.keypadDisplay(amount),
              key: const Key('sheet-amount'),
              style: Theme.of(context).textTheme.displayLarge,
            ),
          ),
        ),
      ),
      Backspace(amount, onChanged: onChanged),
    ],
  );
}

/// Takes the last key off [amount], or all of it on a long press.
class Backspace extends StatelessWidget {
  const Backspace(this.amount, {super.key, required this.onChanged});

  final String amount;
  final ValueChanged<String> onChanged;

  // One node, or VoiceOver finds a button with no name inside a named box.
  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: GestureDetector(
      onLongPress: () => onChanged(''),
      // A tooltip's own long press would win the gesture and block the clear.
      child: Tooltip(
        message: 'Backspace',
        excludeFromSemantics: true,
        triggerMode: TooltipTriggerMode.manual,
        child: IconButton(
          icon: const Icon(
            Icons.backspace_outlined,
            semanticLabel: 'Backspace',
          ),
          color: context.palette.textSecondary,
          onPressed: amount.isEmpty
              ? null
              : () => onChanged(amount.substring(0, amount.length - 1)),
        ),
      ),
    ),
  );
}

/// The 3x4 keypad with an arrow key to confirm. A null [onSubmit] disables it.
class AmountKeypad extends StatelessWidget {
  const AmountKeypad({
    super.key,
    required this.onKey,
    required this.onSubmit,
    this.compact = false,
  });

  final ValueChanged<String> onKey;
  final VoidCallback? onSubmit;

  /// Shorter keys, for a small iPhone.
  final bool compact;

  static const _keyHeight = 60.0;
  static const _compactKeyHeight = 48.0;
  static const _gap = 8.0;

  /// Four rows of keys and the gaps between them.
  static const height = 4 * _keyHeight + 3 * _gap;
  static const compactHeight = 4 * _compactKeyHeight + 3 * _gap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final keyHeight = compact ? _compactKeyHeight : _keyHeight;
    Widget digit(String key) => _Key(
      key: Key('key-$key'),
      height: keyHeight,
      color: palette.surface,
      onTap: () => onKey(key),
      child: Text(
        key,
        semanticsLabel: key == '.' ? 'Decimal point' : null,
        // The keys do not grow, and the digits are already large.
        textScaler: chartTextScaler(context),
        style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w600),
      ),
    );
    return Column(
      spacing: _gap,
      children: [
        for (final row in const ['123', '456', '789'])
          Row(
            spacing: _gap,
            children: [
              for (final key in row.split('')) Expanded(child: digit(key)),
            ],
          ),
        Row(
          spacing: _gap,
          children: [
            Expanded(child: digit('.')),
            Expanded(child: digit('0')),
            Expanded(
              child: _Key(
                key: const Key('key-save'),
                height: keyHeight,
                color: onSubmit == null ? palette.surface : palette.accent,
                onTap: onSubmit == null
                    ? null
                    : () {
                        HapticFeedback.mediumImpact();
                        onSubmit!();
                      },
                child: Icon(
                  Icons.arrow_forward,
                  color: onSubmit == null ? palette.textSecondary : palette.bg,
                  semanticLabel: 'Save',
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({
    super.key,
    required this.onTap,
    required this.child,
    required this.color,
    required this.height,
  });

  final double height;
  final VoidCallback? onTap;
  final Widget child;
  final Color color;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: Material(
      color: color,
      borderRadius: BorderRadius.circular(AppRadii.chip),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: height,
          child: Center(child: child),
        ),
      ),
    ),
  );
}

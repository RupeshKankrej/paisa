import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/theme/tokens.dart';
import 'amount_keypad.dart';

/// A nearly full-height sheet with a title, scrolling [children] and the amount
/// keypad below them.
class KeypadSheet extends StatelessWidget {
  const KeypadSheet({
    super.key,
    required this.title,
    required this.children,
    required this.onKey,
    required this.onSubmit,
    this.onDelete,
  });

  final String title;
  final List<Widget> children;
  final ValueChanged<String> onKey;
  final VoidCallback? onSubmit;

  /// Adds a delete button, which closes the sheet first.
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final small = MediaQuery.sizeOf(context).height < 700; // iPhone SE
    // The keyboard only comes for a note. It slides over the keypad, and
    // whatever it covers above that is given back to the scroll view.
    final keyboard =
        MediaQuery.viewInsetsOf(context).bottom -
        MediaQuery.viewPaddingOf(context).bottom -
        (small ? AmountKeypad.compactHeight : AmountKeypad.height);
    return FractionallySizedBox(
      heightFactor: 0.97, // leaves a sliver of scrim to tap away on
      child: SafeArea(
        top: false,
        maintainBottomViewPadding: true,
        minimum: const EdgeInsets.only(bottom: 16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Row(
                spacing: 8,
                children: [
                  _RoundIcon(
                    Icons.close,
                    'Close',
                    () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (onDelete == null)
                    const SizedBox(width: 48) // balances the close button
                  else
                    _RoundIcon(Icons.delete_outline, 'Delete', () {
                      Navigator.of(context).pop();
                      onDelete!();
                    }),
                ],
              ),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: children,
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.only(bottom: math.max(0, keyboard)),
                child: AmountKeypad(
                  compact: small,
                  onKey: onKey,
                  onSubmit: onSubmit,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RoundIcon extends StatelessWidget {
  const _RoundIcon(this.icon, this.tooltip, this.onPressed);

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    style: IconButton.styleFrom(backgroundColor: context.palette.surface),
    icon: Icon(icon, color: context.palette.textSecondary),
    onPressed: onPressed,
  );
}

/// Formats and parses integer paise. All UI amounts go through this.
abstract final class Money {
  static final _amount = RegExp(r'^(\d[\d,]*)?(?:\.(\d*))?$');
  static final _lakhGroups = RegExp(r'(\d)(?=(\d\d)+\d$)');

  /// 12345600 -> ₹1,23,456.00 (Indian grouping).
  static String format(int paise) {
    final abs = paise.abs();
    final grouped = _group((abs ~/ 100).toString());
    final fraction = (abs % 100).toString().padLeft(2, '0');
    return '${paise < 0 ? '-' : ''}₹$grouped.$fraction';
  }

  /// Like [format], without paise when there are none: ₹54, but ₹54.50. Nothing
  /// is rounded, so a row never shows less than it is.
  static String short(int paise) =>
      format(paise).replaceFirst(RegExp(r'\.00$'), '');

  /// With a plus or a minus, so a gain and a loss differ by more than colour.
  static String signed(int paise) => '${paise > 0 ? '+' : ''}${format(paise)}';

  /// A price in ten-thousandths of a rupee: 1234567 -> ₹123.4567, and at least
  /// two decimals, so 1230000 -> ₹123.00.
  static String price(int tenThousandths) =>
      '₹${_fourDecimals(tenThousandths, atLeast: 2)}';

  /// Units in ten-thousandths: 12345000 -> 1,234.5.
  static String units(int tenThousandths) =>
      _fourDecimals(tenThousandths, atLeast: 0);

  static String _fourDecimals(int value, {required int atLeast}) {
    var fraction = (value % 10000).toString().padLeft(4, '0');
    while (fraction.length > atLeast && fraction.endsWith('0')) {
      fraction = fraction.substring(0, fraction.length - 1);
    }
    final whole = _group((value ~/ 10000).toString());
    return fraction.isEmpty ? whole : '$whole.$fraction';
  }

  /// Hundredths of a percent, with its sign: 909 -> +9.09%.
  static String percent(int hundredths) {
    final abs = hundredths.abs();
    final sign = hundredths > 0
        ? '+'
        : hundredths < 0
        ? '-'
        : '';
    return '$sign${_group((abs ~/ 100).toString())}'
        '.${(abs % 100).toString().padLeft(2, '0')}%';
  }

  static String _group(String rupees) =>
      rupees.replaceAllMapped(_lakhGroups, (m) => '${m[1]},');

  /// Keypad input for an amount: 12050 -> '120.50', 12000 -> '120'.
  static String keypadText(int paise) =>
      format(paise)
          .replaceAll(RegExp(r'[₹,]'), '')
          .replaceFirst(RegExp(r'\.00$'), '');

  /// Keypad input after pressing a digit or '.'; a press that would make it
  /// invalid (too many decimals, second point, too long) leaves it unchanged.
  static String keypadPress(String text, String key, {int decimals = 2}) {
    final next = key == '.' && text.isEmpty
        ? '0.'
        : text == '0' && key != '.'
        ? key
        : text + key;
    return _parse(next, decimals) == null ? text : next;
  }

  /// Keypad input for display, as typed: '1250.5' -> ₹1,250.5.
  static String keypadDisplay(String text, {String symbol = '₹'}) {
    final point = text.indexOf('.');
    final rupees = point < 0 ? text : text.substring(0, point);
    final rest = point < 0 ? '' : text.substring(point);
    return '$symbol${_group(rupees.isEmpty ? '0' : rupees)}$rest';
  }

  /// A short form for chart axes: ₹500, ₹1.5k, ₹1.5L, ₹1.5Cr.
  static String compact(int paise) {
    if (paise < 0) return '-${compact(-paise)}';
    final rupees = paise / 100;
    String short(double value, String unit) =>
        '₹${value.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}$unit';
    if (rupees < 1000) return '₹${rupees.round()}';
    if (rupees < 100000) return short(rupees / 1000, 'k');
    if (rupees < 10000000) return short(rupees / 100000, 'L');
    return short(rupees / 10000000, 'Cr');
  }

  /// '1,23,456.00' -> 12345600, without going through a double.
  /// Returns null for anything that is not a non-negative amount with at most
  /// two decimals.
  static int? tryParse(String text) => _parse(text, 2);

  /// Units or a price with up to four decimals, in ten-thousandths.
  static int? tryParseUnits(String text) => _parse(text, 4);

  static int? _parse(String text, int decimals) {
    final match = _amount.firstMatch(text.trim());
    final whole = match?[1]?.replaceAll(',', '') ?? '';
    final fraction = match?[2] ?? '';
    if (match == null || (whole.isEmpty && fraction.isEmpty)) return null;
    if (fraction.length > decimals) return null;
    // Would overflow int paise; for four decimals, once units meet a price.
    if (whole.length > (decimals == 2 ? 15 : 8)) return null;
    return int.parse(
      '${whole.isEmpty ? '0' : whole}'
      '${fraction.padRight(decimals, '0')}',
    );
  }
}

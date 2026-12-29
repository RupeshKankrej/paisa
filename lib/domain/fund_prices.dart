/// One fund in AMFI's daily list (SPEC 5.23): its code there, its full name,
/// the price of a unit in ten-thousandths of a rupee, and that price's day.
typedef FundNav = ({String code, String name, int priceE4, DateTime on});

/// A price a holding already has.
typedef KnownPrice = ({int priceE4, DateTime at, bool fetched});

DateTime dayOnly(DateTime at) => DateTime(at.year, at.month, at.day);

/// The funds in AMFI's NAVAll.txt by code, or null when [text] is not that file
/// or was cut short. A line that cannot be read, or has no usable price, is
/// left out and does not stop the rest.
///
/// Columns are found by the names in the first line, as AMFI has added some
/// before.
Map<String, FundNav>? parseNavFile(String text) {
  if (!text.endsWith('\n')) return null; // the last line is not whole
  final lines = text.split('\n');
  final header = [for (final h in lines.first.split(';')) h.trim()];
  final (code, name, nav, date) = (
    header.indexOf('Scheme Code'),
    header.indexOf('Scheme Name'),
    header.indexOf('Net Asset Value'),
    header.indexOf('Date'),
  );
  if ([code, name, nav, date].contains(-1)) return null;
  final extra = [header.indexOf('Plan'), header.indexOf('Option')];
  final funds = <String, FundNav>{};
  for (final line in lines.skip(1)) {
    final fields = line.split(';');
    if (fields.length != header.length) continue; // a heading, or broken
    final id = fields[code].trim();
    final title = fields[name].trim();
    final price = parseNav(fields[nav].trim());
    final on = _parseDay(fields[date].trim());
    if (!_code.hasMatch(id) || title.isEmpty || price == null || on == null) {
      continue;
    }
    funds[id] = (
      code: id,
      name: [
        title,
        for (final i in extra)
          if (i >= 0)
            if (fields[i].trim() case final part
                when part.isNotEmpty && part != '-')
              part,
      ].join(' · '),
      priceE4: price,
      on: on,
    );
  }
  return funds.isEmpty ? null : funds;
}

final _code = RegExp(r'^\d{1,10}$');
final _nav = RegExp(r'^(\d{1,8})(?:\.(\d{1,12}))?$');
final _day = RegExp(r'^(\d{2})-([A-Za-z]{3})-(\d{4})$');
const _months = [
  'jan', 'feb', 'mar', 'apr', 'may', 'jun', //
  'jul', 'aug', 'sep', 'oct', 'nov', 'dec',
];

/// '31.3614' -> 313614, without a double. Some funds publish more than four
/// decimals: those are rounded, halves up. Null for anything else, zero and
/// more than the eight digits a typed price can have.
int? parseNav(String text) {
  final match = _nav.firstMatch(text);
  if (match == null) return null;
  final decimals = (match[2] ?? '').padRight(5, '0');
  final price =
      int.parse(match[1]! + decimals.substring(0, 4)) +
      (decimals.codeUnitAt(4) >= 0x35 ? 1 : 0); // '5'
  return price == 0 || price >= 1000000000000 ? null : price;
}

DateTime? _parseDay(String text) {
  final match = _day.firstMatch(text);
  if (match == null) return null;
  final month = _months.indexOf(match[2]!.toLowerCase()) + 1;
  final (day, year) = (int.parse(match[1]!), int.parse(match[3]!));
  final date = DateTime(year, month, day);
  // 31-Feb would roll over, and an unknown month is 0.
  return month == 0 || date.day != day || date.month != month ? null : date;
}

/// What to do with a fetched price.
enum PriceStep {
  store,

  /// What the holding has is as new, or was typed in for that day or later.
  keep,

  /// It cannot be right.
  refuse,
}

/// Whether [nav] becomes a price of a holding that has [known] (SPEC 5.23).
/// Days are compared, not times.
PriceStep stepFor(FundNav nav, Iterable<KnownPrice> known, DateTime now) {
  if (nav.on.isAfter(dayOnly(now))) return PriceStep.refuse;
  KnownPrice? before;
  for (final k in known) {
    final day = dayOnly(k.at);
    if (day.isAfter(nav.on)) return PriceStep.keep;
    if (day == nav.on) {
      if (!k.fetched || k.priceE4 == nav.priceE4) return PriceStep.keep;
    } else if (before == null || k.at.isAfter(before.at)) {
      before = k;
    }
  }
  // Ten times up or down is a wrong link or a slip, not a day's change.
  if (before != null &&
      (nav.priceE4 > before.priceE4 * 10 ||
          nav.priceE4 * 10 < before.priceE4)) {
    return PriceStep.refuse;
  }
  return PriceStep.store;
}

/// The funds whose name or code has every word of [query], by name. Only for
/// the user to pick from: nothing is ever linked by a name.
List<FundNav> searchFunds(Iterable<FundNav> funds, String query) {
  final words = query
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9]+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return const [];
  return [
    for (final f in funds)
      if ('${f.name} ${f.code}'.toLowerCase() case final text
          when words.every(text.contains))
        f,
  ]..sort((a, b) => a.name.compareTo(b.name));
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/holdings.dart';
import '../../domain/models.dart';
import '../budgets/category_picker.dart';
import '../expenses/entries.dart';
import '../expenses/expenses_screen.dart';
import 'holding_edit_sheet.dart';
import 'holding_entry_sheet.dart';
import 'prices_screen.dart';

/// What each kind is called, one and many, and how it looks.
const holdingKinds = {
  HoldingKind.fund: (
    label: 'Mutual funds',
    one: 'fund',
    many: 'funds',
    emoji: '📈',
    color: 0xFF7B6CF6,
  ),
  HoldingKind.stock: (
    label: 'Stocks',
    one: 'stock',
    many: 'stocks',
    emoji: '📊',
    color: 0xFFF2A65A,
  ),
};

/// '28 Sep', with the year when it is not this one.
String dayOf(DateTime at) => at.year == DateTime.now().year
    ? Period.shortDate(at)
    : '${Period.shortDate(at)} ${at.year}';

/// '1 unit', '12.5 units'.
String unitsLabel(int tenThousandths) =>
    '${Money.units(tenThousandths)} ${tenThousandths == 10000 ? 'unit' : 'units'}';

/// A small heading over a card, with what the card adds up to.
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.label, this.paise, {super.key});

  final String label;
  final int? paise;

  @override
  Widget build(BuildContext context) {
    final caption = Theme.of(context).textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Row(
        spacing: 8,
        children: [
          Expanded(
            child: Semantics(header: true, child: Text(label, style: caption)),
          ),
          if (paise case final paise?)
            Text(Money.format(paise), style: caption),
        ],
      ),
    );
  }
}

/// Stocks and mutual funds on the Accounts tab (SPEC 5.22), the only place
/// that shows what they are worth.
class InvestmentsSection extends StatelessWidget {
  const InvestmentsSection(this.holdings, {super.key});

  final List<HoldingFigures> holdings;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SectionHeader('Investments', sumOf(holdings).value),
      GroupedCard(
        children: [
          for (final kind in HoldingKind.values)
            if ([
                  for (final h in holdings)
                    if (h.holding.kind == kind) h,
                ]
                case final ofKind when ofKind.isNotEmpty)
              _KindTile(kind, ofKind),
          AddRow('Add investment', onTap: () => showHoldingSheet(context)),
        ],
      ),
    ],
  );
}

/// The date behind a value (SPEC 5.22): the oldest, where there are several.
String _pricesOf(List<HoldingFigures> holdings) {
  final dates = [
    for (final h in holdings)
      if (h.position.units > 0) ?h.price?.at,
  ]..sort();
  if (dates.isEmpty) return '';
  final (first, last) = (dayOf(dates.first), dayOf(dates.last));
  return first == last
      ? '${dates.length == 1 ? 'Price' : 'Prices'} of $first'
      : 'Oldest price $first';
}

class _KindTile extends StatelessWidget {
  const _KindTile(this.kind, this.holdings);

  final HoldingKind kind;
  final List<HoldingFigures> holdings;

  @override
  Widget build(BuildContext context) {
    final look = holdingKinds[kind]!;
    final sum = sumOf(holdings);
    return _WorthTile(
      leading: RingAvatar(look.emoji, look.color),
      name: look.label,
      detail: sum.count == 0
          ? 'Nothing held'
          : '${sum.count} ${sum.count == 1 ? look.one : look.many}',
      dated: [
        _pricesOf(holdings),
        if (sum.unpriced.isNotEmpty)
          sum.unpriced.length == sum.count
              ? 'No price yet'
              : '${sum.unpriced.length} with no price',
      ].where((part) => part.isNotEmpty).join(' · '),
      value: sum.count == 0 ? 0 : sum.value,
      invested: sum.invested,
      onTap: () => _open(context, HoldingsScreen(kind)),
    );
  }
}

// Over the tab bar, as a page of its own.
void _open(BuildContext context, Widget page) => Navigator.of(
  context,
  rootNavigator: true,
).push(MaterialPageRoute<void>(builder: (_) => page));

/// A holding, or all of a kind: value, gain or loss, and the price's date.
class _WorthTile extends StatelessWidget {
  const _WorthTile({
    this.leading,
    required this.name,
    required this.detail,
    required this.dated,
    required this.value,
    required this.invested,
    required this.onTap,
  });

  final Widget? leading;
  final String name;
  final String detail;
  final String dated;

  /// Null without a price.
  final int? value;
  final int invested;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    const strong = TextStyle(fontSize: 15, fontWeight: FontWeight.w500);
    final value = this.value;
    final gain = value == null || (value == 0 && invested == 0)
        ? null
        : value - invested;
    final percent = gain == null ? null : gainPercent(gain, invested);
    return ListTile(
      leading: leading,
      title: PairedLines(
        lines: [
          Text(
            name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: strong,
          ),
          Text(detail, style: small),
          if (dated.isNotEmpty) Text(dated, style: small),
        ],
        figures: [
          Text(value == null ? '—' : Money.format(value), style: strong),
          if (gain != null)
            GainText(gain, Money.signed(gain), style: small)
          else if (value == null)
            Text('not counted', style: small),
          if (percent != null)
            GainText(gain!, Money.percent(percent), style: small),
        ],
      ),
      onTap: onTap,
    );
  }
}

/// [text] in the colour of a gain or a loss. It carries its own sign, as colour
/// alone says nothing to some readers.
class GainText extends StatelessWidget {
  const GainText(this.gain, this.text, {super.key, this.style});

  final int gain;
  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Text(
    text,
    semanticsLabel: gain == 0
        ? text
        : '${gain > 0 ? 'Gain' : 'Loss'} ${text.substring(1)}',
    style: (style ?? const TextStyle()).copyWith(
      color: gain > 0
          ? context.palette.income
          : gain < 0
          ? context.palette.debit
          : null,
    ),
  );
}

/// Every stock, or every fund.
class HoldingsScreen extends ConsumerStatefulWidget {
  const HoldingsScreen(this.kind, {super.key});

  final HoldingKind kind;

  @override
  ConsumerState<HoldingsScreen> createState() => _HoldingsScreenState();
}

class _HoldingsScreenState extends ConsumerState<HoldingsScreen>
    with EntryDeletion {
  @override
  Widget build(BuildContext context) {
    final look = holdingKinds[widget.kind]!;
    final holdings = [
      for (final h in ref.watch(holdingsProvider) ?? const <HoldingFigures>[])
        if (h.holding.kind == widget.kind && !isDismissed(h.holding)) h,
    ];
    return ScaffoldMessenger(
      key: messenger,
      child: Scaffold(
        appBar: AppBar(title: Text(look.label)),
        body: ListView(
          padding: EdgeInsets.only(
            top: 8,
            bottom: MediaQuery.paddingOf(context).bottom + 32,
          ),
          children: [
            GroupedCard(
              children: [
                for (final h in holdings) _tile(h),
                AddRow(
                  'Add ${look.one}',
                  onTap: () => showHoldingSheet(context, kind: widget.kind),
                ),
              ],
            ),
            if (widget.kind == HoldingKind.fund) const PriceStatusCard(),
          ],
        ),
      ),
    );
  }

  Widget _tile(HoldingFigures h) {
    final held = h.position.units > 0;
    final price = h.price;
    return _WorthTile(
      name: h.holding.name,
      detail: held ? unitsLabel(h.position.units) : 'Nothing held',
      dated: !held
          ? ''
          : price == null
          ? 'No price yet'
          : '${Money.price(price.priceE4)} on ${dayOf(price.at)}'
                '${price.isFetched ? ' · AMFI' : ''}',
      value: h.value,
      invested: h.position.invested,
      onTap: () => _open(
        context,
        HoldingScreen(
          h.holding.id,
          // Undo is offered here, on the page left behind.
          onDelete: () => deleteEntry(h.holding),
        ),
      ),
    );
  }
}

/// One holding: its value, what it is made of, and every entry behind it.
class HoldingScreen extends ConsumerStatefulWidget {
  const HoldingScreen(this.id, {super.key, required this.onDelete});

  final int id;

  /// Called once this page has closed.
  final VoidCallback onDelete;

  @override
  ConsumerState<HoldingScreen> createState() => _HoldingScreenState();
}

class _HoldingScreenState extends ConsumerState<HoldingScreen>
    with EntryDeletion {
  Future<void> _edit(HoldingFigures h) async {
    final result = await showHoldingSheet(context, existing: h);
    if (result != deletedHolding || !mounted) return;
    Navigator.of(context).pop();
    widget.onDelete();
  }

  @override
  Widget build(BuildContext context) {
    final h = ref
        .watch(holdingsProvider)
        ?.where((h) => h.holding.id == widget.id)
        .firstOrNull;
    return ScaffoldMessenger(
      key: messenger,
      child: Scaffold(
        appBar: AppBar(
          title: Text(h?.holding.name ?? ''),
          actions: [
            if (h != null)
              IconButton(
                tooltip: 'Edit ${h.holding.name}',
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => _edit(h),
              ),
          ],
        ),
        body: h == null
            ? const SizedBox.shrink() // loading, or just deleted
            : ListView(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.paddingOf(context).bottom + 32,
                ),
                children: [..._header(h), ..._entries(h)],
              ),
      ),
    );
  }

  List<Widget> _header(HoldingFigures h) {
    final caption = Theme.of(context).textTheme.bodySmall;
    final position = h.position;
    final (price, value, gain) = (h.price, h.value, h.gain);
    final held = position.units > 0;
    final percent = gain == null ? null : gainPercent(gain, position.invested);
    void entry(EntryKind kind) => openHoldingEntry(context, ref, h, kind);
    Widget note(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(32, 8, 32, 8),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(color: context.palette.textPrimary, fontSize: 15),
      ),
    );
    Widget figure(String label, String amount) => ListTile(
      title: NameAndAmounts(
        name: Text(label, style: const TextStyle(fontSize: 15)),
        amounts: Text(
          amount,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
        ),
      ),
    );
    return [
      const SizedBox(height: 8),
      if (!held)
        note('Nothing held. Buying adds units.')
      else if (value == null)
        note(
          'No price yet, so it is not in your total. Set the price of one '
          'unit to see what this is worth.',
        )
      else ...[
        Text('Value', textAlign: TextAlign.center, style: caption),
        Center(child: HeroAmount(value)),
        if (gain != null)
          Center(
            child: GainText(
              gain,
              [
                Money.signed(gain),
                if (percent != null) '(${Money.percent(percent)})',
              ].join(' '),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w500),
            ),
          ),
        Text(
          'At ${Money.price(price!.priceE4)}, '
          "${price.isFetched ? "AMFI's" : 'the'} price of ${dayOf(price.at)}",
          key: const Key('holding-price'),
          textAlign: TextAlign.center,
          style: caption,
        ),
      ],
      const SizedBox(height: 8),
      Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        children: [
          ActionChip(
            avatar: const Icon(Icons.add, size: 18),
            label: const Text('Buy'),
            onPressed: () => entry(EntryKind.buy),
          ),
          if (held)
            ActionChip(
              avatar: const Icon(Icons.remove, size: 18),
              label: const Text('Sell'),
              onPressed: () => entry(EntryKind.sell),
            ),
          ActionChip(
            avatar: const Icon(Icons.sell_outlined, size: 18),
            label: Text(price == null ? 'Set price' : 'Update price'),
            onPressed: () => entry(EntryKind.price),
          ),
        ],
      ),
      if (held)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: GroupedCard(
            children: [
              figure('Units', Money.units(position.units)),
              figure('Invested', Money.format(position.invested)),
              figure(
                'Average cost of a unit',
                Money.price(perUnit(position.invested, position.units)!),
              ),
            ],
          ),
        ),
      if (h.holding.kind == HoldingKind.fund)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: GroupedCard(children: [FundLinkTile(h.holding)]),
        ),
    ];
  }

  List<Widget> _entries(HoldingFigures h) {
    DateTime at(Object entry) => switch (entry) {
      final Trade t => t.occurredAt,
      _ => (entry as HoldingPrice).at,
    };
    final entries = <Object>[
      for (final e in [...h.trades, ...h.prices])
        if (!isDismissed(e)) e,
    ]..sort((a, b) => at(b).compareTo(at(a)));
    return dayCards(
      context,
      entries,
      at: at,
      keyOf: entryKey,
      tile: (entry) {
        void delete() => deleteEntry(entry);
        return SwipeToDelete(
          key: ValueKey(entryKey(entry)),
          onDismissed: () {
            HapticFeedback.selectionClick();
            delete();
          },
          child: switch (entry) {
            final Trade t => _tradeTile(h, t, delete),
            final HoldingPrice entry => NeutralTile(
              emoji: '🏷️',
              title: 'Price',
              detail: entry.isFetched ? 'From AMFI' : 'Typed in',
              amount: Money.price(entry.priceE4),
              onTap: () => openHoldingEntry(
                context,
                ref,
                h,
                EntryKind.price,
                price: entry,
                onDelete: delete,
              ),
            ),
            _ => throw StateError('Not an entry'),
          },
        );
      },
    );
  }

  Widget _tradeTile(HoldingFigures h, Trade t, VoidCallback delete) {
    final account = (ref.watch(accountsProvider).value ?? const <Account>[])
        .where((a) => a.id == t.accountId)
        .firstOrNull
        ?.name;
    final counted =
        t.type == TradeType.opening ||
        !isInOpening(t.occurredAt, h.opening?.occurredAt);
    final (emoji, title, side) = switch (t.type) {
      TradeType.opening => ('🏁', 'Starting units', ''),
      TradeType.buy => ('📥', 'Bought', 'From '),
      TradeType.sell => ('📤', 'Sold', 'Into '),
    };
    return NeutralTile(
      emoji: emoji,
      title: title,
      detail: [
        if (t.type == TradeType.opening)
          'Held before Paisa'
        else
          account == null ? 'No account' : '$side$account',
        if (!counted) 'in the starting units',
      ].join(' · '),
      amount: Money.short(t.amountPaise),
      under: t.unitsE4 == 0 ? null : unitsLabel(t.unitsE4),
      onTap: () => openHoldingEntry(
        context,
        ref,
        h,
        EntryKind.of(t.type),
        trade: t,
        onDelete: delete,
      ),
    );
  }
}

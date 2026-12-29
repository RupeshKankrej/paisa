import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/theme/motion.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/price_updates.dart';
import '../../data/providers.dart';
import '../../domain/fund_prices.dart';
import '../../domain/models.dart';
import '../budgets/category_edit_sheet.dart';
import 'holdings_screen.dart';

const _whatIsSent =
    'What is sent, and to whom: Paisa downloads the public price list of all '
    "mutual funds from portal.amfiindia.com, the site of AMFI, the funds' "
    'industry body. It finds your funds in the list on this iPhone, so the '
    'request does not say which funds you have, or any name, unit or amount. '
    'As any site does, AMFI sees your internet address and the time.\n\n'
    'Nothing else in Paisa goes online.\n\n'
    'Stock prices stay typed in. The stock exchanges do not allow apps to '
    'collect prices from their sites.';

class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
    child: Text(text, style: Theme.of(context).textTheme.bodySmall),
  );
}

/// The setting for automatic prices, what it sends, and the funds it is for
/// (SPEC 5.23).
class PricesScreen extends ConsumerWidget {
  const PricesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(autoPricesProvider).value ?? false;
    final funds = [
      for (final h in ref.watch(holdingsProvider) ?? const <HoldingFigures>[])
        if (h.holding.kind == HoldingKind.fund) h.holding,
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Automatic prices')),
      body: ListView(
        padding: EdgeInsets.only(
          top: 8,
          bottom: MediaQuery.paddingOf(context).bottom + 32,
        ),
        children: [
          GroupedCard(
            children: [
              SwitchListTile(
                title: const Text('Get fund prices from AMFI'),
                subtitle: Text(
                  on
                      ? 'Once a day at most, when you open Paisa.'
                      : 'Off. Paisa does not go online.',
                ),
                value: on,
                onChanged: ref.read(priceUpdatesProvider.notifier).setOn,
              ),
            ],
          ),
          const _Note(_whatIsSent),
          if (on) ...[
            const PriceStatusCard(),
            const SectionHeader('Your mutual funds', null),
            if (funds.isEmpty)
              const _Note('None yet. Add one on the Accounts tab.')
            else
              GroupedCard(
                children: [
                  for (final h in funds) FundLinkTile(h, title: h.name),
                ],
              ),
          ],
        ],
      ),
    );
  }
}

/// When prices last arrived, what went wrong since, and Refresh. Nothing while
/// the setting is off or no fund is linked.
class PriceStatusCard extends ConsumerWidget {
  const PriceStatusCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final linked = (ref.watch(holdingsProvider) ?? const <HoldingFigures>[])
        .any((h) => h.holding.codeName != null);
    if (!linked || ref.watch(autoPricesProvider).value != true) {
      return const SizedBox.shrink();
    }
    final status = ref.watch(priceUpdatesProvider);
    final updated = ref.watch(pricesUpdatedProvider).value;
    final small = Theme.of(context).textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: GroupedCard(
        children: [
          ListTile(
            title: NameAndAmounts(
              name: Semantics(
                liveRegion: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    if (status.busy)
                      const Text(
                        'Getting prices from AMFI…',
                        style: TextStyle(fontSize: 15),
                      )
                    else if (status.problem case final problem?)
                      Text(
                        '$problem Your prices have not changed.',
                        style: TextStyle(
                          fontSize: 15,
                          color: context.palette.debit,
                        ),
                      ),
                    Text(
                      updated == null
                          ? 'Not updated yet'
                          : 'Last updated ${dayOf(updated)}, '
                                '${TimeOfDay.fromDateTime(updated).format(context)}',
                      style: status.busy || status.problem != null
                          ? small
                          : const TextStyle(fontSize: 15),
                    ),
                  ],
                ),
              ),
              amounts: status.busy
                  ? SizedBox.square(
                      dimension: 44,
                      child: context.reduceMotion
                          ? const Icon(Icons.hourglass_empty, size: 20)
                          : const Padding(
                              padding: EdgeInsets.all(12),
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                    )
                  : TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(44, 44),
                      ),
                      onPressed: ref
                          .read(priceUpdatesProvider.notifier)
                          .refresh,
                      child: const Text('Refresh'),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Which fund at AMFI a holding is linked to. Tapping picks one or clears it.
class FundLinkTile extends ConsumerWidget {
  const FundLinkTile(this.holding, {super.key, this.title = 'Price from AMFI'});

  final Holding holding;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(autoPricesProvider).value ?? false;
    final skipped = ref
        .watch(priceUpdatesProvider)
        .skipped
        .contains(holding.id);
    return ListTile(
      key: ValueKey('link-${holding.id}'),
      title: Text(title, style: const TextStyle(fontSize: 15)),
      subtitle: Text(
        [
          switch (holding) {
            Holding(:final codeName?) =>
              on ? codeName : '$codeName. Automatic prices are off.',
            Holding(:final code?) => 'Not linked. Your note: $code',
            _ => 'Not linked',
          },
          if (skipped && holding.codeName != null)
            "AMFI's latest list has no price for it that Paisa can use, so "
                'the last one stays. You can set it yourself.',
        ].join('\n'),
      ),
      trailing: Icon(Icons.chevron_right, color: context.palette.textSecondary),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => FundSearchScreen(holding)),
      ),
    );
  }
}

/// Finds a holding's fund in AMFI's list, for the user to pick (SPEC 5.23).
class FundSearchScreen extends ConsumerStatefulWidget {
  const FundSearchScreen(this.holding, {super.key});

  final Holding holding;

  @override
  ConsumerState<FundSearchScreen> createState() => _FundSearchScreenState();
}

class _FundSearchScreenState extends ConsumerState<FundSearchScreen> {
  static const _shown = 50;

  // Only what to search for; the user still picks.
  late final _query = TextEditingController(
    text: widget.holding.codeName == null
        ? widget.holding.code ?? widget.holding.name
        : widget.holding.name,
  );
  Map<String, FundNav>? _funds;
  var _busy = false; // a second tap during the pop would close the page below

  @override
  void initState() {
    super.initState();
    // After this frame, as it changes a provider.
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final funds = await ref.read(priceUpdatesProvider.notifier).funds();
    if (mounted) setState(() => _funds = funds);
  }

  Future<void> _finish(Future<void> Function() change) async {
    if (_busy) return;
    _busy = true;
    await change();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    // Loaded once it has been turned on from here.
    ref.listen(autoPricesProvider, (_, on) {
      if (on.value == true && _funds == null) _load();
    });
    final on = ref.watch(autoPricesProvider).value;
    final linked = widget.holding.codeName;
    return Scaffold(
      appBar: AppBar(title: const Text('Link fund')),
      body: ListView(
        padding: EdgeInsets.only(
          top: 8,
          bottom:
              MediaQuery.paddingOf(context).bottom +
              MediaQuery.viewInsetsOf(context).bottom +
              32,
        ),
        children: [
          if (linked != null)
            GroupedCard(
              children: [
                ListTile(
                  title: Text(
                    'Linked to $linked',
                    style: const TextStyle(fontSize: 15),
                  ),
                  subtitle: const Text(
                    'Removing the link keeps the prices. Picking another fund '
                    'drops the ones fetched for this one.',
                  ),
                ),
                ListTile(
                  title: Text(
                    'Remove link',
                    style: TextStyle(color: context.palette.debit),
                  ),
                  onTap: () => _finish(
                    () => ref
                        .read(databaseProvider)
                        .linkHolding(widget.holding.id, null),
                  ),
                ),
              ],
            ),
          if (on == false) ...[
            const _Note(
              "Finding a fund needs AMFI's list, and automatic prices are off.",
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: SecondaryButton(
                label: 'Automatic prices',
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const PricesScreen()),
                ),
              ),
            ),
          ] else if (on == true)
            ..._search(),
        ],
      ),
    );
  }

  List<Widget> _search() {
    final status = ref.watch(priceUpdatesProvider);
    final funds = _funds;
    if (funds == null) {
      return [
        if (status.problem case final problem?) ...[
          _Note(problem),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: SecondaryButton(label: 'Try again', onPressed: _load),
          ),
        ] else
          const _Note("Getting AMFI's list of funds…"),
      ];
    }
    final found = searchFunds(funds.values, _query.text);
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: TextField(
          key: const Key('fund-search'),
          controller: _query,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: 'Search by name or AMFI code',
            filled: true,
            fillColor: context.palette.surfaceRaised,
            border: UnderlineInputBorder(
              borderRadius: BorderRadius.circular(AppRadii.chip),
              borderSide: BorderSide.none,
            ),
          ),
          onChanged: (_) => setState(() {}),
        ),
      ),
      _Note(
        found.isEmpty
            ? 'No fund has all of these words. Try fewer, such as the fund '
                  'house and one word more.'
            : 'Pick the one on your statement. Direct and Regular, and Growth '
                  'and IDCW, have different prices.'
                  '${found.length > _shown ? ' Showing $_shown of ${found.length}: add a word to narrow it.' : ''}',
      ),
      const SizedBox(height: 12),
      if (found.isNotEmpty)
        GroupedCard(
          children: [
            for (final f in found.take(_shown))
              ListTile(
                key: ValueKey('fund-${f.code}'),
                title: Text(f.name, style: const TextStyle(fontSize: 15)),
                subtitle: Text(
                  '${Money.price(f.priceE4)} on ${dayOf(f.on)} · code ${f.code}',
                ),
                trailing:
                    f.code == widget.holding.code &&
                        f.name == widget.holding.codeName
                    ? const Icon(Icons.check, semanticLabel: 'Linked')
                    : null,
                onTap: () => _finish(
                  () => ref
                      .read(priceUpdatesProvider.notifier)
                      .link(widget.holding.id, f),
                ),
              ),
          ],
        ),
    ];
  }
}

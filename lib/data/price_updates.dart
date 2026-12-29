import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/fund_prices.dart';
import 'database.dart';
import 'nav_download.dart';
import 'providers.dart';

const autoPricesKey = 'auto_prices';
const _triedKey = 'prices_tried';
const _updatedKey = 'prices_updated';

/// Off until the user turns it on. While off, nothing goes online.
final autoPricesProvider = StreamProvider<bool>(
  (ref) => ref
      .watch(databaseProvider)
      .watchSetting(autoPricesKey)
      .map((value) => value != null),
);

/// When prices last arrived, whatever has failed since.
final pricesUpdatedProvider = StreamProvider<DateTime?>(
  (ref) => ref
      .watch(databaseProvider)
      .watchSetting(_updatedKey)
      .map((value) => value == null ? null : DateTime.tryParse(value)),
);

/// The one way online. Null when the answer is not the list.
final fundListProvider = Provider<Future<Map<String, FundNav>?> Function()>(
  (ref) => fetchFundList,
);

/// [skipped] holds the linked holdings the last list had no usable price for.
typedef PriceStatus = ({bool busy, String? problem, Set<int> skipped});

/// Fetches fund prices, by itself at most once a day (SPEC 5.23).
class PriceUpdates extends Notifier<PriceStatus> {
  // Kept in memory only, as AMFI's terms bar storing much of its site.
  Map<String, FundNav>? _funds;
  Future<Map<String, FundNav>?>? _running;

  AppDatabase get _db => ref.read(databaseProvider);

  @override
  PriceStatus build() => (busy: false, problem: null, skipped: const {});

  Future<bool> _isOn() async => await _db.setting(autoPricesKey) != null;

  Future<void> setOn(bool on) async {
    await _db.setSetting(autoPricesKey, on ? 'on' : null);
    if (on) return refreshIfDue();
    _funds = null;
    state = (busy: false, problem: null, skipped: const {});
  }

  /// On opening the app and on coming back to it. A try counts whether or not
  /// it worked, so that a bad connection is not asked again and again.
  Future<void> refreshIfDue() async {
    if (!await _isOn() || (await _db.linkedHoldings()).isEmpty) return;
    final tried = DateTime.tryParse(await _db.setting(_triedKey) ?? '');
    if (tried != null && dayOnly(tried) == dayOnly(DateTime.now())) return;
    await refresh();
  }

  /// Every fund, to pick one from: the list this run already has, or a new one.
  Future<Map<String, FundNav>?> funds() async =>
      await _isOn() ? _funds ?? await refresh() : null;

  /// Fetches the list and gives every linked fund its price. Null when it
  /// could not, and then [state] says why and no price has changed.
  Future<Map<String, FundNav>?> refresh() =>
      _running ??= _refresh().whenComplete(() => _running = null);

  Future<Map<String, FundNav>?> _refresh() async {
    if (!await _isOn()) return null;
    state = (busy: true, problem: null, skipped: state.skipped);
    String? problem;
    try {
      await _db.setSetting(_triedKey, DateTime.now().toIso8601String());
      final funds = await ref.read(fundListProvider)();
      // Turned off while it was on its way.
      if (!await _isOn()) return null;
      if (funds == null) {
        problem = "AMFI's answer was not a price list Paisa can read.";
        return null;
      }
      _funds = funds;
      await _apply(funds);
      await _db.setSetting(_updatedKey, DateTime.now().toIso8601String());
      return funds;
    } on TimeoutException {
      problem = 'AMFI took too long to answer.';
    } on SocketException {
      problem = 'Could not reach AMFI. Check your connection.';
    } catch (_) {
      problem = 'Could not get the prices from AMFI.';
    } finally {
      if (ref.mounted) {
        state = (busy: false, problem: problem, skipped: state.skipped);
      }
    }
    return null;
  }

  Future<void> _apply(Map<String, FundNav> funds) async {
    final skipped = await _db.applyFundPrices(funds, DateTime.now());
    if (!ref.mounted) return;
    state = (busy: state.busy, problem: state.problem, skipped: skipped);
  }

  /// Links [holding] to the fund the user picked, with its price at once.
  Future<void> link(int holding, FundNav nav) async {
    await _db.linkHolding(holding, nav);
    if (_funds case final funds?) await _apply(funds);
  }
}

final priceUpdatesProvider = NotifierProvider<PriceUpdates, PriceStatus>(
  PriceUpdates.new,
);

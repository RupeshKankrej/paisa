import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/app/router.dart';
import 'package:paisa/app/shell_widgets.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/ledger.dart';
import 'package:paisa/data/price_updates.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/fund_prices.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/main.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final today = dayOnly(DateTime.now());
  final yesterday = today.copyWith(day: today.day - 1);
  const fund = 'Sample Index Fund';

  FundNav nav(
    String code, {
    String name = '$fund · Direct Plan · Growth',
    int price = 524100,
    DateTime? on,
  }) => (code: code, name: name, priceE4: price, on: on ?? yesterday);

  late AppDatabase db;
  late int requests;
  late Future<Map<String, FundNav>?> Function() source;
  late int id;

  setUp(() async {
    router.go('/expenses');
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
    requests = 0;
    source = () async => {
      '100001': nav('100001'),
      '100002': nav(
        '100002',
        name: '$fund · Regular Plan · Growth',
        price: 501000,
      ),
    };
    id = await db.addHolding(
      name: fund,
      kind: HoldingKind.fund,
      code: null,
      units: 1000000,
      invested: 500000,
    );
    await db.savePrice(id, 500000, today.copyWith(day: today.day - 5));
  });
  tearDown(() => db.close());

  final fake = fundListProvider.overrideWith(
    (ref) => () {
      requests++;
      return source();
    },
  );

  Future<HoldingFigures> figures() async => (await db.holdingFigures()).single;
  Future<List<int>> prices() async => [
    for (final p in (await figures()).prices) p.priceE4,
  ];

  group('without the app', () {
    late ProviderContainer container;
    late PriceUpdates updates;
    setUp(() {
      container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db), fake],
      );
      updates = container.read(priceUpdatesProvider.notifier);
    });
    tearDown(() => container.dispose());
    PriceStatus status() => container.read(priceUpdatesProvider);
    Future<void> triedYesterday() =>
        db.setSetting('prices_tried', yesterday.toIso8601String());

    test('while off, nothing is asked for, whatever is tried', () async {
      await db.linkHolding(id, nav('100001'));
      await updates.refreshIfDue();
      expect(await updates.refresh(), isNull);
      expect(await updates.funds(), isNull);
      await updates.link(id, nav('100001'));
      expect(requests, 0);
      expect(await prices(), [500000]);
    });

    test('by itself once a day, and only with a linked fund', () async {
      await updates.setOn(true);
      expect(requests, 0); // nothing linked, so nothing to ask
      await db.linkHolding(id, nav('100001'));
      await updates.refreshIfDue();
      await updates.refreshIfDue();
      expect(requests, 1);
      await updates.refresh(); // by hand, any time
      expect(requests, 2);
      await updates.refreshIfDue();
      expect(requests, 2);
      await triedYesterday();
      await updates.refreshIfDue();
      expect(requests, 3);
      await updates.setOn(false);
      await triedYesterday();
      await updates.refreshIfDue();
      expect(requests, 3);
    });

    test('a failed try is not repeated by itself that day', () async {
      await db.linkHolding(id, nav('100001'));
      source = () => throw const SocketException('offline');
      await updates.setOn(true);
      await updates.refreshIfDue();
      expect(requests, 1);
    });

    test('two at once are one request', () async {
      await updates.setOn(true);
      await Future.wait([updates.refresh(), updates.refresh()]);
      expect(requests, 1);
    });

    test(
      'the price has the day of the list, and is known as fetched',
      () async {
        await db.linkHolding(id, nav('100001'));
        await updates.setOn(true);
        final h = await figures();
        expect(h.price!.priceE4, 524100);
        expect(dayOnly(h.price!.at), yesterday);
        expect(h.price!.isFetched, isTrue);
        expect(h.prices.last.isFetched, isFalse);
        expect(h.value, 524100); // 100 units at 52.41
        await updates.refresh();
        expect(await prices(), [524100, 500000]); // not twice
      },
    );

    test('a price typed in for that day stays, then and later', () async {
      await db.linkHolding(id, nav('100001'));
      await updates.setOn(true);
      // Typed after it arrived, earlier in the day than its midday.
      await db.savePrice(id, 530000, yesterday.copyWith(hour: 8));
      expect((await figures()).price!.priceE4, 530000);
      final fetched = (await figures()).prices[1];
      await db.deletePrice(fetched.id);
      await updates.refresh();
      expect(await prices(), [530000, 500000]);
    });

    test('changing a fetched price makes it typed in', () async {
      await db.linkHolding(id, nav('100001'));
      await updates.setOn(true);
      final p = (await figures()).price!;
      await db.savePrice(id, 525000, p.at, existing: p);
      await updates.refresh();
      expect(await prices(), [525000, 500000]);
      expect((await figures()).price!.isFetched, isFalse);
    });

    test('a correction replaces the fetched price of its day', () async {
      await db.linkHolding(id, nav('100001'));
      await updates.setOn(true);
      source = () async => {'100001': nav('100001', price: 524200)};
      await updates.refresh();
      expect(await prices(), [524200, 500000]);
    });

    test('every failure leaves the prices and the last good date', () async {
      await db.linkHolding(id, nav('100001'));
      await updates.setOn(true);
      final good = await db.setting('prices_updated');
      final before = await db.select(db.holdingPrices).get();
      for (final (fail, says) in <(Future<Never> Function(), String)>[
        (() => throw const SocketException('x'), 'Could not reach'),
        (() => throw TimeoutException('x'), 'too long'),
        (() => throw const HttpException('Too large'), 'Could not get'),
        (() => throw const HandshakeException('x'), 'Could not get'),
        (() => throw StateError('x'), 'Could not get'),
      ]) {
        source = fail;
        expect(await updates.refresh(), isNull);
        expect(status().problem, contains(says));
        expect(status().busy, isFalse);
      }
      source = () async => null; // truncated or malformed
      await updates.refresh();
      expect(status().problem, contains('not a price list'));
      expect(await db.select(db.holdingPrices).get(), before);
      expect(await db.setting('prices_updated'), good);
      source = () async => {'100001': nav('100001', price: 524200)};
      await updates.refresh();
      expect(status().problem, isNull);
    });

    test('a fund the list has no usable price for is named', () async {
      await db.linkHolding(id, nav('999'));
      await updates.setOn(true);
      expect(status().skipped, {id});
      expect(await prices(), [500000]);
      source = () async => {'999': nav('999', price: 9000000)};
      await updates.refresh();
      expect(status().skipped, {id});
      expect(await prices(), [500000]);
    });

    test('turned off on the way, nothing is stored', () async {
      await db.linkHolding(id, nav('100001'));
      final list = Completer<Map<String, FundNav>?>();
      source = () => list.future;
      final on = updates.setOn(true);
      while (requests == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      await updates.setOn(false);
      list.complete({'100001': nav('100001')});
      await on;
      expect(await prices(), [500000]);
      expect(status().busy, isFalse);
    });

    test('another fund takes its own price; clearing keeps it', () async {
      await updates.setOn(true);
      await updates.funds();
      await updates.link(id, nav('100001'));
      expect(await prices(), [524100, 500000]);
      await updates.link(id, nav('100002'));
      expect(await prices(), [501000, 500000]);
      expect(requests, 1); // from the list it had
      await db.linkHolding(id, null);
      expect(await prices(), [501000, 500000]);
      expect((await figures()).holding.code, isNull);
      await updates.refresh();
      expect(await prices(), [501000, 500000]);
    });

    test('a code typed in as a note is no link', () async {
      await db.updateHolding(
        id,
        name: fund,
        kind: HoldingKind.fund,
        code: '100001',
      );
      await updates.setOn(true);
      await updates.refresh();
      expect(await prices(), [500000]);
      // Renaming keeps a link; becoming a stock drops it.
      await db.linkHolding(id, nav('100001'));
      await db.updateHolding(
        id,
        name: 'Other',
        kind: HoldingKind.fund,
        code: '100001',
      );
      expect((await figures()).holding.codeName, isNotNull);
      await db.updateHolding(
        id,
        name: 'Other',
        kind: HoldingKind.stock,
        code: null,
      );
      expect(await db.linkedHoldings(), isEmpty);
    });
  });

  group('in the app', () {
    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder.first);
      await tester.pumpAndSettle();
      await tester.tap(finder.first);
      await settle(tester);
    }

    Future<void> start(WidgetTester tester, {double textScale = 1}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(393, 1600); // whole pages
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            inboxDrainProvider.overrideWithValue(() async {}),
            widgetPublisherProvider.overrideWithValue((_) async {}),
            categoriesPublisherProvider.overrideWithValue((_) async {}),
            fake,
          ],
          child: const PaisaApp(),
        ),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      });
      await settle(tester);
    }

    Future<void> resume(WidgetTester tester) async {
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await settle(tester);
    }

    Future<void> openFund(WidgetTester tester) async {
      await tap(
        tester,
        find.descendant(
          of: find.byType(PillNavBar),
          matching: find.text('Accounts'),
        ),
      );
      await tap(tester, find.text('Mutual funds'));
      await tap(tester, find.text(fund));
    }

    testWidgets('off, no screen asks; turned on, the fund is picked', (
      tester,
    ) async {
      await start(tester);
      await resume(tester);
      await openFund(tester);
      expect(find.text('Not linked'), findsOneWidget);
      expect(find.text('Typed in'), findsOneWidget);
      await tap(tester, find.text('Price from AMFI'));
      expect(find.textContaining('prices are off'), findsOneWidget);
      await tap(tester, find.text('Automatic prices'));
      expect(find.textContaining('portal.amfiindia.com'), findsOneWidget);
      expect(find.text('Off. Paisa does not go online.'), findsOneWidget);
      expect(requests, 0);

      await tap(tester, find.byType(Switch));
      await tester.pageBack();
      await settle(tester);
      expect(requests, 1);
      // It only searched for the name; both are offered, none is linked.
      expect(await db.linkedHoldings(), isEmpty);
      expect(find.textContaining('code 100002'), findsOneWidget);
      await tap(tester, find.textContaining('code 100001'));
      expect(find.text('$fund · Direct Plan · Growth'), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const Key('holding-price'))).data,
        startsWith("At ₹52.41, AMFI's price of "),
      );
      expect(find.text('From AMFI'), findsOneWidget);

      await tap(tester, find.text('Price from AMFI'));
      await tap(tester, find.text('Remove link'));
      expect(find.text('Not linked'), findsOneWidget);
      expect(find.text('From AMFI'), findsOneWidget); // the price stays
    });

    testWidgets('opening refreshes once; Refresh and a failure', (
      tester,
    ) async {
      await db.linkHolding(id, nav('100001'));
      await db.setSetting(autoPricesKey, 'on');
      await start(tester, textScale: 1.35);
      await resume(tester);
      expect(requests, 1);
      await tap(
        tester,
        find.descendant(
          of: find.byType(PillNavBar),
          matching: find.text('Accounts'),
        ),
      );
      await tap(tester, find.text('Mutual funds'));
      expect(find.textContaining('· AMFI'), findsOneWidget);
      expect(find.textContaining('Last updated'), findsOneWidget);

      source = () => throw const SocketException('offline');
      final button = find.widgetWithText(TextButton, 'Refresh');
      expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
      await tap(tester, button);
      expect(requests, 2);
      expect(
        find.text(
          'Could not reach AMFI. Check your connection. '
          'Your prices have not changed.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Last updated'), findsOneWidget);
      expect(find.textContaining('· AMFI'), findsOneWidget);
    });
  });
}

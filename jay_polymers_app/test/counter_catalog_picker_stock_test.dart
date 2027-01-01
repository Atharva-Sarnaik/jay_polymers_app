import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/supabase/catalog_category_commands.dart';
import 'package:jay_polymers_app/core/supabase/counter_commands.dart';
import 'package:jay_polymers_app/features/accountant/providers/counter_draft_store.dart';
import 'package:jay_polymers_app/features/accountant/widgets/counter_catalog_picker.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _StockPickerDS implements CounterCatalogDataSource {
  final Map<String, List<Variant>> seriesVariants;
  _StockPickerDS(this.seriesVariants);

  @override
  Future<List<Brand>> loadBrands() async => [
        Brand(id: 'b-1', name: 'Kisan', createdAt: DateTime(2026)),
        Brand(id: 'b-2', name: 'Supreme', createdAt: DateTime(2026)),
      ];

  @override
  Future<List<CatalogCategory>> loadCategories(String brandId) async => [
        CatalogCategory(
          id: 'c-$brandId-all',
          brandId: brandId,
          systemKey: 'ALL',
          name: 'All Products',
          productCount: 5,
        ),
      ];

  @override
  Future<List<Series>> loadSeries(String brandId, String categoryId) async => [
        Series(
          id: 's-$brandId',
          brandId: brandId,
          name: brandId == 'b-1' ? 'Kisan PVC' : 'Supreme PVC',
          createdAt: DateTime(2026),
          productCount: seriesVariants['s-$brandId']?.length ?? 0,
        ),
      ];

  @override
  Future<CatalogPage<Variant>> loadProductsPage({
    required String brandId,
    required String categoryId,
    required String seriesId,
    required String query,
    required int page,
    required int pageSize,
  }) async {
    final all = seriesVariants[seriesId] ?? const [];
    final start = page * pageSize;
    final slice = start >= all.length
        ? <Variant>[]
        : all.sublist(start, (start + pageSize).clamp(0, all.length));
    return CatalogPage(
      items: slice,
      page: page,
      pageSize: pageSize,
      hasMore: start + slice.length < all.length,
      totalCount: all.length,
      catalogRevision: 1,
    );
  }
}

Variant _v(String id, String name, {double disc = 10}) => Variant(
      id: id,
      seriesId: 's-b-1',
      name: name,
      sku: 'SKU-$id',
      mrp: 1000,
      stdPkgQty: 1,
      boxPkgQty: 1,
      gstRatePct: 18,
      tallyUnit: 'Nos',
      currentDiscountRate: disc,
      createdAt: DateTime(2026),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'loads stock in batches for empty draft showing verified, decimal, zero, negative, unmapped, and unknown distinctly',
      (t) async {
    await t.binding.setSurfaceSize(const Size(1280, 900));
    final batchCalls = <List<String>>[];
    final ds = _StockPickerDS({
      's-b-1': [
        _v('v-ok', 'Pipe Decimal'),
        _v('v-zero', 'Pipe Zero'),
        _v('v-neg', 'Pipe Negative'),
        _v('v-unmap', 'Pipe Unmapped'),
        _v('v-unk', 'Pipe Unknown'),
      ],
    });

    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CounterCatalogPicker(
          dataSource: ds,
          isTallyMode: true,
          loadStockAvailability: (ids) async {
            batchCalls.add(List<String>.from(ids));
            return {
              'v-ok': CounterStockAvailability(
                variantId: 'v-ok',
                stockItemName: 'Tally Dec',
                guid: 'g-1',
                unit: 'Mtr',
                status: 'VERIFIED',
                availableQty: 12.5,
                sourceObservedAt: DateTime(2027, 1, 1, 10, 30),
              ),
              'v-zero': const CounterStockAvailability(
                variantId: 'v-zero',
                stockItemName: 'Tally Zero',
                guid: 'g-2',
                unit: 'Nos',
                status: 'ZERO',
                availableQty: 0,
              ),
              'v-neg': const CounterStockAvailability(
                variantId: 'v-neg',
                stockItemName: 'Tally Neg',
                guid: 'g-3',
                unit: 'Nos',
                status: 'NEGATIVE',
                observedQty: -3.25,
              ),
              'v-unmap': const CounterStockAvailability(
                variantId: 'v-unmap',
                unit: 'Nos',
                status: 'UNMAPPED',
              ),
              // v-unk intentionally absent -> Stock unknown (NOT 0!)
            };
          },
          qtyInBasket: (_) => 0,
          onAddVariant: (_, _) async => true,
        ),
      ),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text('Kisan'));
    await t.pumpAndSettle();
    await t.tap(find.text('All Products'));
    await t.pumpAndSettle();
    await t.tap(find.text('Kisan PVC'));
    await t.pumpAndSettle();

    // Exactly ONE batched call for all 5 products (no N+1!)
    expect(batchCalls.length, 1);
    expect(batchCalls.first.length, 5);

    expect(find.textContaining('Avail: 12.5 Mtr'), findsOneWidget);
    expect(find.textContaining('Out of stock (0 Nos)'), findsOneWidget);
    expect(find.textContaining('Negative stock (-3.25 Nos)'), findsOneWidget);
    expect(find.text('Tally unmapped'), findsOneWidget);
    expect(find.text('Stock unknown'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('failed stock request shows unavailable + Retry Stock (never zero) and retries cleanly', (t) async {
    await t.binding.setSurfaceSize(const Size(1280, 900));
    var attempts = 0;
    final ds = _StockPickerDS({'s-b-1': [_v('v-r', 'Retry Pipe')]});

    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CounterCatalogPicker(
          dataSource: ds,
          loadStockAvailability: (ids) async {
            attempts++;
            if (attempts == 1) throw Exception('Timeout');
            return {
              'v-r': const CounterStockAvailability(
                variantId: 'v-r',
                stockItemName: 'Tally Retry',
                guid: 'g-r',
                unit: 'Nos',
                status: 'VERIFIED',
                availableQty: 42,
              ),
            };
          },
          qtyInBasket: (_) => 0,
          onAddVariant: (_, _) async => true,
        ),
      ),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text('Kisan'));
    await t.pumpAndSettle();
    await t.tap(find.text('All Products'));
    await t.pumpAndSettle();
    await t.tap(find.text('Kisan PVC'));
    await t.pumpAndSettle();

    expect(find.text('Stock unavailable'), findsOneWidget);
    expect(find.text('Out of stock'), findsNothing);
    expect(find.text('Retry Stock'), findsOneWidget);

    await t.tap(find.text('Retry Stock'));
    await t.pumpAndSettle();
    expect(find.textContaining('Avail: 42 Nos'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('stale delayed stock response after closing picker causes no exception', (t) async {
    await t.binding.setSurfaceSize(const Size(1280, 900));
    final stockGate = Completer<Map<String, CounterStockAvailability>>();
    final ds = _StockPickerDS({'s-b-1': [_v('v-s', 'Slow Pipe')]});

    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => CounterCatalogPicker.show(
              context,
              dataSource: ds,
              loadStockAvailability: (_) => stockGate.future,
              qtyInBasket: (_) => 0,
              onAddVariant: (_, _) async => true,
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ));
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    await t.tap(find.text('Kisan'));
    await t.pumpAndSettle();
    await t.tap(find.text('All Products'));
    await t.pumpAndSettle();
    await t.tap(find.text('Kisan PVC'));
    await t.pump();
    expect(find.text('Checking stock…'), findsOneWidget);

    // Close picker while stock fetch is in-flight
    await t.tap(find.text('Return to Bill'));
    await t.pumpAndSettle();

    // Complete delayed response after dispose
    stockGate.complete({
      'v-s': const CounterStockAvailability(
        variantId: 'v-s',
        stockItemName: 'Tally Slow',
        guid: 'g-s',
        unit: 'Nos',
        status: 'VERIFIED',
        availableQty: 7,
      ),
    });
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets('real CounterDraftStore persistence merges quantities and survives restart', (t) async {
    final store = InMemorySharedPreferencesStore.withData({});
    SharedPreferencesStorePlatform.instance = store;
    SharedPreferences.resetStatic();

    var draft = CounterDraft.create(ownerUserId: 'acct-real-test');
    await CounterDraftStore.saveDraft(draft);
    await CounterDraftStore.setActiveDraftId('acct-real-test', draft.draftId);

    final ds = _StockPickerDS({'s-b-1': [_v('v-m', 'Merge Pipe', disc: 15)]});
    await t.binding.setSurfaceSize(const Size(390, 844));
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CounterCatalogPicker(
          dataSource: ds,
          loadStockAvailability: (ids) async => {
            'v-m': const CounterStockAvailability(
              variantId: 'v-m',
              stockItemName: 'Tally Merge',
              guid: 'g-m',
              unit: 'Nos',
              status: 'VERIFIED',
              availableQty: 100,
            ),
          },
          qtyInBasket: (id) {
            for (final it in draft.items) {
              if (it.variantId == id) return it.qty;
            }
            return 0;
          },
          onAddVariant: (v, qty) async {
            final idx = draft.items.indexWhere((i) => i.variantId == v.id);
            final next = List<CounterDraftItem>.from(draft.items);
            if (idx >= 0) {
              next[idx] = next[idx].copyWith(qty: next[idx].qty + qty);
            } else {
              next.add(CounterDraftItem(
                variantId: v.id,
                name: v.name,
                sku: v.sku,
                unit: v.tallyUnit,
                stdPkgQty: v.stdPkgQty,
                mrp: v.mrp,
                gstRatePct: v.gstRatePct,
                qty: qty,
              ));
            }
            draft = draft.copyWith(items: next, clearQuote: true);
            await CounterDraftStore.saveDraft(draft);
            return true;
          },
        ),
      ),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text('Kisan'));
    await t.pumpAndSettle();
    await t.tap(find.text('All Products'));
    await t.pumpAndSettle();
    await t.tap(find.text('Kisan PVC'));
    await t.pumpAndSettle();

    expect(find.textContaining('15% off'), findsOneWidget);
    await t.tap(find.byIcon(Icons.add_circle_outline));
    await t.pump();
    await t.tap(find.text('Add to Bill'));
    await t.pumpAndSettle();
    await t.tap(find.text('Add to Bill'));
    await t.pumpAndSettle();

    // Simulate app restart reload from SharedPreferences!
    final reloaded = await CounterDraftStore.loadAll('acct-real-test');
    expect(reloaded.single.items.length, 1);
    expect(reloaded.single.items.single.qty, 3);
    expect(t.takeException(), isNull);
  });
}

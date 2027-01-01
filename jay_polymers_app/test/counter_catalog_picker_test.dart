import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/supabase/catalog_category_commands.dart';
import 'package:jay_polymers_app/core/supabase/counter_commands.dart';
import 'package:jay_polymers_app/features/accountant/widgets/counter_catalog_picker.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _FakeCatalogDataSource implements CounterCatalogDataSource {
  final List<Variant> pipesVariants;
  _FakeCatalogDataSource({List<Variant>? pipesVariants})
      : pipesVariants = pipesVariants ??
            [
              Variant(
                id: 'v-pipe-20',
                seriesId: 's-pvc',
                name: 'PVC Pipe 20mm',
                sku: 'KIS-20',
                mrp: 1000,
                stdPkgQty: 1,
                boxPkgQty: 1,
                gstRatePct: 18,
                tallyUnit: 'Nos',
                currentDiscountRate: 10,
                catalogBrand: 'Kisan',
                catalogSeries: 'PVC Pipes',
                createdAt: DateTime(2026),
              ),
            ];

  @override
  Future<List<Brand>> loadBrands() async => [
        Brand(id: 'b-kisan', name: 'Kisan', createdAt: DateTime(2026)),
      ];

  @override
  Future<List<CatalogCategory>> loadCategories(String brandId) async => const [
        CatalogCategory(
          id: 'c-all',
          brandId: 'b-kisan',
          systemKey: 'ALL',
          name: 'All Products',
          productCount: 1,
        ),
        CatalogCategory(
          id: 'c-pipes',
          brandId: 'b-kisan',
          systemKey: 'PIPES',
          name: 'Pipes',
          productCount: 1,
          discountDisplayLabel: '10% OFF',
        ),
        CatalogCategory(
          id: 'c-agri',
          brandId: 'b-kisan',
          name: 'Agriculture',
          productCount: 1,
          discountDisplayLabel: '10% OFF',
        ),
      ];

  @override
  Future<List<Series>> loadSeries(String brandId, String categoryId) async => [
        Series(
          id: 's-pvc',
          brandId: brandId,
          name: 'PVC Pipes',
          createdAt: DateTime(2026),
          productCount: pipesVariants.length,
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
    final q = query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? pipesVariants
        : pipesVariants
            .where((v) =>
                v.name.toLowerCase().contains(q) ||
                (v.sku?.toLowerCase().contains(q) ?? false))
            .toList();
    final start = page * pageSize;
    final slice = start >= filtered.length
        ? <Variant>[]
        : filtered.sublist(start, (start + pageSize).clamp(0, filtered.length));
    return CatalogPage(
      items: slice,
      page: page,
      pageSize: pageSize,
      hasMore: start + slice.length < filtered.length,
      totalCount: filtered.length,
      catalogRevision: 1,
    );
  }
}

void main() {
  testWidgets(
      'navigates Brand -> Category -> Series -> Products, merges Pipes + Agriculture adds into one line (Scenario D qty 5)',
      (t) async {
    await t.binding.setSurfaceSize(const Size(1280, 820));
    final basket = <String, int>{};
    final ds = _FakeCatalogDataSource();

    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => CounterCatalogPicker.show(
              context,
              dataSource: ds,
              isTallyMode: true,
              loadStockAvailability: (_) async => const {
                'v-pipe-20': CounterStockAvailability(
                  variantId: 'v-pipe-20',
                  stockItemName: 'Tally PVC Pipe 20mm',
                  guid: 'guid-pvc-20',
                  status: 'VERIFIED',
                  unit: 'Nos',
                  availableQty: 25,
                ),
              },
              qtyInBasket: (id) => basket[id] ?? 0,
              onAddVariant: (v, qty) async {
                basket[v.id] = (basket[v.id] ?? 0) + qty;
                return true;
              },
            ),
            child: const Text('Browse Catalog'),
          ),
        ),
      ),
    ));

    await t.tap(find.text('Browse Catalog'));
    await t.pumpAndSettle();

    // Brand -> Pipes -> PVC Pipes -> Add qty 2
    await t.tap(find.text('Kisan'));
    await t.pumpAndSettle();
    expect(find.text('Pipes'), findsOneWidget);
    expect(find.text('Agriculture'), findsOneWidget);
    // No admin category creation controls inside counter picker!
    expect(find.text('+ Add Custom Category'), findsNothing);

    await t.tap(find.text('Pipes'));
    await t.pumpAndSettle();
    await t.tap(find.text('PVC Pipes'));
    await t.pumpAndSettle();

    expect(find.text('PVC Pipe 20mm'), findsOneWidget);
    expect(find.textContaining('10% off'), findsOneWidget);
    expect(find.text('Avail: 25 Nos'), findsOneWidget);

    await t.tap(find.byIcon(Icons.add_circle_outline));
    await t.pumpAndSettle();
    await t.tap(find.text('Add to Bill'));
    await t.pumpAndSettle();
    expect(basket['v-pipe-20'], 2);
    expect(find.text('In Bill: 2'), findsOneWidget);

    // Back via breadcrumb to Kisan -> Agriculture -> PVC Pipes -> Add qty 3
    await t.tap(find.text('Kisan'));
    await t.pumpAndSettle();
    await t.tap(find.text('Agriculture'));
    await t.pumpAndSettle();
    await t.tap(find.text('PVC Pipes'));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.add_circle_outline));
    await t.tap(find.byIcon(Icons.add_circle_outline));
    await t.pumpAndSettle();
    await t.tap(find.text('Add to Bill'));
    await t.pumpAndSettle();

    // Single merged line with qty 5!
    expect(basket.length, 1);
    expect(basket['v-pipe-20'], 5);
    expect(find.text('In Bill: 5'), findsOneWidget);

    // Close picker -> parent screen intact
    await t.tap(find.text('Return to Bill'));
    await t.pumpAndSettle();
    expect(find.text('Browse Catalog'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('mobile modal paginates beyond first page with Load More', (t) async {
    await t.binding.setSurfaceSize(const Size(390, 844));
    final items = List.generate(
      12,
      (i) => Variant(
        id: 'vp-$i',
        seriesId: 's-pvc',
        name: 'Item $i',
        sku: 'SKU-$i',
        mrp: 100,
        stdPkgQty: 1,
        boxPkgQty: 1,
        gstRatePct: 18,
        tallyUnit: 'Nos',
        createdAt: DateTime(2026),
      ),
    );
    final ds = _FakeCatalogDataSource(pipesVariants: items);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CounterCatalogPicker(
          dataSource: ds,
          pageSize: 5,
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
    await t.tap(find.text('PVC Pipes'));
    await t.pumpAndSettle();

    expect(find.text('Showing 5 of 12 products'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}

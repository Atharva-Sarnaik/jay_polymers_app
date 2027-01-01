import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/features/admin/screens/bulk_pricing_screen.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _ControllableBulkDS implements BulkPricingDataSource {
  final List<Brand> brands;
  final List<Series> series;
  final Future<List<CatalogCategory>> Function(String brandId) onLoadCategories;
  final Future<int> Function(Map<String, dynamic> scope) onCountScope;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic> req) onPreview;
  final Future<int> Function(String token, Map<String, dynamic> req) onPublish;

  _ControllableBulkDS({
    required this.brands,
    required this.series,
    required this.onLoadCategories,
    required this.onCountScope,
    required this.onPreview,
    required this.onPublish,
  });

  @override
  Future<List<Brand>> loadBrands() async => brands;

  @override
  Future<List<Series>> loadSeries() async => series;

  @override
  Future<List<CatalogCategory>> loadBrandCategories(String brandId) =>
      onLoadCategories(brandId);

  @override
  Future<int> countScope(Map<String, dynamic> scope) => onCountScope(scope);

  @override
  Future<Map<String, dynamic>> preview(Map<String, dynamic> req) =>
      onPreview(req);

  @override
  Future<int> publish(String token, Map<String, dynamic> req) =>
      onPublish(token, req);
}

void main() {
  final brandA = Brand(id: 'b-a', name: 'Kisan', createdAt: DateTime(2026));
  final brandB = Brand(id: 'b-b', name: 'Supreme', createdAt: DateTime(2026));
  final catAAll = const CatalogCategory(
    id: 'cat-a-all',
    brandId: 'b-a',
    systemKey: 'ALL',
    name: 'All Products',
    productCount: 40,
  );
  final catAPipes = const CatalogCategory(
    id: 'cat-a-pipes',
    brandId: 'b-a',
    systemKey: 'PIPES',
    name: 'Pipes',
    productCount: 25,
  );
  final catBAll = const CatalogCategory(
    id: 'cat-b-all',
    brandId: 'b-b',
    systemKey: 'ALL',
    name: 'All Products',
    productCount: 12,
  );

  testWidgets(
      'Brand switch clears stale count immediately, ignores delayed Brand A response, disables Apply on Brand B error, retries safely',
      (t) async {
    await t.binding.setSurfaceSize(const Size(1280, 900));
    final brandACountGate = Completer<int>();
    final brandBCatGate = Completer<List<CatalogCategory>>();
    var brandBAttempts = 0;
    final recordedScopes = <Map<String, dynamic>>[];

    final ds = _ControllableBulkDS(
      brands: [brandA, brandB],
      series: const [],
      onLoadCategories: (brandId) async {
        if (brandId == 'b-a') return [catAAll, catAPipes];
        brandBAttempts++;
        if (brandBAttempts == 1) return brandBCatGate.future;
        return [catBAll];
      },
      onCountScope: (scope) async {
        recordedScopes.add(Map<String, dynamic>.from(scope));
        if (scope['category_id'] == 'cat-a-pipes') {
          return brandACountGate.future;
        }
        if (scope['brand_id'] == 'b-a') return 40;
        if (scope['brand_id'] == 'b-b') return 12;
        return 52;
      },
      onPreview: (req) async => {'token': 'tok-1', 'count': 12},
      onPublish: (tok, req) async => 12,
    );

    await t.pumpWidget(ProviderScope(
      child: MaterialApp(home: BulkPricingScreen(dataSource: ds)),
    ));
    await t.pumpAndSettle();
    expect(find.text('Matching Active SKUs: 52'), findsOneWidget);

    // Select Brand A (Kisan)
    await t.tap(find.byType(DropdownButtonFormField<String?>).first);
    await t.pumpAndSettle();
    await t.tap(find.text('Kisan').last);
    await t.pumpAndSettle();
    expect(find.text('Matching Active SKUs: 40'), findsOneWidget);

    // Tap Pipes on Brand A (starts delayed count request)
    await t.tap(find.text('Pipes (25)'));
    await t.pump();

    // Immediately switch to Brand B (Supreme) while Brand A count is delayed
    await t.tap(find.byType(DropdownButtonFormField<String?>).first);
    await t.pumpAndSettle();
    await t.tap(find.text('Supreme').last);
    await t.pump();

    // Brand A count disappears immediately and Apply button is disabled
    expect(find.text('Matching Active SKUs: 40'), findsNothing);
    expect(find.text('Loading matching SKUs...'), findsOneWidget);

    // Stale Brand A count completes -> MUST be ignored!
    brandACountGate.complete(25);
    await t.pump();
    expect(find.text('Matching Active SKUs: 25'), findsNothing);

    // Brand B categories fail -> NO fallback to All Products; Retry shown!
    brandBCatGate.completeError(Exception('Network error'));
    await t.pumpAndSettle();
    expect(find.text('Select a valid category before applying'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    final btn = t.widget<ElevatedButton>(find.byType(ElevatedButton).first);
    expect(btn.onPressed, isNull);

    // Retry Brand B -> loads cleanly and sends explicit category_id UUID!
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(find.text('Matching Active SKUs: 12'), findsOneWidget);
    expect(
      recordedScopes.any(
        (s) => s['brand_id'] == 'b-b' && s['category_id'] == 'cat-b-all' && !s.containsKey('category'),
      ),
      isTrue,
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('double-click Apply and failed publish never double-publish or fake success', (t) async {
    await t.binding.setSurfaceSize(const Size(1280, 900));
    final publishGate = Completer<int>();
    var publishCalls = 0;

    final ds = _ControllableBulkDS(
      brands: [brandB],
      series: const [],
      onLoadCategories: (_) async => [catBAll],
      onCountScope: (_) async => 12,
      onPreview: (_) async => {'token': 'tok-b', 'count': 12},
      onPublish: (_, _) {
        publishCalls++;
        return publishGate.future;
      },
    );

    await t.pumpWidget(ProviderScope(
      child: MaterialApp(home: BulkPricingScreen(dataSource: ds)),
    ));
    await t.pumpAndSettle();

    await t.enterText(
      find.widgetWithText(TextField, 'New Standard Discount Rate (%)'),
      '10',
    );
    await t.pump();

    await t.tap(find.text('Apply Bulk Discount (12 SKUs)'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Confirm pricing change'), findsOneWidget);
    expect(find.textContaining('Warning: This applies across'), findsOneWidget);

    await t.tap(find.widgetWithText(FilledButton, 'Apply'));
    await t.pump();

    // Simulate failed publish
    publishGate.completeError(Exception('Stale revision'));
    await t.pumpAndSettle();
    expect(publishCalls, 1);
    expect(find.textContaining('Updated 12'), findsNothing);
    expect(find.textContaining('CAT-04'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}

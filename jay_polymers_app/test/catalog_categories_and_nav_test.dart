// ─────────────────────────────────────────────────────────────
// catalog_categories_and_nav_test.dart
// Permanent widget & unit tests for Brand -> Category -> Series
// -> Products hierarchy, role-based controls, mobile/desktop
// responsive grids, distinct counts, and multi-category cart
// deduplication (one product UUID = one cart line).
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:jay_polymers_app/shared/screens/brand_categories_screen.dart';
import 'package:jay_polymers_app/shared/widgets/catalog_helpers.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestAuth extends AuthNotifier {
  final AppRole testRole;
  _TestAuth(this.testRole);
  @override
  AuthState build() => AuthState(role: testRole);
}

List<CatalogCategory> _sampleCategories({required bool includeAdminRate}) => [
      CatalogCategory(
        id: 'c-all',
        brandId: 'b-kisan',
        systemKey: 'ALL',
        name: 'All Products',
        iconKey: 'apps',
        sortOrder: 0,
        productCount: 100,
        configuredDiscountPct: includeAdminRate ? 5.0 : null,
        discountDisplayLabel: 'Up to 15% OFF',
      ),
      CatalogCategory(
        id: 'c-pipes',
        brandId: 'b-kisan',
        systemKey: 'PIPES',
        name: 'Pipes',
        iconKey: 'pipes',
        sortOrder: 10,
        productCount: 60,
        configuredDiscountPct: includeAdminRate ? 10.0 : null,
        discountDisplayLabel: '10% OFF',
      ),
      CatalogCategory(
        id: 'c-fit',
        brandId: 'b-kisan',
        systemKey: 'FITTINGS',
        name: 'Fittings',
        iconKey: 'fittings',
        sortOrder: 20,
        productCount: 40,
        configuredDiscountPct: includeAdminRate ? 8.0 : null,
        discountDisplayLabel: '8% OFF',
      ),
      CatalogCategory(
        id: 'c-agri',
        brandId: 'b-kisan',
        name: 'Agriculture',
        iconKey: 'agriculture',
        sortOrder: 30,
        productCount: 20,
        configuredDiscountPct: includeAdminRate ? 15.0 : null,
        discountDisplayLabel: '15% OFF',
      ),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CatalogCategory & Series models', () {
    test('parses system and custom categories with distinct counts', () {
      final all = CatalogCategory.fromJson({
        'id': 'c1',
        'brand_id': 'b1',
        'system_key': 'ALL',
        'name': 'All Products',
        'sort_order': 0,
        'is_published': true,
        'catalog_version': 2,
        'product_count': 100,
        'configured_discount_pct': 5,
        'discount_display_label': 'Up to 15% OFF',
      });
      expect(all.isAllProducts, isTrue);
      expect(all.isSystemCategory, isTrue);
      expect(all.isCustom, isFalse);
      expect(all.productCount, 100);
      expect(all.discountDisplayLabel, 'Up to 15% OFF');

      final custom = CatalogCategory.fromJson({
        'id': 'c2',
        'brand_id': 'b1',
        'system_key': null,
        'name': 'Agriculture',
        'sort_order': 30,
        'is_published': true,
        'catalog_version': 1,
        'product_count': 20,
        'configured_discount_pct': null,
        'discount_display_label': '15% OFF',
      });
      expect(custom.isCustom, isTrue);
      expect(custom.isAllProducts, isFalse);
      expect(custom.configuredDiscountPct, isNull);
    });

    test('Series.fromJson reads product_count cleanly', () {
      final s = Series.fromJson({
        'id': 's1',
        'brand_id': 'b1',
        'name': 'PVC Pipes',
        'category': 'Pipes',
        'created_at': '2026-01-01T00:00:00Z',
        'product_count': 5,
      });
      expect(s.productCount, 5);
    });
  });

  group('BrandCategoriesScreen role permissions & responsiveness', () {
    Widget wrap({required AppRole role, required Size size}) {
      return ProviderScope(
        overrides: [
          authProvider.overrideWith(() => _TestAuth(role)),
          brandTitleProvider('b-kisan').overrideWith((_) async => 'Kisan'),
          brandCategoriesProvider('b-kisan').overrideWith(
            (_) async => _sampleCategories(includeAdminRate: role == AppRole.admin),
          ),
        ],
        child: MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(size: size),
            child: BrandCategoriesScreen(
              brandId: 'b-kisan',
              role: role,
              customerId: role == AppRole.employee ? 'cust-1' : null,
            ),
          ),
        ),
      );
    }

    testWidgets('Admin sees all category tiles, counts, menu, and + Add Custom Category', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(wrap(role: AppRole.admin, size: const Size(1280, 800)));
      await tester.pumpAndSettle();

      expect(find.text('All Products'), findsOneWidget);
      expect(find.text('Pipes'), findsOneWidget);
      expect(find.text('Fittings'), findsOneWidget);
      expect(find.text('Agriculture'), findsOneWidget);
      expect(find.text('100 items'), findsOneWidget);
      expect(find.text('20 items'), findsOneWidget);
      expect(find.text('+ Add Custom Category'), findsOneWidget);
      expect(find.byIcon(Icons.more_vert_rounded), findsNWidgets(4));
      expect(find.text('Catalog → Kisan'), findsOneWidget);
    });

    testWidgets('Customer sees category tiles without admin menu or Add tile', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(wrap(role: AppRole.customer, size: const Size(390, 844)));
      await tester.pumpAndSettle();

      expect(find.text('All Products'), findsOneWidget);
      expect(find.text('Pipes'), findsOneWidget);
      expect(find.text('Agriculture'), findsOneWidget);
      expect(find.text('+ Add Custom Category'), findsNothing);
      expect(find.byIcon(Icons.more_vert_rounded), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Accountant sees category tiles without admin management controls', (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(wrap(role: AppRole.accountant, size: const Size(900, 700)));
      await tester.pumpAndSettle();

      expect(find.text('All Products'), findsOneWidget);
      expect(find.text('+ Add Custom Category'), findsNothing);
      expect(find.byIcon(Icons.more_vert_rounded), findsNothing);
    });

    testWidgets('Sales Rep sees category tiles without admin management controls', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(wrap(role: AppRole.employee, size: const Size(390, 844)));
      await tester.pumpAndSettle();

      expect(find.text('Pipes'), findsOneWidget);
      expect(find.text('Agriculture'), findsOneWidget);
      expect(find.text('+ Add Custom Category'), findsNothing);
      expect(find.byIcon(Icons.more_vert_rounded), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('Multi-category cart identity deduplication', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('Adding same product discovered via Pipes and Agriculture keeps ONE line with combined qty', () {
      final container = ProviderContainer(
        overrides: [
          authProvider.overrideWith(() => _TestAuth(AppRole.admin)),
        ],
      );
      addTearDown(container.dispose);

      // Same product UUID discovered through Pipes (cat A) and Agriculture (cat B)
      final viaPipes = Variant(
        id: 'prod-p-uuid',
        seriesId: 'series-pvc',
        name: 'PVC Pipe 20mm',
        sku: 'KIS-P-20',
        mrp: 1000,
        currentDiscountRate: 10,
        createdAt: DateTime(2026),
        categoryIds: const ['cat-pipes', 'cat-agri'],
      );
      final viaAgri = Variant(
        id: 'prod-p-uuid',
        seriesId: 'series-pvc',
        name: 'PVC Pipe 20mm',
        sku: 'KIS-P-20',
        mrp: 1000,
        currentDiscountRate: 10,
        createdAt: DateTime(2026),
        categoryIds: const ['cat-pipes', 'cat-agri'],
      );

      final notifier = container.read(cartProvider.notifier);
      notifier.setVariantQty(viaPipes, 2);
      notifier.addItem(viaAgri);
      notifier.addItem(viaAgri);
      notifier.addItem(viaAgri);

      final items = container.read(cartProvider);
      expect(items, hasLength(1));
      expect(items.single.variant.id, 'prod-p-uuid');
      expect(items.single.qty, 5);
      expect(items.single.variant.discountedMrp, 900.0);
    });
  });
}

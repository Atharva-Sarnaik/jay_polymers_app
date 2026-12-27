import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:jay_polymers_app/shared/widgets/series_category_bar.dart';

class _TestAuthNotifier extends AuthNotifier {
  @override
  AuthState build() => const AuthState(
    user: sb.User(
      id: 'test-user-1',
      appMetadata: {'app_role': 'employee'},
      userMetadata: {},
      aud: 'authenticated',
      createdAt: '',
    ),
    role: AppRole.employee,
  );
}

void main() {
  group('AppRoleExt', () {
    test('parses valid roles and returns null for missing or unknown roles', () {
      expect(AppRoleExt.fromString('admin'), AppRole.admin);
      expect(AppRoleExt.fromString('accountant'), AppRole.accountant);
      expect(AppRoleExt.fromString('customer'), AppRole.customer);
      expect(AppRoleExt.fromString('employee'), AppRole.employee);
      expect(AppRoleExt.fromString(null), isNull);
      expect(AppRoleExt.fromString(''), isNull);
      expect(AppRoleExt.fromString('unknown'), isNull);
    });
  });

  group('Pricing models', () {
    test('Variant.discountedMrp applies currentDiscountRate', () {
      final variant = Variant(
        id: 'v1',
        seriesId: 's1',
        name: 'Elbow 90',
        mrp: 200.0,
        currentDiscountRate: 15.0,
        createdAt: DateTime(2026, 1, 1),
      );
      expect(variant.discountedMrp, closeTo(170.0, 0.001));
    });

    test('OrderLineItem computes compound std + additional discount', () {
      const item = OrderLineItem(
        id: 'li1',
        orderId: 'o1',
        variantId: 'v1',
        qty: 4,
        mrpSnapshot: 100.0,
        stdDiscountRateSnapshot: 10.0,
        additionalDiscountRate: 5.0,
      );
      // 100 * 0.90 * 0.95 = 85.50 per unit; * 4 = 342.0
      expect(item.computedUnitPrice, closeTo(85.5, 0.001));
      expect(item.computedLineTotal, closeTo(342.0, 0.001));
    });
  });

  group('CartNotifier', () {
    late ProviderContainer container;
    late Variant v1;
    late Variant v2;

    setUp(() {
      container = ProviderContainer(
        overrides: [authProvider.overrideWith(_TestAuthNotifier.new)],
      );
      v1 = Variant(
        id: 'v1',
        seriesId: 's1',
        name: 'Pipe 20mm',
        mrp: 100.0,
        currentDiscountRate: 10.0,
        createdAt: DateTime(2026, 1, 1),
      );
      v2 = Variant(
        id: 'v2',
        seriesId: 's1',
        name: 'Pipe 25mm',
        mrp: 200.0,
        currentDiscountRate: 20.0,
        createdAt: DateTime(2026, 1, 1),
      );
    });

    tearDown(() => container.dispose());

    test('addItem, setQty, removeItem, and totals work correctly', () {
      final notifier = container.read(cartProvider.notifier);

      notifier.addItem(v1);
      notifier.addItem(v1);
      notifier.setVariantQty(v2, 3);

      expect(notifier.qtyFor('v1'), 2);
      expect(notifier.qtyFor('v2'), 3);
      expect(notifier.itemCount, 2);
      // MRP: 2*100 + 3*200 = 800
      expect(notifier.totalMrp, closeTo(800.0, 0.001));
      // Discounted: 2*90 + 3*160 = 180 + 480 = 660
      expect(notifier.totalAfterDiscount, closeTo(660.0, 0.001));

      notifier.setQty('v1', 0);
      expect(notifier.qtyFor('v1'), 0);
      expect(notifier.itemCount, 1);

      notifier.clear();
      expect(notifier.itemCount, 0);
    });
  });

  group('Series Pipes vs Fittings classification', () {
    test('Series.fromJson parses Pipes and defaults unknown/null to Fittings', () {
      final pipe = Series.fromJson({
        'id': 's1',
        'brand_id': 'b1',
        'name': 'Suction Pipe',
        'category': 'Pipes',
        'created_at': '2026-01-01T00:00:00Z',
      });
      final fitting = Series.fromJson({
        'id': 's2',
        'brand_id': 'b1',
        'name': 'PVC BEND',
        'created_at': '2026-01-01T00:00:00Z',
      });
      expect(pipe.category, 'Pipes');
      expect(fitting.category, 'Fittings');
    });

    test('Series.inferCategory distinguishes pipes from pipe fittings', () {
      expect(Series.inferCategory('PVC Pipe'), 'Pipes');
      expect(Series.inferCategory('Braided Gardan Pipe'), 'Pipes');
      expect(Series.inferCategory('Rain pipe 32/40 MM COCK'), 'Fittings');
      expect(Series.inferCategory('PVC HOSE NIPPLE'), 'Fittings');
      expect(Series.inferCategory('PVC BALL VALVE PL SH'), 'Fittings');
    });

    test('filterSeriesByCategory filters All, Pipes, and Fittings', () {
      final items = [
        Series(id: '1', brandId: 'b1', name: 'PVC Pipe', category: 'Pipes', createdAt: DateTime(2026)),
        Series(id: '2', brandId: 'b1', name: 'Suction Pipe', category: 'Pipes', createdAt: DateTime(2026)),
        Series(id: '3', brandId: 'b1', name: 'PVC Bend', category: 'Fittings', createdAt: DateTime(2026)),
      ];
      expect(filterSeriesByCategory(items, 'All').length, 3);
      expect(filterSeriesByCategory(items, 'Pipes').map((e) => e.id).toList(), ['1', '2']);
      expect(filterSeriesByCategory(items, 'Fittings').map((e) => e.id).toList(), ['3']);
    });
  });
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  group('AppRoleExt', () {
    test('parses valid roles and defaults unknown to employee', () {
      expect(AppRoleExt.fromString('admin'), AppRole.admin);
      expect(AppRoleExt.fromString('accountant'), AppRole.accountant);
      expect(AppRoleExt.fromString('customer'), AppRole.customer);
      expect(AppRoleExt.fromString('employee'), AppRole.employee);
      expect(AppRoleExt.fromString(null), AppRole.employee);
      expect(AppRoleExt.fromString('unknown'), AppRole.employee);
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
      container = ProviderContainer();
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
}

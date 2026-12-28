// Run from the nested Flutter application with the synthetic test configuration.
// flutter test --no-pub --dart-define-from-file=config/test.example.json <path-to-this-file>
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/config/app_config.dart';
import 'package:jay_polymers_app/features/customer/providers/customer_provider.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _CustomerAuth extends AuthNotifier {
  @override
  AuthState build() => const AuthState(
    user: sb.User(id: 'user1', appMetadata: {'app_role': 'customer'},
        userMetadata: {}, aud: 'authenticated', createdAt: ''),
    role: AppRole.customer,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final mode in ['scoped', 'auto', 'manual']) {
    test('Editing a continuous $mode line during checkout retains the correct remainder', () async {
      const a = Customer(id: 'A', name: 'Dealer A');
      const b = Customer(id: 'B', name: 'Dealer B');
      final key = '${AppConfig.target.cartKey}_user1';
      final scoped = '${key}_A';
      String seed(int qty) => jsonEncode([
        {'id': 'pipe', 'name': 'Pipe', 'series_id': 's', 'mrp': 10.0, 'qty': qty},
      ]);
      SharedPreferences.setMockInitialValues({
        (mode == 'scoped' ? scoped : key): seed(2),
        '${key}_B': seed(7),
      });
      Future<ProviderContainer> start() async {
        final c = ProviderContainer(overrides: [
          authProvider.overrideWith(() => _CustomerAuth()),
          activeDealerMembershipsProvider.overrideWith((ref) async =>
              mode == 'manual' ? [a, b] : [a]),
          currentCustomerProvider.overrideWith((ref) async => a),
        ]);
        await c.read(activeDealerMembershipsProvider.future);
        await c.read(currentCustomerProvider.future);
        c.read(cartProvider);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        return c;
      }

      final c = await start();
      final cart = c.read(cartProvider.notifier);
      if (mode == 'manual') {
        expect(await cart.recoverLegacyCartToDealer('A'), isTrue);
      }
      expect(cart.qtyFor('pipe'), 2);
      final snapshot = cart.captureCheckoutSnapshot(operationId: 'op1');
      cart.setQty('pipe', 6);
      expect(cart.qtyFor('pipe'), 6);
      await cart.clearSubmittedBasketFromSnapshot(snapshot);
      final memory = cart.qtyFor('pipe');
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final saved = jsonDecode(prefs.getString(scoped)!).single['qty'];
      expect(prefs.getString('${key}_B'), seed(7));
      c.dispose();
      SharedPreferences.resetStatic();
      final restored = await start();
      final restarted = restored.read(cartProvider.notifier).qtyFor('pipe');
      restored.dispose();
      expect([memory, saved, restarted], [4, 4, 4],
          reason: 'Keep 4 new units without restoring the 2 already submitted');
    });
  }
}

// Run from the nested Flutter application with the synthetic test configuration.
// flutter test --no-pub --dart-define-from-file=config/test.example.json <path-to-this-file>
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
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

class _OneFailedDelete extends InMemorySharedPreferencesStore {
  final String keyToFail;
  final bool throwOnFailure;
  bool failed = false;

  _OneFailedDelete(this.keyToFail, this.throwOnFailure, String seed)
      : super.withData({keyToFail: seed});

  @override
  Future<bool> remove(String key) async {
    if (key == keyToFail && !failed) {
      failed = true;
      if (throwOnFailure) throw StateError('Simulated delete failure');
      return false;
    }
    return super.remove(key);
  }
}

Future<ProviderContainer> _start() async {
  SharedPreferences.resetStatic();
  final c = ProviderContainer(overrides: [
    authProvider.overrideWith(() => _CustomerAuth()),
    activeDealerMembershipsProvider.overrideWith((ref) async =>
        const [Customer(id: 'A', name: 'Dealer A')]),
  ]);
  await c.read(currentCustomerProvider.future);
  c.read(cartProvider);
  // CartNotifier currently launches the restore without exposing its Future.
  await Future<void>.delayed(const Duration(milliseconds: 100));
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final throws in [false, true]) {
    for (final nextQty in [0, 2, 4, 6]) {
      test('Delete throws=$throws, 4 submitted, fresh quantity $nextQty survives restart', () async {
        final key = 'flutter.${AppConfig.target.cartKey}_user1_A';
        final seed = jsonEncode([{
          'id': 'pipe', 'name': 'Pipe', 'series_id': 's', 'mrp': 10.0, 'qty': 4,
        }]);
        final store = _OneFailedDelete(key, throws, seed);
        final original = SharedPreferencesStorePlatform.instance;
        addTearDown(() {
          SharedPreferences.resetStatic();
          SharedPreferencesStorePlatform.instance = original;
        });
        SharedPreferencesStorePlatform.instance = store;
        final c = await _start();
        try {
          final cart = c.read(cartProvider.notifier);
          final item = c.read(cartProvider).single;
          expect(item.qty, 4);
          // Simulate completion of an already accepted order.
          await cart.clearSubmittedBasket(
            expectedUserId: 'user1',
            expectedScopeId: 'A',
            submittedQtyByVariantId: {'pipe': 4},
          );
          expect(c.read(cartProvider), isEmpty);
          if (nextQty > 0) {
            cart.setVariantQty(item.variant, nextQty);
            await Future<void>.delayed(const Duration(milliseconds: 100));
            expect(cart.qtyFor('pipe'), nextQty);
            final saved = (await store.getAll())[key] as String;
            expect(jsonDecode(saved).single['qty'], nextQty,
                reason: 'Check the fresh basket was saved before restart.');
          }
        } finally {
          c.dispose();
        }
        for (var restart = 1; restart <= 2; restart++) {
          final restored = await _start();
          try {
            expect(restored.read(cartProvider.notifier).qtyFor('pipe'), nextQty,
                reason: 'Restart $restart must not apply the prior checkout twice.');
          } finally {
            restored.dispose();
          }
        }
      });
    }
  }
}

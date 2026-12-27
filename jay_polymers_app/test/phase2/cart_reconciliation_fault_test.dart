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


// These are black-box restart checks except for the storage fault hooks.
// If keys change, port the hooks to the equivalent durability boundaries.
enum Fault { partialSave, freshRevision, freshBody, recoveryMarker }

class _Storage extends InMemorySharedPreferencesStore {
  final String basket;
  final String revision;
  final String marker;
  final Fault fault;
  final bool shouldThrow;
  bool rejectedWrite = false;
  bool rejectedDelete = false;
  bool rejectedMarker = false;

  _Storage(this.basket, this.revision, this.marker, this.fault, this.shouldThrow,
      Map<String, Object> initial) : super.withData(initial);

  bool reject() {
    if (shouldThrow) throw StateError('Injected storage failure');
    return false;
  }

  @override
  Future<bool> remove(String key) async {
    if (!rejectedDelete && key == basket &&
        (fault == Fault.freshRevision || fault == Fault.freshBody)) {
      rejectedDelete = true;
      return reject();
    }
    if (key == marker && fault == Fault.recoveryMarker && !rejectedMarker) {
      rejectedMarker = true;
      return reject();
    }
    return super.remove(key);
  }

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (!rejectedWrite && key == (fault == Fault.freshRevision ? revision : basket)) {
      rejectedWrite = true;
      return reject();
    }
    return super.setValue(type, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final fault in Fault.values) {
    for (final shouldThrow in [false, true]) {
      test('$fault throws=$shouldThrow over two cold restarts', () async {
        final root = 'flutter.${AppConfig.target.cartKey}';
        final key = '${root}_user1_A';
        final b = '${root}_user1_B';
        String seed(int qty) => jsonEncode([{
          'id': 'pipe', 'name': 'Pipe', 'series_id': 's', 'mrp': 10.0, 'qty': qty,
        }]);
        final store = _Storage(key, '${root}_rev_user1_A',
            '${root}_submitted_user1_A', fault, shouldThrow, {key: seed(4), b: seed(7)});
        final previous = SharedPreferencesStorePlatform.instance;
        addTearDown(() {
          SharedPreferences.resetStatic();
          SharedPreferencesStorePlatform.instance = previous;
        });
        SharedPreferencesStorePlatform.instance = store;
        final partial = fault == Fault.partialSave || fault == Fault.recoveryMarker;
        final c = await _start();
        try {
          final cart = c.read(cartProvider.notifier);
          final line = c.read(cartProvider).single;
          expect(line.qty, 4);
          // In the partial case, 2 were submitted and 2 added before completion.
          await cart.clearSubmittedBasket(expectedUserId: 'user1', expectedScopeId: 'A',
              submittedQtyByVariantId: {'pipe': partial ? 2 : 4});
          expect(cart.qtyFor('pipe'), partial ? 2 : 0);
          if (fault != Fault.recoveryMarker) {
            cart.setVariantQty(line.variant, 6);
            await Future<void>.delayed(const Duration(milliseconds: 120));
            expect(cart.qtyFor('pipe'), 6);
            if (fault != Fault.freshBody) {
              expect(jsonDecode((await store.getAll())[key] as String).single['qty'], 6);
            }
          }
          expect(store.rejectedWrite, isTrue, reason: 'Ensure fault injection ran');
          if (!partial) expect(store.rejectedDelete, isTrue);
        } finally {
          c.dispose();
        }
        final seen = <int>[];
        for (int i = 0; i < 2; i++) {
          final restarted = await _start();
          try {
            seen.add(restarted.read(cartProvider.notifier).qtyFor('pipe'));
          } finally {
            restarted.dispose();
          }
        }
        expect((await store.getAll())[b], seed(7), reason: 'Dealer B changed');
        if (fault == Fault.recoveryMarker) {
          expect(store.rejectedMarker, isTrue);
          expect(seen, [2, 2], reason: 'A failed marker delete cannot deduct twice');
        } else if (fault == Fault.freshBody) {
          // A failed save may result in no durable new cart or a successfully
          // recovered new one. It must never revive the accepted four units.
          expect(seen, anyOf(equals([0, 0]), equals([6, 6])),
              reason: 'Never bring back the already submitted order');
        } else {
          expect(seen, [6, 6], reason: 'The new saved quantity is already net of checkout');
        }
      });
    }
  }
}

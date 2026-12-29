import 'package:jay_polymers_app/core/db/checkout_review.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/config/app_settings_provider.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/providers/connectivity_provider.dart';
import 'package:jay_polymers_app/core/config/app_config.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';
import 'package:jay_polymers_app/features/customer/providers/customer_provider.dart';
import 'package:jay_polymers_app/features/customer/screens/customer_cart_screen.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _ActiveCustomerAuth extends AuthNotifier {
  @override
  AuthState build() => const AuthState(
        user: sb.User(
          id: 'cust-user-1',
          appMetadata: {'app_role': 'customer'},
          userMetadata: {},
          aud: 'authenticated',
          createdAt: '',
        ),
        role: AppRole.customer,
      );
}

class _PauseDelete extends InMemorySharedPreferencesStore {
  _PauseDelete(this.key, String value) : super.withData({key: value});
  final String key;
  final entered = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<bool> remove(String k) async {
    if (k == key && !entered.isCompleted) {
      entered.complete();
      await resume.future;
    }
    return super.remove(k);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('jay_p2_pending_');
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(File('${tempDir.path}/db.sqlite')));
  });
  tearDown(() async {
    await LocalDatabase.instance.closeAndReset();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });
  test('Adding an unrelated SKU during local checkout cleanup survives', () async {
    final key = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-A';
    final store = _PauseDelete(key, jsonEncode([
      {'id': 'pipe', 'name': 'Pipe', 'series_id': 's', 'mrp': 10.0, 'qty': 2}
    ]));
    final original = SharedPreferencesStorePlatform.instance;
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = store;
    const a = Customer(id: 'dealer-A', name: 'Dealer A');
    final c = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _ActiveCustomerAuth()),
      activeDealerMembershipsProvider.overrideWith((ref) async => [a]),
      currentCustomerProvider.overrideWith((ref) async => a),
    ]);
    addTearDown(() {
      if (!store.resume.isCompleted) store.resume.complete();
      c.dispose();
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = original;
    });
    await c.read(activeDealerMembershipsProvider.future);
    await c.read(currentCustomerProvider.future);
    final cart = c.read(cartProvider.notifier);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(cart.qtyFor('pipe'), 2);
    final cleanup = cart.clearSubmittedBasket(expectedUserId: 'cust-user-1',
        expectedScopeId: a.id, submittedQtyByVariantId: {'pipe': 2});
    await store.entered.future.timeout(const Duration(seconds: 3));
    cart.addItem(Variant(id: 'elbow', name: 'Elbow', seriesId: 's',
        mrp: 12, createdAt: DateTime(2026)));
    expect(cart.qtyFor('elbow'), 1);
    store.resume.complete();
    await cleanup;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final saved = jsonDecode((await store.getAll())[key] as String? ?? '[]') as List;
    expect([cart.qtyFor('pipe'), cart.qtyFor('elbow'),
      for (final item in saved) item['id'], for (final item in saved) item['qty']],
      [0, 1, 'elbow', 1]);
  });
  for (final online in [true, false]) {
    for (final replace in [false, true]) {
      testWidgets('Pending checkout online=$online replacement=$replace',
          (tester) async {
        const a = Customer(id: 'dealer-A', name: 'Dealer A', isUnlimitedCredit: true);
        const b = Customer(id: 'dealer-B', name: 'Dealer B', isUnlimitedCredit: true);
        final key = '${AppConfig.target.cartKey}_cust-user-1_dealer-A';
        final keyB = '${AppConfig.target.cartKey}_cust-user-1_dealer-B';
        String seed(int qty) => jsonEncode([{
          'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 100.0,
          'std_pkg_qty': 1, 'box_pkg_qty': 1, 'qty': qty,
        }]);
        SharedPreferences.setMockInitialValues({key: seed(2), keyB: seed(7)});
        final onlineDone = Completer<OrderSubmissionResult>();
        final offlineDone = Completer<void>();
        final started = Completer<void>();
        String? capturedDraftId;
        final calls = <int>[];
        final visible = StateProvider<bool>((ref) => true);
        await tester.pumpWidget(ProviderScope(
          overrides: [
            authProvider.overrideWith(() => _ActiveCustomerAuth()),
            activeDealerMembershipsProvider.overrideWith((ref) async => [a, b]),
            currentCustomerProvider.overrideWith((ref) async => a),
            appSettingsProvider.overrideWith((ref) async => const AppSettings(
                id: 's1', customerSelfOrderEnabled: true, enforceCreditLimit: false)),
            isOnlineProvider.overrideWithValue(online),
            checkoutReviewProvider.overrideWithValue(null), // This fixture supplies its own offline/test transport.
            customerOnlineSubmitProvider.overrideWithValue(
                ({required customerId, required localDraftId, required items}) {
              expect(online, isTrue);
              capturedDraftId = localDraftId;
              calls.add(items.single.qty);
              if (!started.isCompleted) started.complete();
              return onlineDone.future;
            }),
            customerOfflineSaveProvider.overrideWithValue(
                ({required localId, required customerId, required customerName,
                  required items, required ownerUserId}) {
              expect(online, isFalse);
              calls.add(items.single.qty);
              if (!started.isCompleted) started.complete();
              return offlineDone.future;
            }),
          ],
          child: Consumer(builder: (_, ref, _) => MaterialApp(
            home: ref.watch(visible) ? const CustomerCartScreen() : const Scaffold(),
          )),
        ));
        await tester.pumpAndSettle();
        final submit = find.text('Submit Order');
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pump();
        await tester.runAsync(() => started.future.timeout(const Duration(seconds: 5)));
        expect(calls, [2]);
        final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
        final sub = c.listen(cartProvider, (_, _) {});
        addTearDown(sub.close);
        final cart = c.read(cartProvider.notifier);
        final pipe = c.read(cartProvider).single.variant;
        c.read(visible.notifier).state = false;
        await tester.pumpAndSettle();
        final prefs = await SharedPreferences.getInstance();
        if (replace) {
          cart.removeItem(pipe.id);
          await tester.pumpAndSettle();
          await prefs.reload();
          expect(prefs.getString(key), isNull, reason: 'Old basket was emptied');
        }
        cart.setVariantQty(pipe, 6);
        await tester.pumpAndSettle();
        await prefs.reload();
        int saved(String k) => prefs.getString(k) == null
            ? 0 : jsonDecode(prefs.getString(k)!).single['qty'] as int;
        expect(saved(key), 6);
        if (online) {
          onlineDone.complete(OrderSubmissionResult.fromRpc({
            'order_id': 'rem-p2-1',
            'customer_id': 'dealer-A',
            'submitted_by_user_id': 'cust-user-1',
            'local_draft_id': capturedDraftId,
            'deduplicated': false,
            'items': [{'variant_id': 'pipe', 'qty': 2}],
            'line_count': 1,
          }));
        } else {
          offlineDone.complete();
        }
        await tester.pumpAndSettle();
        await prefs.reload();
        expect(calls, [2]);
        expect(saved(keyB), 7);
        final expected = replace ? 6 : 4;
        expect([cart.qtyFor('pipe'), saved(key)], [expected, expected],
            reason: 'Only deduct units still belonging to the submitted basket');
      });
    }
  }
}

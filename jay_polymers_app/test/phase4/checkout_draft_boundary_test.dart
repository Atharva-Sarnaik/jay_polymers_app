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

class _PauseDraft extends InMemorySharedPreferencesStore {
  _PauseDraft(Map<String,Object> initial):super.withData(initial);
  final entered=Completer<void>();
  final resume=Completer<void>();
  @override
  Future<bool> setValue(String type,String key,Object value) async {
    if(key.contains('_draft_') && !entered.isCompleted){
      entered.complete();
      await resume.future;
    }
    return super.setValue(type,key,value);
  }
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('jay_p4_boundary_');
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(File('${tempDir.path}/db.sqlite')));
  });
  tearDown(() async {
    await LocalDatabase.instance.closeAndReset();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });
  for (final online in [true, false]) {
    for (final replace in [false, true]) {
      testWidgets('Edit during draft write online=$online replacement=$replace',
          (tester) async {
        const a = Customer(id: 'dealer-A', name: 'Dealer A', isUnlimitedCredit: true);
        const b = Customer(id: 'dealer-B', name: 'Dealer B', isUnlimitedCredit: true);
        final key = '${AppConfig.target.cartKey}_cust-user-1_dealer-A';
        final keyB = '${AppConfig.target.cartKey}_cust-user-1_dealer-B';
        String seed(int qty) => jsonEncode([{
          'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 100.0,
          'std_pkg_qty': 1, 'box_pkg_qty': 1, 'qty': qty,
        }]);
        final original = SharedPreferencesStorePlatform.instance;
        SharedPreferences.resetStatic();
        final store=_PauseDraft({'flutter.$key':seed(2),'flutter.$keyB':seed(7)});
        SharedPreferencesStorePlatform.instance=store;
        addTearDown((){
          if(!store.resume.isCompleted) store.resume.complete();
          SharedPreferences.resetStatic();
          SharedPreferencesStorePlatform.instance=original;
        });
        final onlineDone = Completer<OrderSubmissionResult>();
        final offlineDone = Completer<void>();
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
              return onlineDone.future;
            }),
            customerOfflineSaveProvider.overrideWithValue(
                ({required localId, required customerId, required customerName,
                  required items, required ownerUserId}) {
              expect(online, isFalse);
              calls.add(items.single.qty);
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
        expect(store.entered.isCompleted,isTrue); expect(calls,isEmpty);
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
          expect(cart.qtyFor('pipe'),0);
        }
        cart.setVariantQty(pipe, 6);
        store.resume.complete();
        await tester.pumpAndSettle();
        await prefs.reload();
        int saved(String k) => prefs.getString(k) == null
            ? 0 : jsonDecode(prefs.getString(k)!).single['qty'] as int;
        expect(saved(key), 6);
        if (online) {
          onlineDone.complete(OrderSubmissionResult.fromRpc({
            'order_id': 'rem-boundary-1',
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

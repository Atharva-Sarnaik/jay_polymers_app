import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/config/app_config.dart';
import 'package:jay_polymers_app/core/db/checkout_coordinator.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _TestAuth extends AuthNotifier {
  final String uid;
  _TestAuth(this.uid);
  @override
  AuthState build() => AuthState(
        user: sb.User(
          id: uid,
          appMetadata: const {'app_role': 'employee'},
          userMetadata: const {},
          aud: 'authenticated',
          createdAt: '',
        ),
        role: AppRole.employee,
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late File dbFile;

  const dealer = Customer(id: 'dealer-A', name: 'Dealer A', isUnlimitedCredit: true);
  const settings = AppSettings(id: 's1', enforceCreditLimit: false);
  final pipe = Variant(
    id: 'pipe',
    seriesId: 's',
    name: 'Pipe',
    mrp: 100,
    gstRatePct: 18,
    tallyUnit: 'Nos',
    createdAt: DateTime(2026),
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jay_p45_matrix_');
    dbFile = File('${tempDir.path}/matrix.sqlite');
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
  });

  tearDown(() async {
    await LocalDatabase.instance.closeAndReset();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  ProviderContainer openCart() {
    final c = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      activeCustomerProvider.overrideWith((ref) => dealer),
    ]);
    c.listen(cartProvider, (_, _) {});
    return c;
  }

  test('R01: corrupt SP JSON and stale SP mirror both yield to SQLite across two cold restarts', () async {
    final spKey = '${AppConfig.target.cartKey}_user-A_dealer-A';
    final itemsJson = jsonEncode([
      {
        'id': pipe.id,
        'series_id': pipe.seriesId,
        'name': pipe.name,
        'mrp': pipe.mrp,
        'std_pkg_qty': pipe.stdPkgQty,
        'box_pkg_qty': pipe.boxPkgQty,
        'gst_rate_pct': pipe.gstRatePct,
        'tally_unit': pipe.tallyUnit,
        'current_discount_rate': 0.0,
        'created_at': pipe.createdAt.toIso8601String(),
        'qty': 6,
        'line_id': 'line-6',
      }
    ]);
    await OfflineRepository.saveScopedCartToDb(
      ownerUserId: 'user-A',
      scopeId: 'dealer-A',
      revision: 'rev-new',
      itemsJson: itemsJson,
    );

    // Restart 1: corrupt JSON in SP mirror
    SharedPreferences.setMockInitialValues({spKey: '{not valid json!!!'});
    final c1 = openCart();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(c1.read(cartProvider.notifier).qtyFor('pipe'), 6);
    c1.dispose();

    // Restart 2: verify repaired mirror + stale override still restores 6
    final staleJson = jsonEncode([
      {
        'id': pipe.id,
        'series_id': pipe.seriesId,
        'name': pipe.name,
        'mrp': pipe.mrp,
        'qty': 2,
      }
    ]);
    SharedPreferences.setMockInitialValues({spKey: staleJson});
    final c2 = openCart();
    addTearDown(c2.dispose);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(c2.read(cartProvider.notifier).qtyFor('pipe'), 6);
    final prefs = await SharedPreferences.getInstance();
    final repaired = jsonDecode(prefs.getString(spKey)!) as List;
    expect(repaired.single['qty'], 6);
  });

  test('R02: unchanged basket retains draft ID across restart; remove+re-add same qty allocates new ID', () async {
    final c1 = openCart();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final cart1 = c1.read(cartProvider.notifier);
    cart1.setVariantQty(pipe, 2);
    final op1 = cart1.beginCheckoutOperation();
    await cart1.ensurePendingDraftId(operation: op1);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    c1.dispose();

    // Restart with unchanged basket -> SAME draft ID
    await LocalDatabase.instance.closeAndReset();
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
    final c2 = openCart();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final cart2 = c2.read(cartProvider.notifier);
    expect(cart2.qtyFor('pipe'), 2);
    expect(cart2.beginCheckoutOperation().localDraftId, op1.localDraftId);

    // Remove and re-add SAME qty (2) -> NEW revision, NEW draft ID
    cart2.removeItem(pipe.id);
    cart2.setVariantQty(pipe, 2);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final op2 = cart2.beginCheckoutOperation();
    expect(op2.localDraftId, isNot(op1.localDraftId));
    c2.dispose();
  });

  test('R03/R04: foreground retry confirms exact match via lookup without resending, rejects malformed lookup, holds on lookup timeout, and retries only on authoritative absence', () async {
    Future<CheckoutOutcome> runCase(String scenario) async {
      await LocalDatabase.instance.closeAndReset();
      await dbFile.parent.create(recursive: true);
      if (await dbFile.exists()) await dbFile.delete();
      LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
      SharedPreferences.setMockInitialValues({});

      final c = openCart();
      addTearDown(c.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final cart = c.read(cartProvider.notifier);
      cart.setVariantQty(pipe, 2);
      final op = cart.beginCheckoutOperation();
      await cart.ensurePendingDraftId(operation: op);

      await OfflineRepository.persistOrderIdempotent(
        localId: op.localDraftId,
        customerId: dealer.id,
        customerName: dealer.name,
        items: op.items,
        ownerUserId: 'user-A',
      );
      final gen = await OfflineRepository.claimOrderForSyncWithGeneration(
        localId: op.localDraftId,
        ownerUserId: 'user-A',
        leaseOwner: 'old',
        leaseDuration: const Duration(seconds: -1),
      );
      if (scenario == 'confirmed') {
        await OfflineRepository.markOrderConfirmed(
          op.localDraftId,
          'rem-already',
          expectedLeaseOwner: 'old',
          expectedClaimGeneration: gen,
        );
      } else if (scenario == 'review') {
        await OfflineRepository.markOrderNeedsReview(
          op.localDraftId,
          StateError('bad'),
          expectedLeaseOwner: 'old',
          expectedClaimGeneration: gen,
        );
      } else {
        await OfflineRepository.markOrderAwaitingConfirmation(
          op.localDraftId,
          StateError('lost reply'),
          expectedLeaseOwner: 'old',
          expectedClaimGeneration: gen,
        );
      }

      var submits = 0;
      var lookups = 0;
      final outcome = await CheckoutCoordinator.execute(
        operation: op,
        customer: dealer,
        settings: settings,
        isOnline: true,
        cartNotifier: cart,
        creditCheck: (_) async => null,
        offlineSave: ({required localId, required customerId, required customerName, required items, required ownerUserId}) async {},
        lookupReceipt: ({required customerId, required localDraftId}) async {
          lookups++;
          if (scenario == 'lookup-timeout') throw TimeoutException('lookup timed out');
          if (scenario == 'lookup-absent') return const OrderReceiptLookupResult(found: false);
          if (scenario == 'lookup-malformed') {
            return OrderReceiptLookupResult.fromRpc({
              'found': true,
              'order_id': 'rem-bad',
              'customer_id': customerId,
              'submitted_by_user_id': 'user-A',
              'local_draft_id': localDraftId,
              'items': [{'variant_id': 'pipe', 'qty': 2}, null],
              'line_count': 1,
            });
          }
          return OrderReceiptLookupResult.fromRpc({
            'found': true,
            'order_id': 'rem-exact',
            'customer_id': customerId,
            'submitted_by_user_id': 'user-A',
            'local_draft_id': localDraftId,
            'items': [{'variant_id': 'pipe', 'qty': 2}],
            'line_count': 1,
            'payable_paise': 20000,
          });
        },
        onlineSubmit: ({required customerId, required localDraftId, required items}) async {
          submits++;
          return OrderSubmissionResult.fromRpc({
            'order_id': 'rem-retry',
            'customer_id': customerId,
            'submitted_by_user_id': 'user-A',
            'local_draft_id': localDraftId,
            'deduplicated': false,
            'items': items.map((e) => e.toJson()).toList(),
            'line_count': 1,
            'payable_paise': 20000,
          });
        },
      );

      if (scenario == 'lookup-exact') expect([lookups, submits], [1, 0]);
      if (scenario == 'lookup-malformed') expect([lookups, submits], [1, 0]);
      if (scenario == 'lookup-timeout') expect([lookups, submits], [1, 0]);
      if (scenario == 'lookup-absent') expect([lookups, submits], [1, 1]);
      if (scenario == 'confirmed') expect([lookups, submits], [0, 0]);
      if (scenario == 'review') expect([lookups, submits], [0, 0]);
      return outcome;
    }

    expect((await runCase('lookup-exact')).status, CheckoutOutcomeStatus.confirmed);
    expect((await runCase('lookup-malformed')).status, CheckoutOutcomeStatus.needsReview);
    expect((await runCase('lookup-timeout')).status, CheckoutOutcomeStatus.awaitingConfirmation);
    expect((await runCase('lookup-absent')).status, CheckoutOutcomeStatus.confirmed);
    expect((await runCase('confirmed')).status, CheckoutOutcomeStatus.confirmed);
    expect((await runCase('review')).status, CheckoutOutcomeStatus.needsReview);
  });

  test('R02: delayed ensurePendingDraftId for old 2-unit operation does not bind onto edited 6-unit SQLite cart', () async {
    final c = openCart();
    addTearDown(c.dispose);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final cart = c.read(cartProvider.notifier);
    cart.setVariantQty(pipe, 2);
    final op2 = cart.beginCheckoutOperation();
    await Future<void>.delayed(const Duration(milliseconds: 60));

    // Edit to 6 units before calling ensurePendingDraftId for old 2-unit op
    cart.setVariantQty(pipe, 6);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await cart.ensurePendingDraftId(operation: op2);

    final row = await OfflineRepository.readScopedCartFromDb(ownerUserId: 'user-A', scopeId: 'dealer-A');
    expect(row?['pending_draft_id'], isNull);
    expect(cart.beginCheckoutOperation().localDraftId, isNot(op2.localDraftId));
  });
}

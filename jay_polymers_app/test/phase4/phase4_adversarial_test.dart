import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:jay_polymers_app/core/db/checkout_coordinator.dart';
import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/config/app_config.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/core/db/sync_service.dart';
import 'package:jay_polymers_app/core/providers/connectivity_provider.dart';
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

  const dealerA = Customer(id: 'dealer-A', name: 'Dealer A', isUnlimitedCredit: true);
  const settings = AppSettings(id: 's1', enforceCreditLimit: false, roundOffEnabled: true);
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
    tempDir = await Directory.systemTemp.createTemp('jay_p4_adv_');
    dbFile = File('${tempDir.path}/adv.sqlite');
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
  });

  tearDown(() async {
    try {
      await LocalDatabase.instance.db.close();
    } catch (_) {}
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('Strict integer parsers reject NaN, Infinity, fractions, strings, bools, and allow signed round-off', () {
    expect(parseStrictNonNegativeInt(20000), 20000);
    expect(parseStrictNonNegativeInt(0), 0);
    expect(parseStrictNonNegativeInt(-1), isNull);
    expect(parseStrictNonNegativeInt(20000.5), isNull);
    expect(parseStrictNonNegativeInt(double.nan), isNull);
    expect(parseStrictNonNegativeInt(double.infinity), isNull);
    expect(parseStrictNonNegativeInt('20000'), isNull);
    expect(parseStrictNonNegativeInt(true), isNull);
    expect(parseStrictNonNegativeInt(null), isNull);

    expect(parseStrictSignedInt(-18), -18);
    expect(parseStrictSignedInt(35), 35);
    expect(parseStrictSignedInt(-18.5), isNull);
    expect(parseStrictSignedInt(double.negativeInfinity), isNull);

    final dupItems = OrderSubmissionResult.fromRpc({
      'order_id': 'rem-1',
      'customer_id': 'dealer-A',
      'submitted_by_user_id': 'user-A',
      'local_draft_id': 'draft-1',
      'deduplicated': false,
      'items': [
        {'variant_id': 'pipe', 'qty': 1},
        {'variant_id': 'pipe', 'qty': 1},
      ],
      'line_count': 2,
      'payable_paise': 20000,
    });
    expect(dupItems.itemsInvalid, isTrue);

    final strItem = OrderSubmissionResult.fromRpc({
      'order_id': 'rem-1',
      'customer_id': 'dealer-A',
      'submitted_by_user_id': 'user-A',
      'local_draft_id': 'draft-1',
      'deduplicated': false,
      'items': ['not-a-map'],
      'line_count': 1,
      'payable_paise': 20000,
    });
    expect(strItem.itemsInvalid, isTrue);

    final badRoundOff = OrderSubmissionResult.fromRpc({
      'order_id': 'rem-1',
      'customer_id': 'dealer-A',
      'submitted_by_user_id': 'user-A',
      'local_draft_id': 'draft-1',
      'deduplicated': false,
      'items': [{'variant_id': 'pipe', 'qty': 2}],
      'line_count': 1,
      'payable_paise': 20000,
      'round_off_paise': -18.5,
    });
    expect(badRoundOff.roundOffPaiseInvalid, isTrue);
    expect(badRoundOff.hasFinancialErrors, isTrue);
  });

  test('Concurrent foreground checkout and background SyncService send order only ONCE', () async {
    final c = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      activeCustomerProvider.overrideWith((ref) => dealerA),
      isOnlineProvider.overrideWithValue(true),
    ]);
    addTearDown(c.dispose);
    final sub = c.listen(cartProvider, (_, __) {});
    addTearDown(sub.close);

    await Future<void>.delayed(const Duration(milliseconds: 50));
    final cart = c.read(cartProvider.notifier);
    cart.setVariantQty(pipe, 2);
    final op = cart.beginCheckoutOperation();

    final fgStarted = Completer<void>();
    final fgRelease = Completer<OrderSubmissionResult>();
    int totalSends = 0;

    final fgFuture = CheckoutCoordinator.execute(
      operation: op,
      customer: dealerA,
      settings: settings,
      isOnline: true,
      cartNotifier: cart,
      creditCheck: (_) async => null,
      onlineSubmit: ({required customerId, required localDraftId, required items}) async {
        totalSends++;
        if (!fgStarted.isCompleted) fgStarted.complete();
        return fgRelease.future;
      },
      offlineSave: ({required localId, required customerId, required customerName, required items, required ownerUserId}) async {},
    );

    await fgStarted.future.timeout(const Duration(seconds: 3));

    // Background SyncService attempts to drain while foreground holds the lease
    final bgC = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      isOnlineProvider.overrideWithValue(true),
      syncSubmitFnProvider.overrideWithValue(({required customerId, required items, required localDraftId, notes, clientCreatedAt, expectedPayablePaise}) async {
        totalSends++;
        throw StateError('Background sync must NOT double-send an order claimed by foreground checkout');
      }),
    ]);
    addTearDown(bgC.dispose);
    final bgSynced = await bgC.read(syncServiceProvider).syncPendingOrders(ignoreRetryDelay: true);
    expect(bgSynced, 0);
    expect(totalSends, 1);

    // Complete foreground with verified receipt
    fgRelease.complete(OrderSubmissionResult.fromRpc({
      'order_id': 'rem-once',
      'customer_id': 'dealer-A',
      'submitted_by_user_id': 'user-A',
      'local_draft_id': op.localDraftId,
      'deduplicated': false,
      'items': [{'variant_id': 'pipe', 'qty': 2}],
      'line_count': 1,
      'payable_paise': 23600,
    }));
    final outcome = await fgFuture;
    expect(outcome.isConfirmed, isTrue);
    expect(totalSends, 1);
    expect(await OfflineRepository.getPendingOrders(ownerUserId: 'user-A'), isEmpty);
  });

  test('Foreground checkout timeout transitions to AWAITING_CONFIRMATION and lookup recovers without resend', () async {
    final c = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      activeCustomerProvider.overrideWith((ref) => dealerA),
      isOnlineProvider.overrideWithValue(true),
    ]);
    addTearDown(c.dispose);
    final sub = c.listen(cartProvider, (_, __) {});
    addTearDown(sub.close);

    await Future<void>.delayed(const Duration(milliseconds: 50));
    final cart = c.read(cartProvider.notifier);
    cart.setVariantQty(pipe, 2);
    final op = cart.beginCheckoutOperation();

    final outcome = await CheckoutCoordinator.execute(
      operation: op,
      customer: dealerA,
      settings: settings,
      isOnline: true,
      cartNotifier: cart,
      creditCheck: (_) async => null,
      onlineSubmit: ({required customerId, required localDraftId, required items}) async =>
          throw TimeoutException('reply lost after server accept'),
      offlineSave: ({required localId, required customerId, required customerName, required items, required ownerUserId}) async {},
    );

    expect(outcome.status, CheckoutOutcomeStatus.awaitingConfirmation);
    final pending = await OfflineRepository.getPendingOrders(ownerUserId: 'user-A');
    expect(pending.single.order.syncState, OfflineSyncStates.awaitingConfirmation);

    int lookups = 0;
    int resends = 0;
    final syncC = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      isOnlineProvider.overrideWithValue(true),
      syncLookupReceiptFnProvider.overrideWithValue(({required customerId, required localDraftId}) async {
        lookups++;
        return OrderReceiptLookupResult.fromRpc({
          'found': true,
          'order_id': 'rem-recovered',
          'customer_id': 'dealer-A',
          'submitted_by_user_id': 'user-A',
          'local_draft_id': localDraftId,
          'items': [{'variant_id': 'pipe', 'qty': 2}],
          'line_count': 1,
        });
      }),
      syncSubmitFnProvider.overrideWithValue(({required customerId, required items, required localDraftId, notes, clientCreatedAt, expectedPayablePaise}) async {
        resends++;
        throw StateError('Must not resend when lookup confirms order');
      }),
    ]);
    addTearDown(syncC.dispose);

    final recovered = await syncC.read(syncServiceProvider).syncPendingOrders(ignoreRetryDelay: true);
    expect([lookups, resends, recovered], [1, 0, 1]);
  });

  test('SQLite partial checkout and remove+re-add preserve exact remaining quantities across restart', () async {
    for (final replace in [false, true]) {
      SharedPreferences.setMockInitialValues({});
      await LocalDatabase.instance.db.close();
      LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
      final c1 = ProviderContainer(overrides: [
        authProvider.overrideWith(() => _TestAuth('user-A')),
        activeCustomerProvider.overrideWith((ref) => dealerA),
      ]);
      final s1 = c1.listen(cartProvider, (_, __) {});
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final cart = c1.read(cartProvider.notifier);
      cart.setVariantQty(pipe, 2);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final op = cart.beginCheckoutOperation();
      if (replace) {
        cart.removeItem(pipe.id);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      cart.setVariantQty(pipe, 6);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      await cart.clearSubmittedBasketFromSnapshot(op.snapshot);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final expected = replace ? 6 : 4;
      expect(cart.qtyFor('pipe'), expected);
      s1.close();
      c1.dispose();

      // Simulate cold restart with SharedPreferences wiped: SQLite MUST restore exact remaining qty!
      SharedPreferences.setMockInitialValues({});
      final c2 = ProviderContainer(overrides: [
        authProvider.overrideWith(() => _TestAuth('user-A')),
        activeCustomerProvider.overrideWith((ref) => dealerA),
      ]);
      addTearDown(c2.dispose);
      final s2 = c2.listen(cartProvider, (_, __) {});
      addTearDown(s2.close);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(c2.read(cartProvider.notifier).qtyFor('pipe'), expected);
    }
  });

  test('SQLite tombstone prevents stale SharedPreferences mirror from resurrecting cleared cart across two cold restarts', () async {
    final key = '${AppConfig.target.cartKey}_user-A_dealer-A';
    final staleCartJson = jsonEncode([
      {
        'id': 'pipe',
        'series_id': 's',
        'name': 'Pipe',
        'mrp': 100.0,
        'std_pkg_qty': 1,
        'box_pkg_qty': 1,
        'qty': 2,
        'line_id': 'l1',
      }
    ]);

    // Seed SQLite deletion tombstone + stale SharedPreferences mirror
    await OfflineRepository.markScopedCartDeletedInDb(
      ownerUserId: 'user-A',
      scopeId: 'dealer-A',
      revision: 'rev-after-submit',
      opId: 'op-1',
    );
    SharedPreferences.setMockInitialValues({key: staleCartJson});

    // Restart 1
    final c1 = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      activeCustomerProvider.overrideWith((ref) => dealerA),
    ]);
    final s1 = c1.listen(cartProvider, (_, __) {});
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(c1.read(cartProvider.notifier).qtyFor('pipe'), 0);
    s1.close();
    c1.dispose();

    // Restart 2
    final c2 = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      activeCustomerProvider.overrideWith((ref) => dealerA),
    ]);
    addTearDown(c2.dispose);
    final s2 = c2.listen(cartProvider, (_, __) {});
    addTearDown(s2.close);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(c2.read(cartProvider.notifier).qtyFor('pipe'), 0);
  });

  test('Claim generation fencing rejects delayed obsolete worker even when lease_owner matches', () async {
    await OfflineRepository.saveOfflineOrder(
      localId: 'ord-gen',
      customerId: 'dealer-A',
      customerName: 'Dealer A',
      ownerUserId: 'user-A',
      items: [CartItem(variant: pipe, qty: 2)],
    );

    final gen1 = await OfflineRepository.claimOrderForSyncWithGeneration(
      localId: 'ord-gen',
      ownerUserId: 'user-A',
      leaseOwner: 'same-worker',
      leaseDuration: const Duration(milliseconds: 1),
    );
    expect(gen1, 1);

    await Future<void>.delayed(const Duration(milliseconds: 20));
    final gen2 = await OfflineRepository.claimOrderForSyncWithGeneration(
      localId: 'ord-gen',
      ownerUserId: 'user-A',
      leaseOwner: 'same-worker',
      leaseDuration: const Duration(minutes: 2),
    );
    expect(gen2, 2);

    // Delayed gen1 cannot overwrite gen2
    final staleOk = await OfflineRepository.markOrderRetryable(
      'ord-gen',
      Exception('stale'),
      1,
      expectedLeaseOwner: 'same-worker',
      expectedClaimGeneration: gen1,
    );
    expect(staleOk, isFalse);

    final validOk = await OfflineRepository.markOrderConfirmed(
      'ord-gen',
      'rem-gen2',
      expectedLeaseOwner: 'same-worker',
      expectedClaimGeneration: gen2,
    );
    expect(validOk, isTrue);
  });
}

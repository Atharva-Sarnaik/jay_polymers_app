import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/db/checkout_coordinator.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/core/db/sync_service.dart';
import 'package:jay_polymers_app/core/providers/connectivity_provider.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _TestAuth extends AuthNotifier {
  final String? uid;
  _TestAuth(this.uid);

  @override
  AuthState build() => uid == null
      ? const AuthState()
      : AuthState(
          user: sb.User(
            id: uid!,
            appMetadata: const {'app_role': 'employee'},
            userMetadata: const {},
            aud: 'authenticated',
            createdAt: '',
          ),
          role: AppRole.employee,
        );

  void switchTo(String? nextUid) {
    state = nextUid == null
        ? const AuthState()
        : AuthState(
            user: sb.User(
              id: nextUid,
              appMetadata: const {'app_role': 'employee'},
              userMetadata: const {},
              aud: 'authenticated',
              createdAt: '',
            ),
            role: AppRole.employee,
          );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late File dbFile;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jay_p4_guards_');
    dbFile = File('${tempDir.path}/test_offline.sqlite');
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
  });

  tearDown(() async {
    try {
      await LocalDatabase.instance.closeAndReset();
    } catch (_) {}
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  final pipe = Variant(id: 'pipe', seriesId: 's', name: 'Pipe', mrp: 100, createdAt: DateTime(2026));
  const dealer = Customer(id: 'dealer-A', name: 'Dealer A');

  test('G01/G02 parser matrix rejects every missing, null, or non-boolean found value', () {
    final invalidPayloads = <Object?>[
      null,
      'not-a-map',
      42,
      <Object?>[],
      <String, dynamic>{},
      <String, dynamic>{'found': null},
      <String, dynamic>{'found': ''},
      <String, dynamic>{'found': 'false'},
      <String, dynamic>{'found': 'true'},
      <String, dynamic>{'found': 0},
      <String, dynamic>{'found': 1},
      <String, dynamic>{'found': <Object?>[]},
      <String, dynamic>{'found': <String, dynamic>{}},
    ];

    for (final raw in invalidPayloads) {
      final parsed = OrderReceiptLookupResult.fromRpc(raw);
      expect(parsed.found, isFalse, reason: 'raw=$raw');
      expect(parsed.foundInvalid, isTrue, reason: 'raw=$raw must be marked foundInvalid');
      expect(parsed.isAuthoritativelyAbsent, isFalse, reason: 'raw=$raw must never be treated as absent');
      expect(parsed.validationErrors, isNotEmpty, reason: 'raw=$raw must record a sanitized error');
    }

    final absent = OrderReceiptLookupResult.fromRpc({'found': false});
    expect(absent.found, isFalse);
    expect(absent.foundInvalid, isFalse);
    expect(absent.isAuthoritativelyAbsent, isTrue);

    final present = OrderReceiptLookupResult.fromRpc(validPositiveReceipt(localDraftId: 'd-1'));
    expect(present.found, isTrue);
    expect(present.foundInvalid, isFalse);
    expect(present.isAuthoritativelyAbsent, isFalse);
    expect(present.orderId, 'remote-order-1');
  });

  test('G01/G02 foreground CheckoutCoordinator never resubmits on malformed, wrong, or failing lookups', () async {
    final cases = <String, Future<OrderReceiptLookupResult> Function()>{
      'missing_found': () async => OrderReceiptLookupResult.fromRpc(<String, dynamic>{}),
      'null_found': () async => OrderReceiptLookupResult.fromRpc(<String, dynamic>{'found': null}),
      'string_false': () async => OrderReceiptLookupResult.fromRpc(<String, dynamic>{'found': 'false'}),
      'int_zero': () async => OrderReceiptLookupResult.fromRpc(<String, dynamic>{'found': 0}),
      'map_found': () async => OrderReceiptLookupResult.fromRpc(<String, dynamic>{'found': <String, dynamic>{}}),
      'timeout': () async => throw TimeoutException('lookup timed out'),
      'http_500': () async => throw Exception('HTTP 500 internal error'),
      'http_502': () async => throw Exception('HTTP 502 bad gateway'),
      'http_503': () async => throw Exception('HTTP 503 unavailable'),
      'auth_expired': () async => throw Exception('Unauthorized: JWT expired'),
      'malformed_json': () async => throw const FormatException('Unexpected character'),
    };

    for (final entry in cases.entries) {
      SharedPreferences.setMockInitialValues({});
      await LocalDatabase.instance.closeAndReset();
      final testDb = File('${tempDir.path}/${entry.key}.sqlite');
      LocalDatabase.instance.db = AppDatabase(NativeDatabase(testDb));

      final c = ProviderContainer(overrides: [
        authProvider.overrideWith(() => _TestAuth('user-A')),
        activeCustomerProvider.overrideWith((ref) => dealer),
      ]);
      c.listen(cartProvider, (_, _) {});
      await Future<void>.delayed(const Duration(milliseconds: 30));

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
        expectedPayablePaise: 20000,
      );
      final gen = await OfflineRepository.claimOrderForSyncWithGeneration(
        localId: op.localDraftId,
        ownerUserId: 'user-A',
        leaseOwner: 'old',
        leaseDuration: const Duration(seconds: -1),
      );
      expect(gen, isNotNull);
      await OfflineRepository.markOrderAwaitingConfirmation(
        op.localDraftId,
        StateError('lost reply'),
        expectedLeaseOwner: 'old',
        expectedClaimGeneration: gen,
      );

      var sends = 0;
      final res = await CheckoutCoordinator.execute(
        operation: cart.beginCheckoutOperation(),
        customer: dealer,
        settings: const AppSettings(id: 's'),
        isOnline: true,
        cartNotifier: cart,
        creditCheck: (_) async => null,
        offlineSave: ({required localId, required customerId, required customerName, required items, required ownerUserId}) async =>
            fail('should stay online'),
        lookupReceipt: ({required customerId, required localDraftId}) => entry.value(),
        onlineSubmit: ({required customerId, required localDraftId, required items}) async {
          sends++;
          return OrderSubmissionResult.fromRpc(validPositiveReceipt(localDraftId: localDraftId));
        },
      );

      expect(sends, 0, reason: 'case=${entry.key} must not call onlineSubmit');
      expect(res.status, isNot(CheckoutOutcomeStatus.confirmed), reason: 'case=${entry.key}');
      final stored = await OfflineRepository.getOrderBundle(op.localDraftId);
      expect(stored, isNotNull, reason: 'case=${entry.key} must preserve durable order');
      expect(stored!.order.syncState, isNot(OfflineSyncStates.confirmed), reason: 'case=${entry.key}');
      c.dispose();
    }
  });

  test('G01/G02 background SyncService blocks resends on malformed found and confirms exact match without resend', () async {
    Future<({int sends, int synced, String finalState})> runCase(
      OrderReceiptLookupResult Function(String draftId) lookupBuilder,
    ) async {
      await LocalDatabase.instance.closeAndReset();
      final db = File('${tempDir.path}/sync_${DateTime.now().microsecondsSinceEpoch}.sqlite');
      LocalDatabase.instance.db = AppDatabase(NativeDatabase(db));

      final draftId = 'draft-bg-1';
      await OfflineRepository.persistOrderIdempotent(
        localId: draftId,
        customerId: dealer.id,
        customerName: dealer.name,
        items: [CartItem(variant: pipe, qty: 2)],
        ownerUserId: 'user-A',
        expectedPayablePaise: 20000,
      );
      final gen = await OfflineRepository.claimOrderForSyncWithGeneration(
        localId: draftId,
        ownerUserId: 'user-A',
        leaseOwner: 'old',
        leaseDuration: const Duration(seconds: -1),
      );
      await OfflineRepository.markOrderAwaitingConfirmation(
        draftId,
        StateError('lost reply'),
        expectedLeaseOwner: 'old',
        expectedClaimGeneration: gen,
      );

      var sends = 0;
      final container = ProviderContainer(overrides: [
        authProvider.overrideWith(() => _TestAuth('user-A')),
        isOnlineProvider.overrideWith((ref) => true),
        syncLookupReceiptFnProvider.overrideWithValue(({required customerId, required localDraftId}) async {
          return lookupBuilder(localDraftId);
        }),
        syncSubmitFnProvider.overrideWithValue(({
          required customerId,
          required items,
          required localDraftId,
          notes,
          clientCreatedAt,
          expectedPayablePaise,
        }) async {
          sends++;
          return OrderSubmissionResult.fromRpc(validPositiveReceipt(localDraftId: localDraftId));
        }),
      ]);
      addTearDown(container.dispose);

      final synced = await SyncService(container.read(syncTestRefProvider)).syncPendingOrders(ignoreRetryDelay: true);
      final bundle = await OfflineRepository.getOrderBundle(draftId);
      return (sends: sends, synced: synced, finalState: bundle!.order.syncState);
    }

    // Malformed found values -> 0 sends, stays AWAITING_CONFIRMATION
    for (final raw in [
      <String, dynamic>{},
      <String, dynamic>{'found': null},
      <String, dynamic>{'found': 'false'},
      <String, dynamic>{'found': 0},
    ]) {
      final out = await runCase((_) => OrderReceiptLookupResult.fromRpc(raw));
      expect(out.sends, 0, reason: 'raw=$raw');
      expect(out.synced, 0, reason: 'raw=$raw');
      expect(out.finalState, OfflineSyncStates.awaitingConfirmation, reason: 'raw=$raw');
    }

    // Positive malformed receipts (wrong actor, wrong dealer, missing payable, fractional payable, extra null item) -> 0 sends, NEEDS_REVIEW
    for (final badPositive in <Map<String, dynamic> Function(String)>[
      (d) => validPositiveReceipt(localDraftId: d, actorId: 'user-B'),
      (d) => validPositiveReceipt(localDraftId: d, customerId: 'dealer-B'),
      (d) => validPositiveReceipt(localDraftId: d, localDraftIdOverride: null)
        ..remove('payable_paise'),
      (d) => validPositiveReceipt(localDraftId: d)..['payable_paise'] = 20000.5,
      (d) => validPositiveReceipt(localDraftId: d, items: [{'variant_id': 'pipe', 'qty': 2}, null], lineCount: 1),
    ]) {
      final out = await runCase((d) => OrderReceiptLookupResult.fromRpc(badPositive(d)));
      expect(out.sends, 0);
      expect(out.synced, 0);
      expect(out.finalState, OfflineSyncStates.needsReview);
    }

    // Exact valid positive receipt -> 0 sends, CONFIRMED
    final exact = await runCase((d) => OrderReceiptLookupResult.fromRpc(validPositiveReceipt(localDraftId: d)));
    expect(exact.sends, 0);
    expect(exact.synced, 1);
    expect(exact.finalState, OfflineSyncStates.confirmed);

    // Explicit valid absence -> 1 send with original localDraftId, CONFIRMED
    final absent = await runCase((_) => OrderReceiptLookupResult.fromRpc({'found': false}));
    expect(absent.sends, 1);
    expect(absent.synced, 1);
    expect(absent.finalState, OfflineSyncStates.confirmed);
  });

  test('Session switch during lookup prevents confirming or clearing under another user', () async {
    final auth = _TestAuth('user-A');
    final lookupCompleter = Completer<OrderReceiptLookupResult>();
    final container = ProviderContainer(overrides: [
      authProvider.overrideWith(() => auth),
      isOnlineProvider.overrideWith((ref) => true),
      syncLookupReceiptFnProvider.overrideWithValue(({required customerId, required localDraftId}) => lookupCompleter.future),
      syncSubmitFnProvider.overrideWithValue(({
        required customerId,
        required items,
        required localDraftId,
        notes,
        clientCreatedAt,
        expectedPayablePaise,
      }) async =>
          fail('must not submit after user switch')),
    ]);
    addTearDown(container.dispose);

    const draftId = 'draft-switch-1';
    await OfflineRepository.persistOrderIdempotent(
      localId: draftId,
      customerId: dealer.id,
      customerName: dealer.name,
      items: [CartItem(variant: pipe, qty: 2)],
      ownerUserId: 'user-A',
      expectedPayablePaise: 20000,
    );
    final gen = await OfflineRepository.claimOrderForSyncWithGeneration(
      localId: draftId,
      ownerUserId: 'user-A',
      leaseOwner: 'old',
      leaseDuration: const Duration(seconds: -1),
    );
    await OfflineRepository.markOrderAwaitingConfirmation(
      draftId,
      StateError('lost reply'),
      expectedLeaseOwner: 'old',
      expectedClaimGeneration: gen,
    );

    final syncFuture = SyncService(container.read(syncTestRefProvider)).syncPendingOrders(ignoreRetryDelay: true);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    auth.switchTo('user-B');
    lookupCompleter.complete(OrderReceiptLookupResult.fromRpc({'found': false}));
    final synced = await syncFuture;
    expect(synced, 0);
    final bundle = await OfflineRepository.getOrderBundle(draftId);
    expect(bundle!.order.ownerUserId, 'user-A');
    expect(bundle.order.syncState, isNot(OfflineSyncStates.confirmed));
  });
}

final syncTestRefProvider = Provider<Ref>((ref) => ref);

Map<String, dynamic> validPositiveReceipt({
  required String localDraftId,
  String? localDraftIdOverride,
  String customerId = 'dealer-A',
  String actorId = 'user-A',
  int payablePaise = 20000,
  List<Object?>? items,
  int? lineCount,
}) {
  final rowItems = items ?? [{'variant_id': 'pipe', 'qty': 2}];
  return {
    'found': true,
    'order_id': 'remote-order-1',
    'local_draft_id': localDraftIdOverride ?? localDraftId,
    'customer_id': customerId,
    'submitted_by_user_id': actorId,
    'line_count': lineCount ?? rowItems.length,
    'payable_paise': payablePaise,
    'items': rowItems,
  };
}

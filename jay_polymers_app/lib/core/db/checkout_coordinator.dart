import 'package:uuid/uuid.dart';

import '../../features/rep/providers/cart_provider.dart';
import '../../shared/models/models.dart';
import '../pricing/money_engine.dart';
import '../supabase/order_submission_service.dart';
import 'local_database.dart';
import 'offline_repository.dart';
import 'sync_service.dart';

enum CheckoutOutcomeStatus {
  confirmed,
  queuedOffline,
  awaitingConfirmation,
  retryable,
  needsReview,
}

class CheckoutOutcome {
  final CheckoutOutcomeStatus status;
  final String localDraftId;
  final OrderSubmissionResult? receipt;
  final String message;

  const CheckoutOutcome({
    required this.status,
    required this.localDraftId,
    this.receipt,
    required this.message,
  });

  bool get isConfirmed => status == CheckoutOutcomeStatus.confirmed;
  bool get shouldClearCart =>
      status == CheckoutOutcomeStatus.confirmed ||
      status == CheckoutOutcomeStatus.queuedOffline ||
      status == CheckoutOutcomeStatus.awaitingConfirmation ||
      status == CheckoutOutcomeStatus.retryable;
}

typedef TypedOnlineSubmitFn = Future<OrderSubmissionResult> Function({
  required String customerId,
  required String localDraftId,
  required List<OrderLinePayload> items,
});

typedef OfflineOrderSaveFn = Future<void> Function({
  required String localId,
  required String customerId,
  required String customerName,
  required List<CartItem> items,
  required String ownerUserId,
});

/// Single shared durable checkout coordinator for both Customer and Rep ordering (`N01`).
/// Persists the complete immutable order & all lines into Drift BEFORE any network call,
/// claims the draft atomically with `lease_owner` + `claim_generation` to prevent double
/// submission alongside background `SyncService`, validates the complete server receipt
/// strictly (`N02`–`N04`), and transitions state safely on every failure boundary.
class CheckoutCoordinator {
  CheckoutCoordinator._();
  static const _uuid = Uuid();

  static Future<CheckoutOutcome> execute({
    required CheckoutOperation operation,
    required Customer customer,
    required AppSettings settings,
    required bool isOnline,
    required CartNotifier cartNotifier,
    required Future<String?> Function(MoneyQuote quote) creditCheck,
    required TypedOnlineSubmitFn onlineSubmit,
    required OfflineOrderSaveFn offlineSave,
    bool Function()? isSessionStillValid,
    String? notes,
  }) async {
    final submittedUserId = operation.userId;
    final submittedDealerId = customer.id;
    final localDraftId = operation.localDraftId;
    final submittedItems = operation.items;

    // 1. Durably persist and verify request identity BEFORE any network mutation (O06)
    await cartNotifier.ensurePendingDraftId(operation: operation);

    if (isSessionStillValid != null && !isSessionStillValid()) {
      throw StateError('Active session changed during checkout; order was not submitted.');
    }

    final quote = MoneyEngine.computeQuote(
      roundOffEnabled: settings.roundOffEnabled,
      lines: submittedItems
          .map((ci) => MoneyLineInput(
                variantId: ci.variant.id,
                qty: ci.qty,
                mrp: ci.variant.mrp,
                stdDiscountPct: ci.variant.currentDiscountRate,
                gstRatePct: ci.variant.gstRatePct,
              ))
          .toList(),
    );

    if (!isOnline) {
      await offlineSave(
        localId: localDraftId,
        customerId: submittedDealerId,
        customerName: customer.name,
        items: submittedItems,
        ownerUserId: submittedUserId,
      );
      await cartNotifier.clearSubmittedBasketFromSnapshot(operation.snapshot);
      return CheckoutOutcome(
        status: CheckoutOutcomeStatus.queuedOffline,
        localDraftId: localDraftId,
        message: 'Order saved offline and safely queued. Final price, tax & credit will be verified on sync.',
      );
    }

    // 2. Approved credit check BEFORE persisting/sending an online order
    final creditError = await creditCheck(quote);
    if (creditError != null) {
      throw Exception(creditError);
    }

    if (isSessionStillValid != null && !isSessionStillValid()) {
      throw StateError('Active session changed during credit check; order was not submitted.');
    }

    // 3. Persist the FULL immutable order + all lines in SQLite BEFORE initiating network mutation (N01)
    OfflineOrderBundle? persistedBundle;
    String? leaseOwner;
    int? claimGen;
    final dbReady = LocalDatabase.instance.isInitialized;
    if (!dbReady) {
      throw StateError('Local offline database is unavailable; order was not sent.');
    }

    persistedBundle = await OfflineRepository.persistOrderIdempotent(
      localId: localDraftId,
      customerId: submittedDealerId,
      customerName: customer.name,
      items: submittedItems,
      ownerUserId: submittedUserId,
      notes: notes ?? operation.notes,
      expectedPayablePaise: null, // Online authoritative quote is derived by server (provisional local estimate differs by tax regime)
      clientCreatedAt: operation.createdAt,
    );

    // 4. Atomically claim lease so background SyncService cannot double-send concurrently
    leaseOwner = 'fg_${_uuid.v4()}';
    claimGen = await OfflineRepository.claimOrderForSyncWithGeneration(
      localId: localDraftId,
      ownerUserId: submittedUserId,
      leaseOwner: leaseOwner,
      ignoreRetryDelay: true,
    );
    if (claimGen == null) {
      return CheckoutOutcome(
        status: CheckoutOutcomeStatus.awaitingConfirmation,
        localDraftId: localDraftId,
        message: 'Order is already being processed or awaiting confirmation. Check Pending Orders before retrying.',
      );
    }

    // 5. Perform the network mutation using the frozen immutable operation
    try {
      final result = await onlineSubmit(
        customerId: submittedDealerId,
        localDraftId: localDraftId,
        items: submittedItems
            .map((ci) => OrderLinePayload(variantId: ci.variant.id, qty: ci.qty))
            .toList(),
      );

      // 6. Strictly verify the complete receipt BEFORE acknowledging confirmation (N02-N04)
      final verified = OfflineRepository.submissionResultMatchesBundle(
        bundle: persistedBundle,
        expectedOwnerUserId: submittedUserId,
        result: result,
      );
      if (!verified) {
        await OfflineRepository.markOrderNeedsReview(
          localDraftId,
          result.validationErrors.isNotEmpty
              ? 'Receipt rejected: ${result.validationErrors.join(' ')}'
              : 'Server acknowledgment lacked matching identity/lines/line_count/amount receipt; draft preserved.',
          expectedLeaseOwner: leaseOwner,
          expectedClaimGeneration: claimGen,
        );
        return CheckoutOutcome(
          status: CheckoutOutcomeStatus.needsReview,
          localDraftId: localDraftId,
          receipt: result,
          message: 'Order response could not be verified. Your draft is safely preserved for review — do not place a duplicate order.',
        );
      }

      // 7. Mark confirmed ONLY after verified receipt match + lease/generation fencing check
      final confirmed = await OfflineRepository.markOrderConfirmed(
        localDraftId,
        result.orderId,
        expectedLeaseOwner: leaseOwner,
        expectedClaimGeneration: claimGen,
      );
      if (!confirmed) {
        return CheckoutOutcome(
          status: CheckoutOutcomeStatus.awaitingConfirmation,
          localDraftId: localDraftId,
          receipt: result,
          message: 'Order accepted by server, awaiting local confirmation sync.',
        );
      }

      // 8. Reconcile ONLY the original submitted basket snapshot
      await cartNotifier.clearSubmittedBasketFromSnapshot(operation.snapshot);

      return CheckoutOutcome(
        status: CheckoutOutcomeStatus.confirmed,
        localDraftId: localDraftId,
        receipt: result,
        message: switch (result.stockNotice) {
          'SHORT' => 'Order accepted. Stock is short. Availability is not guaranteed.',
          null => 'Order submitted successfully!',
          _ => 'Order accepted. Stock is unverified. Availability is not guaranteed.',
        },
      );
    } catch (e) {
      final kind = classifySyncError(e);
      switch (kind) {
        case SyncErrorKind.uncertain:
          await OfflineRepository.markOrderAwaitingConfirmation(
            localDraftId,
            e,
            expectedLeaseOwner: leaseOwner,
            expectedClaimGeneration: claimGen,
          );
          await cartNotifier.clearSubmittedBasketFromSnapshot(operation.snapshot);
          return CheckoutOutcome(
            status: CheckoutOutcomeStatus.awaitingConfirmation,
            localDraftId: localDraftId,
            message: 'Network timed out. Your order is safely saved and awaiting confirmation — it will verify automatically.',
          );
        case SyncErrorKind.transient:
          await OfflineRepository.markOrderRetryable(
            localDraftId,
            e,
            persistedBundle.order.attemptCount + 1,
            expectedLeaseOwner: leaseOwner,
            expectedClaimGeneration: claimGen,
          );
          await cartNotifier.clearSubmittedBasketFromSnapshot(operation.snapshot);
          return CheckoutOutcome(
            status: CheckoutOutcomeStatus.retryable,
            localDraftId: localDraftId,
            message: 'Connection interrupted. Your order is safely queued and will retry automatically.',
          );
        case SyncErrorKind.permanent:
          await OfflineRepository.markOrderNeedsReview(
            localDraftId,
            e,
            expectedLeaseOwner: leaseOwner,
            expectedClaimGeneration: claimGen,
          );
          rethrow;
      }
    }
  }
}

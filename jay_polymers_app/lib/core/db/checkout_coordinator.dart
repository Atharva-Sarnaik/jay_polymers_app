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

typedef TypedOnlineSubmitFn =
    Future<OrderSubmissionResult> Function({
      required String customerId,
      required String localDraftId,
      required List<OrderLinePayload> items,
    });

typedef TypedLookupReceiptFn =
    Future<OrderReceiptLookupResult> Function({
      required String customerId,
      required String localDraftId,
    });

typedef OfflineOrderSaveFn =
    Future<void> Function({
      required String localId,
      required String customerId,
      required String customerName,
      required List<CartItem> items,
      required String ownerUserId,
    });

/// Single shared durable checkout coordinator for both Customer and Rep ordering (`N01`, `R03`, `R04`).
/// Persists the complete immutable order & all lines into Drift BEFORE any network call,
/// claims the draft atomically capturing exact pre-claim state + `claim_generation`,
/// performs lookup-first recovery on `AWAITING_CONFIRMATION` and expired `SENDING` orders
/// (identical to background `SyncService`), validates complete server receipts strictly (`N02`–`N04`),
/// and transitions state safely on every failure boundary.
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
    Future<MoneyQuote?> Function(String draft, List<OrderLinePayload> items)?
    reviewQuote,
    TypedLookupReceiptFn? lookupReceipt,
    required OfflineOrderSaveFn offlineSave,
    bool Function()? isSessionStillValid,
    String? notes,
  }) async {
    final submittedUserId = operation.userId;
    final submittedDealerId = customer.id;
    final localDraftId = operation.localDraftId;
    final submittedItems = operation.items;
    final effectiveLookup =
        lookupReceipt ?? OrderSubmissionService.lookupReceipt;

    // 1. Durably persist and verify request identity BEFORE any network mutation (O06, R02)
    await cartNotifier.ensurePendingDraftId(operation: operation);

    if (isSessionStillValid != null && !isSessionStillValid()) {
      throw StateError(
        'Active session changed during checkout; order was not submitted.',
      );
    }

    final quote = MoneyEngine.computeQuote(
      roundOffEnabled: settings.roundOffEnabled,
      lines: submittedItems
          .map(
            (ci) => MoneyLineInput(
              variantId: ci.variant.id,
              qty: ci.qty,
              mrp: ci.variant.mrp,
              stdDiscountPct: ci.variant.currentDiscountRate,
              gstRatePct: ci.variant.gstRatePct,
            ),
          )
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
        message:
            'Order saved offline and safely queued. Final price, tax & credit will be verified on sync.',
      );
    }

    // 2. Approved credit check BEFORE persisting/sending an online order
    // A durable outbox item must recover its original approval, never acquire a new one on retry.
    final existing = reviewQuote == null
        ? null
        : await OfflineRepository.getOrderBundle(localDraftId);
    MoneyQuote? reviewed;
    final reprice =
        existing?.order.syncState == OfflineSyncStates.needsReview &&
        (existing?.order.lastError?.toLowerCase().contains('quote_changed') ??
            false);
    if (reviewQuote != null && (existing == null || reprice)) {
      reviewed = await reviewQuote(
        localDraftId,
        submittedItems
            .map(
              (ci) => OrderLinePayload(variantId: ci.variant.id, qty: ci.qty),
            )
            .toList(),
      );
      if (reviewed == null) {
        return CheckoutOutcome(
          status: CheckoutOutcomeStatus.needsReview,
          localDraftId: localDraftId,
          message: 'Order not submitted. Cart preserved.',
        );
      }
    }
    final creditError = existing == null || reprice
        ? await creditCheck(reviewed ?? quote)
        : null;
    if (creditError != null) {
      return CheckoutOutcome(
        status: CheckoutOutcomeStatus.needsReview,
        localDraftId: localDraftId,
        message: creditError,
      );
    }

    if (isSessionStillValid != null && !isSessionStillValid()) {
      throw StateError(
        'Active session changed during credit check; order was not submitted.',
      );
    }

    // 3. Persist the FULL immutable order + all lines in SQLite BEFORE initiating network mutation (N01)
    if (!LocalDatabase.instance.isInitialized) {
      throw StateError(
        'Local offline database is unavailable; order was not sent.',
      );
    }

    await OfflineRepository.persistOrderIdempotent(
      localId: localDraftId,
      customerId: submittedDealerId,
      customerName: customer.name,
      items: submittedItems,
      ownerUserId: submittedUserId,
      notes: notes ?? operation.notes,
      expectedPayablePaise: reviewed?.payablePaise,
      clientCreatedAt: operation.createdAt,
    );

    if (reprice && reviewed != null && existing != null) {
      await OfflineRepository.renewRejectedQuote(
        existing.order,
        reviewed.payablePaise,
      );
    }

    // 4. Atomically claim lease AND capture exact pre-claim sync_state (`R03`, `R04`)
    final leaseOwner = 'fg_${_uuid.v4()}';
    final claim = await OfflineRepository.claimOrderForSyncContext(
      localId: localDraftId,
      ownerUserId: submittedUserId,
      leaseOwner: leaseOwner,
      ignoreRetryDelay: true,
    );
    if (claim == null) {
      final current = await OfflineRepository.getOrderBundle(localDraftId);
      final curState = current?.order.syncState;
      if (curState == OfflineSyncStates.confirmed) {
        await cartNotifier.clearSubmittedBasketFromSnapshot(operation.snapshot);
        return CheckoutOutcome(
          status: CheckoutOutcomeStatus.confirmed,
          localDraftId: localDraftId,
          message: 'Order is already confirmed.',
        );
      }
      if (curState == OfflineSyncStates.needsReview) {
        return CheckoutOutcome(
          status: CheckoutOutcomeStatus.needsReview,
          localDraftId: localDraftId,
          message:
              'Order requires review before retrying. Your draft is safely preserved.',
        );
      }
      if (curState == OfflineSyncStates.retryable) {
        return CheckoutOutcome(
          status: CheckoutOutcomeStatus.retryable,
          localDraftId: localDraftId,
          message: 'Order is safely queued and waiting for retry.',
        );
      }
      return CheckoutOutcome(
        status: CheckoutOutcomeStatus.awaitingConfirmation,
        localDraftId: localDraftId,
        message:
            'Order is already being processed or awaiting confirmation. Check Pending Orders before retrying.',
      );
    }

    final claimedBundle = claim.bundle;
    final claimGen = claim.claimGeneration;

    // 5. Lookup-first recovery when prior delivery may have already occurred (AWAITING_CONFIRMATION / expired SENDING)
    if (claim.requiresLookupFirst) {
      if (isSessionStillValid != null && !isSessionStillValid()) {
        await OfflineRepository.markOrderAwaitingConfirmation(
          localDraftId,
          StateError('Session changed before receipt lookup.'),
          expectedLeaseOwner: leaseOwner,
          expectedClaimGeneration: claimGen,
        );
        throw StateError('Active session changed before receipt lookup.');
      }

      try {
        final lookup = await effectiveLookup(
          customerId: claimedBundle.order.customerId,
          localDraftId: localDraftId,
        );
        // G01 & G02: Missing, null, or non-boolean `found` MUST hold as uncertain — NEVER resubmit.
        if (lookup.foundInvalid ||
            (!lookup.found && !lookup.isAuthoritativelyAbsent)) {
          await OfflineRepository.markOrderAwaitingConfirmation(
            localDraftId,
            StateError(
              lookup.validationErrors.isNotEmpty
                  ? 'Invalid receipt lookup response: ${lookup.validationErrors.join(' ')}'
                  : 'Receipt lookup response did not establish confirmation or authoritative absence.',
            ),
            expectedLeaseOwner: leaseOwner,
            expectedClaimGeneration: claimGen,
          );
          return CheckoutOutcome(
            status: CheckoutOutcomeStatus.awaitingConfirmation,
            localDraftId: localDraftId,
            message:
                'Could not verify prior order status (invalid lookup response). Your draft is safely held awaiting confirmation.',
          );
        }
        if (lookup.found) {
          final matches = OfflineRepository.receiptMatchesBundle(
            bundle: claimedBundle,
            expectedOwnerUserId: submittedUserId,
            remoteOrderId: lookup.orderId,
            receiptLocalDraftId: lookup.localDraftId,
            receiptCustomerId: lookup.customerId,
            receiptSubmittedByUserId: lookup.submittedByUserId,
            receiptNotes: lookup.notes,
            receiptItems: lookup.items,
            receiptItemsInvalid: lookup.itemsInvalid,
            receiptLineCount: lookup.lineCount,
            receiptLineCountInvalid: lookup.lineCountInvalid,
            receiptPayablePaise: lookup.payablePaise,
            receiptPayablePaiseInvalid: lookup.payablePaiseInvalid,
            receiptHasFinancialErrors: lookup.hasFinancialErrors,
          );
          if (matches && lookup.orderId != null && lookup.orderId!.isNotEmpty) {
            final confirmed = await OfflineRepository.markOrderConfirmed(
              localDraftId,
              lookup.orderId!,
              expectedLeaseOwner: leaseOwner,
              expectedClaimGeneration: claimGen,
            );
            if (confirmed) {
              await cartNotifier.clearSubmittedBasketFromSnapshot(
                operation.snapshot,
              );
              return CheckoutOutcome(
                status: CheckoutOutcomeStatus.confirmed,
                localDraftId: localDraftId,
                message: 'Order confirmed via receipt verification!',
              );
            }
            return CheckoutOutcome(
              status: CheckoutOutcomeStatus.awaitingConfirmation,
              localDraftId: localDraftId,
              message:
                  'Order accepted by server, awaiting local confirmation sync.',
            );
          }
          await OfflineRepository.markOrderNeedsReview(
            localDraftId,
            lookup.validationErrors.isNotEmpty
                ? 'Receipt rejected: ${lookup.validationErrors.join(' ')}'
                : 'Server receipt mismatch or incomplete fields; draft preserved for review.',
            expectedLeaseOwner: leaseOwner,
            expectedClaimGeneration: claimGen,
          );
          return CheckoutOutcome(
            status: CheckoutOutcomeStatus.needsReview,
            localDraftId: localDraftId,
            message:
                'Order response could not be verified. Your draft is safely preserved for review — do not place a duplicate order.',
          );
        }
      } catch (e) {
        // Lookup failed or uncertain: preserve original request in AWAITING_CONFIRMATION — NEVER blindly resend!
        await OfflineRepository.markOrderAwaitingConfirmation(
          localDraftId,
          e,
          expectedLeaseOwner: leaseOwner,
          expectedClaimGeneration: claimGen,
        );
        return CheckoutOutcome(
          status: CheckoutOutcomeStatus.awaitingConfirmation,
          localDraftId: localDraftId,
          message:
              'Could not verify prior order attempt yet. Your draft is safely held awaiting confirmation.',
        );
      }
    }

    // Revalidate session immediately before network submission
    if (isSessionStillValid != null && !isSessionStillValid()) {
      await OfflineRepository.markOrderRetryable(
        localDraftId,
        StateError('Session changed before network submission.'),
        claimedBundle.order.attemptCount,
        expectedLeaseOwner: leaseOwner,
        expectedClaimGeneration: claimGen,
      );
      throw StateError('Active session changed before order submission.');
    }

    // 6. Perform the network mutation using the immutable claimed bundle
    try {
      final result = await onlineSubmit(
        customerId: claimedBundle.order.customerId,
        localDraftId: localDraftId,
        items: claimedBundle.items
            .map((li) => OrderLinePayload(variantId: li.variantId, qty: li.qty))
            .toList(),
      );

      // 7. Strictly verify the complete receipt BEFORE acknowledging confirmation (N02-N04)
      final verified = OfflineRepository.submissionResultMatchesBundle(
        bundle: claimedBundle,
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
          message:
              'Order response could not be verified. Your draft is safely preserved for review — do not place a duplicate order.',
        );
      }

      // 8. Mark confirmed ONLY after verified receipt match + lease/generation fencing check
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
          message:
              'Order accepted by server, awaiting local confirmation sync.',
        );
      }

      // 9. Reconcile ONLY the original submitted basket snapshot
      await cartNotifier.clearSubmittedBasketFromSnapshot(operation.snapshot);

      return CheckoutOutcome(
        status: CheckoutOutcomeStatus.confirmed,
        localDraftId: localDraftId,
        receipt: result,
        message: switch (result.stockNotice) {
          'SHORT' =>
            'Order accepted. Stock is short. Availability is not guaranteed.',
          null => 'Order submitted successfully!',
          _ =>
            'Order accepted. Stock is unverified. Availability is not guaranteed.',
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
          await cartNotifier.clearSubmittedBasketFromSnapshot(
            operation.snapshot,
          );
          return CheckoutOutcome(
            status: CheckoutOutcomeStatus.awaitingConfirmation,
            localDraftId: localDraftId,
            message:
                'Network timed out. Your order is safely saved and awaiting confirmation — it will verify automatically.',
          );
        case SyncErrorKind.transient:
          await OfflineRepository.markOrderRetryable(
            localDraftId,
            e,
            claimedBundle.order.attemptCount,
            expectedLeaseOwner: leaseOwner,
            expectedClaimGeneration: claimGen,
          );
          await cartNotifier.clearSubmittedBasketFromSnapshot(
            operation.snapshot,
          );
          return CheckoutOutcome(
            status: CheckoutOutcomeStatus.retryable,
            localDraftId: localDraftId,
            message:
                'Connection interrupted. Your order is safely queued and will retry automatically.',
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

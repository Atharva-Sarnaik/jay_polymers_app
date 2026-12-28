import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../auth/auth_provider.dart';
import '../providers/connectivity_provider.dart';
import '../supabase/order_submission_service.dart';
import 'offline_repository.dart';

/// Allows pausing the outbox cleanly during support/recovery without deleting drafts.
final outboxPausedProvider = StateProvider<bool>((ref) => false);

/// Injectable submit dependency for deterministic Phase 4 outbox tests.
final syncSubmitFnProvider = Provider<
    Future<OrderSubmissionResult> Function({
      required String customerId,
      required List<OrderLinePayload> items,
      required String localDraftId,
      String? notes,
      DateTime? clientCreatedAt,
      int? expectedPayablePaise,
    })>((ref) {
  return ({
    required customerId,
    required items,
    required localDraftId,
    notes,
    clientCreatedAt,
    expectedPayablePaise,
  }) =>
      OrderSubmissionService.submitAtomic(
        customerId: customerId,
        items: items,
        localDraftId: localDraftId,
        notes: notes,
        clientCreatedAt: clientCreatedAt,
        expectedPayablePaise: expectedPayablePaise,
      );
});

/// Injectable receipt-lookup dependency for deterministic B09/O06 tests.
final syncLookupReceiptFnProvider = Provider<
    Future<OrderReceiptLookupResult> Function({
      required String customerId,
      required String localDraftId,
    })>((ref) {
  return ({required customerId, required localDraftId}) =>
      OrderSubmissionService.lookupReceipt(
        customerId: customerId,
        localDraftId: localDraftId,
      );
});

/// Strictly scoped pending sync counter for the currently signed-in user (`O02`).
final pendingSyncCountProvider = StreamProvider<int>((ref) {
  final userId = ref.watch(authProvider.select((s) => s.user?.id));
  return OfflineRepository.watchPendingSyncCount(ownerUserId: userId);
});

enum SyncErrorKind { transient, uncertain, permanent }

/// Classifies errors into transient (retry with backoff), uncertain (lookup receipt before
/// resending), or permanent (isolate in NEEDS_REVIEW so remaining orders still progress).
SyncErrorKind classifySyncError(Object error) {
  final msg = error.toString().toLowerCase();
  if (error is TimeoutException || msg.contains('timeout') || msg.contains('timed out')) {
    return SyncErrorKind.uncertain;
  }
  if (msg.contains('forbidden') ||
      msg.contains('unauthorized') ||
      msg.contains('conflict') ||
      msg.contains('credit limit') ||
      msg.contains('inactive') ||
      msg.contains('ambiguous') ||
      msg.contains('quote_changed') ||
      msg.contains('invalid quantity') ||
      msg.contains('multiple of standard packing') ||
      msg.contains('order_acceptance_paused') ||
      msg.contains('disabled')) {
    return SyncErrorKind.permanent;
  }
  if (msg.contains('socket') ||
      msg.contains('network') ||
      msg.contains('connection') ||
      msg.contains('503') ||
      msg.contains('502') ||
      msg.contains('500')) {
    return SyncErrorKind.transient;
  }
  return SyncErrorKind.permanent;
}

class SyncService {
  final Ref _ref;
  static const _uuid = Uuid();
  Timer? _retryTimer;
  bool _isSyncing = false;
  bool _rerunRequested = false;

  SyncService(this._ref);

  void cancelScheduledWakeup() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  void _scheduleNextWakeup(List<OfflineOrderBundle> remaining) {
    cancelScheduledWakeup();
    if (_ref.read(outboxPausedProvider) || !_ref.read(isOnlineProvider)) return;
    final user = _ref.read(authProvider).user;
    if (user == null) return;

    final now = DateTime.now().toUtc();
    DateTime? earliest;
    for (final b in remaining) {
      final o = b.order;
      if (o.syncState == OfflineSyncStates.needsReview || o.syncState == OfflineSyncStates.confirmed) {
        continue;
      }
      final candidate = o.syncState == OfflineSyncStates.sending ? o.leaseExpiresAt : o.nextRetryAt;
      if (candidate != null && (earliest == null || candidate.isBefore(earliest))) {
        earliest = candidate;
      }
    }
    if (earliest == null) return;
    final rawDelay = earliest.difference(now);
    final delay = rawDelay.isNegative ? const Duration(seconds: 1) : rawDelay + const Duration(milliseconds: 250);
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      syncPendingOrders();
    });
  }

  /// Pushes eligible pending offline orders for the active user, claiming each atomically,
  /// verifying complete receipts before acknowledgment (`B09`), and isolating failures (`O04`).
  Future<int> syncPendingOrders({bool ignoreRetryDelay = false}) async {
    if (_isSyncing) {
      _rerunRequested = true;
      return 0;
    }
    if (_ref.read(outboxPausedProvider)) return 0;

    final user = _ref.read(authProvider).user;
    if (user == null) return 0;
    if (!_ref.read(isOnlineProvider)) return 0;

    _isSyncing = true;
    int syncedCount = 0;

    try {
      await OfflineRepository.backfillLegacyOwnersFromPrefs();

      do {
        _rerunRequested = false;
        final activeUser = _ref.read(authProvider).user;
        if (activeUser == null || activeUser.id != user.id) break;
        if (_ref.read(outboxPausedProvider) || !_ref.read(isOnlineProvider)) break;

        final submitFn = _ref.read(syncSubmitFnProvider);
        final lookupFn = _ref.read(syncLookupReceiptFnProvider);
        final leaseOwner = 'worker_${_uuid.v4()}';
        final pending = await OfflineRepository.getPendingOrders(ownerUserId: activeUser.id);

        for (final bundle in pending) {
          final localOrder = bundle.order;
          if (bundle.items.isEmpty) {
            await OfflineRepository.markOrderNeedsReview(
              localOrder.id,
              'Draft has no line items; preserved for supervised review.',
            );
            continue;
          }

          // Recheck authenticated session before each claim
          final preUser = _ref.read(authProvider).user;
          if (preUser == null || preUser.id != activeUser.id) break;

          if (localOrder.syncState == OfflineSyncStates.needsReview) continue;

          // Respect backoff unless manual retry requested
          if (!ignoreRetryDelay &&
              localOrder.nextRetryAt != null &&
              localOrder.nextRetryAt!.isAfter(DateTime.now().toUtc())) {
            continue;
          }

          final ownerId = await OfflineRepository.getDraftOwner(localOrder.id);
          if (ownerId == null || ownerId != preUser.id) {
            continue;
          }

          final claim = await OfflineRepository.claimOrderForSyncContext(
            localId: localOrder.id,
            ownerUserId: preUser.id,
            leaseOwner: leaseOwner,
            ignoreRetryDelay: ignoreRetryDelay,
          );
          if (claim == null) continue;
          final claimGen = claim.claimGeneration;
          final claimedBundle = claim.bundle;

          var verifyingPriorSend = claim.requiresLookupFirst;
          try {
            // If prior attempt was uncertain or crashed mid-send, look up exact receipt FIRST
            if (claim.requiresLookupFirst) {
              final lookup = await lookupFn(
                customerId: claimedBundle.order.customerId,
                localDraftId: localOrder.id,
              );
              final midUser = _ref.read(authProvider).user;
              if (midUser == null || midUser.id != preUser.id) break;

              if (lookup.foundInvalid || (!lookup.found && !lookup.isAuthoritativelyAbsent)) {
                // G01 & G02: Missing/null/invalid `found` MUST stay awaiting confirmation — never blindly resubmit.
                await OfflineRepository.markOrderAwaitingConfirmation(
                  localOrder.id,
                  StateError(
                    lookup.validationErrors.isNotEmpty
                        ? 'Invalid receipt lookup response: ${lookup.validationErrors.join(' ')}'
                        : 'Receipt lookup response did not establish confirmation or authoritative absence.',
                  ),
                  expectedLeaseOwner: leaseOwner,
                  expectedClaimGeneration: claimGen,
                );
                continue;
              }
              if (lookup.found) {
                final matches = OfflineRepository.receiptMatchesBundle(
                  bundle: claimedBundle,
                  expectedOwnerUserId: preUser.id,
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
                  final ok = await OfflineRepository.markOrderConfirmed(
                    localOrder.id,
                    lookup.orderId!,
                    expectedLeaseOwner: leaseOwner,
                    expectedClaimGeneration: claimGen,
                  );
                  if (ok) syncedCount++;
                } else {
                  // Incomplete/header-only/mismatched receipt MUST stay pending for review (B09, N02-N04)
                  await OfflineRepository.markOrderNeedsReview(
                    localOrder.id,
                    lookup.validationErrors.isNotEmpty
                        ? 'Receipt rejected: ${lookup.validationErrors.join(' ')}'
                        : 'Server receipt mismatch or incomplete fields; draft preserved for review.',
                    expectedLeaseOwner: leaseOwner,
                    expectedClaimGeneration: claimGen,
                  );
                }
                continue;
              }
            }

            verifyingPriorSend = false;
            final result = await submitFn(
              customerId: claimedBundle.order.customerId,
              localDraftId: localOrder.id,
              notes: claimedBundle.order.notes,
              clientCreatedAt: claimedBundle.order.clientCreatedAt ?? claimedBundle.order.createdAt,
              expectedPayablePaise: claimedBundle.order.expectedPayablePaise,
              items: claimedBundle.items
                  .map((item) => OrderLinePayload(variantId: item.variantId, qty: item.qty))
                  .toList(),
            );

            // Recheck authenticated session before acknowledging local pending state
            final postUser = _ref.read(authProvider).user;
            if (postUser == null || postUser.id != preUser.id) break;

            // Require complete matching server receipt before marking confirmed (B09, N02-N04)
            final verified = OfflineRepository.submissionResultMatchesBundle(
              bundle: claimedBundle,
              expectedOwnerUserId: preUser.id,
              result: result,
            );
            if (!verified) {
              await OfflineRepository.markOrderNeedsReview(
                localOrder.id,
                result.validationErrors.isNotEmpty
                    ? 'Receipt rejected: ${result.validationErrors.join(' ')}'
                    : 'Server acknowledgment lacked matching owner/dealer/line/line_count/amount receipt; draft preserved.',
                expectedLeaseOwner: leaseOwner,
                expectedClaimGeneration: claimGen,
              );
              continue;
            }

            final confirmed = await OfflineRepository.markOrderConfirmed(
              localOrder.id,
              result.orderId,
              expectedLeaseOwner: leaseOwner,
              expectedClaimGeneration: claimGen,
            );
            if (confirmed) syncedCount++;
          } catch (e) {
            // A failed lookup cannot authorize a resend on the next wakeup.
            final kind = verifyingPriorSend ? SyncErrorKind.uncertain : classifySyncError(e);
            switch (kind) {
              case SyncErrorKind.uncertain:
                await OfflineRepository.markOrderAwaitingConfirmation(
                  localOrder.id,
                  e,
                  expectedLeaseOwner: leaseOwner,
                  expectedClaimGeneration: claimGen,
                );
              case SyncErrorKind.transient:
                await OfflineRepository.markOrderRetryable(
                  localOrder.id,
                  e,
                  localOrder.attemptCount + 1,
                  expectedLeaseOwner: leaseOwner,
                  expectedClaimGeneration: claimGen,
                );
              case SyncErrorKind.permanent:
                await OfflineRepository.markOrderNeedsReview(
                  localOrder.id,
                  e,
                  expectedLeaseOwner: leaseOwner,
                  expectedClaimGeneration: claimGen,
                );
            }
          }
        }
      } while (_rerunRequested);

      // Schedule next wake-up timer for retryable/expired-lease items while online & signed in
      final activeAfter = _ref.read(authProvider).user;
      if (activeAfter != null && activeAfter.id == user.id) {
        final stillPending = await OfflineRepository.getPendingOrders(ownerUserId: activeAfter.id);
        _scheduleNextWakeup(stillPending);
      } else {
        cancelScheduledWakeup();
      }
    } finally {
      _isSyncing = false;
    }

    return syncedCount;
  }
}

final syncServiceProvider = Provider<SyncService>((ref) {
  final svc = SyncService(ref);
  ref.onDispose(svc.cancelScheduledWakeup);
  return svc;
});

/// Coalesced trigger on cold startup when already ready, connectivity restore, and qualified login.
final syncAutoTriggerProvider = Provider<void>((ref) {
  final svc = ref.watch(syncServiceProvider);

  ref.listen<bool>(outboxPausedProvider, (prev, next) {
    if (next == true) {
      svc.cancelScheduledWakeup();
    } else if (ref.read(isOnlineProvider) && ref.read(authProvider).user != null) {
      svc.syncPendingOrders();
    }
  });
  ref.listen<bool>(isOnlineProvider, (prev, next) {
    if (next == true) {
      svc.syncPendingOrders();
    } else {
      svc.cancelScheduledWakeup();
    }
  });
  ref.listen<String?>(authProvider.select((s) => s.user?.id), (prev, next) {
    if (next == null) {
      svc.cancelScheduledWakeup();
    } else if (next != prev && ref.read(isOnlineProvider)) {
      svc.syncPendingOrders();
    }
  });

  // Cold startup when auth and connectivity are already ready before listeners attach
  if (ref.read(authProvider).user != null &&
      ref.read(isOnlineProvider) &&
      !ref.read(outboxPausedProvider)) {
    Future.microtask(() => svc.syncPendingOrders());
  }
});

import 'package:uuid/uuid.dart';

import '../../../core/supabase/counter_commands.dart';
import '../../../core/tally/tally_client.dart';
import '../../../core/tally/tally_gateway.dart';
import '../../../shared/models/models.dart';
import 'counter_draft_store.dart';

/// Backend adapter so ledger creation, recovery, and bill-wise preflight run
/// real production logic in both the UI and isolated unit/widget tests.
abstract class CounterLedgerBackend {
  Future<Map<String, dynamic>?> getActiveClaim({
    required String customerId,
    String? expectedCompanyName,
  });

  Future<Map<String, dynamic>> claimCreate({
    required String customerId,
    required String operationId,
    required String ledgerName,
    required int expectedConfigVersion,
    required String expectedCompanyName,
  });

  Future<String> authorizeSend({
    required String claimId,
    required String claimToken,
    required int expectedConfigVersion,
    required String expectedCompanyName,
  });

  Future<String> failUnsent({
    required String claimId,
    required String claimToken,
    String? detail,
  });

  Future<String> releaseUnsentClaim({
    required String claimId,
    String? detail,
  });

  Future<String> markUncertain({
    required String claimId,
    String? detail,
  });

  Future<String> markReview({
    required String claimId,
    String? detail,
  });

  Future<Map<String, dynamic>> completeFromReadback({
    required String claimId,
    required int expectedConfigVersion,
    required String expectedCompanyName,
    required String ledgerName,
    required String guid,
    required bool isBillwise,
    String? companyGuid,
  });

  Future<TallyIdentityLookupResult> findCustomerByIdentity({
    required String companyName,
    required String guid,
    String? ledgerName,
  });

  Future<void> linkCustomerLedger({
    required String customerId,
    required String ledgerName,
    required int expectedConfigVersion,
    required String expectedCompanyName,
    required String guid,
  });
}

class SupabaseCounterLedgerBackend implements CounterLedgerBackend {
  const SupabaseCounterLedgerBackend();

  @override
  Future<Map<String, dynamic>?> getActiveClaim({
    required String customerId,
    String? expectedCompanyName,
  }) =>
      CounterCommands.getActiveLedgerClaim(
        customerId: customerId,
        expectedCompanyName: expectedCompanyName,
      );

  @override
  Future<Map<String, dynamic>> claimCreate({
    required String customerId,
    required String operationId,
    required String ledgerName,
    required int expectedConfigVersion,
    required String expectedCompanyName,
  }) =>
      CounterCommands.claimLedgerCreate(
        customerId: customerId,
        operationId: operationId,
        ledgerName: ledgerName,
        expectedConfigVersion: expectedConfigVersion,
        expectedCompanyName: expectedCompanyName,
      );

  @override
  Future<String> authorizeSend({
    required String claimId,
    required String claimToken,
    required int expectedConfigVersion,
    required String expectedCompanyName,
  }) =>
      CounterCommands.authorizeLedgerSend(
        claimId: claimId,
        claimToken: claimToken,
        expectedConfigVersion: expectedConfigVersion,
        expectedCompanyName: expectedCompanyName,
      );

  @override
  Future<String> failUnsent({
    required String claimId,
    required String claimToken,
    String? detail,
  }) =>
      CounterCommands.failLedgerUnsent(
        claimId: claimId,
        claimToken: claimToken,
        detail: detail,
      );

  @override
  Future<String> releaseUnsentClaim({
    required String claimId,
    String? detail,
  }) =>
      CounterCommands.releaseUnsentLedgerClaim(
        claimId: claimId,
        detail: detail,
      );

  @override
  Future<String> markUncertain({
    required String claimId,
    String? detail,
  }) =>
      CounterCommands.markLedgerUncertain(claimId: claimId, detail: detail);

  @override
  Future<String> markReview({
    required String claimId,
    String? detail,
  }) =>
      CounterCommands.markLedgerReview(claimId: claimId, detail: detail);

  @override
  Future<Map<String, dynamic>> completeFromReadback({
    required String claimId,
    required int expectedConfigVersion,
    required String expectedCompanyName,
    required String ledgerName,
    required String guid,
    required bool isBillwise,
    String? companyGuid,
  }) =>
      CounterCommands.completeLedgerFromReadback(
        claimId: claimId,
        expectedConfigVersion: expectedConfigVersion,
        expectedCompanyName: expectedCompanyName,
        ledgerName: ledgerName,
        guid: guid,
        isBillwise: isBillwise,
        companyGuid: companyGuid,
      );

  @override
  Future<TallyIdentityLookupResult> findCustomerByIdentity({
    required String companyName,
    required String guid,
    String? ledgerName,
  }) =>
      CounterCommands.findCustomerByTallyIdentity(
        companyName: companyName,
        guid: guid,
        ledgerName: ledgerName,
      );

  @override
  Future<void> linkCustomerLedger({
    required String customerId,
    required String ledgerName,
    required int expectedConfigVersion,
    required String expectedCompanyName,
    required String guid,
  }) =>
      CounterCommands.linkCustomerTallyLedger(
        customerId: customerId,
        ledgerName: ledgerName,
        expectedConfigVersion: expectedConfigVersion,
        expectedCompanyName: expectedCompanyName,
        guid: guid,
      );
}

enum LedgerActionKind {
  create,
  checkLedger,
  resumeVerification,
  reviewConflict,
  verified,
  blocked,
}

enum LedgerOpOutcomeStatus {
  verified,
  existingFound,
  releasedUnsent,
  uncertain,
  review,
  conflict,
  unavailable,
  blocked,
}

class LedgerOpOutcome {
  final LedgerOpOutcomeStatus status;
  final String message;
  final String? ledgerName;
  final String? ledgerGuid;
  final TallyLedger? existingLedger;
  final String? claimId;
  final String? claimState;

  const LedgerOpOutcome({
    required this.status,
    required this.message,
    this.ledgerName,
    this.ledgerGuid,
    this.existingLedger,
    this.claimId,
    this.claimState,
  });

  bool get isVerified => status == LedgerOpOutcomeStatus.verified;
}

class BillWisePreflightResult {
  final bool eligible;
  final String message;
  final TallyLedger? verifiedLedger;

  const BillWisePreflightResult({
    required this.eligible,
    required this.message,
    this.verifiedLedger,
  });
}

/// Evaluates which action button should be shown for the selected buyer.
/// A label change always maps to a genuinely distinct handler.
({LedgerActionKind kind, String label}) resolveLedgerAction({
  required bool isTallyMode,
  required TallyConfig? config,
  required CounterDraft draft,
  required Map<String, dynamic>? activeClaim,
}) {
  if (!isTallyMode || draft.customerId == null) {
    return (kind: LedgerActionKind.blocked, label: 'Tally Disabled');
  }
  final hasLinked = (draft.customerTallyLedger ?? '').trim().isNotEmpty &&
      (draft.customerTallyGuid ?? '').trim().isNotEmpty;
  if (hasLinked) {
    return (kind: LedgerActionKind.verified, label: 'Ledger Verified');
  }

  final state = (activeClaim?['state'] as String?)?.toUpperCase() ?? '';
  if (state == 'SEND_AUTHORIZED' || state == 'UNCERTAIN') {
    return (kind: LedgerActionKind.checkLedger, label: 'Check Ledger');
  }
  if (state == 'REVIEW') {
    return (kind: LedgerActionKind.reviewConflict, label: 'Review Ledger Conflict');
  }
  if (state == 'CLAIMED' || draft.pendingLedgerOp != null) {
    return (kind: LedgerActionKind.resumeVerification, label: 'Resume Verification');
  }
  if (config == null ||
      config.workerModeEnabled ||
      config.directClientTallyDisabled) {
    return (kind: LedgerActionKind.blocked, label: 'Worker Read-Only');
  }
  return (kind: LedgerActionKind.create, label: 'Create Tally Ledger');
}

String _norm(String? s) =>
    (s ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Coordinates durable Tally debtor creation, restart recovery, existing-ledger
/// verification, and bill-wise preflight (`Fixes 1, 2, 5`).
class CounterLedgerRecoveryService {
  final CounterLedgerBackend backend;
  final TallyGateway Function(TallyConfig config) gatewayFactory;

  CounterLedgerRecoveryService({
    CounterLedgerBackend? backend,
    TallyGateway Function(TallyConfig config)? gatewayFactory,
  })  : backend = backend ?? const SupabaseCounterLedgerBackend(),
        gatewayFactory = gatewayFactory ?? TallyGateway.forConfig;

  /// Checks whether the configured Tally route is permitted to create masters.
  static String? creationBlockedReason(TallyConfig config) {
    if (config.workerModeEnabled) {
      return 'Worker mode is read-only. Create the debtor ledger in TallyPrime manually, then select & verify it via Tally Debtors.';
    }
    if (config.directClientTallyDisabled) {
      return 'Direct Tally access is disabled by administrator. Master creation is unavailable on this route.';
    }
    if (config.configVersion == null) {
      return 'Tally configuration version is missing. Reload Tally Settings.';
    }
    if (config.companyName.trim().isEmpty) {
      return 'Tally company name is missing in Tally Settings.';
    }
    return null;
  }

  /// Strict bill-wise & identity preflight for Tally-mode counter checkout (`Fix 5`).
  /// Never treats missing/null bill-wise evidence as verified.
  Future<BillWisePreflightResult> verifyLedgerBillWiseEligibility({
    required TallyConfig config,
    required String customerId,
    required String? customerGstin,
    required String? expectedLedgerName,
    required String? expectedGuid,
  }) async {
    final name = (expectedLedgerName ?? '').trim();
    final guid = (expectedGuid ?? '').trim();
    if (name.isEmpty || guid.isEmpty) {
      return const BillWisePreflightResult(
        eligible: false,
        message:
            'Link a verified Tally debtor ledger (with GUID and bill-wise ON) before creating a counter order.',
      );
    }

    final List<TallyLedger> ledgers;
    try {
      ledgers = await gatewayFactory(config).fetchLedgers(config.companyName);
    } catch (_) {
      return const BillWisePreflightResult(
        eligible: false,
        message:
            'Could not verify live bill-wise eligibility from Tally. Retry when Tally is reachable.',
      );
    }

    final byGuid = ledgers
        .where((l) => _norm(l.guid) == _norm(guid))
        .toList();
    final byName = ledgers
        .where((l) => _norm(l.name) == _norm(name))
        .toList();
    if (byGuid.length > 1) {
      return const BillWisePreflightResult(
        eligible: false,
        message:
            'Ambiguous Tally response: multiple debtor ledgers share this GUID. Resolve in Tally before billing.',
      );
    }
    if (byName.length > 1) {
      return const BillWisePreflightResult(
        eligible: false,
        message:
            'Multiple Tally ledgers match this customer name. Resolve the duplicate ledger identity in Tally Sync before billing.',
      );
    }
    if (byGuid.isEmpty) {
      if (byName.isNotEmpty) {
        return const BillWisePreflightResult(
          eligible: false,
          message:
              'Conflict: Tally ledger GUID changed for this buyer. Re-verify mapping in Tally Debtors before billing.',
        );
      }
      return BillWisePreflightResult(
        eligible: false,
        message:
            'Mapped Tally ledger "$name" was not found in "${config.companyName}". Check company settings or re-link.',
      );
    }

    final match = byGuid.single;
    if (byName.isEmpty ||
        _norm(match.name) != _norm(name) ||
        _norm(byName.single.guid) != _norm(guid)) {
      return BillWisePreflightResult(
        eligible: false,
        message:
            'Tally ledger name changed from "$name" to "${match.name}". Re-verify mapping before billing.',
      );
    }

    final lGstin = (customerGstin ?? '').trim().toUpperCase();
    final tGstin = (match.gstin ?? '').trim().toUpperCase();
    if (lGstin.isNotEmpty && tGstin.isNotEmpty && lGstin != tGstin) {
      return const BillWisePreflightResult(
        eligible: false,
        message:
            'Conflict: Tally ledger GSTIN differs from this buyer’s saved GSTIN. Reconcile before billing.',
      );
    }

    if (match.isBillWiseExplicitlyDisabled) {
      return BillWisePreflightResult(
        eligible: false,
        message:
            'Tally ledger "${match.name}" has bill-wise details turned OFF. Enable "Maintain balances bill-by-bill" in Tally before checkout.',
      );
    }
    if (match.isBillWiseUnknown || !match.billWise) {
      return BillWisePreflightResult(
        eligible: false,
        message:
            'Bill-wise evidence is unavailable for "${match.name}" (update the Tally worker or check Tally response). Cannot proceed until bill-wise ON is verified.',
      );
    }

    // Confirm authoritative exclusive ownership server-side for an already-mapped customer.
    try {
      final ownership = await backend.findCustomerByIdentity(
        companyName: config.companyName,
        guid: guid,
        ledgerName: match.name,
      );
      if (ownership.guidMatches.isEmpty) {
        return BillWisePreflightResult(
          eligible: false,
          message:
              'Ownership of Tally ledger "${match.name}" could not be confirmed for this customer. Re-verify mapping in Tally Sync before billing.',
        );
      }
      if (ownership.guidMatches.length > 1 ||
          ownership.guidMatches.single.id != customerId) {
        return const BillWisePreflightResult(
          eligible: false,
          message:
              'Conflict: this Tally ledger GUID is already owned by another app customer.',
        );
      }
      if (!ownership.guidMatches.single.isActive) {
        return const BillWisePreflightResult(
          eligible: false,
          message:
              'Mapped customer record is inactive or archived. Ask an administrator to review before billing.',
        );
      }
      if (ownership.nameMatches.any((c) => c.id != customerId)) {
        return BillWisePreflightResult(
          eligible: false,
          message:
              'Conflict: Tally ledger name "${match.name}" is also associated with another app customer.',
        );
      }
    } catch (_) {
      return const BillWisePreflightResult(
        eligible: false,
        message: 'Could not verify exclusive Tally ledger ownership with server.',
      );
    }

    return BillWisePreflightResult(
      eligible: true,
      message: 'Verified bill-wise debtor "${match.name}".',
      verifiedLedger: match,
    );
  }

  /// Releases a strictly unsent `CLAIMED` operation (never resets `SEND_AUTHORIZED`/`UNCERTAIN`).
  Future<LedgerOpOutcome> releaseConfirmedUnsentClaim({
    required String userId,
    required String customerId,
    required String claimId,
    String? claimToken,
    String? detail,
  }) async {
    try {
      if (claimToken != null && claimToken.isNotEmpty) {
        await backend.failUnsent(
          claimId: claimId,
          claimToken: claimToken,
          detail: detail ?? 'Released before send authorization',
        );
      } else {
        await backend.releaseUnsentClaim(
          claimId: claimId,
          detail: detail ?? 'Released interrupted unsent claim',
        );
      }
      await CounterDraftStore.clearPendingLedgerOp(userId, customerId);
      return const LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.releasedUnsent,
        message: 'Previous unsent ledger attempt was released. You can safely retry.',
        claimState: 'FAILED',
      );
    } catch (e) {
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.unavailable,
        message:
            'Could not release the previous unsent claim yet. Check connection and tap Resume Verification.',
        claimId: claimId,
      );
    }
  }

  /// Verifies and links an already-existing Tally ledger to the selected customer
  /// without ever issuing a Create XML request (`Fix 2` + `Fix 5`).
  Future<LedgerOpOutcome> verifyAndLinkExistingLedger({
    required TallyConfig config,
    required String userId,
    required String customerId,
    required String? customerGstin,
    required TallyLedger ledger,
  }) async {
    final cfgVersion = config.configVersion;
    if (cfgVersion == null) {
      return const LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.blocked,
        message: 'Tally configuration version is missing. Reload Tally Settings.',
      );
    }
    final guid = (ledger.guid ?? '').trim();
    if (guid.isEmpty) {
      return const LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.conflict,
        message: 'Existing Tally ledger is missing a verified GUID.',
      );
    }
    if (ledger.isBillWiseExplicitlyDisabled) {
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.conflict,
        message:
            'Existing Tally ledger "${ledger.name}" has bill-wise details OFF. Enable bill-by-bill in Tally before linking.',
      );
    }
    if (ledger.isBillWiseUnknown || !ledger.billWise) {
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.conflict,
        message:
            'Bill-wise status could not be verified for "${ledger.name}". Refresh from Tally or update the worker.',
      );
    }
    final lGstin = (customerGstin ?? '').trim().toUpperCase();
    final tGstin = (ledger.gstin ?? '').trim().toUpperCase();
    if (lGstin.isNotEmpty && tGstin.isNotEmpty && lGstin != tGstin) {
      return const LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.conflict,
        message:
            'Existing Tally ledger GSTIN conflicts with this buyer’s saved GSTIN.',
      );
    }

    final lookup = await backend.findCustomerByIdentity(
      companyName: config.companyName,
      guid: guid,
      ledgerName: ledger.name,
    );
    if (lookup.guidMatches.any((c) => c.id != customerId) ||
        lookup.guidMatches.length > 1) {
      return const LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.conflict,
        message:
            'This Tally ledger GUID is already owned by another app customer.',
      );
    }
    if (lookup.nameMatches.any((c) => c.id != customerId)) {
      return const LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.conflict,
        message:
            'This Tally ledger name is already associated with another app customer.',
      );
    }

    await backend.linkCustomerLedger(
      customerId: customerId,
      ledgerName: ledger.name,
      expectedConfigVersion: cfgVersion,
      expectedCompanyName: config.companyName,
      guid: guid,
    );
    await CounterDraftStore.clearPendingLedgerOp(userId, customerId);
    return LedgerOpOutcome(
      status: LedgerOpOutcomeStatus.verified,
      message: 'Verified and linked existing bill-wise ledger "${ledger.name}".',
      ledgerName: ledger.name,
      ledgerGuid: guid,
    );
  }

  /// Recovers an existing server claim or persisted pending operation strictly
  /// via readback — NEVER calls `upsertCustomerLedger` (`Fix 1` + `Fix 2`).
  Future<LedgerOpOutcome> recoverExistingLedgerOperation({
    required TallyConfig config,
    required String userId,
    required String customerId,
    required String? customerGstin,
    required String fallbackLedgerName,
  }) async {
    final cfgVersion = config.configVersion;
    if (cfgVersion == null) {
      return const LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.blocked,
        message: 'Tally configuration version is missing. Reload Tally Settings.',
      );
    }

    final pendingMap = await CounterDraftStore.loadPendingLedgerOps(userId);
    final pending = pendingMap[customerId];
    final Map<String, dynamic>? claim;
    try {
      claim = await backend.getActiveClaim(
        customerId: customerId,
        expectedCompanyName: config.companyName,
      );
    } catch (e) {
      return const LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.unavailable,
        message: 'Could not reach server to check ledger claim status. Retry shortly.',
      );
    }

    if (claim == null) {
      // No server claim exists for this customer+company (e.g., lost claim response before server commit).
      if (pending != null && !pending.sendAttempted) {
        await CounterDraftStore.clearPendingLedgerOp(userId, customerId);
        return const LedgerOpOutcome(
          status: LedgerOpOutcomeStatus.releasedUnsent,
          message:
              'No active server claim was found for the interrupted attempt. You can safely retry.',
        );
      }
      return const LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.blocked,
        message: 'No active ledger claim found to recover for this company.',
      );
    }

    final claimId = claim['claim_id'] as String;
    final state = (claim['state'] as String? ?? '').toUpperCase();
    final claimCompany = (claim['company_name'] as String? ?? '').trim();
    final claimLedgerName =
        (claim['ledger_name'] as String? ?? fallbackLedgerName).trim();

    if (_norm(claimCompany) != _norm(config.companyName)) {
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.conflict,
        message:
            'Active ledger claim belongs to company "$claimCompany", not "${config.companyName}". Switch back to verify it.',
        claimId: claimId,
        claimState: state,
      );
    }
    if (claim['config_version_matches'] == false) {
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.conflict,
        message:
            'Tally configuration changed since this ledger operation started. Review settings before reconciling.',
        claimId: claimId,
        claimState: state,
      );
    }

    if (state == 'VERIFIED') {
      await CounterDraftStore.clearPendingLedgerOp(userId, customerId);
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.verified,
        message: 'Ledger "$claimLedgerName" is already verified.',
        ledgerName: claimLedgerName,
        ledgerGuid: claim['verified_guid'] as String?,
        claimId: claimId,
        claimState: state,
      );
    }

    if (state == 'FAILED') {
      await CounterDraftStore.clearPendingLedgerOp(userId, customerId);
      return const LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.releasedUnsent,
        message: 'Previous ledger attempt failed before send. You can retry.',
        claimState: 'FAILED',
      );
    }

    // Readback check via configured Tally gateway (read-only!).
    final List<TallyLedger> ledgers;
    try {
      ledgers = await gatewayFactory(config).fetchLedgers(config.companyName);
    } catch (_) {
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.unavailable,
        message:
            'Tally is unreachable right now. Recovery state ($state) is preserved — tap Check Ledger again later.',
        claimId: claimId,
        claimState: state,
      );
    }

    final exact = ledgers
        .where((l) => _norm(l.name) == _norm(claimLedgerName))
        .toList();

    // Case 1: Strictly unsent CLAIMED operation.
    if (state == 'CLAIMED') {
      if (exact.isEmpty) {
        return releaseConfirmedUnsentClaim(
          userId: userId,
          customerId: customerId,
          claimId: claimId,
          detail: 'Confirmed unsent and absent in Tally during recovery',
        );
      }
      if (exact.length == 1) {
        // Ledger already exists in Tally! Do NOT send Create; link after release/verify!
        final existing = exact.single;
        final released = await releaseConfirmedUnsentClaim(
          userId: userId,
          customerId: customerId,
          claimId: claimId,
          detail: 'Existing Tally ledger found before send; released for verification',
        );
        if (released.status != LedgerOpOutcomeStatus.releasedUnsent) {
          return released;
        }
        return LedgerOpOutcome(
          status: LedgerOpOutcomeStatus.existingFound,
          message:
              'Ledger "${existing.name}" already exists in Tally. Confirm to verify & link it without creating a duplicate.',
          existingLedger: existing,
          claimId: claimId,
          claimState: 'FAILED',
        );
      }
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.conflict,
        message:
            'Multiple Tally ledgers (${exact.length}) match "$claimLedgerName". Resolve duplicates in Tally before linking.',
        claimId: claimId,
        claimState: state,
      );
    }

    // Case 2: SEND_AUTHORIZED / UNCERTAIN / REVIEW — NEVER auto-create!
    if (exact.isEmpty) {
      if (state == 'SEND_AUTHORIZED') {
        try {
          await backend.markUncertain(
            claimId: claimId,
            detail: 'Ledger not yet visible on readback after send authorization',
          );
        } catch (_) {}
      }
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.uncertain,
        message:
            'Ledger "$claimLedgerName" was not found in Tally yet. Outcome remains UNCERTAIN — do NOT create again blindly.',
        claimId: claimId,
        claimState: 'UNCERTAIN',
      );
    }

    if (exact.length > 1) {
      try {
        await backend.markReview(
          claimId: claimId,
          detail: 'Readback found ${exact.length} duplicate ledgers matching "$claimLedgerName"',
        );
      } catch (_) {}
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.review,
        message:
            'Multiple matching ledgers (${exact.length}) found in Tally for "$claimLedgerName". Manual review required.',
        claimId: claimId,
        claimState: 'REVIEW',
      );
    }

    final match = exact.single;
    final guid = (match.guid ?? '').trim();
    if (guid.isEmpty) {
      try {
        await backend.markReview(
          claimId: claimId,
          detail: 'Readback matched "$claimLedgerName" without a GUID',
        );
      } catch (_) {}
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.review,
        message:
            'Ledger "${match.name}" has no verified GUID in Tally. Moved to REVIEW.',
        claimId: claimId,
        claimState: 'REVIEW',
      );
    }

    final lGstin = (customerGstin ?? '').trim().toUpperCase();
    final tGstin = (match.gstin ?? '').trim().toUpperCase();
    if (lGstin.isNotEmpty && tGstin.isNotEmpty && lGstin != tGstin) {
      try {
        await backend.markReview(
          claimId: claimId,
          detail: 'Readback GSTIN mismatch for "${match.name}"',
        );
      } catch (_) {}
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.review,
        message:
            'Conflict: Tally ledger "${match.name}" has a different GSTIN than this buyer. Moved to REVIEW.',
        claimId: claimId,
        claimState: 'REVIEW',
      );
    }

    if (!match.billWise) {
      try {
        await backend.markReview(
          claimId: claimId,
          detail: match.isBillWiseUnknown
              ? 'Readback missing bill-wise evidence'
              : 'Readback confirmed bill-wise is OFF',
        );
      } catch (_) {}
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.review,
        message: match.isBillWiseUnknown
            ? 'Bill-wise status unavailable for "${match.name}". Moved to REVIEW.'
            : 'Ledger "${match.name}" has bill-wise details OFF. Enable bill-by-bill in Tally and re-check.',
        claimId: claimId,
        claimState: 'REVIEW',
      );
    }

    // Check exclusive ownership before completing.
    final ownership = await backend.findCustomerByIdentity(
      companyName: config.companyName,
      guid: guid,
      ledgerName: match.name,
    );
    if (ownership.guidMatches.any((c) => c.id != customerId) ||
        ownership.nameMatches.any((c) => c.id != customerId)) {
      try {
        await backend.markReview(
          claimId: claimId,
          detail: 'Readback ledger identity is already owned by another customer',
        );
      } catch (_) {}
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.review,
        message:
            'Conflict: "${match.name}" is already owned by another app customer. Manual review required.',
        claimId: claimId,
        claimState: 'REVIEW',
      );
    }

    final done = await backend.completeFromReadback(
      claimId: claimId,
      expectedConfigVersion: cfgVersion,
      expectedCompanyName: config.companyName,
      ledgerName: match.name,
      guid: guid,
      isBillwise: match.billWise,
      companyGuid: config.companyGuid,
    );
    if (done['state'] != 'VERIFIED') {
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.review,
        message:
            'Readback could not verify bill-wise ledger ownership. Claim held in REVIEW.',
        claimId: claimId,
        claimState: done['state'] as String? ?? 'REVIEW',
      );
    }

    await CounterDraftStore.clearPendingLedgerOp(userId, customerId);
    return LedgerOpOutcome(
      status: LedgerOpOutcomeStatus.verified,
      message: 'Recovered and verified ledger "${match.name}" without creating a duplicate.',
      ledgerName: match.name,
      ledgerGuid: guid,
      claimId: claimId,
      claimState: 'VERIFIED',
    );
  }

  /// Creates a new Sundry Debtor (bill-wise ON) with durable operation identity,
  /// strict pre-send release on confirmed pre-auth errors, and zero duplicate
  /// sends on lost authorization or lost Tally responses (`Fixes 1, 2`).
  Future<LedgerOpOutcome> createDebtorInTally({
    required TallyConfig config,
    required String userId,
    required Customer customer,
  }) async {
    final blocked = creationBlockedReason(config);
    if (blocked != null) {
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.blocked,
        message: blocked,
      );
    }
    final cfgVersion = config.configVersion!;
    final ledgerName = customer.name.trim();
    if (ledgerName.isEmpty) {
      return const LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.blocked,
        message: 'Customer name is required to create a Tally ledger.',
      );
    }

    // Refuse creating a fresh claim when an unresolved claim already exists on the server.
    final Map<String, dynamic>? existingActive;
    try {
      existingActive = await backend.getActiveClaim(
        customerId: customer.id,
        expectedCompanyName: config.companyName,
      );
    } catch (_) {
      return const LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.unavailable,
        message: 'Could not check existing ledger status with server. Retry shortly.',
      );
    }
    if (existingActive != null && existingActive['is_active_claim'] == true) {
      return recoverExistingLedgerOperation(
        config: config,
        userId: userId,
        customerId: customer.id,
        customerGstin: customer.gstin,
        fallbackLedgerName: ledgerName,
      );
    }

    // Reuse any persisted unsent operation ID instead of blindly generating a fresh one!
    final pendingMap = await CounterDraftStore.loadPendingLedgerOps(userId);
    final prior = pendingMap[customer.id];
    final sameRoute = prior != null &&
        _norm(prior.companyName) == _norm(config.companyName) &&
        prior.configVersion == cfgVersion &&
        _norm(prior.ledgerName) == _norm(ledgerName);
    var op = sameRoute
        ? prior
        : PendingLedgerOp(
            operationId: 'ldg-${const Uuid().v4()}',
            ownerUserId: userId,
            customerId: customer.id,
            companyName: config.companyName,
            companyGuid: config.companyGuid,
            configVersion: cfgVersion,
            ledgerName: ledgerName,
            host: config.host,
            updatedAt: DateTime.now().toUtc(),
          );
    await CounterDraftStore.savePendingLedgerOp(op);

    String? claimId;
    String? claimToken;
    bool authAttempted = false;
    bool sendAuthorized = false;
    try {
      final claim = await backend.claimCreate(
        customerId: customer.id,
        operationId: op.operationId,
        ledgerName: ledgerName,
        expectedConfigVersion: cfgVersion,
        expectedCompanyName: config.companyName,
      );
      claimId = claim['claim_id'] as String?;
      claimToken = claim['claim_token'] as String?;
      final state = (claim['state'] as String? ?? '').toUpperCase();
      if (claimId != null) {
        op = op.copyWith(claimId: claimId);
        await CounterDraftStore.savePendingLedgerOp(op);
      }
      if (claimId == null || state != 'CLAIMED' || claimToken == null) {
        return await recoverExistingLedgerOperation(
          config: config,
          userId: userId,
          customerId: customer.id,
          customerGstin: customer.gstin,
          fallbackLedgerName: ledgerName,
        );
      }

      // Pre-send readback check: if ledger already exists, release unsent claim and link safely!
      final List<TallyLedger> existingLedgers;
      try {
        existingLedgers = await gatewayFactory(config).fetchLedgers(config.companyName);
      } catch (_) {
        // Confirmed BEFORE send authorization: safely release the unsent CLAIMED record!
        final rel = await releaseConfirmedUnsentClaim(
          userId: userId,
          customerId: customer.id,
          claimId: claimId,
          claimToken: claimToken,
          detail: 'Initial Tally ledger fetch failed before send authorization',
        );
        return LedgerOpOutcome(
          status: LedgerOpOutcomeStatus.unavailable,
          message: rel.status == LedgerOpOutcomeStatus.releasedUnsent
              ? 'Could not reach Tally before sending. The attempt was safely released — retry when Tally is online.'
              : 'Could not reach Tally before sending. Tap Resume Verification once online to release the unsent claim.',
          claimId: claimId,
        );
      }

      final preMatches = existingLedgers
          .where((l) => _norm(l.name) == _norm(ledgerName))
          .toList();
      if (preMatches.isNotEmpty) {
        await releaseConfirmedUnsentClaim(
          userId: userId,
          customerId: customer.id,
          claimId: claimId,
          claimToken: claimToken,
          detail: 'Same-name ledger already exists in Tally before send',
        );
        if (preMatches.length == 1) {
          return LedgerOpOutcome(
            status: LedgerOpOutcomeStatus.existingFound,
            message:
                'Ledger "${preMatches.single.name}" already exists in Tally. Confirm to verify & link it without creating a duplicate.',
            existingLedger: preMatches.single,
          );
        }
        return LedgerOpOutcome(
          status: LedgerOpOutcomeStatus.conflict,
          message:
              'Multiple ledgers (${preMatches.length}) named "$ledgerName" already exist in Tally. Resolve in Tally first.',
        );
      }

      // Consume single-use authorization token BEFORE outbound Create XML.
      authAttempted = true;
      op = op.copyWith(sendAttempted: true);
      await CounterDraftStore.savePendingLedgerOp(op);

      try {
        await backend.authorizeSend(
          claimId: claimId,
          claimToken: claimToken,
          expectedConfigVersion: cfgVersion,
          expectedCompanyName: config.companyName,
        );
      } catch (_) {
        // Authorization response may have been lost! NEVER mark FAILED blindly.
        return await _reconcileAfterLostAuthorization(
          config: config,
          userId: userId,
          customer: customer,
          claimId: claimId,
        );
      }
      sendAuthorized = true;

      final createRes = await gatewayFactory(config).upsertCustomerLedger(
        config.companyName,
        customer,
      );
      if (!createRes.success) {
        try {
          await backend.markUncertain(
            claimId: claimId,
            detail: 'Tally create did not confirm success',
          );
        } catch (_) {}
        return LedgerOpOutcome(
          status: LedgerOpOutcomeStatus.uncertain,
          message:
              'Tally did not confirm ledger creation. Use Check Ledger to verify before retrying.',
          claimId: claimId,
          claimState: 'UNCERTAIN',
        );
      }

      // Verify exact created ledger & bill-wise ON via readback.
      return await recoverExistingLedgerOperation(
        config: config,
        userId: userId,
        customerId: customer.id,
        customerGstin: customer.gstin,
        fallbackLedgerName: ledgerName,
      );
    } catch (_) {
      if (claimId != null && (sendAuthorized || authAttempted)) {
        try {
          await backend.markUncertain(
            claimId: claimId,
            detail: 'Interrupted after send authorization',
          );
        } catch (_) {}
        return LedgerOpOutcome(
          status: LedgerOpOutcomeStatus.uncertain,
          message:
              'Ledger operation interrupted after authorization. Tap Check Ledger to verify in Tally.',
          claimId: claimId,
          claimState: 'UNCERTAIN',
        );
      }
      if (claimId != null && claimToken != null) {
        await releaseConfirmedUnsentClaim(
          userId: userId,
          customerId: customer.id,
          claimId: claimId,
          claimToken: claimToken,
          detail: 'Interrupted before send authorization',
        );
      }
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.unavailable,
        message: 'Could not complete ledger setup. Retry or tap Resume Verification.',
        claimId: claimId,
      );
    }
  }

  Future<LedgerOpOutcome> _reconcileAfterLostAuthorization({
    required TallyConfig config,
    required String userId,
    required Customer customer,
    required String claimId,
  }) async {
    try {
      final current = await backend.getActiveClaim(
        customerId: customer.id,
        expectedCompanyName: config.companyName,
      );
      final state = (current?['state'] as String? ?? '').toUpperCase();
      if (state == 'CLAIMED') {
        // Authoritatively NOT authorized on server: safe to release!
        return await releaseConfirmedUnsentClaim(
          userId: userId,
          customerId: customer.id,
          claimId: claimId,
          detail: 'Verified still CLAIMED after authorization RPC error',
        );
      }
      // Server already transitioned to SEND_AUTHORIZED / UNCERTAIN / REVIEW / VERIFIED!
      return await recoverExistingLedgerOperation(
        config: config,
        userId: userId,
        customerId: customer.id,
        customerGstin: customer.gstin,
        fallbackLedgerName: customer.name,
      );
    } catch (_) {
      // Cannot confirm whether server authorized send: stay conservatively UNCERTAIN.
      return LedgerOpOutcome(
        status: LedgerOpOutcomeStatus.uncertain,
        message:
            'Could not confirm whether Tally send authorization completed. Tap Check Ledger before retrying.',
        claimId: claimId,
        claimState: 'UNCERTAIN',
      );
    }
  }
}

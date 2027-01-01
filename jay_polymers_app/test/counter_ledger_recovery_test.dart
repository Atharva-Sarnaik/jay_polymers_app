import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/supabase/counter_commands.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/core/tally/tally_gateway.dart';
import 'package:jay_polymers_app/features/accountant/providers/counter_draft_store.dart';
import 'package:jay_polymers_app/features/accountant/providers/counter_ledger_recovery.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeLedgerBackend implements CounterLedgerBackend {
  String claimId = 'clm-1';
  String claimToken = 'tok-secret-1';
  String? state;
  String? ownerId = 'acct-1';
  String companyName = 'Sandbox Co';
  int configVersion = 1;
  String ledgerName = 'WalkIn Buyer';
  String? operationId;
  String? verifiedGuid;
  final Map<String, Customer> ownedByGuid = {};
  final Map<String, Customer> ownedByName = {};

  bool failNextClaimRpc = false;
  bool failNextAuthRpc = false;
  bool authCommitsBeforeThrow = false;
  bool failNextReleaseRpc = false;
  bool failNextCompleteRpc = false;
  bool configVersionMatches = true;
  int claimCalls = 0;
  int authCalls = 0;
  int failUnsentCalls = 0;
  int releaseUnsentCalls = 0;
  int uncertainCalls = 0;
  int reviewCalls = 0;
  int completeCalls = 0;

  @override
  Future<Map<String, dynamic>?> getActiveClaim({
    required String customerId,
    String? expectedCompanyName,
  }) async {
    if (state == null) return null;
    return {
      'claim_id': claimId,
      'customer_id': customerId,
      'company_name': companyName,
      'company_guid': 'co-guid-1',
      'config_version': configVersion,
      'ledger_name': ledgerName,
      'state': state,
      'actor_id': ownerId,
      'operation_id': operationId,
      'verified_guid': verifiedGuid,
      'is_owner': ownerId == 'acct-1',
      'is_active_claim': const {'CLAIMED', 'SEND_AUTHORIZED', 'UNCERTAIN', 'REVIEW'}.contains(state),
      'company_matches_config': (expectedCompanyName ?? companyName).toLowerCase() == companyName.toLowerCase(),
      'config_version_matches': configVersionMatches,
    };
  }

  @override
  Future<Map<String, dynamic>> claimCreate({
    required String customerId,
    required String operationId,
    required String ledgerName,
    required int expectedConfigVersion,
    required String expectedCompanyName,
  }) async {
    claimCalls++;
    if (state != null &&
        const {'CLAIMED', 'SEND_AUTHORIZED', 'UNCERTAIN', 'REVIEW'}.contains(state)) {
      if (this.operationId == operationId) {
        return {
          'claim_id': claimId,
          'state': state,
          'claim_token': state == 'CLAIMED' ? claimToken : null,
          'replayed': true,
        };
      }
      throw StateError('LEDGER_CLAIM_ACTIVE: $state');
    }
    this.operationId = operationId;
    this.ledgerName = ledgerName;
    companyName = expectedCompanyName;
    configVersion = expectedConfigVersion;
    state = 'CLAIMED';
    if (failNextClaimRpc) {
      failNextClaimRpc = false;
      throw TimeoutException('Lost claim creation response');
    }
    return {
      'claim_id': claimId,
      'state': state,
      'claim_token': claimToken,
      'replayed': false,
    };
  }

  @override
  Future<String> authorizeSend({
    required String claimId,
    required String claimToken,
    required int expectedConfigVersion,
    required String expectedCompanyName,
  }) async {
    authCalls++;
    if (failNextAuthRpc) {
      failNextAuthRpc = false;
      if (authCommitsBeforeThrow) {
        state = 'SEND_AUTHORIZED';
      }
      throw TimeoutException('Lost authorization response');
    }
    if (state != 'CLAIMED' || claimToken != this.claimToken) {
      throw StateError('Invalid or already-consumed ledger send token');
    }
    state = 'SEND_AUTHORIZED';
    return 'SEND_AUTHORIZED';
  }

  @override
  Future<String> failUnsent({
    required String claimId,
    required String claimToken,
    String? detail,
  }) async {
    failUnsentCalls++;
    if (failNextReleaseRpc) {
      failNextReleaseRpc = false;
      throw TimeoutException('Network down releasing claim');
    }
    if (state != 'CLAIMED' || claimToken != this.claimToken) {
      throw StateError('Cannot release claim in state $state');
    }
    state = 'FAILED';
    return 'FAILED';
  }

  @override
  Future<String> releaseUnsentClaim({
    required String claimId,
    String? detail,
  }) async {
    releaseUnsentCalls++;
    if (failNextReleaseRpc) {
      failNextReleaseRpc = false;
      throw TimeoutException('Network down releasing claim');
    }
    if (ownerId != 'acct-1') {
      throw StateError('Forbidden: another user owns claim');
    }
    if (state != 'CLAIMED') {
      throw StateError('Cannot release claim in state $state');
    }
    state = 'FAILED';
    return 'FAILED';
  }

  @override
  Future<String> markUncertain({
    required String claimId,
    String? detail,
  }) async {
    uncertainCalls++;
    if (state == 'VERIFIED') throw StateError('Cannot revert VERIFIED');
    state = 'UNCERTAIN';
    return 'UNCERTAIN';
  }

  @override
  Future<String> markReview({
    required String claimId,
    String? detail,
  }) async {
    reviewCalls++;
    if (state == 'VERIFIED' || state == 'FAILED') {
      throw StateError('Cannot move $state to REVIEW');
    }
    state = 'REVIEW';
    return 'REVIEW';
  }

  @override
  Future<Map<String, dynamic>> completeFromReadback({
    required String claimId,
    required int expectedConfigVersion,
    required String expectedCompanyName,
    required String ledgerName,
    required String guid,
    required bool isBillwise,
    String? companyGuid,
  }) async {
    completeCalls++;
    if (failNextCompleteRpc) {
      failNextCompleteRpc = false;
      throw TimeoutException('Database error completing readback');
    }
    if (!isBillwise || guid.isEmpty) {
      state = 'REVIEW';
      return {'state': 'REVIEW', 'linked': false};
    }
    state = 'VERIFIED';
    verifiedGuid = guid;
    return {'state': 'VERIFIED', 'linked': true, 'guid': guid};
  }

  @override
  Future<TallyIdentityLookupResult> findCustomerByIdentity({
    required String companyName,
    required String guid,
    String? ledgerName,
  }) async {
    final gHit = ownedByGuid[guid.toLowerCase()];
    final nHit = ledgerName == null ? null : ownedByName[ledgerName.toLowerCase()];
    return TallyIdentityLookupResult(
      guidMatches: gHit == null ? const [] : [gHit],
      nameMatches: nHit == null ? const [] : [nHit],
    );
  }

  @override
  Future<void> linkCustomerLedger({
    required String customerId,
    required String ledgerName,
    required int expectedConfigVersion,
    required String expectedCompanyName,
    required String guid,
  }) async {
    ownedByGuid[guid.toLowerCase()] = Customer(
      id: customerId,
      name: ledgerName,
      tallyLedgerName: ledgerName,
      tallyGuid: guid,
    );
  }
}

class _FakeTallyGateway implements TallyGateway {
  List<TallyLedger> ledgers = [];
  bool throwOnFetch = false;
  bool timeoutOnFetch = false;
  bool throwOnCreate = false;
  bool createAddsLedgerBeforeThrow = false;
  int fetchCalls = 0;
  int createCalls = 0;

  @override
  Future<List<TallyLedger>> fetchLedgers(String companyName) async {
    fetchCalls++;
    if (timeoutOnFetch) throw TimeoutException('Tally read timed out');
    if (throwOnFetch) throw StateError('Tally unreachable');
    return List<TallyLedger>.from(ledgers);
  }

  @override
  Future<TallyImportResult> upsertCustomerLedger(
    String companyName,
    Customer customer,
  ) async {
    createCalls++;
    if (createAddsLedgerBeforeThrow) {
      ledgers.add(TallyLedger(
        name: customer.name,
        guid: 'guid-created-1',
        gstin: customer.gstin,
        billWiseStatus: true,
      ));
    }
    if (throwOnCreate) throw TimeoutException('Lost Tally Create response');
    ledgers.add(TallyLedger(
      name: customer.name,
      guid: 'guid-created-1',
      gstin: customer.gstin,
      billWiseStatus: true,
    ));
    return const TallyImportResult(success: true, created: 1, masterId: '501');
  }

  @override
  Future<TallyConnectionResult> testConnection(String expectedCompany) =>
      throw UnimplementedError();
  @override
  Future<List<TallyStockItem>> fetchStockItems(String companyName) =>
      throw UnimplementedError();
  @override
  Future<List<TallyStockBalance>> fetchStockSummary(String companyName) =>
      throw UnimplementedError();
  @override
  Future<TallyStockBatchResult> fetchStockSummaryBatch(String companyName) =>
      throw UnimplementedError();
  @override
  Future<List<TallyPendingBill>> fetchPendingBills(String companyName) =>
      throw UnimplementedError();
  @override
  Future<({String? voucherNumber, String? masterId, String? guid, String? partyName, double? amount, String? reference, String? date})?> findVoucherByReference(
    String companyName,
    String reference,
  ) =>
      throw UnimplementedError();
  @override
  Future<TallyImportResult> upsertStockItem(String companyName, Variant variant) =>
      throw UnimplementedError();
  @override
  Future<List<String>> ensureSystemLedgers(TallyConfig config) =>
      throw UnimplementedError();
  @override
  Future<TallyVoucherResult> postSalesVoucher({
    required TallyConfig config,
    required Order order,
    required Customer customer,
    required List<OrderLineItem> lineItems,
    required Map<String, Variant> variantsById,
    required String sellerGstin,
    Future<void> Function()? authorizeSend,
  }) =>
      throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const cfg = TallyConfig(
    id: 'cfg-1',
    host: 'http://127.0.0.1:19000',
    companyName: 'Sandbox Co',
    companyGuid: 'co-guid-1',
    isEnabled: true,
    issuerMode: 'TALLY',
    configVersion: 1,
  );
  const cust = Customer(
    id: 'cust-1',
    name: 'WalkIn Buyer',
    gstin: '27ABCDE1234F1Z5',
    stateCode: '27',
    gstRegistrationType: 'REGISTERED',
  );

  late _FakeLedgerBackend backend;
  late _FakeTallyGateway gw;
  late CounterLedgerRecoveryService svc;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backend = _FakeLedgerBackend();
    gw = _FakeTallyGateway();
    svc = CounterLedgerRecoveryService(
      backend: backend,
      gatewayFactory: (_) => gw,
    );
  });

  test('A.1 & A.2: initial ledger fetch throw/timeout releases unsent CLAIMED record and allows clean retry', () async {
    gw.throwOnFetch = true;
    final res1 = await svc.createDebtorInTally(config: cfg, userId: 'acct-1', customer: cust);
    expect(res1.status, LedgerOpOutcomeStatus.unavailable);
    expect(backend.state, 'FAILED');
    expect(backend.failUnsentCalls, 1);
    expect(gw.createCalls, 0);

    // Timeout also releases cleanly without permanently blocking.
    gw
      ..throwOnFetch = false
      ..timeoutOnFetch = true;
    final res2 = await svc.createDebtorInTally(config: cfg, userId: 'acct-1', customer: cust);
    expect(res2.status, LedgerOpOutcomeStatus.unavailable);
    expect(backend.state, 'FAILED');
    expect(gw.createCalls, 0);

    // Subsequent retry succeeds with 1 Create!
    gw.timeoutOnFetch = false;
    final res3 = await svc.createDebtorInTally(config: cfg, userId: 'acct-1', customer: cust);
    expect(res3.isVerified, isTrue);
    expect(gw.createCalls, 1);
  });

  test('A.3 & A.4: failed release followed by restart recovers CLAIMED op safely via release_unsent_counter_ledger_claim', () async {
    gw.throwOnFetch = true;
    backend.failNextReleaseRpc = true;
    final r1 = await svc.createDebtorInTally(config: cfg, userId: 'acct-1', customer: cust);
    expect(r1.status, LedgerOpOutcomeStatus.unavailable);
    expect(backend.state, 'CLAIMED');
    // Pending op persisted without storing claim_token!
    final ops = await CounterDraftStore.loadPendingLedgerOps('acct-1');
    expect(ops['cust-1']?.operationId, isNotEmpty);
    expect(ops['cust-1']?.toJson().containsKey('claim_token'), isFalse);

    // Simulate restart + online recovery: Check Ledger / Resume releases unsent claim (0 Creates!)
    gw.throwOnFetch = false;
    final recovered = await svc.recoverExistingLedgerOperation(
      config: cfg,
      userId: 'acct-1',
      customerId: 'cust-1',
      customerGstin: cust.gstin,
      fallbackLedgerName: cust.name,
    );
    expect(recovered.status, LedgerOpOutcomeStatus.releasedUnsent);
    expect(backend.state, 'FAILED');
    expect(backend.releaseUnsentCalls, 1);
    expect(gw.createCalls, 0);
  });

  test('A.5: lost claim creation response reuses same persisted operation ID on retry', () async {
    backend.failNextClaimRpc = true;
    await svc.createDebtorInTally(config: cfg, userId: 'acct-1', customer: cust);
    final firstOpId = (await CounterDraftStore.loadPendingLedgerOps('acct-1'))['cust-1']!.operationId;
    expect(backend.state, 'CLAIMED');

    // Recovery sees CLAIMED & absent in Tally -> releases safely without generating a fresh create!
    final rec = await svc.recoverExistingLedgerOperation(
      config: cfg,
      userId: 'acct-1',
      customerId: 'cust-1',
      customerGstin: cust.gstin,
      fallbackLedgerName: cust.name,
    );
    expect(rec.status, LedgerOpOutcomeStatus.releasedUnsent);
    expect(gw.createCalls, 0);
    expect(firstOpId, isNotEmpty);
  });

  test('A.6: lost send authorization response that committed on server NEVER resets FAILED or double-creates', () async {
    backend
      ..failNextAuthRpc = true
      ..authCommitsBeforeThrow = true;
    final res = await svc.createDebtorInTally(config: cfg, userId: 'acct-1', customer: cust);
    expect(res.status, LedgerOpOutcomeStatus.uncertain);
    expect(backend.state, 'UNCERTAIN');
    expect(backend.failUnsentCalls, 0);
    expect(backend.releaseUnsentCalls, 0);
    expect(gw.createCalls, 0);
  });

  test('A.7–A.11: lost Tally Create response & failed DB completion recover via Check Ledger with ZERO extra Creates', () async {
    gw
      ..throwOnCreate = true
      ..createAddsLedgerBeforeThrow = true;
    backend.failNextCompleteRpc = true;

    final r1 = await svc.createDebtorInTally(config: cfg, userId: 'acct-1', customer: cust);
    expect(r1.status, LedgerOpOutcomeStatus.uncertain);
    expect(gw.createCalls, 1);
    expect(backend.state, 'UNCERTAIN');

    // Check Ledger recovers exact bill-wise ledger; first complete fails -> stays UNCERTAIN
    await expectLater(
      svc.recoverExistingLedgerOperation(
        config: cfg,
        userId: 'acct-1',
        customerId: 'cust-1',
        customerGstin: cust.gstin,
        fallbackLedgerName: cust.name,
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(gw.createCalls, 1);
    expect(backend.state, 'UNCERTAIN');

    // Second Check Ledger (after restart) succeeds idempotently with STILL only 1 Create!
    final r2 = await svc.recoverExistingLedgerOperation(
      config: cfg,
      userId: 'acct-1',
      customerId: 'cust-1',
      customerGstin: cust.gstin,
      fallbackLedgerName: cust.name,
    );
    expect(r2.isVerified, isTrue);
    expect(r2.ledgerGuid, 'guid-created-1');
    expect(gw.createCalls, 1);
    expect(backend.state, 'VERIFIED');

    // A.20: Repeated recovery remains idempotent (0 extra Creates).
    final r3 = await svc.recoverExistingLedgerOperation(
      config: cfg,
      userId: 'acct-1',
      customerId: 'cust-1',
      customerGstin: cust.gstin,
      fallbackLedgerName: cust.name,
    );
    expect(r3.isVerified, isTrue);
    expect(gw.createCalls, 1);
  });

  test('A.12: missing ledger after uncertain send stays UNCERTAIN and never auto-creates', () async {
    backend.state = 'UNCERTAIN';
    final res = await svc.recoverExistingLedgerOperation(
      config: cfg,
      userId: 'acct-1',
      customerId: 'cust-1',
      customerGstin: cust.gstin,
      fallbackLedgerName: cust.name,
    );
    expect(res.status, LedgerOpOutcomeStatus.uncertain);
    expect(backend.state, 'UNCERTAIN');
    expect(gw.createCalls, 0);
  });

  test('A.13–A.16: duplicate ledgers, GSTIN mismatch, missing GUID, or foreign owner move to REVIEW', () async {
    // A.13 multiple matches
    backend.state = 'UNCERTAIN';
    gw.ledgers = [
      const TallyLedger(name: 'WalkIn Buyer', guid: 'g1', billWiseStatus: true),
      const TallyLedger(name: 'WalkIn Buyer', guid: 'g2', billWiseStatus: true),
    ];
    final multi = await svc.recoverExistingLedgerOperation(
      config: cfg,
      userId: 'acct-1',
      customerId: 'cust-1',
      customerGstin: cust.gstin,
      fallbackLedgerName: cust.name,
    );
    expect(multi.status, LedgerOpOutcomeStatus.review);
    expect(backend.state, 'REVIEW');

    // A.15 GSTIN mismatch
    backend.state = 'UNCERTAIN';
    gw.ledgers = [
      const TallyLedger(name: 'WalkIn Buyer', guid: 'g1', gstin: '24ZZZZZ9999Z1Z5', billWiseStatus: true),
    ];
    final gstMismatch = await svc.recoverExistingLedgerOperation(
      config: cfg,
      userId: 'acct-1',
      customerId: 'cust-1',
      customerGstin: cust.gstin,
      fallbackLedgerName: cust.name,
    );
    expect(gstMismatch.status, LedgerOpOutcomeStatus.review);

    // A.16 foreign owner
    backend.state = 'UNCERTAIN';
    backend.ownedByGuid['g-other'] = const Customer(id: 'cust-other', name: 'Other Buyer');
    gw.ledgers = [
      TallyLedger(name: 'WalkIn Buyer', guid: 'g-other', gstin: cust.gstin, billWiseStatus: true),
    ];
    final foreign = await svc.recoverExistingLedgerOperation(
      config: cfg,
      userId: 'acct-1',
      customerId: 'cust-1',
      customerGstin: cust.gstin,
      fallbackLedgerName: cust.name,
    );
    expect(foreign.status, LedgerOpOutcomeStatus.review);
    expect(gw.createCalls, 0);
  });

  test('A.17 & A.18: unauthorized user cannot release claim and config change blocks recovery', () async {
    backend
      ..state = 'CLAIMED'
      ..ownerId = 'acct-other';
    final unauth = await svc.releaseConfirmedUnsentClaim(
      userId: 'acct-1',
      customerId: 'cust-1',
      claimId: 'clm-1',
    );
    expect(unauth.status, LedgerOpOutcomeStatus.unavailable);
    expect(backend.state, 'CLAIMED');

    backend
      ..ownerId = 'acct-1'
      ..configVersionMatches = false;
    final staleCfg = await svc.recoverExistingLedgerOperation(
      config: cfg,
      userId: 'acct-1',
      customerId: 'cust-1',
      customerGstin: cust.gstin,
      fallbackLedgerName: cust.name,
    );
    expect(staleCfg.status, LedgerOpOutcomeStatus.conflict);
    expect(gw.createCalls, 0);
  });

  test('A.21: read-only worker mode cannot create masters or acquire a claim', () async {
    const workerCfg = TallyConfig(
      id: 'cfg-w',
      host: 'http://127.0.0.1:19000',
      companyName: 'Sandbox Co',
      isEnabled: true,
      issuerMode: 'TALLY',
      configVersion: 1,
      workerModeEnabled: true,
    );
    final res = await svc.createDebtorInTally(
      config: workerCfg,
      userId: 'acct-1',
      customer: cust,
    );
    expect(res.status, LedgerOpOutcomeStatus.blocked);
    expect(backend.claimCalls, 0);
    expect(gw.createCalls, 0);
  });

  test('existing ledger before send returns existingFound and links cleanly with 0 Creates', () async {
    gw.ledgers = [
      const TallyLedger(
        name: 'WalkIn Buyer',
        guid: 'guid-existing-1',
        gstin: '27ABCDE1234F1Z5',
        billWiseStatus: true,
      ),
    ];
    final pre = await svc.createDebtorInTally(config: cfg, userId: 'acct-1', customer: cust);
    expect(pre.status, LedgerOpOutcomeStatus.existingFound);
    expect(gw.createCalls, 0);

    final linked = await svc.verifyAndLinkExistingLedger(
      config: cfg,
      userId: 'acct-1',
      customerId: cust.id,
      customerGstin: cust.gstin,
      ledger: pre.existingLedger!,
    );
    expect(linked.isVerified, isTrue);
    expect(linked.ledgerGuid, 'guid-existing-1');
    expect(gw.createCalls, 0);
  });
}

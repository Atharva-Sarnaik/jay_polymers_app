import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jay_polymers_app/core/supabase/counter_commands.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/core/tally/tally_gateway.dart';
import 'package:jay_polymers_app/features/accountant/providers/counter_draft_store.dart';
import 'package:jay_polymers_app/features/accountant/providers/counter_ledger_recovery.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _OwnershipBackend implements CounterLedgerBackend {
  final Map<String, Customer> byGuid = {};
  final Map<String, Customer> byName = {};
  bool throwLookup = false;

  @override
  Future<TallyIdentityLookupResult> findCustomerByIdentity({
    required String companyName,
    required String guid,
    String? ledgerName,
  }) async {
    if (throwLookup) throw StateError('Server ownership lookup unavailable');
    final gHit = byGuid[guid.toLowerCase()];
    final nHit = ledgerName == null ? null : byName[ledgerName.toLowerCase()];
    return TallyIdentityLookupResult(
      guidMatches: gHit == null ? const [] : [gHit],
      nameMatches: nHit == null ? const [] : [nHit],
    );
  }

  @override
  Future<String> authorizeSend({required String claimId, required String claimToken, required int expectedConfigVersion, required String expectedCompanyName}) =>
      throw UnimplementedError();
  @override
  Future<Map<String, dynamic>> claimCreate({required String customerId, required String operationId, required String ledgerName, required int expectedConfigVersion, required String expectedCompanyName}) =>
      throw UnimplementedError();
  @override
  Future<Map<String, dynamic>> completeFromReadback({required String claimId, required int expectedConfigVersion, required String expectedCompanyName, required String ledgerName, required String guid, required bool isBillwise, String? companyGuid}) =>
      throw UnimplementedError();
  @override
  Future<String> failUnsent({required String claimId, required String claimToken, String? detail}) =>
      throw UnimplementedError();
  @override
  Future<Map<String, dynamic>?> getActiveClaim({required String customerId, String? expectedCompanyName}) =>
      throw UnimplementedError();
  @override
  Future<void> linkCustomerLedger({required String customerId, required String ledgerName, required int expectedConfigVersion, required String expectedCompanyName, required String guid}) =>
      throw UnimplementedError();
  @override
  Future<String> markReview({required String claimId, String? detail}) =>
      throw UnimplementedError();
  @override
  Future<String> markUncertain({required String claimId, String? detail}) =>
      throw UnimplementedError();
  @override
  Future<String> releaseUnsentClaim({required String claimId, String? detail}) =>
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

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('Direct TallyClient.fetchLedgers distinguishes Yes, No, and missing ISBILLWISEON', () async {
    final client = MockClient((req) async {
      if (req.body.contains('<ID>OpenCompanies</ID>')) {
        return http.Response(
          '<ENVELOPE><HEADER><STATUS>1</STATUS></HEADER><BODY><DATA><COLLECTION>'
          '<COMPANY NAME="Sandbox Co"><NAME>Sandbox Co</NAME><GUID>co-guid-1</GUID></COMPANY>'
          '</COLLECTION></DATA></BODY></ENVELOPE>',
          200,
        );
      }
      return http.Response(
        '<ENVELOPE><HEADER><STATUS>1</STATUS></HEADER><BODY><DATA><COLLECTION>'
        '<LEDGER NAME="BW Yes"><NAME>BW Yes</NAME><GUID>g1</GUID><ISBILLWISEON>Yes</ISBILLWISEON></LEDGER>'
        '<LEDGER NAME="BW No"><NAME>BW No</NAME><GUID>g2</GUID><ISBILLWISEON>No</ISBILLWISEON></LEDGER>'
        '<LEDGER NAME="BW Missing"><NAME>BW Missing</NAME><GUID>g3</GUID></LEDGER>'
        '</COLLECTION></DATA></BODY></ENVELOPE>',
        200,
      );
    });

    final ledgers = await http.runWithClient(
      () => TallyClient.fetchLedgers(
        cfg.host,
        cfg.companyName,
        expectedCompanyGuid: cfg.companyGuid,
      ),
      () => client,
    );

    expect(ledgers[0].billWise, isTrue);
    expect(ledgers[0].billWiseStatus, isTrue);
    expect(ledgers[1].billWise, isFalse);
    expect(ledgers[1].isBillWiseExplicitlyDisabled, isTrue);
    expect(ledgers[2].billWise, isFalse);
    expect(ledgers[2].isBillWiseUnknown, isTrue);
  });

  test('WorkerTallyGateway preserves bill_wise bool and leaves missing as null (never defaults true)', () async {
    final gw = WorkerTallyGateway(
      config: const TallyConfig(
        id: 'cfg-w',
        host: 'http://127.0.0.1:19000',
        companyName: 'Sandbox Co',
        isEnabled: true,
        issuerMode: 'TALLY',
        configVersion: 1,
        workerModeEnabled: true,
      ),
      pollInterval: const Duration(milliseconds: 1),
      enqueueFn: ({required environment, required companyName, required companyGuid, required jobType, required payload}) async => 'job-1',
      pollFn: (_) async => {
        'id': 'job-1',
        'status': 'COMPLETED',
        'result': {
          'ledgers': [
            {'name': 'Worker Yes', 'guid': 'gw1', 'bill_wise': true},
            {'name': 'Worker No', 'guid': 'gw2', 'bill_wise': false},
            {'name': 'Legacy Worker', 'guid': 'gw3'},
          ],
        },
      },
    );

    final rows = await gw.fetchLedgers('Sandbox Co');
    expect(rows[0].billWise, isTrue);
    expect(rows[1].isBillWiseExplicitlyDisabled, isTrue);
    expect(rows[2].isBillWiseUnknown, isTrue);
    expect(rows[2].billWise, isFalse);
  });

  test('verifyLedgerBillWiseEligibility accepts verified ON and blocks OFF, unknown, changed GUID, duplicates, and unreachable', () async {
    final backend = _OwnershipBackend();
    var mockLedgers = <TallyLedger>[];
    var throwRead = false;
    final gw = WorkerTallyGateway(
      config: cfg,
      pollInterval: const Duration(milliseconds: 1),
      enqueueFn: ({required environment, required companyName, required companyGuid, required jobType, required payload}) async => 'j1',
      pollFn: (_) async {
        if (throwRead) throw StateError('offline');
        return {
          'status': 'COMPLETED',
          'result': {
            'ledgers': [
              for (final l in mockLedgers)
                {
                  'name': l.name,
                  'guid': l.guid,
                  'gstin': l.gstin,
                  if (l.billWiseStatus != null) 'bill_wise': l.billWiseStatus,
                },
            ],
          },
        };
      },
    );
    final svc = CounterLedgerRecoveryService(
      backend: backend,
      gatewayFactory: (_) => gw,
    );

    // 52: Confirmed bill-wise debtor with authoritative ownership accepted
    backend.byGuid['g1'] = const Customer(
      id: 'c1',
      name: 'Dealer A',
      tallyLedgerName: 'Dealer A',
      tallyGuid: 'g1',
      isActive: true,
    );
    mockLedgers = [const TallyLedger(name: 'Dealer A', guid: 'g1', gstin: '27ABCDE1234F1Z5', billWiseStatus: true)];
    final ok = await svc.verifyLedgerBillWiseEligibility(
      config: cfg,
      customerId: 'c1',
      customerGstin: '27ABCDE1234F1Z5',
      expectedLedgerName: 'Dealer A',
      expectedGuid: 'g1',
    );
    expect(ok.eligible, isTrue);

    // Fix #2: Same name and different GUIDs (ambiguous Tally ledger) REJECTED!
    mockLedgers = [
      const TallyLedger(name: 'Dealer A', guid: 'g1', gstin: '27ABCDE1234F1Z5', billWiseStatus: true),
      const TallyLedger(name: 'Dealer A', guid: 'g2', billWiseStatus: true),
    ];
    final sameNameDiffGuid = await svc.verifyLedgerBillWiseEligibility(
      config: cfg,
      customerId: 'c1',
      customerGstin: null,
      expectedLedgerName: 'Dealer A',
      expectedGuid: 'g1',
    );
    expect(sameNameDiffGuid.eligible, isFalse);
    expect(sameNameDiffGuid.message, contains('Multiple Tally ledgers match this customer name'));

    // Fix #2: Duplicate normalized whitespace/case names REJECTED!
    mockLedgers = [
      const TallyLedger(name: 'Dealer A', guid: 'g1', billWiseStatus: true),
      const TallyLedger(name: '  dealer   a ', guid: 'g9', billWiseStatus: true),
    ];
    final normDup = await svc.verifyLedgerBillWiseEligibility(
      config: cfg,
      customerId: 'c1',
      customerGstin: null,
      expectedLedgerName: 'Dealer A',
      expectedGuid: 'g1',
    );
    expect(normDup.eligible, isFalse);

    // Fix #2: Missing authoritative ownership REJECTED!
    backend.byGuid.clear();
    mockLedgers = [const TallyLedger(name: 'Dealer A', guid: 'g1', billWiseStatus: true)];
    final missingOwner = await svc.verifyLedgerBillWiseEligibility(
      config: cfg,
      customerId: 'c1',
      customerGstin: null,
      expectedLedgerName: 'Dealer A',
      expectedGuid: 'g1',
    );
    expect(missingOwner.eligible, isFalse);
    expect(missingOwner.message, contains('Ownership'));

    // Fix #2: Inactive/archived owner REJECTED!
    backend.byGuid['g1'] = const Customer(
      id: 'c1',
      name: 'Dealer A',
      tallyLedgerName: 'Dealer A',
      tallyGuid: 'g1',
      isActive: false,
    );
    final inactiveOwner = await svc.verifyLedgerBillWiseEligibility(
      config: cfg,
      customerId: 'c1',
      customerGstin: null,
      expectedLedgerName: 'Dealer A',
      expectedGuid: 'g1',
    );
    expect(inactiveOwner.eligible, isFalse);

    // Fix #2: Conflicting foreign name owner REJECTED!
    backend.byGuid['g1'] = const Customer(
      id: 'c1',
      name: 'Dealer A',
      tallyLedgerName: 'Dealer A',
      tallyGuid: 'g1',
      isActive: true,
    );
    backend.byName['dealer a'] = const Customer(id: 'c-other', name: 'Other Dealer');
    final nameConflict = await svc.verifyLedgerBillWiseEligibility(
      config: cfg,
      customerId: 'c1',
      customerGstin: null,
      expectedLedgerName: 'Dealer A',
      expectedGuid: 'g1',
    );
    expect(nameConflict.eligible, isFalse);
    backend.byName.clear();

    // Fix #2: Ownership lookup unavailable REJECTED!
    backend.throwLookup = true;
    final lookupDown = await svc.verifyLedgerBillWiseEligibility(
      config: cfg,
      customerId: 'c1',
      customerGstin: null,
      expectedLedgerName: 'Dealer A',
      expectedGuid: 'g1',
    );
    expect(lookupDown.eligible, isFalse);
    backend.throwLookup = false;

    // 53 & 55: Explicitly disabled bill-wise blocked
    mockLedgers = [const TallyLedger(name: 'Dealer A', guid: 'g1', billWiseStatus: false)];
    final off = await svc.verifyLedgerBillWiseEligibility(
      config: cfg,
      customerId: 'c1',
      customerGstin: null,
      expectedLedgerName: 'Dealer A',
      expectedGuid: 'g1',
    );
    expect(off.eligible, isFalse);
    expect(off.message, contains('OFF'));

    // 54 & 60: Missing bill-wise evidence (legacy worker) blocked
    mockLedgers = [const TallyLedger(name: 'Dealer A', guid: 'g1')];
    final unk = await svc.verifyLedgerBillWiseEligibility(
      config: cfg,
      customerId: 'c1',
      customerGstin: null,
      expectedLedgerName: 'Dealer A',
      expectedGuid: 'g1',
    );
    expect(unk.eligible, isFalse);
    expect(unk.message, contains('unavailable'));

    // 56: Changed GUID blocked
    mockLedgers = [const TallyLedger(name: 'Dealer A', guid: 'g-NEW', billWiseStatus: true)];
    final changed = await svc.verifyLedgerBillWiseEligibility(
      config: cfg,
      customerId: 'c1',
      customerGstin: null,
      expectedLedgerName: 'Dealer A',
      expectedGuid: 'g1',
    );
    expect(changed.eligible, isFalse);
    expect(changed.message, contains('GUID changed'));

    // 57: Multiple matching ledgers blocked
    mockLedgers = [
      const TallyLedger(name: 'Dealer A', guid: 'g1', billWiseStatus: true),
      const TallyLedger(name: 'Dealer A', guid: 'g1', billWiseStatus: true),
    ];
    final dup = await svc.verifyLedgerBillWiseEligibility(
      config: cfg,
      customerId: 'c1',
      customerGstin: null,
      expectedLedgerName: 'Dealer A',
      expectedGuid: 'g1',
    );
    expect(dup.eligible, isFalse);
    expect(dup.message, contains('multiple'));

    // 58: Tally unreachable blocked
    throwRead = true;
    final down = await svc.verifyLedgerBillWiseEligibility(
      config: cfg,
      customerId: 'c1',
      customerGstin: null,
      expectedLedgerName: 'Dealer A',
      expectedGuid: 'g1',
    );
    expect(down.eligible, isFalse);
  });

  test('resolveLedgerAction maps every state to distinct action & label', () {
    final draft = CounterDraft.create(ownerUserId: 'u1').withCustomer(id: 'c1', name: 'Buyer');
    expect(resolveLedgerAction(isTallyMode: true, config: cfg, draft: draft, activeClaim: null).kind,
        LedgerActionKind.create);
    expect(resolveLedgerAction(isTallyMode: true, config: cfg, draft: draft, activeClaim: {'state': 'UNCERTAIN'}).kind,
        LedgerActionKind.checkLedger);
    expect(resolveLedgerAction(isTallyMode: true, config: cfg, draft: draft, activeClaim: {'state': 'SEND_AUTHORIZED'}).kind,
        LedgerActionKind.checkLedger);
    expect(resolveLedgerAction(isTallyMode: true, config: cfg, draft: draft, activeClaim: {'state': 'CLAIMED'}).kind,
        LedgerActionKind.resumeVerification);
    expect(resolveLedgerAction(isTallyMode: true, config: cfg, draft: draft, activeClaim: {'state': 'REVIEW'}).kind,
        LedgerActionKind.reviewConflict);
    expect(
      resolveLedgerAction(
        isTallyMode: true,
        config: const TallyConfig(id: 'w', host: 'http://127.0.0.1:19000', companyName: 'Sandbox Co', workerModeEnabled: true, isEnabled: true, issuerMode: 'TALLY'),
        draft: draft,
        activeClaim: null,
      ).kind,
      LedgerActionKind.blocked,
    );
    expect(
      resolveLedgerAction(
        isTallyMode: true,
        config: cfg,
        draft: draft.withCustomer(id: 'c1', name: 'Buyer', tallyLedger: 'Buyer', tallyGuid: 'g1'),
        activeClaim: null,
      ).kind,
      LedgerActionKind.verified,
    );
  });
}

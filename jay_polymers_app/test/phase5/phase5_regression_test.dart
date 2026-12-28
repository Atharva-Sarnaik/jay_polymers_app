import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xml/xml.dart';

import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/core/tally/tally_gateway.dart';
import 'package:jay_polymers_app/core/tally/tally_master_matcher.dart';
import 'package:jay_polymers_app/core/tally/tally_stock_observations.dart';
import 'package:jay_polymers_app/features/admin/screens/tally_sync_screen.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import '../../tool/tally_worker/worker_main.dart';

void main() {
  test('T05: Balanced voucher validator enforces paise balance, both round-off directions, and required ledgers', () {
    const cfg = TallyConfig(
      id: 'cfg',
      host: 'http://127.0.0.1:19000',
      companyName: 'Sandbox Co',
      salesLedgerName: 'Sales GST',
      cgstLedgerName: 'CGST',
      sgstLedgerName: 'SGST',
      igstLedgerName: 'IGST',
      roundOffLedgerName: 'Round Off',
      isEnabled: true,
      issuerMode: 'TALLY',
    );
    const cfgNoRo = TallyConfig(
      id: 'cfg',
      host: 'http://127.0.0.1:19000',
      companyName: 'Sandbox Co',
      salesLedgerName: 'Sales GST',
      cgstLedgerName: 'CGST',
      sgstLedgerName: 'SGST',
      igstLedgerName: 'IGST',
      roundOffLedgerName: '',
      isEnabled: true,
      issuerMode: 'TALLY',
    );

    // Exact ₹119.18 without round-off
    expect(
      TallyClient.validateBalancedVoucherEntries(
        config: cfgNoRo,
        isInterState: false,
        partyPaise: 11918,
        taxablePaise: 10100,
        cgstPaise: 909,
        sgstPaise: 909,
        igstPaise: 0,
        roundOffPaise: 0,
      ),
      isNull,
    );
    // Rounded down ₹119.00 with -₹0.18 Round Off ledger
    expect(
      TallyClient.validateBalancedVoucherEntries(
        config: cfg,
        isInterState: false,
        partyPaise: 11900,
        taxablePaise: 10100,
        cgstPaise: 909,
        sgstPaise: 909,
        igstPaise: 0,
        roundOffPaise: -18,
      ),
      isNull,
    );
    // Rounded up ₹120.00 with +₹0.35 Round Off
    expect(
      TallyClient.validateBalancedVoucherEntries(
        config: cfg,
        isInterState: false,
        partyPaise: 12000,
        taxablePaise: 10135,
        cgstPaise: 915,
        sgstPaise: 915,
        igstPaise: 0,
        roundOffPaise: 35,
      ),
      isNull,
    );
    // Blank Round Off ledger with non-zero adjustment MUST block
    expect(
      TallyClient.validateBalancedVoucherEntries(
        config: cfgNoRo,
        isInterState: false,
        partyPaise: 11900,
        taxablePaise: 10100,
        cgstPaise: 909,
        sgstPaise: 909,
        igstPaise: 0,
        roundOffPaise: -18,
      ),
      contains('Round Off'),
    );
    // Unbalanced Diagnostic 3 (no -18 adjustment) MUST block
    expect(
      TallyClient.validateBalancedVoucherEntries(
        config: cfg,
        isInterState: false,
        partyPaise: 11900,
        taxablePaise: 10100,
        cgstPaise: 909,
        sgstPaise: 909,
        igstPaise: 0,
        roundOffPaise: 0,
      ),
      contains('Unbalanced'),
    );
  });

  test('T07: TallyMasterMatcher blocks duplicate names, conflicting GSTINs, and cross-brand variants, while honoring GUID renames', () {
    const cust = Customer(
      id: 'c1',
      name: 'Jay Traders',
      gstin: '27ABCDE1234F1Z5',
    );
    final conflict = TallyMasterMatcher.matchCustomer(
      customer: cust,
      ledgers: const [TallyLedger(name: 'Jay Traders', guid: 'g1', gstin: '24ZZZZZ9999Z1Z1')],
    );
    expect(conflict.isAutoLinkSafe, isFalse);
    expect(conflict.confidence, MatchConfidence.conflict);

    final dup = TallyMasterMatcher.matchCustomer(
      customer: cust,
      ledgers: const [
        TallyLedger(name: 'Jay Traders', guid: 'g1', gstin: '27ABCDE1234F1Z5'),
        TallyLedger(name: 'Jay Traders', guid: 'g2', gstin: '27ABCDE1234F1Z5'),
      ],
    );
    expect(dup.isAutoLinkSafe, isFalse);
    expect(dup.confidence, MatchConfidence.ambiguous);

    const renamedCust = Customer(
      id: 'c2',
      name: 'Old Name',
      tallyGuid: 'g-stable',
    );
    final renamedMatch = TallyMasterMatcher.matchCustomer(
      customer: renamedCust,
      ledgers: const [TallyLedger(name: 'New Renamed Ledger', guid: 'g-stable')],
    );
    expect(renamedMatch.isAutoLinkSafe, isTrue);
    expect(renamedMatch.confidence, MatchConfidence.exactGuid);

    final v = Variant(id: 'v1', seriesId: 's1', name: 'Elbow 1', mrp: 10, tallyUnit: 'Nos', createdAt: DateTime(2026));
    expect(
      TallyMasterMatcher.matchVariant(variant: v, items: const [TallyStockItem(name: 'Elbow 1', baseUnits: 'Nos')], localDuplicateNameCount: 2).isAutoLinkSafe,
      isFalse,
    );
    expect(
      TallyMasterMatcher.matchVariant(variant: v, items: const [TallyStockItem(name: 'Elbow 1', baseUnits: 'Box')], localDuplicateNameCount: 1).confidence,
      MatchConfidence.conflict,
    );
  });

  test('T08: StockObservation distinguishes zero, fraction, negative, malformed, missing, and unknown conversions', () {
    final zero = StockObservation.evaluate(companyName: 'Co', variantId: 'v', rawSourceQty: '0 Nos', sourceUnit: 'Nos', targetUnit: 'Nos');
    expect(zero.status, StockObservationStatus.zero);
    final frac = StockObservation.evaluate(companyName: 'Co', variantId: 'v', rawSourceQty: '22.75 Mtr', sourceUnit: 'Mtr', targetUnit: 'Mtr');
    expect(frac.status, StockObservationStatus.valid);
    expect(frac.convertedQty, 22.75);
    final neg = StockObservation.evaluate(companyName: 'Co', variantId: 'v', rawSourceQty: '-5.5 Nos', sourceUnit: 'Nos', targetUnit: 'Nos');
    expect(neg.status, StockObservationStatus.negative);
    expect(neg.convertedQty, -5.5);
    final bad = StockObservation.evaluate(companyName: 'Co', variantId: 'v', rawSourceQty: 'N/A', sourceUnit: 'Nos', targetUnit: 'Nos');
    expect(bad.status, StockObservationStatus.malformed);
    expect(bad.blocksPosting, isTrue);
    final miss = StockObservation.evaluate(companyName: 'Co', variantId: 'v', rawSourceQty: '', sourceUnit: 'Nos', targetUnit: 'Nos', lastVerifiedQty: 9.0);
    expect(miss.status, StockObservationStatus.missing);
    expect(miss.lastVerifiedQty, 9.0);
    final unkConv = StockObservation.evaluate(companyName: 'Co', variantId: 'v', rawSourceQty: '3 Box', sourceUnit: 'Box', targetUnit: 'Nos');
    expect(unkConv.status, StockObservationStatus.unknownConversion);
    expect(unkConv.blocksPosting, isTrue);
    final conv = StockObservation.evaluate(
      companyName: 'Co',
      variantId: 'v',
      rawSourceQty: '3 Box',
      sourceUnit: 'Box',
      targetUnit: 'Nos',
      conversions: const [UnitConversionRule(fromUnit: 'Box', toUnit: 'Nos', factor: 12)],
    );
    expect(conv.status, StockObservationStatus.valid);
    expect(conv.convertedQty, 36.0);
  });

  test('T09: Diagnostic 2 inverted — testConnection rejects missing, wrong, and ambiguous companies', () async {
    Future<TallyConnectionResult> run(String responseXml, String expected) {
      return http.runWithClient(
        () => TallyClient.testConnection('http://127.0.0.1:19000', expected),
        () => MockClient((req) async {
          XmlDocument.parse(req.body);
          return http.Response(responseXml, 200);
        }),
      );
    }

    final noCo = await run('<ENVELOPE><BODY><DATA/></BODY></ENVELOPE>', 'Sandbox Co');
    expect(noCo.connected, isFalse);
    expect(noCo.reachable, isTrue);

    final wrongCo = await run('<ENVELOPE><BODY><DATA><COMPANYNAME>Other Co</COMPANYNAME></DATA></BODY></ENVELOPE>', 'Sandbox Co');
    expect(wrongCo.connected, isFalse);
    expect(wrongCo.reachable, isTrue);

    final blankExpected = await run('<ENVELOPE><BODY><DATA><COMPANYNAME>Other Co</COMPANYNAME></DATA></BODY></ENVELOPE>', '');
    expect(blankExpected.connected, isFalse);

    final dupCo = await run('<ENVELOPE><BODY><DATA><COMPANYNAME>Sandbox Co</COMPANYNAME><COMPANYNAME>sandbox co</COMPANYNAME></DATA></BODY></ENVELOPE>', 'Sandbox Co');
    expect(dupCo.connected, isFalse);

    final secondMatch = await run('<ENVELOPE><BODY><DATA><COMPANYNAME>Other Co</COMPANYNAME><COMPANYNAME>Sandbox Co</COMPANYNAME></DATA></BODY></ENVELOPE>', 'Sandbox Co');
    expect(secondMatch.connected, isTrue);
    expect(secondMatch.activeCompany, 'Sandbox Co');
  });

  test('T11: DirectTallyGateway blocks HTTP access when direct client mode is disabled', () async {
    const gw = DirectTallyGateway(host: 'http://127.0.0.1:19000', directDisabled: true);
    expect(() => gw.testConnection('Sandbox Co'), throwsA(isA<StateError>()));
    expect(() => gw.fetchLedgers('Sandbox Co'), throwsA(isA<StateError>()));
  });

  testWidgets('T12: showManualMappingDialog handles stale deleted entry, save without selection, and explicit unlink', (tester) async {
    ManualMappingResult<TallyLedger>? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                result = await showManualMappingDialog<TallyLedger>(
                  context: ctx,
                  title: 'Map Ledger',
                  fieldLabel: 'Tally Sundry Debtor',
                  currentName: 'Deleted Old Name',
                  options: const [TallyLedger(name: 'Renamed New Name', guid: 'g1')],
                  nameOf: (l) => l.name,
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('missing or renamed'), findsOneWidget);

    // Save without selection MUST NOT throw
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(result?.action, ManualMappingAction.cancel);

    // Explicit unlink
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unlink'));
    await tester.pumpAndSettle();
    expect(result?.action, ManualMappingAction.unlink);
  });

  test('T08: parseStockClosingBalance accepts valid grouping and rejects malformed/compound/conflicting units', () {
    expect(TallyClient.parseStockClosingBalance('1,234.50 Nos', baseUnits: 'Nos').qty, 1234.5);
    expect(TallyClient.parseStockClosingBalance('1,23,456.75 Nos', baseUnits: 'Nos').qty, 123456.75);
    expect(TallyClient.parseStockClosingBalance('0 Nos', baseUnits: 'Nos').qty, 0.0);
    expect(TallyClient.parseStockClosingBalance('-5.25 Nos', baseUnits: 'Nos').qty, -5.25);
    expect(TallyClient.parseStockClosingBalance('10 Pcs', baseUnits: 'Nos').qty, 10.0);
    expect(() => TallyClient.parseStockClosingBalance('12.3.4 Nos', baseUnits: 'Nos'), throwsA(isA<TallyValidationException>()));
    expect(() => TallyClient.parseStockClosingBalance('1,2,3 Nos', baseUnits: 'Nos'), throwsA(isA<TallyValidationException>()));
    expect(() => TallyClient.parseStockClosingBalance('3 Box', baseUnits: 'Nos'), throwsA(isA<TallyValidationException>()));
    expect(() => TallyClient.parseStockClosingBalance('3 Box 2 Nos', baseUnits: 'Nos'), throwsA(isA<TallyValidationException>()));
  });

  test('T11: TallyGateway.forConfig blocks all operations including payments and voucher lookup when disabled', () {
    const cfg = TallyConfig(
      id: 'cfg',
      host: 'http://127.0.0.1:19000',
      companyName: 'Sandbox Co',
      directClientTallyDisabled: true,
    );
    final gw = TallyGateway.forConfig(cfg);
    expect(() => gw.fetchPendingBills('Sandbox Co'), throwsA(isA<StateError>()));
    expect(() => gw.findVoucherByReference('Sandbox Co', 'ORD-1'), throwsA(isA<StateError>()));
    expect(() => gw.fetchStockSummary('Sandbox Co'), throwsA(isA<StateError>()));
  });

  test('T11 Worker: TallyWorkerRunner enforces read-only allowlist, company match, loopback, and log redaction', () async {
    expect(
      () => const TallyWorkerConfig(environment: 'local', companyName: 'Co', localTallyUrl: 'http://10.0.0.5:9000').validate(),
      throwsA(isA<StateError>()),
    );
    expect(
      () => const TallyWorkerConfig(environment: 'local', companyName: 'Co', localTallyUrl: 'http://127.0.0.1:9000', readOnly: false).validate(),
      throwsA(isA<StateError>()),
    );
    expect(
      TallyWorkerRunner.sanitizeLog('Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.abc'),
      isNot(contains('eyJhbGci')),
    );

    final backend = _FakeWorkerBackend([
      const WorkerJobClaim(jobId: 'j1', jobType: 'POST_SALES_VOUCHER', companyName: 'Sandbox Co', claimGeneration: 1),
      const WorkerJobClaim(jobId: 'j2', jobType: 'FETCH_LEDGERS', companyName: 'Other Co', claimGeneration: 1),
      const WorkerJobClaim(jobId: 'j3', jobType: 'FETCH_LEDGERS', companyName: 'Sandbox Co', claimGeneration: 2),
    ]);
    final logs = <String>[];
    final runner = TallyWorkerRunner(
      config: const TallyWorkerConfig(environment: 'local', companyName: 'Sandbox Co', localTallyUrl: 'http://127.0.0.1:9000'),
      backend: backend,
      executor: (claim) async => {'ledgers': 3},
      logger: logs.add,
    );

    expect(await runner.runOnce(), isTrue);
    expect(await runner.runOnce(), isTrue);
    expect(await runner.runOnce(), isTrue);
    expect(await runner.runOnce(), isFalse);
    expect(backend.failed['j1'], 'BLOCKED');
    expect(backend.failed['j2'], 'BLOCKED');
    expect(backend.completed['j3'], {'ledgers': 3});
  });
}

class _FakeWorkerBackend implements TallyWorkerBackend {
  final List<WorkerJobClaim> queue;
  final Map<String, Map<String, dynamic>> completed = {};
  final Map<String, String> failed = {};
  _FakeWorkerBackend(this.queue);

  @override
  Future<bool> heartbeat() async => true;

  @override
  Future<WorkerJobClaim?> claimNextJob({String? expectedCompanyGuid}) async =>
      queue.isEmpty ? null : queue.removeAt(0);

  @override
  Future<bool> renewLease({required String jobId, required int claimGeneration}) async => true;

  @override
  Future<bool> completeJob({required String jobId, required int claimGeneration, required Map<String, dynamic> result}) async {
    completed[jobId] = result;
    return true;
  }

  @override
  Future<bool> failJob({required String jobId, required int claimGeneration, required String error, required String finalStatus}) async {
    failed[jobId] = finalStatus;
    return true;
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/core/tally/tally_gateway.dart';
import 'package:jay_polymers_app/core/tally/tally_stock_observations.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  test('T11 Gateway 4-way routing matrix enforces server flags with zero silent fallback', () async {
    // 1. legacy direct
    const directCfg = TallyConfig(
      id: 'c1',
      host: 'http://127.0.0.1:19000',
      companyName: 'Test Co',
      workerModeEnabled: false,
      directClientTallyDisabled: false,
    );
    expect(TallyGateway.forConfig(directCfg), isA<DirectTallyGateway>());

    // 2. worker only (direct disabled)
    const workerOnlyCfg = TallyConfig(
      id: 'c2',
      host: 'http://127.0.0.1:19000',
      companyName: 'Test Co',
      workerModeEnabled: true,
      directClientTallyDisabled: true,
    );
    final gw2 = TallyGateway.forConfig(workerOnlyCfg);
    expect(gw2, isA<WorkerTallyGateway>());
    expect(() => gw2.upsertCustomerLedger('Test Co', const Customer(id: 'c', name: 'X')), throwsA(isA<StateError>()));
    expect(
      () => gw2.postSalesVoucher(
        config: workerOnlyCfg,
        order: Order(id: 'o', customerId: 'c', status: 'CHIT_CREATED', createdAt: DateTime(2026), updatedAt: DateTime(2026)),
        customer: const Customer(id: 'c', name: 'X'),
        lineItems: const [],
        variantsById: const {},
        sellerGstin: '27ABCDE1234F1Z5',
      ),
      throwsA(isA<StateError>()),
    );

    // 3. worker enabled + direct not disabled -> still routes to WorkerTallyGateway (no silent fallback)
    const hybridCfg = TallyConfig(
      id: 'c3',
      host: 'http://127.0.0.1:19000',
      companyName: 'Test Co',
      workerModeEnabled: true,
      directClientTallyDisabled: false,
    );
    expect(TallyGateway.forConfig(hybridCfg), isA<WorkerTallyGateway>());

    // 4. direct disabled + worker off -> BlockedTallyGateway (zero HTTP requests)
    const blockedCfg = TallyConfig(
      id: 'c4',
      host: 'http://127.0.0.1:19000',
      companyName: 'Test Co',
      workerModeEnabled: false,
      directClientTallyDisabled: true,
    );
    final gw4 = TallyGateway.forConfig(blockedCfg);
    expect(gw4, isA<BlockedTallyGateway>());
    expect(() => gw4.testConnection('Test Co'), throwsA(isA<StateError>()));
    expect(() => gw4.fetchLedgers('Test Co'), throwsA(isA<StateError>()));
    expect(() => gw4.fetchStockSummaryBatch('Test Co'), throwsA(isA<StateError>()));
    expect(() => gw4.fetchPendingBills('Test Co'), throwsA(isA<StateError>()));

    // copyWith preserves cutover flags
    final updated = workerOnlyCfg.copyWith(companyName: 'Renamed Co');
    expect(updated.workerModeEnabled, isTrue);
    expect(updated.directClientTallyDisabled, isTrue);
    expect(updated.companyName, 'Renamed Co');
  });

  test('T11 WorkerTallyGateway completes read-only job via enqueue/poll and never falls back to direct HTTP', () async {
    const cfg = TallyConfig(
      id: 'c',
      host: 'http://127.0.0.1:19000',
      companyName: 'Sandbox Co',
      companyGuid: 'guid-co-1',
      workerModeEnabled: true,
      directClientTallyDisabled: false,
    );
    final gw = WorkerTallyGateway(
      config: cfg,
      pollInterval: const Duration(milliseconds: 5),
      enqueueFn: ({required environment, required companyName, required companyGuid, required jobType, required payload}) async {
        expect(jobType, 'FETCH_LEDGERS');
        expect(companyGuid, 'guid-co-1');
        return 'job-123';
      },
      pollFn: (jobId) async => {
        'id': jobId,
        'status': 'COMPLETED',
        'result': {
          'ledgers': [
            {'name': 'Dealer A', 'guid': 'g-1', 'gstin': '27ABCDE1234F1Z5'},
          ],
        },
      },
    );
    final ledgers = await gw.fetchLedgers('Sandbox Co');
    expect(ledgers.single.name, 'Dealer A');
    expect(ledgers.single.guid, 'g-1');

    // Failing worker job MUST throw, never fall back to direct HTTP
    final failingGw = WorkerTallyGateway(
      config: cfg,
      pollInterval: const Duration(milliseconds: 5),
      enqueueFn: ({required environment, required companyName, required companyGuid, required jobType, required payload}) async => 'job-fail',
      pollFn: (_) async => {'id': 'job-fail', 'status': 'FAILED', 'last_error': 'Tally offline'},
    );
    expect(() => failingGw.fetchLedgers('Sandbox Co'), throwsA(isA<StateError>()));
  });

  test('T08 & N07/N08: mixed stock batch quarantines malformed & unitless rows while wrong-company envelope rejects whole batch', () async {
    final batch = await http.runWithClient(
      () => TallyClient.fetchStockSummaryBatch('http://127.0.0.1:19000', 'Test Co'),
      () => MockClient((_) async => http.Response(
            '<ENVELOPE><SVCURRENTCOMPANY>Test Co</SVCURRENTCOMPANY>'
            '<STOCKITEM NAME="Pipe A"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>37.25 Nos</CLOSINGBALANCE></STOCKITEM>'
            '<STOCKITEM NAME="Pipe B"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>12.3.4 Nos</CLOSINGBALANCE></STOCKITEM>'
            '<STOCKITEM NAME="Pipe C"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>20 Nos</CLOSINGBALANCE></STOCKITEM>'
            '<STOCKITEM NAME="Pipe D"><CLOSINGBALANCE>37.25</CLOSINGBALANCE></STOCKITEM>'
            '<STOCKITEM NAME="Pipe E"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>0 Nos</CLOSINGBALANCE></STOCKITEM>'
            '<STOCKITEM NAME="Pipe F"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>-5.25 Nos</CLOSINGBALANCE></STOCKITEM>'
            '</ENVELOPE>',
            200,
          )),
    );

    expect(batch.validItems.map((e) => e.name).toList(), ['Pipe A', 'Pipe C', 'Pipe E', 'Pipe F']);
    expect(batch.quarantinedItems.map((e) => e.name).toList(), ['Pipe B', 'Pipe D']);

    // Evaluate each with centralized StockObservation
    final obsE = StockObservation.evaluate(
      companyName: 'Test Co',
      variantId: 'e',
      rawSourceQty: '0 Nos',
      sourceUnit: 'Nos',
      targetUnit: 'Nos',
    );
    expect(obsE.status, StockObservationStatus.zero);
    final obsF = StockObservation.evaluate(
      companyName: 'Test Co',
      variantId: 'f',
      rawSourceQty: '-5.25 Nos',
      sourceUnit: 'Nos',
      targetUnit: 'Nos',
    );
    expect(obsF.status, StockObservationStatus.negative);
    final obsUnitless = StockObservation.evaluate(
      companyName: 'Test Co',
      variantId: 'd',
      rawSourceQty: '37.25',
      sourceUnit: null,
      targetUnit: 'Nos',
    );
    expect(obsUnitless.status, StockObservationStatus.missing);
    expect(obsUnitless.canApplyToSellableStock, isFalse);
    expect(obsUnitless.blocksPosting, isTrue);

    // Wrong company envelope rejects ENTIRE batch
    expect(
      () => http.runWithClient(
        () => TallyClient.fetchStockSummaryBatch('http://127.0.0.1:19000', 'Test Co'),
        () => MockClient((_) async => http.Response(
              '<ENVELOPE><SVCURRENTCOMPANY>Wrong Co</SVCURRENTCOMPANY>'
              '<STOCKITEM NAME="Pipe A"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>37.25 Nos</CLOSINGBALANCE></STOCKITEM>'
              '</ENVELOPE>',
              200,
            )),
      ),
      throwsA(isA<TallyValidationException>()),
    );
  });

  test('T10: postSalesVoucher never performs implicit system-ledger creation during voucher posting', () async {
    final seenXml = <String>[];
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
    final order = Order(
      id: '12345678-1111-1111-1111-111111111111',
      customerId: 'c1',
      status: 'CHIT_CREATED',
      taxablePaise: 10000,
      cgstPaise: 900,
      sgstPaise: 900,
      igstPaise: 0,
      totalTaxPaise: 1800,
      roundOffPaise: 0,
      payablePaise: 11800,
      taxRegime: 'LOCAL',
      invoicedAt: DateTime(2026, 6, 1),
      createdAt: DateTime(2026, 6, 1),
      updatedAt: DateTime(2026, 6, 1),
    );
    final line = OrderLineItem(
      id: 'l1',
      orderId: order.id,
      variantId: 'v1',
      qty: 1,
      mrpSnapshot: 100,
      gstRatePct: 18,
      lineTaxablePaise: 10000,
      lineTaxPaise: 1800,
      lineTotalPaise: 11800,
      variantName: 'Pipe 1',
      unitSnapshot: 'Nos',
    );
    final variant = Variant(
      id: 'v1',
      seriesId: 's1',
      name: 'Pipe 1',
      mrp: 100,
      tallyStockItemName: 'Pipe 1',
      tallyUnit: 'Nos',
      createdAt: DateTime(2026),
    );

    final res = await http.runWithClient(
      () => TallyClient.postSalesVoucher(
        config: cfg,
        order: order,
        customer: const Customer(id: 'c1', name: 'Dealer A', tallyLedgerName: 'Dealer A'),
        lineItems: [line],
        variantsById: {'v1': variant},
        sellerGstin: '27ABCDE1234F1Z5',
      ),
      () => MockClient((req) async {
        seenXml.add(req.body);
        if (req.body.contains('VoucherByRef')) {
          return http.Response(
            '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><BODY><DATA/></BODY></ENVELOPE>',
            200,
          );
        }
        if (req.body.contains('<REPORTNAME>Vouchers</REPORTNAME>')) {
          return http.Response('<RESPONSE><CREATED>1</CREATED><LASTVCHID>99</LASTVCHID></RESPONSE>', 200);
        }
        if (req.body.contains('VoucherByMasterId')) {
          return http.Response(
            '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><VOUCHER>'
            '<VOUCHERNUMBER>INV-99</VOUCHERNUMBER><MASTERID>99</MASTERID><GUID>g-99</GUID>'
            '<PARTYLEDGERNAME>Dealer A</PARTYLEDGERNAME><REFERENCE>ORD-${order.id.toUpperCase()}</REFERENCE>'
            '<VOUCHERTYPENAME>Sales</VOUCHERTYPENAME><DATE>20260601</DATE><AMOUNT>-118.00</AMOUNT>'
            '</VOUCHER></ENVELOPE>',
            200,
          );
        }
        return http.Response('unexpected request: ${req.body}', 500);
      }),
    );

    expect(res.success, isTrue);
    expect(res.voucherNumber, 'INV-99');
    expect(seenXml.any((x) => x.contains('AllLedgerNames')), isFalse,
        reason: 'Voucher posting must NOT call ensureSystemLedgers implicitly');
    expect(seenXml.any((x) => x.contains('<REPORTNAME>All Masters</REPORTNAME>')), isFalse,
        reason: 'Voucher posting must NOT silently create masters');
  });

  test('T11 Executable Runtime: worker_main.dart starts real polling loop against synthetic relay & loopback Tally', () async {
    const secretToken = 'super-secret-worker-token-123456';
    var heartbeatSeen = false;
    var claimCount = 0;
    Map<String, dynamic>? completedPayload;
    var tallyRequests = 0;

    final tallyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => tallyServer.close(force: true));
    tallyServer.listen((req) async {
      tallyRequests++;
      final body = await utf8.decoder.bind(req).join();
      expect(body, isNot(contains('ACTION="Create"')), reason: 'Phase 5 worker must never create Tally records');
      req.response.statusCode = 200;
      req.response.write(
        '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY>'
        '<COMPANYGUID>co-guid-1</COMPANYGUID><LEDGER NAME="Dealer One"><GUID>g-1</GUID><PARTYGSTIN>27ABCDE1234F1Z5</PARTYGSTIN></LEDGER>'
        '</ENVELOPE>',
      );
      await req.response.close();
    });

    final relayServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => relayServer.close(force: true));
    relayServer.listen((req) async {
      expect(req.headers.value(HttpHeaders.authorizationHeader), 'Bearer $secretToken');
      final path = req.uri.path;
      final body = await utf8.decoder.bind(req).join();
      req.response.headers.contentType = ContentType.json;
      if (path.endsWith('/heartbeat')) {
        heartbeatSeen = true;
        req.response.write(jsonEncode({'ok': true, 'status': 'ACTIVE'}));
      } else if (path.endsWith('/claim')) {
        claimCount++;
        if (claimCount == 1) {
          req.response.write(jsonEncode({
            'claimed': true,
            'job_id': 'job-exec-1',
            'job_type': 'FETCH_LEDGERS',
            'company_name': 'Sandbox Co',
            'company_guid': 'co-guid-1',
            'claim_generation': 1,
            'payload': {},
          }));
        } else {
          req.response.write(jsonEncode({'claimed': false}));
        }
      } else if (path.endsWith('/complete')) {
        completedPayload = jsonDecode(body) as Map<String, dynamic>;
        req.response.write(jsonEncode({'completed': true}));
      } else {
        req.response.statusCode = 404;
        req.response.write(jsonEncode({'error': 'not found'}));
      }
      await req.response.close();
    });

    final proc = await Process.run(
      'dart',
      ['run', 'tool/tally_worker/worker_main.dart', '--once'],
      runInShell: Platform.isWindows,
      environment: {
        'JP_WORKER_ENV': 'local',
        'JP_WORKER_COMPANY': 'Sandbox Co',
        'JP_WORKER_COMPANY_GUID': 'co-guid-1',
        'JP_TALLY_LOCAL_URL': 'http://127.0.0.1:${tallyServer.port}',
        'JP_WORKER_RELAY_URL': 'http://127.0.0.1:${relayServer.port}',
        'JP_WORKER_TOKEN': secretToken,
      },
    );

    expect(proc.exitCode, 0, reason: 'stdout=${proc.stdout}\nstderr=${proc.stderr}');
    expect(heartbeatSeen, isTrue);
    expect(claimCount, 1);
    expect(tallyRequests, 1);
    expect(completedPayload?['job_id'], 'job-exec-1');
    expect((completedPayload?['result']?['ledgers'] as List).single['name'], 'Dealer One');
    expect(proc.stdout.toString(), isNot(contains(secretToken)));
    expect(proc.stderr.toString(), isNot(contains(secretToken)));

    // Missing relay URL without --dry-run MUST exit non-zero
    final missingRelay = await Process.run(
      'dart',
      ['run', 'tool/tally_worker/worker_main.dart', '--once'],
      runInShell: Platform.isWindows,
      environment: {
        'JP_WORKER_ENV': 'local',
        'JP_WORKER_COMPANY': 'Sandbox Co',
        'JP_TALLY_LOCAL_URL': 'http://127.0.0.1:${tallyServer.port}',
        'JP_WORKER_TOKEN': secretToken,
      },
    );
    expect(missingRelay.exitCode, 2);
  });
}

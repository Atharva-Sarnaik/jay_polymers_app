import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/core/tally/tally_gateway.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  test('R07 Direct: TallyClient.findVoucherByReference verifies exact full reference and XML escaping', () async {
    Future<({String? voucherNumber, String? masterId, String? guid, String? partyName, double? amount, String? reference, String? date})?> runLookup(
      String xml,
      String requestedRef,
    ) {
      return http.runWithClient(
        () => TallyClient.findVoucherByReference('http://127.0.0.1:19000', 'Sandbox Co', requestedRef),
        () => MockClient((_) async => http.Response(xml, 200)),
      );
    }

    // Exact match (including XML special character &)
    final ok = await runLookup(
      '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY>'
      '<VOUCHER><REFERENCE>ORD-12345678&amp;A</REFERENCE><VOUCHERNUMBER>INV-1</VOUCHERNUMBER><AMOUNT>100</AMOUNT></VOUCHER></ENVELOPE>',
      'ORD-12345678&A',
    );
    expect(ok?.voucherNumber, 'INV-1');
    expect(ok?.reference, 'ORD-12345678&A');

    // Genuine verified absence
    final absent = await runLookup('<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><BODY><DATA/></BODY></ENVELOPE>', 'ORD-9999');
    expect(absent, isNull);

    // Same first 8 characters (prefix collision) MUST throw
    await expectLater(
      runLookup(
        '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY>'
        '<VOUCHER><REFERENCE>ORD-12345678-OTHER</REFERENCE><VOUCHERNUMBER>INV-2</VOUCHERNUMBER><AMOUNT>100</AMOUNT></VOUCHER></ENVELOPE>',
        'ORD-12345678-FULL',
      ),
      throwsA(isA<TallyValidationException>()),
    );

    // Missing REFERENCE MUST throw
    await expectLater(
      runLookup(
        '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY>'
        '<VOUCHER><VOUCHERNUMBER>INV-3</VOUCHERNUMBER><AMOUNT>100</AMOUNT></VOUCHER></ENVELOPE>',
        'ORD-12345678',
      ),
      throwsA(isA<TallyValidationException>()),
    );

    // Missing VOUCHERNUMBER MUST throw
    await expectLater(
      runLookup(
        '<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY>'
        '<VOUCHER><REFERENCE>ORD-12345678</REFERENCE><AMOUNT>100</AMOUNT></VOUCHER></ENVELOPE>',
        'ORD-12345678',
      ),
      throwsA(isA<TallyValidationException>()),
    );
  });

  test('R07 Gateway: WorkerTallyGateway rejects tampered found=true with wrong reference and explicit unresolved statuses', () async {
    const cfg = TallyConfig(
      id: 'c',
      host: 'http://127.0.0.1:19000',
      companyName: 'Sandbox Co',
      workerModeEnabled: true,
    );

    WorkerTallyGateway gwWith(Map<String, dynamic> result) => WorkerTallyGateway(
          config: cfg,
          pollInterval: const Duration(milliseconds: 2),
          enqueueFn: ({required environment, required companyName, required companyGuid, required jobType, required payload}) async => 'j1',
          pollFn: (_) async => {'id': 'j1', 'status': 'COMPLETED', 'result': result},
        );

    // Tampered wrong reference returned as found=true MUST throw
    await expectLater(
      gwWith({
        'found': true,
        'status': 'VERIFIED_MATCH',
        'company_name': 'Sandbox Co',
        'reference': 'UNRELATED',
        'voucher_number': 'INV-1',
      }).findVoucherByReference('Sandbox Co', 'EXPECTED'),
      throwsA(isA<TallyValidationException>()),
    );

    // Ambiguous status MUST throw (never collapsed into null/absent)
    await expectLater(
      gwWith({
        'found': false,
        'status': 'AMBIGUOUS',
        'company_name': 'Sandbox Co',
        'error': '2 vouchers found',
      }).findVoucherByReference('Sandbox Co', 'EXPECTED'),
      throwsA(isA<TallyValidationException>()),
    );

    // Wrong company in lookup result MUST throw
    await expectLater(
      gwWith({
        'found': true,
        'status': 'VERIFIED_MATCH',
        'company_name': 'Other Co',
        'reference': 'EXPECTED',
        'voucher_number': 'INV-1',
      }).findVoucherByReference('Sandbox Co', 'EXPECTED'),
      throwsA(isA<TallyValidationException>()),
    );

    // Exact match passes
    final exact = await gwWith({
      'found': true,
      'status': 'VERIFIED_MATCH',
      'company_name': 'Sandbox Co',
      'reference': 'EXPECTED',
      'voucher_number': 'INV-99',
      'amount': 118.0,
    }).findVoucherByReference('Sandbox Co', 'EXPECTED');
    expect(exact?.voucherNumber, 'INV-99');
    expect(exact?.reference, 'EXPECTED');

    // Genuine ABSENT returns null
    final absent = await gwWith({
      'found': false,
      'status': 'ABSENT',
      'company_name': 'Sandbox Co',
    }).findVoucherByReference('Sandbox Co', 'EXPECTED');
    expect(absent, isNull);
  });

  for (final scenario in ['exact-voucher', 'prefix-voucher', 'guid-mismatch', 'multi-company-discovery']) {
    test('R05-R07 Worker executable handles $scenario', () async {
      const token = 'synthetic-worker-token-98765432';
      Map<String, dynamic>? completed;
      bool failed = false;

      final tallyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => tallyServer.close(force: true));
      tallyServer.listen((req) async {
        req.response.statusCode = 200;
        switch (scenario) {
          case 'exact-voucher':
            req.response.write('<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY>'
                '<COMPANYGUID>co-guid-1</COMPANYGUID><VOUCHER><REFERENCE>ORD-EXACT-12345</REFERENCE><VOUCHERNUMBER>INV-12</VOUCHERNUMBER><AMOUNT>118.00</AMOUNT></VOUCHER></ENVELOPE>');
          case 'prefix-voucher':
            req.response.write('<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY>'
                '<COMPANYGUID>co-guid-1</COMPANYGUID><VOUCHER><REFERENCE>ORD-EXAC</REFERENCE><VOUCHERNUMBER>INV-12</VOUCHERNUMBER><AMOUNT>118.00</AMOUNT></VOUCHER></ENVELOPE>');
          case 'guid-mismatch':
            req.response.write('<ENVELOPE><SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY><COMPANYGUID>wrong-guid</COMPANYGUID>'
                '<STOCKITEM NAME="Pipe"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>10 Nos</CLOSINGBALANCE></STOCKITEM></ENVELOPE>');
          case 'multi-company-discovery':
            req.response.write('<ENVELOPE><HEADER><STATUS>1</STATUS></HEADER><BODY><DATA><COLLECTION><COMPANY NAME="Other Co"><GUID>other</GUID></COMPANY><COMPANY NAME="Sandbox Co"><GUID>co-guid-1</GUID></COMPANY></COLLECTION></DATA></BODY></ENVELOPE>');
        }
        await req.response.close();
      });

      final relayServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => relayServer.close(force: true));
      var claimCount = 0;
      relayServer.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        req.response.headers.contentType = ContentType.json;
        if (req.uri.path.endsWith('/heartbeat')) {
          req.response.write(jsonEncode({'ok': true, 'status': 'ACTIVE'}));
        } else if (req.uri.path.endsWith('/claim')) {
          claimCount++;
          if (claimCount == 1) {
            final jobType = switch (scenario) {
              'exact-voucher' || 'prefix-voucher' => 'FIND_VOUCHER',
              'guid-mismatch' => 'FETCH_STOCK_SUMMARY',
              _ => 'TEST_CONNECTION',
            };
            req.response.write(jsonEncode({
              'claimed': true,
              'job_id': 'j-$scenario',
              'job_type': jobType,
              'company_name': 'Sandbox Co',
              'company_guid': 'co-guid-1',
              'claim_generation': 1,
              'payload': {'reference': 'ORD-EXACT-12345'},
            }));
          } else {
            req.response.write(jsonEncode({'claimed': false}));
          }
        } else if (req.uri.path.endsWith('/complete')) {
          completed = jsonDecode(body) as Map<String, dynamic>;
          req.response.write(jsonEncode({'completed': true}));
        } else if (req.uri.path.endsWith('/fail')) {
          failed = true;
          req.response.write(jsonEncode({'updated': true}));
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
          'JP_WORKER_TOKEN': token,
        },
      );
      expect(proc.exitCode, 0, reason: 'stderr=${proc.stderr}');

      if (scenario == 'exact-voucher') {
        expect(completed?['result']?['found'], isTrue);
        expect(completed?['result']?['status'], 'VERIFIED_MATCH');
      } else if (scenario == 'prefix-voucher') {
        expect(completed?['result']?['found'], isFalse);
        expect(completed?['result']?['status'], 'IDENTITY_MISMATCH');
      } else if (scenario == 'guid-mismatch') {
        expect(failed, isTrue);
      } else if (scenario == 'multi-company-discovery') {
        expect(completed?['result']?['connected'], isTrue);
        expect(completed?['result']?['active_company'], 'Sandbox Co');
      }
    });
  }
}

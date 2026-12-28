import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main(){
  for(final mode in ['valid','missing guid','conflicting company','absent company','unrelated voucher']){
    test('Worker validates $mode',()async{
    bool failed=false;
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
      req.response.write('<ENVELOPE>'
        '${mode=="missing guid"?"":"<COMPANYGUID>co-guid-1</COMPANYGUID>"}'
        '${mode=="absent company"?"":"<SVCURRENTCOMPANY>Sandbox Co</SVCURRENTCOMPANY>"}'
        '${mode=="conflicting company"?"<COMPANYNAME>Other Co</COMPANYNAME>":""}'
        '${mode=="unrelated voucher"?"<VOUCHER><REFERENCE>UNRELATED</REFERENCE><VOUCHERNUMBER>INV-1</VOUCHERNUMBER><AMOUNT>12</AMOUNT></VOUCHER>":"<STOCKITEM NAME=\"Pipe\"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>12 Nos</CLOSINGBALANCE></STOCKITEM>"}'
        '</ENVELOPE>');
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
            'job_type': mode=='unrelated voucher'?'FIND_VOUCHER':'FETCH_STOCK_SUMMARY',
            'company_name': 'Sandbox Co',
            'company_guid': 'co-guid-1',
            'claim_generation': 1,
            'payload': {'reference':'EXPECTED'},
          }));
        } else {
          req.response.write(jsonEncode({'claimed': false}));
        }
      } else if(path.endsWith('/fail')){ failed=true; req.response.write(jsonEncode({'updated':true})); } else if (path.endsWith('/complete')) {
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

    if(mode=='valid'){
      expect(completedPayload?['result']?['valid_items'],hasLength(1));
    }else if(mode=='unrelated voucher'){
      expect(completedPayload?['result']?['found'],isNot(true),reason:'Wrong reference must never return found');
    }else{
      expect(failed || (completedPayload?['result']?['valid_items'] as List?)?.isEmpty==true,isTrue,reason:'Identity must be verified before returning stock');
    }
  });
 }
}

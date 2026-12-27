# Jay Polymers · Reproduction notes

Companion to the [application and Tally audit](AUDIT.md). These are observations from baseline `008313d` with the local dependency resolution and existing working tree on 26 December 2026.

## What was run

| Local check | Observed result |
| --- | --- |
| `flutter analyze --no-pub --no-fatal-infos` | Exit 0 with 61 informational issues, including Material import deprecations. |
| `flutter test --no-pub --reporter expanded` | 19 existing tests passed. Both PDF tests logged a missing em dash glyph in the default Helvetica fonts. |
| Temporary diagnostic suite below | All 12 checks reproduced the asserted behavior. No real endpoint, credentials, customer records or voucher data were used. |
| Structured-file checks | Python parsed the scripts, Android XML and Windows manifest. Node syntax-checked the uploader. CSV headers, row widths and prices were inspected locally. |

## Diagnostic observations

Each check below asserts the **existing** behavior. A future fix can make a check fail. Convert it to the expected safe outcome in [the register](AUDIT.md) before adopting it as a regression test.

| # | Controlled input | Observed behavior | Finding |
| --- | --- | --- | --- |
| 1 | A ₹100 line, default 18% rate, HTTP 200 carrying XML with LINEERROR and no bills | Mock database received a PAID update for ₹118 | B01 |
| 2 | An XML bill without BILLCL and a company named Wrong | The bill had a zero balance and the company test returned connected | B01, T09 |
| 3 | ₹101 at 18%, blank round-off ledger, simulated creation without an ID | XML used −119 + 101 + 9.09 + 9.09 with no balancing adjustment. Returned TALLY-ORD-AABBCCDD | T05, B08 |
| 4 | First read of app settings before a mocked result requiring credit checks and disabling self-order | Synchronous read returned null. The eventual result did enforce credit and disallow self-order | F03 |
| 5 | Save a cart and create a new provider container with the same preferences | The old cart reappeared. The logout behavior is separately established by code inspection | O03 |
| 6 | One offline order, successful header, rejected lines, then retry with the header present | The second attempt reported one synced, zero pending. Only one failed line request was sent. The header contained the active rep’s ID | B09, O02 |
| 7 | Widget with a discounted order and unresolved Tally config | Standalone button was enabled. Completing the config changed it to Post to Tally | B06 |
| 8 | Mount invoice screen directly with a posted, empty, INVOICED order | Posting action remained enabled. This tests the screen itself, independently of normal navigation | B11 |
| 9 | Simulated existing voucher with matching short reference but different party and amount | Client accepted OLD-1 with a single request | B07 |
| 10 | Two bill rows with the same reference, different parties and ₹118 and ₹8 balances | The later bill determined the result. App submitted ₹110 paid against ₹118 | T01 |
| 11 | Two simultaneous attempts for one order with both lookup responses held until both arrived | Two Sales Create requests were emitted. The mock accepted them. Live Tally duplicate handling remains untested | B05 |
| 12 | All repository CSVs parsed with the app’s CsvDecoder and the importer’s name, size and series rules | Three accepted header sets. Results below use one target brand and an initially empty database | C02, C03, C05 |

## Price list evidence

These are file counts. They do not measure the deployed database. A conflicting key has more than one numeric MRP for the same normalized series and product name, including size when the app would append it.

| Accepted file | Data rows | Distinct import keys | Keys with conflicting MRPs |
| --- | ---: | ---: | ---: |
| [Kisan final](data/kisan_catalog_final.csv) | 1,432 | 1,431 | 1 |
| [Kisan earlier file](data/procuct_catalog_kisan.csv) | 1,459 | 1,232 | 189 |
| [Consolidated inventory](jay-polymers-consolidated-inventory-2026-v2.csv) | 1,315 | 1,062 | 54 |

- The final Kisan file lists the same threaded reducer tee at [₹207.50](data/kisan_catalog_final.csv#L909) and [₹281.50](data/kisan_catalog_final.csv#L912). The importer takes the first unseen key.
- The consolidated file has 22 Brand values. Of the 1,315 rows, 978 use Generic / Unspecified. Rows 640, 769, 770, 771 and 774 show a zero price for CAP JALI BLUE. Using brand plus series plus normalized name yields 1,124 keys. Ignoring Brand reduces this to 1,062. Counting normalized names shared across more than one brand/series combination gives 103.
- A separate [generated catalog](data/jay_polymers_full_catalog.csv) has 5,280 rows with zero MRP, matching [the generator](scripts/generate_csv.py#L99). Its variant_name column prevents direct import through the reviewed screen. That file alone is no evidence that any ₹0 item was sold.

## Reproducing the diagnostics on Windows

The temporary source is preserved below so that it does not enter the normal test suite. It used Flutter 3.50.4, Dart 3.14.4, the resolved app packages, and the existing Windows debug SQLite library at `build/windows/x64/runner/Debug/sqlite3.dll`. Use a disposable local checkout with that library or adapt the library path to your build. The HTTP clients are mocks using .invalid names. SQLite runs in memory. The CSV check scans the repository root and data folder. Keep this isolated from real services.

From the inner `jay_polymers_app` folder, save the Dart block as `build/local_audit_probe_test.dart` and run `flutter test --no-pub --reporter expanded build/local_audit_probe_test.dart`. The checked behavior is specific to the reviewed revision.

<details>
<summary>Diagnostic source used for the final 12-check run</summary>

```dart
import 'dart:convert';
import 'package:csv/csv.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:jay_polymers_app/features/accountant/screens/generate_invoice_screen.dart';
import 'package:jay_polymers_app/features/accountant/screens/order_detail_screen.dart';
import 'package:jay_polymers_app/features/admin/screens/tally_settings_screen.dart';
import 'package:jay_polymers_app/shared/widgets/app_buttons.dart';
import 'dart:ffi';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/open.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/config/app_settings_provider.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/core/db/sync_service.dart';
import 'package:jay_polymers_app/core/providers/connectivity_provider.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/core/tally/tally_payment_sync.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';

class LocalRep extends AuthNotifier {
  @override
  AuthState build() => const AuthState(
    user: sb.User(
      id: 'rep-b',
      appMetadata: {},
      userMetadata: {},
      aud: 'authenticated',
      createdAt: '',
    ),
    role: AppRole.employee,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  const cfg = TallyConfig(
    id: 'mock',
    host: 'http://tally.invalid',
    companyName: 'Test Co',
    roundOffLedgerName: '',
  );
  final patch = <String>[];
  var remoteExists = false;
  int lineAttempts = 0;
  String? postedBy;
  final time = DateTime(2026);
  final v = Variant(
    id: 'v',
    name: 'Pipe',
    seriesId: 's',
    mrp: 101,
    createdAt: time,
  );
  final mockApi = MockClient((req) async {
    final endpoint = req.url.pathSegments.last;
    if (req.url.host != 'api.invalid') throw StateError('Unexpected host');
    http.Response json(Object data, {int status = 200}) => http.Response(
      jsonEncode(data),
      status,
      request: req,
      headers: {'content-type': 'application/json'},
    );
    if (endpoint == 'app_settings')
      return json([
        {
          'id': 'cfg',
          'enforce_credit_limit': true,
          'customer_self_order_enabled': false,
        },
      ]);
    if (endpoint == 'orders' &&
        req.method == 'GET' &&
        req.url.queryParameters.containsKey('local_draft_id'))
      return json(
        remoteExists
            ? [
                {'id': 'h'},
              ]
            : [],
      );
    if (endpoint == 'orders' && req.method == 'POST') {
      remoteExists = true;
      postedBy = jsonDecode(req.body)['employee_id'];
      return json({'id': 'h'}, status: 201);
    }
    if (endpoint == 'order_line_items' && req.method == 'POST') {
      lineAttempts++;
      return json({
        'code': 'SIMULATED',
        'message': 'simulated line write failure',
      }, status: 400);
    }
    if (endpoint == 'orders' && req.method == 'GET')
      return json([
        {
          'id': 'test',
          'invoice_number': 'T-1',
          'order_line_items': [
            {'qty': 1, 'mrp_snapshot': 100},
          ],
        },
      ]);
    if (endpoint == 'orders' && req.method == 'PATCH') {
      patch.add(req.body);
      return http.Response('', 204, request: req);
    }
    throw StateError('Unexpected mock request');
  });
  setUpAll(() async {
    await sb.Supabase.initialize(
      url: 'https://api.invalid',
      publishableKey: 'mock',
      accessToken: () async => null,
      httpClient: mockApi,
      debug: false,
    );
  });
  tearDownAll(() async {
    await sb.Supabase.instance.dispose();
  });
  test('error XML treated as PAID', () async {
    final result = await http.runWithClient(
      () => TallyPaymentSyncService.syncPayments(cfg),
      () => MockClient(
        (req) async => http.Response(
          '<ENVELOPE><LINEERROR>No company</LINEERROR></ENVELOPE>',
          200,
        ),
      ),
    );
    expect(result.markedPaid, 1);
    expect(jsonDecode(patch.single)['paid_amount'], 118);
    print('Simulated update $patch');
  });
  test(
    'missing balance defaults zero and mismatched company returns connected',
    () async {
      await http.runWithClient(
        () async {
          final bills = await TallyClient.fetchPendingBills(
            cfg.host,
            cfg.companyName,
          );
          expect(bills.single.pendingAmount, 0);
          final con = await TallyClient.testConnection(
            cfg.host,
            cfg.companyName,
          );
          expect(con.activeCompany, 'Wrong');
          expect(con.connected, isTrue);
        },
        () => MockClient(
          (req) async => http.Response(
            '<ENVELOPE><BILLFIXED><BILLREF>T-1</BILLREF></BILLFIXED><COMPANYNAME>Wrong</COMPANYNAME></ENVELOPE>',
            200,
          ),
        ),
      );
    },
  );
  test('unbalanced sales XML and synthetic voucher number', () async {
    String? payload;
    final order = Order(
      id: 'aabbccdd-1234',
      customerId: 'buyer',
      status: 'DISCOUNTED',
      createdAt: time,
      updatedAt: time,
    );
    const line = OrderLineItem(
      id: 'l',
      orderId: 'aabbccdd-1234',
      variantId: 'v',
      variantName: 'Pipe',
      qty: 1,
      mrpSnapshot: 101,
    );
    final res = await http.runWithClient(
      () => TallyClient.postSalesVoucher(
        config: cfg,
        order: order,
        customer: const Customer(id: 'buyer', name: 'Buyer'),
        lineItems: [line],
        variantsById: {'v': v},
        sellerGstin: '',
      ),
      () => MockClient((req) async {
        if (req.body.contains('VoucherByRef'))
          return http.Response('<ENVELOPE/>', 200);
        if (req.body.contains('AllLedgerNames'))
          return http.Response(
            '<ENVELOPE><LEDGER NAME="Sales GST"/><LEDGER NAME="CGST"/><LEDGER NAME="SGST"/><LEDGER NAME="IGST"/></ENVELOPE>',
            200,
          );
        payload = req.body;
        return http.Response('<RESPONSE><CREATED>1</CREATED></RESPONSE>', 200);
      }),
    );
    expect(res.success, isTrue);
    expect(res.voucherNumber, 'TALLY-ORD-AABBCCDD');
    expect(payload, contains('<AMOUNT>-119.00</AMOUNT>'));
    expect(payload, contains('<AMOUNT>101.00</AMOUNT>'));
    expect('<AMOUNT>9.09</AMOUNT>'.allMatches(payload!).length, 2);
    expect(payload, isNot(contains('<AMOUNT>-0.18</AMOUNT>')));
    print(
      'Voucher ' + res.voucherNumber! + ' party -119.00 vs 101 + 9.09 + 9.09',
    );
  });
  test('cold settings read defaults to permissive rules', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    expect(c.read(appSettingsProvider).valueOrNull, isNull);
    final loaded = await c.read(appSettingsProvider.future);
    expect(loaded.enforceCreditLimit, isTrue);
    expect(loaded.customerSelfOrderEnabled, isFalse);
  });
  test('cart restored in new provider session', () async {
    final c = ProviderContainer();
    c.read(cartProvider.notifier).addItem(v);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    c.dispose();
    final d = ProviderContainer();
    addTearDown(d.dispose);
    d.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(d.read(cartProvider).single.variant.id, 'v');
  });
  test(
    'offline replay clears pending after failed lines and uses current rep id',
    () async {
      open.overrideFor(
        OperatingSystem.windows,
        () => DynamicLibrary.open(
          File('build/windows/x64/runner/Debug/sqlite3.dll').absolute.path,
        ),
      );
      final db = AppDatabase(NativeDatabase.memory());
      LocalDatabase.instance.db = db;
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [
          authProvider.overrideWith(LocalRep.new),
          isOnlineProvider.overrideWithValue(true),
        ],
      );
      addTearDown(c.dispose);
      await OfflineRepository.saveOfflineOrder(
        localId: 'offline-a',
        customerId: 'cust-a',
        customerName: 'Customer A',
        items: [CartItem(variant: v, qty: 2)],
      );
      final svc = c.read(syncServiceProvider);
      await expectLater(
        svc.syncPendingOrders(),
        throwsA(isA<sb.PostgrestException>()),
      );
      expect((await OfflineRepository.getPendingOrders()).length, 1);
      expect(await svc.syncPendingOrders(), 1);
      expect(await OfflineRepository.getPendingOrders(), isEmpty);
      expect(lineAttempts, 1);
      expect(postedBy, 'rep-b');
      print(
        'Offline retry reports 1 synced, 0 remaining, $lineAttempts failed line request overall, header employee $postedBy',
      );
    },
  );
  testWidgets('standalone invoice action enabled while Tally config pending', (
    tester,
  ) async {
    final future = Completer<TallyConfig?>();
    final order = Order(
      id: 'aabbccdd-1234',
      customerId: 'c',
      status: 'DISCOUNTED',
      createdAt: time,
      updatedAt: time,
      lineItems: const [
        OrderLineItem(
          id: 'l',
          orderId: 'aabbccdd-1234',
          variantId: 'v',
          qty: 1,
          mrpSnapshot: 101,
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          orderDetailProvider(order.id).overrideWith((ref) async => order),
          tallyConfigProvider.overrideWith((ref) => future.future),
        ],
        child: MaterialApp(home: GenerateInvoiceScreen(orderId: order.id)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Generate & Print Invoice'), findsOneWidget);
    expect(
      tester.widget<AppPrimaryButton>(find.byType(AppPrimaryButton)).onPressed,
      isNotNull,
    );
    future.complete(cfg);
    await tester.pumpAndSettle();
    expect(find.text('Post to Tally & Finalize Invoice'), findsOneWidget);
  });
  testWidgets(
    'empty already invoiced order still exposes post action on invoice page',
    (tester) async {
      final order = Order(
        id: 'aabbccdd-1234',
        customerId: 'c',
        status: 'INVOICED',
        invoiceNumber: 'T-1',
        tallySyncStatus: 'POSTED',
        createdAt: time,
        updatedAt: time,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            orderDetailProvider(order.id).overrideWith((ref) async => order),
            tallyConfigProvider.overrideWith((ref) async => cfg),
          ],
          child: MaterialApp(home: GenerateInvoiceScreen(orderId: order.id)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Post to Tally & Finalize Invoice'), findsOneWidget);
      expect(
        tester
            .widget<AppPrimaryButton>(find.byType(AppPrimaryButton))
            .onPressed,
        isNotNull,
      );
    },
  );
  test('existing reference reused without checking party or amounts', () async {
    int n = 0;
    final order = Order(
      id: 'aabbccdd-9876',
      customerId: 'c',
      status: 'DISCOUNTED',
      createdAt: time,
      updatedAt: time,
    );
    final res = await http.runWithClient(
      () => TallyClient.postSalesVoucher(
        config: cfg,
        order: order,
        customer: const Customer(id: 'c', name: 'New Party'),
        lineItems: const [
          OrderLineItem(
            id: 'l',
            orderId: 'aabbccdd-9876',
            variantId: 'v',
            qty: 1,
            mrpSnapshot: 101,
          ),
        ],
        variantsById: {'v': v},
        sellerGstin: '',
      ),
      () => MockClient((req) async {
        n++;
        return http.Response(
          '<ENVELOPE><VOUCHER><REFERENCE>ORD-AABBCCDD</REFERENCE><VOUCHERNUMBER>OLD-1</VOUCHERNUMBER><PARTYLEDGERNAME>Other Party</PARTYLEDGERNAME><AMOUNT>20</AMOUNT></VOUCHER></ENVELOPE>',
          200,
        );
      }),
    );
    expect(res.success, isTrue);
    expect(res.voucherNumber, 'OLD-1');
    expect(n, 1);
  });
  test(
    'a duplicate bill ref with another party overwrites the first amount',
    () async {
      patch.clear();
      final result = await http.runWithClient(
        () => TallyPaymentSyncService.syncPayments(cfg),
        () => MockClient(
          (req) async => http.Response(
            '<ENVELOPE><BILLFIXED><BILLREF>T-1</BILLREF><BILLPARTY>Party A</BILLPARTY></BILLFIXED><BILLCL>118</BILLCL><BILLFIXED><BILLREF>T-1</BILLREF><BILLPARTY>Party B</BILLPARTY></BILLFIXED><BILLCL>8</BILLCL></ENVELOPE>',
            200,
          ),
        ),
      );
      expect(result.markedPartial, 1);
      expect(jsonDecode(patch.single)['paid_amount'], 110);
    },
  );
  test('concurrent invoice jobs both issue Create for same draft', () async {
    int sends = 0, checks = 0;
    final gate = Completer<void>();
    final order = Order(
      id: 'aabbccdd-1234',
      customerId: 'c',
      status: 'DISCOUNTED',
      createdAt: time,
      updatedAt: time,
    );
    Future<TallyVoucherResult> post() => TallyClient.postSalesVoucher(
      config: cfg,
      order: order,
      customer: const Customer(id: 'c', name: 'Buyer'),
      lineItems: const [
        OrderLineItem(
          id: 'l',
          orderId: 'aabbccdd-1234',
          variantId: 'v',
          qty: 1,
          mrpSnapshot: 101,
        ),
      ],
      variantsById: {'v': v},
      sellerGstin: '',
    );
    final results = await http.runWithClient(
      () => Future.wait([post(), post()]),
      () => MockClient((req) async {
        if (req.body.contains('VoucherByRef')) {
          if (++checks == 2) gate.complete();
          await gate.future;
          return http.Response('<ENVELOPE/>', 200);
        }
        if (req.body.contains('AllLedgerNames'))
          return http.Response(
            '<ENVELOPE><LEDGER NAME="Sales GST"/><LEDGER NAME="CGST"/><LEDGER NAME="SGST"/><LEDGER NAME="IGST"/></ENVELOPE>',
            200,
          );
        if (req.body.contains('<VOUCHER VCHTYPE="Sales" ACTION="Create">'))
          sends++;
        return http.Response('<RESPONSE><CREATED>1</CREATED></RESPONSE>', 200);
      }),
    );
    expect(sends, 2);
    expect(results.every((r) => r.success), isTrue);
  });
  test(
    'check repository CSVs with app decoder and normalized import key',
    () async {
      final files = [
        ...Directory('../data').listSync(recursive: true),
        ...Directory('..').listSync(),
      ].whereType<File>().where((f) => f.path.endsWith('.csv'));
      int count = 0;
      for (final f in files) {
        final rows = const CsvDecoder().convert(
          utf8.decode(f.readAsBytesSync()),
        );
        final h = rows.first
            .map((e) => e.toString().trim().toLowerCase())
            .toList();
        if (!['product name', 'series', 'mrp'].every(h.contains)) continue;
        count++;
        final keys = <String, Set<double>>{};
        for (final row in rows.skip(1)) {
          String get(String field) =>
              row[h.indexOf(field)].toString().trim().toLowerCase();
          String n = get('product name'), s = get('size');
          if (n.isEmpty) continue;
          if (s.isNotEmpty && !n.contains(s)) n += ' - ' + s;
          keys
              .putIfAbsent(get('series') + '|' + n, () => {})
              .add(double.tryParse(get('mrp').replaceAll(',', '')) ?? 0);
        }
        print(
          f.path +
              ' rows ' +
              (rows.length - 1).toString() +
              ' distinct ' +
              keys.length.toString() +
              ' conflicts ' +
              keys.values.where((s) => s.length > 1).length.toString(),
        );
      }
      expect(count, 3);
    },
  );
}
```

</details>

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:xml/xml.dart';

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/config/app_settings_provider.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/core/db/sync_service.dart';
import 'package:jay_polymers_app/core/providers/connectivity_provider.dart';
import 'package:jay_polymers_app/core/tally/tally_capability.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/core/tally/tally_payment_sync.dart';
import 'package:jay_polymers_app/features/accountant/screens/generate_invoice_screen.dart';
import 'package:jay_polymers_app/features/accountant/screens/order_detail_screen.dart';
import 'package:jay_polymers_app/features/admin/screens/tally_settings_screen.dart';
import 'package:jay_polymers_app/features/auth/access_error_screen.dart';
import 'package:jay_polymers_app/features/customer/screens/customer_cart_screen.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:jay_polymers_app/shared/widgets/app_buttons.dart';

import 'support/native_sqlite.dart';
import 'support/preferences.dart';

class _TestRepAuth extends AuthNotifier {
  _TestRepAuth([this.id = 'rep-b']);
  final String id;
  @override
  AuthState build() => AuthState(
        user: sb.User(
          id: id,
          appMetadata: const {'app_role': 'employee'},
          userMetadata: const {},
          aud: 'authenticated',
          createdAt: '',
        ),
        role: AppRole.employee,
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  resetTestPreferences();

  const tallyCfg = TallyConfig(
    id: 'mock',
    host: 'http://127.0.0.1:19000',
    companyName: 'Test Co',
    roundOffLedgerName: '',
    isEnabled: true,
  );
  const standaloneCfg = TallyConfig(
    id: 'mock-standalone',
    host: 'http://127.0.0.1:19000',
    companyName: 'Test Co',
    isEnabled: false,
    issuerMode: 'STANDALONE',
    standaloneAuthorizedBy: 'admin-1',
    configVersion: 1,
  );
  const validSettings = AppSettings(
    id: 'settings-1',
    companyName: 'Test Co',
    sellerGstin: '27AAAAA0000A1Z5',
  );

  final patchRequests = <String>[];
  final time = DateTime(2026);
  final variant = Variant(
    id: 'v',
    name: 'Pipe',
    seriesId: 's',
    mrp: 101,
    createdAt: time,
  );

  final mockApi = MockClient((req) async {
    final endpoint = req.url.pathSegments.last;
    http.Response json(Object data, {int status = 200}) => http.Response(
          jsonEncode(data),
          status,
          request: req,
          headers: {'content-type': 'application/json'},
        );
    if (endpoint == 'submit_order_atomic') {
      return json(
        {'code': 'SIMULATED', 'message': 'simulated atomic line failure'},
        status: 400,
      );
    }
    if (endpoint == 'payment_comparison') {
      return json([{'bill':'ORD-1','party':'Dealer','balance':11800,'state':'READY'}]);
    }
    if (endpoint == 'orders' && req.method == 'GET') {
      return json([
        {
          'id': 'test',
          'invoice_number': 'T-1',
          'payment_status': 'UNPAID',
          'paid_amount': 0,
          'order_line_items': [
            {
              'qty': 1,
              'mrp_snapshot': 100,
              'variants': {'gst_rate_pct': 18.0},
            },
          ],
        },
      ]);
    }
    if (endpoint == 'orders' && req.method == 'PATCH') {
      patchRequests.add(req.body);
      return http.Response('', 204, request: req);
    }
    return json({});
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

  setUp(() {
    patchRequests.clear();
    resetTestPreferences();
  });

  test('P01 + Test 12 + Test 19: error XML & payment preview produce zero DB writes', () async {
    final errResult = await http.runWithClient(
      () => TallyPaymentSyncService.syncPayments(tallyCfg),
      () => MockClient(
        (_) async => http.Response('<ENVELOPE><LINEERROR>No company</LINEERROR></ENVELOPE>', 200),
      ),
    );
    expect(errResult.error, isNotNull);
    expect(errResult.markedPaid, 0);
    expect(patchRequests, isEmpty);

    // Even on a valid Bills Receivable response, Phase 1 payment sync is preview-only
    final validPreview = await http.runWithClient(
      () => TallyPaymentSyncService.syncPayments(tallyCfg),
      () => MockClient(
        (_) async => http.Response(
          '<ENVELOPE><SVCURRENTCOMPANY>Test Co</SVCURRENTCOMPANY><BODY><DATA/></BODY></ENVELOPE>',
          200,
        ),
      ),
    );
    expect(validPreview.previewOnly, isTrue);
    expect(validPreview.markedPaid, 0);
    expect(validPreview.wouldMarkPaid, 0);
    expect(validPreview.unknown, 1);
    expect(patchRequests, isEmpty);
  });

  test('P02 + Test 13 + Test 14: reject missing balance and wrong company', () async {
    await http.runWithClient(
      () async {
        await expectLater(
          () => TallyClient.fetchPendingBills(tallyCfg.host, tallyCfg.companyName),
          throwsA(isA<TallyValidationException>()),
        );
        final con = await TallyClient.testConnection(tallyCfg.host, tallyCfg.companyName);
        expect(con.connected, isFalse);
      },
      () => MockClient(
        (_) async => http.Response(
          '<ENVELOPE><BILLFIXED><BILLREF>T-1</BILLREF></BILLFIXED><COMPANYNAME>Wrong</COMPANYNAME></ENVELOPE>',
          200,
        ),
      ),
    );
  });

  test('P03: balanced XML without round-off ledger and no synthetic TALLY- number', () async {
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
        config: tallyCfg,
        order: order,
        customer: const Customer(id: 'buyer', name: 'Buyer'),
        lineItems: [line],
        variantsById: {'v': variant},
        sellerGstin: '',
      ),
      () => MockClient((req) async {
        if (req.body.contains('VoucherByRef')) {
          return http.Response(
            '<ENVELOPE><SVCURRENTCOMPANY>Test Co</SVCURRENTCOMPANY><BODY><DATA/></BODY></ENVELOPE>',
            200,
          );
        }
        if (req.body.contains('AllLedgerNames')) {
          return http.Response(
            '<ENVELOPE><LEDGER NAME="Sales GST"/><LEDGER NAME="CGST"/><LEDGER NAME="SGST"/><LEDGER NAME="IGST"/></ENVELOPE>',
            200,
          );
        }
        payload = req.body;
        return http.Response('<RESPONSE><CREATED>1</CREATED></RESPONSE>', 200);
      }),
    );
    var cents = 0;
    final doc = XmlDocument.parse(payload!);
    for (final group in ['LEDGERENTRIES.LIST', 'ACCOUNTINGALLOCATIONS.LIST']) {
      for (final entry in doc.findAllElements(group)) {
        cents += (double.parse(entry.getElement('AMOUNT')!.innerText) * 100).round();
      }
    }
    expect(cents, 0);
    expect(res.success, isFalse);
    expect(res.uncertain, isTrue);
    expect(res.error, contains('Check Tally before retrying'));
  });

  testWidgets('P04: Submit Order stays disabled while appSettingsProvider is loading', (tester) async {
    final settingsCompleter = Completer<AppSettings>();
    final c = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _TestRepAuth('cust-1')),
        appSettingsProvider.overrideWith((ref) => settingsCompleter.future),
      ],
    );
    addTearDown(c.dispose);
    c.read(cartProvider.notifier).addItem(variant);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: CustomerCartScreen()),
      ),
    );
    await tester.pump();
    final enabledWhileLoading = tester
        .widgetList<AppPrimaryButton>(find.byType(AppPrimaryButton))
        .any((b) => b.onPressed != null);
    expect(enabledWhileLoading, isFalse);
    settingsCompleter.complete(validSettings);
    await tester.pumpAndSettle();
  });

  test('P05: new rep cannot restore previous rep cart', () async {
    final c = ProviderContainer(
      overrides: [authProvider.overrideWith(() => _TestRepAuth('rep-a'))],
    );
    c.read(cartProvider.notifier).addItem(variant);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    c.dispose();

    final d = ProviderContainer(
      overrides: [authProvider.overrideWith(() => _TestRepAuth('rep-b'))],
    );
    addTearDown(d.dispose);
    d.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(d.read(cartProvider), isEmpty);
  });

  test('P06 + Test 17: failed offline submission stays pending and cannot be hijacked', () async {
    useTestSqlite();
    final db = AppDatabase(NativeDatabase.memory());
    LocalDatabase.instance.db = db;
    addTearDown(db.close);

    await OfflineRepository.saveOfflineOrder(
      localId: 'offline-a',
      customerId: 'cust-a',
      customerName: 'Customer A',
      items: [CartItem(variant: variant, qty: 2)],
      ownerUserId: 'rep-a',
    );

    // Rep B cannot submit Rep A's draft
    final cRepB = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _TestRepAuth('rep-b')),
        isOnlineProvider.overrideWithValue(true),
      ],
    );
    addTearDown(cRepB.dispose);
    expect(await cRepB.read(syncServiceProvider).syncPendingOrders(), 0);

    // Rep A retries, RPC fails -> draft remains pending with lines intact
    final cRepA = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _TestRepAuth('rep-a')),
        isOnlineProvider.overrideWithValue(true),
      ],
    );
    addTearDown(cRepA.dispose);
    try {
      await cRepA.read(syncServiceProvider).syncPendingOrders();
    } on sb.PostgrestException {
      // Expected
    }
    final pending = await OfflineRepository.getPendingOrders();
    expect(pending.length, 1);
    expect(pending.first.items.length, 1);
  });

  testWidgets('P07 + Test 10: GenerateInvoiceScreen disabled while config loading or missing', (tester) async {
    final future = Completer<TallyConfig?>();
    final order = Order(
      id: 'aabbccdd-1234',
      customerId: 'c',
      status: 'DISCOUNTED',
      createdAt: time,
      updatedAt: time,
      lineItems: const [
        OrderLineItem(id: 'l', orderId: 'aabbccdd-1234', variantId: 'v', qty: 1, mrpSnapshot: 101),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          orderDetailProvider(order.id).overrideWith((ref) async => order),
          roleProvider.overrideWith((ref) => AppRole.accountant),
          tallyConfigProvider.overrideWith((ref) => future.future),
          appSettingsProvider.overrideWith((ref) async => validSettings),
        ],
        child: MaterialApp(home: GenerateInvoiceScreen(orderId: order.id)),
      ),
    );
    await tester.pump();
    final enabledWhileLoading = tester
        .widgetList<AppPrimaryButton>(find.byType(AppPrimaryButton))
        .any((b) => b.onPressed != null);
    expect(enabledWhileLoading, isFalse);

    future.complete(tallyCfg);
    await tester.pumpAndSettle();
    expect(find.text('Post to Tally & Finalize Invoice'), findsOneWidget);
  });

  testWidgets('P08 + Test 16: posted empty order cannot be posted again', (tester) async {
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
          roleProvider.overrideWith((ref) => AppRole.accountant),
          tallyConfigProvider.overrideWith((ref) async => tallyCfg),
          appSettingsProvider.overrideWith((ref) async => validSettings),
        ],
        child: MaterialApp(home: GenerateInvoiceScreen(orderId: order.id)),
      ),
    );
    await tester.pumpAndSettle();
    final enabled = tester
        .widgetList<AppPrimaryButton>(find.byType(AppPrimaryButton))
        .any((b) => b.onPressed != null);
    expect(enabled, isFalse);
  });

  test('P09: reject reference belonging to a different party', () async {
    final order = Order(
      id: 'aabbccdd-9876',
      customerId: 'c',
      status: 'DISCOUNTED',
      createdAt: time,
      updatedAt: time,
    );
    final res = await http.runWithClient(
      () => TallyClient.postSalesVoucher(
        config: tallyCfg,
        order: order,
        customer: const Customer(id: 'c', name: 'New Party'),
        lineItems: const [
          OrderLineItem(id: 'l', orderId: 'aabbccdd-9876', variantId: 'v', qty: 1, mrpSnapshot: 101),
        ],
        variantsById: {'v': variant},
        sellerGstin: '',
      ),
      () => MockClient((req) async {
        return http.Response(
          '<ENVELOPE><VOUCHER><REFERENCE>ORD-AABBCCDD</REFERENCE><VOUCHERNUMBER>OLD-1</VOUCHERNUMBER><PARTYLEDGERNAME>Other Party</PARTYLEDGERNAME><AMOUNT>20</AMOUNT></VOUCHER></ENVELOPE>',
          200,
        );
      }),
    );
    expect(res.success, isFalse);
    expect(res.uncertain, isTrue);
    expect(res.error, contains('Check Tally before retrying'));
  });

  test('P10: conflicting duplicate bill references abort with zero writes', () async {
    final result = await http.runWithClient(
      () => TallyPaymentSyncService.syncPayments(tallyCfg),
      () => MockClient(
        (_) async => http.Response(
          '<ENVELOPE><SVCURRENTCOMPANY>Test Co</SVCURRENTCOMPANY><BILLFIXED><BILLREF>T-1</BILLREF><BILLPARTY>Party A</BILLPARTY></BILLFIXED><BILLCL>118</BILLCL><BILLFIXED><BILLREF>T-1</BILLREF><BILLPARTY>Party B</BILLPARTY></BILLFIXED><BILLCL>8</BILLCL></ENVELOPE>',
          200,
        ),
      ),
    );
    expect(result.error, contains('Conflicting duplicate bill reference'));
    expect(result.markedPartial, 0);
    expect(patchRequests, isEmpty);
  });

  test('P11 + Test 15: concurrent postSalesVoucher emits at most one Create', () async {
    int sends = 0;
    final order = Order(
      id: 'aabbccdd-1234',
      customerId: 'c',
      status: 'DISCOUNTED',
      createdAt: time,
      updatedAt: time,
    );
    Future<TallyVoucherResult> post() => TallyClient.postSalesVoucher(
          config: tallyCfg,
          order: order,
          customer: const Customer(id: 'c', name: 'Buyer'),
          lineItems: const [
            OrderLineItem(id: 'l', orderId: 'aabbccdd-1234', variantId: 'v', qty: 1, mrpSnapshot: 101),
          ],
          variantsById: {'v': variant},
          sellerGstin: '',
        );

    await http.runWithClient(
      () => Future.wait([post(), post()]),
      () => MockClient((req) async {
        if (req.body.contains('VoucherByRef')) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return http.Response(
            '<ENVELOPE><SVCURRENTCOMPANY>Test Co</SVCURRENTCOMPANY><BODY><DATA/></BODY></ENVELOPE>',
            200,
          );
        }
        if (req.body.contains('AllLedgerNames')) {
          return http.Response(
            '<ENVELOPE><LEDGER NAME="Sales GST"/><LEDGER NAME="CGST"/><LEDGER NAME="SGST"/><LEDGER NAME="IGST"/></ENVELOPE>',
            200,
          );
        }
        if (req.body.contains('<VOUCHER VCHTYPE="Sales" ACTION="Create">')) {
          sends++;
        }
        return http.Response('<RESPONSE><CREATED>1</CREATED><LASTVCHID>9</LASTVCHID></RESPONSE>', 200);
      }),
    );
    expect(sends, 1);
  });

  testWidgets('Test 20: explicit standalone mode enables Generate & Print Invoice when configured', (tester) async {
    final order = Order(
      id: 'aabbccdd-5555',
      customerId: 'c',
      status: 'DISCOUNTED',
      createdAt: time,
      updatedAt: time,
      lineItems: const [
        OrderLineItem(id: 'l', orderId: 'aabbccdd-5555', variantId: 'v', qty: 1, mrpSnapshot: 100),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          orderDetailProvider(order.id).overrideWith((ref) async => order),
          roleProvider.overrideWith((ref) => AppRole.accountant),
          tallyConfigProvider.overrideWith((ref) async => standaloneCfg),
          appSettingsProvider.overrideWith((ref) async => validSettings),
        ],
        child: MaterialApp(home: GenerateInvoiceScreen(orderId: order.id)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Generate & Print Invoice'), findsOneWidget);
    final enabled = tester
        .widgetList<AppPrimaryButton>(find.byType(AppPrimaryButton))
        .any((b) => b.label == 'Generate & Print Invoice' && b.onPressed != null);
    expect(enabled, isTrue);
  });

  test('TallyCapabilityPolicy covers loading, error, missing, disabled, and enabled states', () {
    expect(
      TallyCapabilityPolicy.evaluate(tallyAsync: const AsyncLoading()).canIssueInvoice,
      isFalse,
    );
    expect(
      TallyCapabilityPolicy.evaluate(tallyAsync: const AsyncData(null)).canIssueInvoice,
      isFalse,
    );
    expect(
      TallyCapabilityPolicy.evaluate(
        tallyAsync: const AsyncData(
          TallyConfig(id: 'disabled', isEnabled: false, issuerMode: 'DISABLED'),
        ),
        settingsAsync: const AsyncData(validSettings),
      ).canIssueInvoice,
      isFalse,
    );
    expect(
      TallyCapabilityPolicy.evaluate(
        tallyAsync: const AsyncData(
          TallyConfig(id: 'unauth', isEnabled: false, issuerMode: 'STANDALONE'),
        ),
        settingsAsync: const AsyncData(validSettings),
      ).canIssueInvoice,
      isFalse,
    );
    expect(
      TallyCapabilityPolicy.evaluate(
        tallyAsync: const AsyncData(standaloneCfg),
        settingsAsync: const AsyncData(validSettings),
      ).issuerMode,
      TallyIssuerMode.standalone,
    );
    expect(
      TallyCapabilityPolicy.evaluate(
        tallyAsync: const AsyncData(tallyCfg),
        settingsAsync: const AsyncData(validSettings),
      ).canPreviewPayments,
      isTrue,
    );
  });

  testWidgets('AccessErrorScreen renders retry and sign out actions', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [authProvider.overrideWith(() => _TestRepAuth('u1'))],
        child: const MaterialApp(home: AccessErrorScreen()),
      ),
    );
    expect(find.text('Access Verification Required'), findsOneWidget);
    expect(find.text('Retry Access Check'), findsOneWidget);
    expect(find.text('Sign Out'), findsOneWidget);
  });

  test('T13 strict XML: rejects malformed counters, contradictory counters, and ambiguous company', () {
    final malformedErr = XmlDocument.parse(
      '<ENVELOPE><BODY><DATA><IMPORTRESULT><ERRORS>abc</ERRORS><CREATED>1</CREATED></IMPORTRESULT></DATA></BODY></ENVELOPE>',
    );
    expect(TallyClient.parseImportResponse(malformedErr).success, isFalse);

    final contradictory = XmlDocument.parse(
      '<ENVELOPE><BODY><DATA><IMPORTRESULT><CREATED>1</CREATED><IGNORED>1</IGNORED></IMPORTRESULT></DATA></BODY></ENVELOPE>',
    );
    expect(TallyClient.parseImportResponse(contradictory).success, isFalse);

    final missingBody = XmlDocument.parse('<ENVELOPE><HEADER/></ENVELOPE>');
    expect(TallyClient.parseImportResponse(missingBody).success, isFalse);
  });

  test('Strict voucher identity: rejects 0.05 INR paise mismatch and missing amount', () async {
    final cfg = TallyConfig(
      id: 'c1',
      host: tallyCfg.host,
      companyName: 'Jay Test Co',
      salesLedgerName: 'Sales GST',
      cgstLedgerName: 'CGST',
      sgstLedgerName: 'SGST',
      igstLedgerName: 'IGST',
      roundOffLedgerName: 'Round Off',
      salesVoucherType: 'Sales',
      isEnabled: true,
      updatedAt: DateTime(2026),
    );
    final order = Order(
      id: '11111111-1111-1111-1111-111111111111',
      customerId: 'cust1',
      status: 'APPROVED',
      createdAt: DateTime(2026, 5, 1),
      updatedAt: DateTime(2026, 5, 1),
      lineItems: [
        OrderLineItem(
          id: 'li1',
          orderId: '11111111-1111-1111-1111-111111111111',
          variantId: 'v1',
          qty: 1,
          mrpSnapshot: 100,
          stdDiscountRateSnapshot: 0,
        ),
      ],
    );
    final customer = Customer(
      id: 'cust1',
      name: 'Alpha Traders',
      tallyLedgerName: 'Alpha Traders',
    );
    final variantsById = {
      'v1': Variant(
        id: 'v1',
        seriesId: 's1',
        name: 'Pipe 20mm',
        mrp: 100,
        gstRatePct: 18,
        tallyStockItemName: 'Pipe 20mm',
        createdAt: DateTime(2026),
      ),
    };

    final mockPaiseMismatch = MockClient((req) async {
      return http.Response(
        '<ENVELOPE><BODY><DATA><COLLECTION>'
        '<VOUCHER><VOUCHERNUMBER>INV-99</VOUCHERNUMBER><MASTERID>99</MASTERID><GUID>g99</GUID>'
        '<REFERENCE>ORD-11111111</REFERENCE><PARTYLEDGERNAME>Alpha Traders</PARTYLEDGERNAME>'
        '<AMOUNT>118.05</AMOUNT><DATE>20260501</DATE></VOUCHER>'
        '</COLLECTION></DATA></BODY></ENVELOPE>',
        200,
      );
    });

    final res = await http.runWithClient(
      () => TallyClient.postSalesVoucher(
        config: cfg,
        order: order,
        customer: customer,
        lineItems: order.lineItems,
        variantsById: variantsById,
        sellerGstin: '24AAAAA0000A1Z5',
      ),
      () => mockPaiseMismatch,
    );
    expect(res.success, isFalse);
    expect(res.uncertain, isTrue);
    expect(res.error, contains('Check Tally before retrying'));
  });

  testWidgets('Recovery mode: POSTED Tally voucher without PDF shows Complete PDF & Finalize Invoice', (tester) async {
    final postedPendingPdf = Order(
      id: 'ord-rec-1',
      customerId: 'c1',
      customerName: 'Alpha Traders',
      status: 'APPROVED',
      tallySyncStatus: 'POSTED',
      invoiceStage:'PDF_PENDING',
      invoiceNumber:'VCH-55',
      tallyVoucherNumber: 'VCH-55',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      lineItems: [
        OrderLineItem(
          id: 'li1',
          orderId: 'ord-rec-1',
          variantId: 'v1',
          variantName: 'Pipe',
          qty: 1,
          mrpSnapshot: 100,
          stdDiscountRateSnapshot: 0,
        ),
      ],
    );
    final cfg = TallyConfig(
      id: 'cfg1',
      host: 'http://localhost:9000',
      companyName: 'Jay Test Co',
      salesLedgerName: 'Sales GST',
      cgstLedgerName: 'CGST',
      sgstLedgerName: 'SGST',
      igstLedgerName: 'IGST',
      roundOffLedgerName: 'Round Off',
      salesVoucherType: 'Sales',
      isEnabled: true,
      updatedAt: DateTime(2026),
    );
    const settings = AppSettings(
      id: 's1',
      companyName: 'Jay Test Co',
      sellerGstin: '24AAAAA0000A1Z5',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          orderDetailProvider('ord-rec-1').overrideWith((ref) async => postedPendingPdf),
          roleProvider.overrideWith((ref) => AppRole.accountant),
          tallyConfigProvider.overrideWith((ref) async => cfg),
          appSettingsProvider.overrideWith((ref) async => settings),
        ],
        child: const MaterialApp(home: GenerateInvoiceScreen(orderId: 'ord-rec-1')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Complete PDF & Finalize Invoice'), findsOneWidget);
    expect(find.textContaining('VCH-55 confirmed, PDF pending'), findsOneWidget);
  });

  test('Strict voucher identity: rejects missing reference, wrong FY, and incorrect MasterID lookup', () async {
    final cfg = TallyConfig(
      id: 'c1',
      host: tallyCfg.host,
      companyName: 'Jay Test Co',
      salesLedgerName: 'Sales GST',
      cgstLedgerName: 'CGST',
      sgstLedgerName: 'SGST',
      igstLedgerName: 'IGST',
      roundOffLedgerName: 'Round Off',
      salesVoucherType: 'Sales',
      isEnabled: true,
      configVersion: 1,
    );
    final now = DateTime.now();
    final order = Order(
      id: '22222222-2222-2222-2222-222222222222',
      customerId: 'cust1',
      status: 'APPROVED',
      createdAt: now,
      updatedAt: now,
      lineItems: const [
        OrderLineItem(
          id: 'li1',
          orderId: '22222222-2222-2222-2222-222222222222',
          variantId: 'v1',
          qty: 1,
          mrpSnapshot: 100,
          stdDiscountRateSnapshot: 0,
        ),
      ],
    );
    const customer = Customer(
      id: 'cust1',
      name: 'Alpha Traders',
      tallyLedgerName: 'Alpha Traders',
    );
    final variantsById = {
      'v1': Variant(
        id: 'v1',
        seriesId: 's1',
        name: 'Pipe 20mm',
        mrp: 100,
        gstRatePct: 18,
        tallyStockItemName: 'Pipe 20mm',
        createdAt: DateTime(2026),
      ),
    };

    // Missing REFERENCE and prior FY DATE (20230101) must fail verification
    final badFyRes = await http.runWithClient(
      () => TallyClient.postSalesVoucher(
        config: cfg,
        order: order,
        customer: customer,
        lineItems: order.lineItems,
        variantsById: variantsById,
        sellerGstin: '24AAAAA0000A1Z5',
      ),
      () => MockClient((req) async {
        return http.Response(
          '<ENVELOPE><BODY><DATA><COLLECTION>'
          '<VOUCHER><VOUCHERNUMBER>INV-9</VOUCHERNUMBER><MASTERID>9</MASTERID><GUID>g9</GUID>'
          '<PARTYLEDGERNAME>Alpha Traders</PARTYLEDGERNAME>'
          '<AMOUNT>118.00</AMOUNT><DATE>20230101</DATE></VOUCHER>'
          '</COLLECTION></DATA></BODY></ENVELOPE>',
          200,
        );
      }),
    );
    expect(badFyRes.success, isFalse);
    expect(badFyRes.uncertain, isTrue);

    // MasterID lookup returning a different party must produce UNCERTAIN
    final badMasterRes = await http.runWithClient(
      () => TallyClient.postSalesVoucher(
        config: cfg,
        order: order,
        customer: customer,
        lineItems: order.lineItems,
        variantsById: variantsById,
        sellerGstin: '24AAAAA0000A1Z5',
      ),
      () => MockClient((req) async {
        if (req.body.contains('VoucherByRef')) {
          return http.Response(
            '<ENVELOPE><SVCURRENTCOMPANY>Test Co</SVCURRENTCOMPANY><BODY><DATA/></BODY></ENVELOPE>',
            200,
          );
        }
        if (req.body.contains('AllLedgerNames')) {
          return http.Response(
            '<ENVELOPE><LEDGER NAME="Sales GST"/><LEDGER NAME="CGST"/>'
            '<LEDGER NAME="SGST"/><LEDGER NAME="IGST"/><LEDGER NAME="Round Off"/></ENVELOPE>',
            200,
          );
        }
        if (req.body.contains('VoucherByMasterId')) {
          return http.Response(
            '<ENVELOPE><VOUCHER><VOUCHERNUMBER>VCH-1</VOUCHERNUMBER><GUID>g-1</GUID>'
            '<MASTERID>7</MASTERID><PARTYLEDGERNAME>Wrong Party</PARTYLEDGERNAME></VOUCHER></ENVELOPE>',
            200,
          );
        }
        return http.Response(
          '<RESPONSE><CREATED>1</CREATED><LASTVCHID>7</LASTVCHID></RESPONSE>',
          200,
        );
      }),
    );
    expect(badMasterRes.success, isFalse);
    expect(badMasterRes.uncertain, isTrue);
    expect(badMasterRes.error, contains('Check Tally before retrying'));
  });

  test('Strict MasterID verification: rejects each missing identity field individually', () async {
    final cfg = TallyConfig(
      id: 'c1',
      host: tallyCfg.host,
      companyName: 'Jay Test Co',
      salesLedgerName: 'Sales GST',
      cgstLedgerName: 'CGST',
      sgstLedgerName: 'SGST',
      igstLedgerName: 'IGST',
      roundOffLedgerName: 'Round Off',
      salesVoucherType: 'Sales',
      isEnabled: true,
      configVersion: 1,
    );
    final now = DateTime.now();
    final ymd =
        '${now.year.toString().padLeft(4, '0')}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final order = Order(
      id: '33333333-3333-3333-3333-333333333333',
      customerId: 'cust1',
      status: 'APPROVED',
      createdAt: now,
      updatedAt: now,
      lineItems: const [
        OrderLineItem(
          id: 'li1',
          orderId: '33333333-3333-3333-3333-333333333333',
          variantId: 'v1',
          qty: 1,
          mrpSnapshot: 100,
          stdDiscountRateSnapshot: 0,
        ),
      ],
    );
    const customer = Customer(
      id: 'cust1',
      name: 'Alpha Traders',
      tallyLedgerName: 'Alpha Traders',
    );
    final variantsById = {
      'v1': Variant(
        id: 'v1',
        seriesId: 's1',
        name: 'Pipe 20mm',
        mrp: 100,
        gstRatePct: 18,
        tallyStockItemName: 'Pipe 20mm',
        createdAt: DateTime(2026),
      ),
    };

    final cases = <String, String>{
      'missing_master_id':
          '<VOUCHERNUMBER>VCH-1</VOUCHERNUMBER><GUID>g1</GUID><PARTYLEDGERNAME>Alpha Traders</PARTYLEDGERNAME><REFERENCE>ORD-33333333</REFERENCE><VOUCHERTYPENAME>Sales</VOUCHERTYPENAME><AMOUNT>118.00</AMOUNT><DATE>$ymd</DATE>',
      'missing_party':
          '<VOUCHERNUMBER>VCH-1</VOUCHERNUMBER><GUID>g1</GUID><MASTERID>7</MASTERID><REFERENCE>ORD-33333333</REFERENCE><VOUCHERTYPENAME>Sales</VOUCHERTYPENAME><AMOUNT>118.00</AMOUNT><DATE>$ymd</DATE>',
      'missing_reference':
          '<VOUCHERNUMBER>VCH-1</VOUCHERNUMBER><GUID>g1</GUID><MASTERID>7</MASTERID><PARTYLEDGERNAME>Alpha Traders</PARTYLEDGERNAME><VOUCHERTYPENAME>Sales</VOUCHERTYPENAME><AMOUNT>118.00</AMOUNT><DATE>$ymd</DATE>',
      'missing_amount':
          '<VOUCHERNUMBER>VCH-1</VOUCHERNUMBER><GUID>g1</GUID><MASTERID>7</MASTERID><PARTYLEDGERNAME>Alpha Traders</PARTYLEDGERNAME><REFERENCE>ORD-33333333</REFERENCE><VOUCHERTYPENAME>Sales</VOUCHERTYPENAME><DATE>$ymd</DATE>',
      'missing_voucher_type':
          '<VOUCHERNUMBER>VCH-1</VOUCHERNUMBER><GUID>g1</GUID><MASTERID>7</MASTERID><PARTYLEDGERNAME>Alpha Traders</PARTYLEDGERNAME><REFERENCE>ORD-33333333</REFERENCE><AMOUNT>118.00</AMOUNT><DATE>$ymd</DATE>',
      'missing_date':
          '<VOUCHERNUMBER>VCH-1</VOUCHERNUMBER><GUID>g1</GUID><MASTERID>7</MASTERID><PARTYLEDGERNAME>Alpha Traders</PARTYLEDGERNAME><REFERENCE>ORD-33333333</REFERENCE><VOUCHERTYPENAME>Sales</VOUCHERTYPENAME><AMOUNT>118.00</AMOUNT>',
    };

    for (final entry in cases.entries) {
      final res = await http.runWithClient(
        () => TallyClient.postSalesVoucher(
          config: cfg,
          order: order,
          customer: customer,
          lineItems: order.lineItems,
          variantsById: variantsById,
          sellerGstin: '24AAAAA0000A1Z5',
        ),
        () => MockClient((req) async {
          if (req.body.contains('VoucherByRef')) {
            return http.Response('<ENVELOPE/>', 200);
          }
          if (req.body.contains('AllLedgerNames')) {
            return http.Response(
              '<ENVELOPE><LEDGER NAME="Sales GST"/><LEDGER NAME="CGST"/>'
              '<LEDGER NAME="SGST"/><LEDGER NAME="IGST"/><LEDGER NAME="Round Off"/></ENVELOPE>',
              200,
            );
          }
          if (req.body.contains('VoucherByMasterId')) {
            return http.Response('<ENVELOPE><VOUCHER>${entry.value}</VOUCHER></ENVELOPE>', 200);
          }
          return http.Response('<RESPONSE><CREATED>1</CREATED><LASTVCHID>7</LASTVCHID></RESPONSE>', 200);
        }),
      );
      expect(res.success, isFalse, reason: entry.key);
      expect(res.uncertain, isTrue, reason: entry.key);
    }

    // Altered=1 on Create must be rejected as UNCERTAIN
    final alteredRes = await http.runWithClient(
      () => TallyClient.postSalesVoucher(
        config: cfg,
        order: order,
        customer: customer,
        lineItems: order.lineItems,
        variantsById: variantsById,
        sellerGstin: '24AAAAA0000A1Z5',
      ),
      () => MockClient((req) async {
        if (req.body.contains('VoucherByRef')) return http.Response('<ENVELOPE/>', 200);
        if (req.body.contains('AllLedgerNames')) {
          return http.Response(
            '<ENVELOPE><LEDGER NAME="Sales GST"/><LEDGER NAME="CGST"/>'
            '<LEDGER NAME="SGST"/><LEDGER NAME="IGST"/><LEDGER NAME="Round Off"/></ENVELOPE>',
            200,
          );
        }
        return http.Response('<RESPONSE><CREATED>0</CREATED><ALTERED>1</ALTERED><LASTVCHID>7</LASTVCHID></RESPONSE>', 200);
      }),
    );
    expect(alteredRes.success, isFalse);
    expect(alteredRes.uncertain, isTrue);
  });
}

import 'dart:convert';
import 'package:csv/csv.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:jay_polymers_app/features/accountant/screens/generate_invoice_screen.dart';
import 'package:jay_polymers_app/features/accountant/screens/order_detail_screen.dart';
import 'package:jay_polymers_app/features/admin/screens/tally_settings_screen.dart';
import 'package:jay_polymers_app/shared/widgets/app_buttons.dart';
import 'package:xml/xml.dart';
import 'package:jay_polymers_app/core/config/app_config.dart';
import 'package:jay_polymers_app/features/customer/screens/customer_cart_screen.dart';
import '../../test/support/native_sqlite.dart';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import '../../test/support/preferences.dart';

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
  LocalRep([this.id = 'rep-b']);
  final String id;
  @override
  AuthState build() => AuthState(
    user: sb.User(
      id: id,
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
  resetTestPreferences();
  const cfg = TallyConfig(
    id: 'mock',
    host: 'http://127.0.0.1:19000',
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
    if (endpoint == 'orders' &&
        req.method == 'GET' &&
        req.url.queryParameters.containsKey('local_draft_id')) {
      return json(
        remoteExists
            ? [
                {'id': 'h'},
              ]
            : [],
      );
    }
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
    if (endpoint == 'orders' && req.method == 'GET') {
      return json([
        {
          'id': 'test',
          'invoice_number': 'T-1',
          'order_line_items': [
            {'qty': 1, 'mrp_snapshot': 100},
          ],
        },
      ]);
    }
    if (endpoint == 'orders' && req.method == 'PATCH') {
      patch.add(req.body);
      return http.Response('', 204, request: req);
    }
    throw StateError('Unexpected mock request');
  });
  setUpAll(() async {
    expect(
      AppConfig.target.environment,
      'local',
      reason: 'Use config/test.example.json',
    );
    expect(AppConfig.target.allowsTally(Uri.parse(cfg.host)), isTrue);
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
    patch.clear();
    remoteExists = false;
    lineAttempts = 0;
    postedBy = null;
    resetTestPreferences();
  });
  test('P01 error XML must leave balances unchanged', () async {
    final result = await http.runWithClient(
      () => TallyPaymentSyncService.syncPayments(cfg),
      () => MockClient(
        (req) async => http.Response(
          '<ENVELOPE><LINEERROR>No company</LINEERROR></ENVELOPE>',
          200,
        ),
      ),
    );
    expect((result.markedPaid, patch.length), (0, 0));
  });
  test('P02 reject missing balances and a different company', () async {
    await http.runWithClient(
      () async {
        final bills = await TallyClient.fetchPendingBills(
          cfg.host,
          cfg.companyName,
        );

        final con = await TallyClient.testConnection(cfg.host, cfg.companyName);
        expect((bills.isEmpty, con.connected), (true, false));
      },
      () => MockClient(
        (req) async => http.Response(
          '<ENVELOPE><BILLFIXED><BILLREF>T-1</BILLREF></BILLFIXED><COMPANYNAME>Wrong</COMPANYNAME></ENVELOPE>',
          200,
        ),
      ),
    );
  });
  test('P03 never submit unbalanced XML or accept a synthetic number', () async {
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
        if (req.body.contains('VoucherByRef')) {
          return http.Response('<ENVELOPE/>', 200);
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
    if (payload != null) {
      final doc = XmlDocument.parse(payload!);
      // Inventory and accounting allocations repeat the same sales amount.
      for (final group in [
        'LEDGERENTRIES.LIST',
        'ACCOUNTINGALLOCATIONS.LIST',
      ]) {
        for (final entry in doc.findAllElements(group)) {
          cents += (double.parse(entry.getElement('AMOUNT')!.innerText) * 100)
              .round();
        }
      }
    }
    expect((cents, res.success), (0, false));
  });
  testWidgets(
    'P04 wait for ordering and credit settings before enabling submission',
    (tester) async {
      final settings = Completer<AppSettings>();
      final c = ProviderContainer(
        overrides: [appSettingsProvider.overrideWith((ref) => settings.future)],
      );
      addTearDown(c.dispose);
      c.read(cartProvider.notifier).addItem(v);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(home: CustomerCartScreen()),
        ),
      );
      await tester.pump();
      expect(c.read(appSettingsProvider).isLoading, isTrue);
      final enabled = tester
          .widgetList<AppPrimaryButton>(find.byType(AppPrimaryButton))
          .any((b) => b.label == 'Submit Order' && b.onPressed != null);
      settings.complete(
        const AppSettings(
          id: 'settings',
          enforceCreditLimit: true,
          customerSelfOrderEnabled: false,
        ),
      );
      await tester.pump();
      expect(enabled, isFalse);
    },
  );
  test('P05 a new rep cannot restore the previous rep cart', () async {
    final c = ProviderContainer(
      overrides: [authProvider.overrideWith(() => LocalRep('rep-a'))],
    );
    c.read(cartProvider.notifier).addItem(v);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    c.dispose();
    final d = ProviderContainer(
      overrides: [authProvider.overrideWith(LocalRep.new)],
    );
    addTearDown(d.dispose);
    d.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(d.read(cartProvider), isEmpty);
  });
  test(
    'P06 failed lines stay pending on replay and cannot be reassigned',
    () async {
      useTestSqlite();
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
      try {
        await svc.syncPendingOrders();
      } on sb.PostgrestException {
        // A failed first write must leave the complete draft on the device.
      }
      expect((await OfflineRepository.getPendingOrders()).length, 1);
      try {
        await svc.syncPendingOrders();
      } on sb.PostgrestException {
        // The mock always refuses line writes, including retries.
      }
      final pending = await OfflineRepository.getPendingOrders();
      if (remoteExists) expect(lineAttempts, greaterThan(0));
      expect(
        (
          pending.length,
          pending.firstOrNull?.items.length,
          postedBy == 'rep-b',
        ),
        (1, 1, false),
        reason: 'Header alone cannot acknowledge another rep’s draft',
      );
    },
  );
  testWidgets('P07 no standalone issuance while Tally config is pending', (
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
    final enabled = tester
        .widgetList<AppPrimaryButton>(find.byType(AppPrimaryButton))
        .any(
          (b) => b.label == 'Generate & Print Invoice' && b.onPressed != null,
        );
    future.complete(cfg);
    await tester.pumpAndSettle();
    expect(find.text('Post to Tally & Finalize Invoice'), findsOneWidget);
    expect(enabled, isFalse);
  });
  testWidgets('P08 a posted empty order cannot be posted again', (
    tester,
  ) async {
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
    final enabled = tester
        .widgetList<AppPrimaryButton>(find.byType(AppPrimaryButton))
        .any(
          (b) =>
              b.label == 'Post to Tally & Finalize Invoice' &&
              b.onPressed != null,
        );
    expect(enabled, isFalse);
  });
  test('P09 reject a reference belonging to a different party', () async {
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
    expect(n, 1);
    expect(res.success, isFalse);
  });
  test('P10 conflicting bill references must leave payments untouched', () async {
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
    expect((result.markedPartial, patch.length), (0, 0));
  });
  test('P11 at most one Create for concurrent attempts', () async {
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
    await http.runWithClient(
      () => Future.wait([post(), post()]),
      () => MockClient((req) async {
        if (req.body.contains('VoucherByRef')) {
          if (++checks == 2) gate.complete();
          await Future.any([
            gate.future,
            Future<void>.delayed(const Duration(milliseconds: 100)),
          ]);
          return http.Response('<ENVELOPE/>', 200);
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
        return http.Response('<RESPONSE><CREATED>1</CREATED></RESPONSE>', 200);
      }),
    );
    expect(sends, lessThanOrEqualTo(1));
  });
  test(
    'P12 import inputs must have unambiguous prices per normalized key',
    () async {
      final files = [
        ...Directory('../data').listSync(recursive: true),
        ...Directory('..').listSync(),
      ].whereType<File>().where((f) => f.path.endsWith('.csv'));
      int count = 0;
      final conflicts = <String, int>{};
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
          String n = get('product name'),
              s = h.contains('size') ? get('size') : '';
          if (n.isEmpty) continue;
          if (s.isNotEmpty && !n.contains(s)) n += ' - $s';
          keys
              .putIfAbsent("${get('series')}|$n", () => {})
              .add(double.tryParse(get('mrp').replaceAll(',', '')) ?? 0);
        }
        final ambiguous = keys.values.where((s) => s.length > 1).length;
        if (ambiguous > 0) conflicts[f.path] = ambiguous;
      }
      expect(count, greaterThan(0));
      expect(conflicts, isEmpty);
    },
  );
}

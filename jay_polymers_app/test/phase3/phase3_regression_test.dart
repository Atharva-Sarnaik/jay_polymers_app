import 'package:jay_polymers_app/core/db/checkout_review.dart';
import 'dart:async';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:xml/xml.dart';

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/config/app_config.dart';
import 'package:jay_polymers_app/core/config/app_settings_provider.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/pricing/money_engine.dart';
import 'package:jay_polymers_app/core/providers/connectivity_provider.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/core/tally/tally_invoice_pdf.dart';
import 'package:jay_polymers_app/core/tally/tally_payment_sync.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/features/rep/screens/cart_screen.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _RepAuth extends AuthNotifier {
  @override
  AuthState build() => const AuthState(
        user: sb.User(
          id: 'rep-user-1',
          appMetadata: {'app_role': 'employee'},
          userMetadata: {},
          aud: 'authenticated',
          createdAt: '',
        ),
        role: AppRole.employee,
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory sharedTempDir;
  setUp(() async {
    sharedTempDir = await Directory.systemTemp.createTemp('jay_p3_reg_');
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(File('${sharedTempDir.path}/db.sqlite')));
  });
  tearDown(() async {
    await LocalDatabase.instance.closeAndReset();
    if (await sharedTempDir.exists()) await sharedTempDir.delete(recursive: true);
  });

  test('F01 & F05: 100 taxable at 12% yields 112.00 payable across MoneyEngine, PaymentSync, and PDF', () async {
    final quote = MoneyEngine.computeQuote(
      lines: const [
        MoneyLineInput(variantId: 'v1', qty: 1, mrp: 100.0, gstRatePct: 12.0),
      ],
    );
    expect(quote.taxablePaise, 10000);
    expect(quote.cgstPaise, 600);
    expect(quote.sgstPaise, 600);
    expect(quote.igstPaise, 0);
    expect(quote.totalTaxPaise, 1200);
    expect(quote.payablePaise, 11200);

    final syncTotal = TallyPaymentSyncService.computeOrderGrandTotal(
      orderDiscountPct: 0,
      lineItems: [
        {
          'variant_id': 'v1',
          'qty': 1,
          'mrp_snapshot': 100.0,
          'std_discount_rate_snapshot': 0.0,
          'additional_discount_rate': 0.0,
          'variants': {'gst_rate_pct': 12.0},
        },
      ],
    );
    expect(syncTotal, 112.0);

    final v = Variant(
      id: 'v1',
      seriesId: 's1',
      name: 'Pipe 100',
      mrp: 100.0,
      gstRatePct: 12.0,
      createdAt: DateTime(2026),
    );
    final order = Order(
      id: '00000000-0000-0000-0000-000000000001',
      customerId: 'c1',
      status: 'INVOICED',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      taxablePaise: quote.taxablePaise,
      totalTaxPaise: quote.totalTaxPaise,
      cgstPaise: quote.cgstPaise,
      sgstPaise: quote.sgstPaise,
      igstPaise: quote.igstPaise,
      roundOffPaise: quote.roundOffPaise,
      payablePaise: quote.payablePaise,
    );
    final pdfBytes = await TallyInvoicePdf.build(
      invoiceNumber: 'INV-1',
      order: order,
      customer: const Customer(id: 'c1', name: 'Dealer A'),
      lineItems: [
        OrderLineItem(id: 'l1', orderId: 'o1', variantId: 'v1', qty: 1, mrpSnapshot: 100.0, gstRatePct: 12.0),
      ],
      variantsById: {'v1': v},
      settings: const AppSettings(id: 's1', sellerGstin: '27ABCDE1234F1Z5'),
    );
    expect(pdfBytes, isNotEmpty);
  });

  test('F08: Two stackable 10% extra discounts on 100 produce 81.00 before tax', () {
    final q = MoneyEngine.computeQuote(
      orderDiscountPct: 10.0,
      roundOffEnabled: false,
      lines: const [
        MoneyLineInput(
          variantId: 'v1',
          qty: 1,
          mrp: 100.0,
          stdDiscountPct: 0.0,
          additionalDiscountPct: 10.0,
          gstRatePct: 18.0,
        ),
      ],
    );
    expect(q.taxablePaise, 8100);
    expect(q.totalTaxPaise, 1458);
    expect(q.payablePaise, 9558);
  });

  test('F05: Odd paise CGST/SGST split, mixed slabs, and rounding on vs off', () {
    final qOff = MoneyEngine.computeQuote(
      roundOffEnabled: false,
      lines: const [
        MoneyLineInput(variantId: 'odd', qty: 1, mrp: 1.0, gstRatePct: 5.0),
        MoneyLineInput(variantId: 'mix', qty: 3, mrp: 33.33, stdDiscountPct: 12.5, gstRatePct: 12.0),
      ],
    );
    expect(qOff.lines[0].taxPaise, 5);
    expect(qOff.lines[0].cgstPaise + qOff.lines[0].sgstPaise, 5);
    expect(qOff.cgstPaise + qOff.sgstPaise, qOff.totalTaxPaise);
    expect(qOff.roundOffPaise, 0);

    final qOn = MoneyEngine.computeQuote(
      roundOffEnabled: true,
      lines: const [
        MoneyLineInput(variantId: 'odd', qty: 1, mrp: 1.0, gstRatePct: 5.0),
        MoneyLineInput(variantId: 'mix', qty: 3, mrp: 33.33, stdDiscountPct: 12.5, gstRatePct: 12.0),
      ],
    );
    expect(qOn.payablePaise % 100, 0);
    expect(qOn.payablePaise - (qOn.taxablePaise + qOn.totalTaxPaise), qOn.roundOffPaise);
  });

  test('A09: Standard 12-unit pack rejects 13 in enforced mode and allows when disabled', () {
    final v = Variant(
      id: 'v12',
      seriesId: 's1',
      name: 'Pack 12',
      mrp: 10,
      stdPkgQty: 12,
      createdAt: DateTime(2026),
    );
    expect(MoneyEngine.validatePackageQty(variant: v, qty: 13, enforcePkgMultiples: true), isNotNull);
    expect(MoneyEngine.validatePackageQty(variant: v, qty: 24, enforcePkgMultiples: true), isNull);
    expect(MoneyEngine.validatePackageQty(variant: v, qty: 13, enforcePkgMultiples: false), isNull);
  });

  testWidgets('B04 & O01: Rep CartScreen delayed online submission preserves switched activeCustomer B', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const a = Customer(id: 'dealer-A', name: 'Dealer A', isUnlimitedCredit: true);
    const b = Customer(id: 'dealer-B', name: 'Dealer B', isUnlimitedCredit: true);
    final pipe = Variant(id: 'pipe', seriesId: 's1', name: 'Pipe', mrp: 100, createdAt: DateTime(2026));
    final done = Completer<OrderSubmissionResult>();
    String? capturedDraftId;
    final visible = StateProvider<bool>((ref) => true);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        authProvider.overrideWith(() => _RepAuth()),
        activeCustomerProvider.overrideWith((ref) => a),
        appSettingsProvider.overrideWith((ref) async => const AppSettings(id: 's1', enforceCreditLimit: false)),
        isOnlineProvider.overrideWithValue(true),
        checkoutReviewProvider.overrideWithValue(null), // This fixture supplies its own offline/test transport.
        repOnlineSubmitProvider.overrideWithValue(({required customerId, required localDraftId, required items}) {
          expect(customerId, 'dealer-A');
          expect(items.single.qty, 2);
          capturedDraftId = localDraftId;
          return done.future;
        }),
      ],
      child: Consumer(builder: (_, ref, _) {
        return MaterialApp(
          home: ref.watch(visible) ? const CartScreen(customerId: 'dealer-A') : const Scaffold(),
        );
      }),
    ));

    final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    c.read(cartProvider.notifier).setVariantQty(pipe, 2);
    await tester.pumpAndSettle();

    final submitBtn = find.text('Submit Order');
    await tester.ensureVisible(submitBtn);
    await tester.tap(submitBtn);
    await tester.pump();

    // Dispose screen and switch Rep's active customer to Dealer B mid-flight
    c.read(visible.notifier).state = false;
    c.read(activeCustomerProvider.notifier).state = b;
    await tester.pumpAndSettle();

    done.complete(OrderSubmissionResult.fromRpc({
      'order_id': 'rem-rep-1',
      'customer_id': 'dealer-A',
      'submitted_by_user_id': 'rep-user-1',
      'local_draft_id': capturedDraftId,
      'deduplicated': false,
      'items': [{'variant_id': 'pipe', 'qty': 2}],
      'line_count': 1,
    }));
    await tester.pumpAndSettle();

    expect(c.read(activeCustomerProvider)?.id, 'dealer-B');
    expect(c.read(cartProvider), isEmpty);
  });

  test('F01 & F04: Saved 12% order posts -112.00 and CGST/SGST 6.00 even after catalog changes to 18%', () async {
    const config = TallyConfig(
      id: 'test',
      host: 'http://127.0.0.1:19000',
      companyName: 'Sandbox & Co',
    );
    const line = OrderLineItem(
      id: 'l',
      orderId: '12345678-test',
      variantId: 'v',
      variantName: 'Pipe',
      qty: 1,
      mrpSnapshot: 100,
      gstRatePct: 12,
      lineTaxablePaise: 10000,
      lineTaxPaise: 1200,
      lineTotalPaise: 11200,
    );
    final time = DateTime(2026);
    final order = Order(
      id: line.orderId,
      customerId: 'c',
      status: 'DISCOUNTED',
      acceptedPayablePaise: 11200,
      payablePaise: 11200,
      taxablePaise: 10000,
      totalTaxPaise: 1200,
      cgstPaise: 600,
      sgstPaise: 600,
      igstPaise: 0,
      roundOffPaise: 0,
      taxRegime: 'LOCAL',
      createdAt: time,
      updatedAt: time,
      lineItems: const [line],
    );
    final requests = <XmlDocument>[];
    const customer = Customer(id: 'c', name: 'Sandbox dealer');
    final variants = {
      'v': Variant(
        id: 'v',
        name: 'Pipe',
        seriesId: 's',
        mrp: 100,
        gstRatePct: 18,
        createdAt: time,
      ),
    };
    final result = await http.runWithClient(
      () => TallyClient.postSalesVoucher(
        config: config,
        order: order,
        customer: customer,
        lineItems: order.lineItems,
        sellerGstin: '',
        variantsById: variants,
      ),
      () => MockClient((req) async {
        final doc = XmlDocument.parse(req.body);
        requests.add(doc);
        if (req.body.contains('VoucherByRef')) {
          return http.Response(
            '<ENVELOPE><SVCURRENTCOMPANY>Sandbox &amp; Co</SVCURRENTCOMPANY><BODY><DATA/></BODY></ENVELOPE>',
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
          final now = DateTime.now();
          final y = now.year.toString().padLeft(4, '0');
          final m = now.month.toString().padLeft(2, '0');
          final d = now.day.toString().padLeft(2, '0');
          return http.Response(
            '<ENVELOPE><SVCURRENTCOMPANY>Sandbox &amp; Co</SVCURRENTCOMPANY>'
            '<VOUCHER><VOUCHERNUMBER>SAFE-1</VOUCHERNUMBER>'
            '<GUID>test-guid</GUID><MASTERID>7</MASTERID>'
            '<PARTYLEDGERNAME>Sandbox dealer</PARTYLEDGERNAME>'
            '<REFERENCE>ORD-${order.id.toUpperCase()}</REFERENCE>'
            '<VOUCHERTYPENAME>Sales</VOUCHERTYPENAME>'
            '<AMOUNT>112.00</AMOUNT><DATE>$y$m$d</DATE>'
            '</VOUCHER></ENVELOPE>',
            200,
          );
        }
        return http.Response('<RESPONSE><CREATED>1</CREATED><LASTVCHID>7</LASTVCHID></RESPONSE>', 200);
      }),
    );
    final vouchers = requests.expand((doc) => doc.findAllElements('VOUCHER')).toList();
    expect(vouchers.length, 1);
    final amounts = <String?, String?>{
      for (final node in vouchers.single.findAllElements('LEDGERENTRIES.LIST'))
        node.getElement('LEDGERNAME')?.innerText: node.getElement('AMOUNT')?.innerText,
    };
    expect(amounts['Sandbox dealer'], '-112.00');
    expect(amounts['CGST'], '6.00');
    expect(amounts['SGST'], '6.00');
    expect(result.success, isTrue, reason: result.error);
  });

  test('F10: TallyClient blocks AMBIGUOUS taxRegime before sending any XML', () async {
    const config = TallyConfig(id: 'test', host: 'http://127.0.0.1:19000', companyName: 'Sandbox & Co');
    final time = DateTime(2026);
    final order = Order(
      id: '12345678-ambig',
      customerId: 'c',
      status: 'DISCOUNTED',
      taxRegime: 'AMBIGUOUS',
      createdAt: time,
      updatedAt: time,
    );
    final res = await TallyClient.postSalesVoucher(
      config: config,
      order: order,
      customer: const Customer(id: 'c', name: 'Ambiguous Dealer'),
      lineItems: [OrderLineItem(id: 'l', orderId: order.id, variantId: 'v', qty: 1, mrpSnapshot: 100)],
      sellerGstin: '27ABCDE1234F1Z5',
      variantsById: const {},
    );
    expect(res.success, isFalse);
    expect(res.error, contains('AMBIGUOUS'));
  });

  test('C.2 & C.5: Restored cart preserves gstRatePct, tallyUnit, and stable pending localDraftId', () async {
    SharedPreferences.setMockInitialValues({});
    const dealer = Customer(id: 'dealer-c2', name: 'Dealer C2');
    final c1 = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _RepAuth()),
      activeCustomerProvider.overrideWith((ref) => dealer),
    ]);
    final cart1 = c1.read(cartProvider.notifier);
    final v = Variant(
      id: 'v-12',
      seriesId: 's1',
      name: 'Special Pipe',
      mrp: 100,
      gstRatePct: 12.0,
      tallyUnit: 'Box',
      createdAt: DateTime(2026),
    );
    cart1.setVariantQty(v, 3);
    final id1 = await cart1.ensurePendingDraftId();
    final id2 = cart1.getOrCreatePendingDraftId();
    expect(id1, id2);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    c1.dispose();

    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();
    final c2 = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _RepAuth()),
      activeCustomerProvider.overrideWith((ref) => dealer),
    ]);
    c2.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final restored = c2.read(cartProvider).single;
    expect(restored.variant.gstRatePct, 12.0);
    expect(restored.variant.tallyUnit, 'Box');
    expect(restored.qty, 3);
    expect(AppConfig.target.environment, 'local');
    final retryId = c2.read(cartProvider.notifier).getOrCreatePendingDraftId();
    expect(retryId, id1, reason: 'Retry after restart must preserve the pre-network request ID');
    c2.dispose();
  });

  test('A4: TallyInvoicePdf.computeDisplayModel preserves saved 12% GST, interstate w/o buyer GSTIN, and AMBIGUOUS block', () {
    final time = DateTime(2026);
    const savedLine = OrderLineItem(
      id: 'l1',
      orderId: '12345678-pdf',
      variantId: 'v1',
      variantName: 'Pipe',
      qty: 1,
      mrpSnapshot: 100,
      gstRatePct: 12,
      lineTaxablePaise: 10000,
      lineTaxPaise: 1200,
      lineTotalPaise: 11200,
    );
    final savedOrder = Order(
      id: savedLine.orderId,
      customerId: 'c1',
      status: 'DISCOUNTED',
      taxablePaise: 10000,
      totalTaxPaise: 1200,
      cgstPaise: 600,
      sgstPaise: 600,
      igstPaise: 0,
      roundOffPaise: 0,
      payablePaise: 11200,
      taxRegime: 'LOCAL',
      createdAt: time,
      updatedAt: time,
      lineItems: const [savedLine],
    );
    final mutatedCatalog = {
      'v1': Variant(id: 'v1', seriesId: 's1', name: 'Pipe', mrp: 999, gstRatePct: 18, createdAt: time),
    };
    final localModel = TallyInvoicePdf.computeDisplayModel(
      order: savedOrder,
      customer: const Customer(id: 'c1', name: 'Dealer A'),
      lineItems: const [savedLine],
      variantsById: mutatedCatalog,
      sellerGstin: '27ABCDE1234F1Z5',
    );
    expect(localModel.taxablePaise, 10000);
    expect(localModel.cgstPaise, 600);
    expect(localModel.sgstPaise, 600);
    expect(localModel.igstPaise, 0);
    expect(localModel.payablePaise, 11200);
    expect(localModel.rows.single[6], '12%');

    // Explicit interstate with NO buyer GSTIN
    final igstOrder = Order(
      id: '12345678-igst',
      customerId: 'c2',
      status: 'DISCOUNTED',
      taxablePaise: 10000,
      totalTaxPaise: 1200,
      cgstPaise: 0,
      sgstPaise: 0,
      igstPaise: 1200,
      roundOffPaise: 0,
      payablePaise: 11200,
      taxRegime: 'INTERSTATE',
      createdAt: time,
      updatedAt: time,
      lineItems: const [savedLine],
    );
    final igstModel = TallyInvoicePdf.computeDisplayModel(
      order: igstOrder,
      customer: const Customer(id: 'c2', name: 'Interstate Unreg', stateCode: '24', gstRegistrationType: 'UNREGISTERED'),
      lineItems: const [savedLine],
      variantsById: mutatedCatalog,
      sellerGstin: '27ABCDE1234F1Z5',
    );
    expect(igstModel.isInterState, isTrue);
    expect(igstModel.igstPaise, 1200);
    expect(igstModel.cgstPaise, 0);
    expect(igstModel.sgstPaise, 0);

    // AMBIGUOUS must throw before generating PDF
    final ambigOrder = Order(
      id: '12345678-ambig',
      customerId: 'c3',
      status: 'DRAFT',
      taxRegime: 'AMBIGUOUS',
      createdAt: time,
      updatedAt: time,
    );
    expect(
      () => TallyInvoicePdf.computeDisplayModel(
        order: ambigOrder,
        customer: const Customer(id: 'c3', name: 'Ambig'),
        lineItems: const [savedLine],
        variantsById: mutatedCatalog,
        sellerGstin: '',
      ),
      throwsStateError,
    );
  });
}

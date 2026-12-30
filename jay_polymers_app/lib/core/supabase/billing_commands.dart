import 'dart:typed_data';
import 'dart:convert';
import '../supabase/storage_service.dart';
import '../supabase/supabase_client.dart';
import '../tally/tally_capability.dart';
import '../tally/tally_gateway.dart';
import '../tally/tally_invoice_pdf.dart';
import '../../shared/models/models.dart';

final class BillingFailure implements Exception {
  const BillingFailure(this.recovery);
  final String recovery;
}

abstract final class BillingCommands {
  static Future<Map<String, String>> profile(
    String gstin, {
    Map<String, String>? save,
    Map<String, String>? expected,
  }) async {
    final result = await supabase.rpc(
      'invoice_print_profile',
      params: {
        'p_gstin': gstin,
        if (save != null) 'p_save': save,
        if (expected != null) 'p_expected': expected,
      },
    );
    return Map<String, String>.from(result as Map);
  }

  static Future<String> createChit(String orderId) async {
    final response = await supabase.functions.invoke(
      'generate-chit',
      body: {'order_id': orderId},
    );
    if (response.status != 200)
      throw const BillingFailure('Check the saved chit.');
    return response.data['chit_url'] as String;
  }

  static Future<void> discount(
    Order order,
    bool flat,
    num rate,
    List<Map<String, dynamic>> lines,
  ) async {
    await supabase.rpc(
      'apply_discounts_atomic',
      params: {
        'p_order_id': order.id,
        'p_use_order_flat': flat,
        'p_order_discount_pct': rate,
        'p_line_discounts': lines,
        'p_expected_revision': order.currentPriceRevision,
      },
    );
  }

  /// Maps known pre-send `reserve_invoice_day` / `issue_invoice` failures to
  /// clear actionable guidance. Post-reservation errors keep safe recovery text.
  static String? describeReserveError(Object error) {
    final lower = error.toString().toLowerCase();
    if (lower.contains('tally route or master setup required')) {
      return 'Tally setup incomplete: map the dealer’s Tally Ledger Name and every item’s Tally Stock Item Name in Tally Sync, and verify Company Name, Sales Voucher Type, and Sales Ledger in Tally Settings.';
    }
    if (lower.contains('incomplete seller profile')) {
      return 'Seller profile incomplete: fill Company Name, Seller GSTIN, and Seller Address in Business Settings.';
    }
    if (lower.contains('order not ready for issuance')) {
      return 'Order is not ready for invoicing: generate the warehouse chit first (if required), confirm discounts/tax are saved, and refresh the order.';
    }
    if (lower.contains('stale order')) {
      return 'This order was updated elsewhere. Refresh the order before generating the invoice.';
    }
    if (lower.contains('customer inactive or credit exceeded')) {
      return 'Dealer account is inactive or exceeds its configured credit limit.';
    }
    if (lower.contains('issuer not authorized or stale')) {
      return 'Invoice / Tally mode configuration changed or is unauthorized. Refresh Tally Settings and try again.';
    }
    if (lower.contains('original tally route required')) {
      return 'Tally configuration changed after reservation. Restore the original Tally route before verifying or finishing.';
    }
    if (lower.contains('invalid invoice print details')) {
      return 'Invalid delivery or reference details. Check field lengths and try again.';
    }
    if (lower.contains('forbidden')) {
      return 'Only active Admin or Accountant accounts can issue invoices.';
    }
    return null;
  }

  /// Null indicates a completed voucher verification with no print request.
  static Future<Uint8List?> issue(
    Order order,
    TallyCapabilityState capability, {
    Map<String, String> details = const {},
  }) async {
    var recovery =
        'Refresh the order and verify the original invoice before retrying.';
    try {
      Future<Map<String, dynamic>> reserve() async {
        try {
          return Map<String, dynamic>.from(
            await supabase.rpc(
                  'reserve_invoice_day',
                  params: {
                    'p_order': order.id,
                    'p_revision': order.currentPriceRevision,
                    'p_details': details,
                    'p_mode': capability.issuerMode.name.toUpperCase(),
                    'p_version': capability.configVersion,
                  },
                )
                as Map,
          );
        } catch (e) {
          final friendly = describeReserveError(e);
          if (friendly != null) throw BillingFailure(friendly);
          rethrow;
        }
      }
      var job = await reserve();
      final snap = job['snapshot'] as Map<String, dynamic>;
      final frozen = Order.fromJson(snap['order']);
      final customer = Customer.fromJson(snap['customer']);
      final settings = AppSettings.fromJson(snap['settings']);
      final variants = <String, Variant>{
        for (final l in snap['order']['order_line_items'])
          l['variant_id'] as String: Variant.fromJson(l['variants']),
      };
      recovery = 'Check the original voucher with accounting. Do not resend.';
      final tally = job['issuer'] == 'TALLY';
      if (tally && job['state'] != 'PDF_PENDING') {
        final cfg = capability.tallyConfig;
        if (cfg == null ||
            cfg.configVersion != job['config_version'] ||
            cfg.companyName != job['company']) {
          throw StateError(
            'Original Tally configuration required for verification.',
          );
        }
        final gateway = TallyGateway.forConfig(cfg);
        if (gateway is! DirectTallyGateway) {
          throw StateError('Tally posting route unavailable.');
        }
        if (job['state'] == 'CLAIMED') {
          final token = job['token'];
          if (token == null) {
            throw StateError(
              'Another invoice claim is active. Check again in two minutes.',
            );
          }
          var crossed = false;
          final result = await gateway.postSalesVoucher(
            config: cfg,
            order: frozen,
            customer: customer,
            lineItems: frozen.lineItems,
            variantsById: variants,
            sellerGstin: settings.sellerGstin,
            authorizeSend: () async {
              await supabase.rpc(
                'invoice_event',
                params: {
                  'p_order': order.id,
                  'p_action': 'SEND',
                  'p_token': token,
                },
              );
              crossed = true;
            },
          );
          if (!crossed) {
            throw StateError(
              result.error ?? 'Could not authorize the voucher.',
            );
          }
        }
        Map<String, dynamic> evidence;
        try {
          evidence = await gateway.readInvoice(cfg.companyName, frozen);
        } catch (e) {
          evidence = {'error': 'readback unavailable'};
        }
        final stage = await supabase.rpc(
          'invoice_event',
          params: {
            'p_order': order.id,
            'p_action': 'READBACK',
            'p_data': evidence,
          },
        );
        if (stage == 'UNAVAILABLE') {
          recovery =
              'Tally verification unavailable. Retry verification only. No voucher was resent.';
          throw BillingFailure(recovery);
        }
        if (stage == 'REVIEW') {
          throw StateError(
            'Accounting review required. Check the original voucher in Tally. No resend allowed.',
          );
        }
        if (stage == 'READY') return null;
        job = await reserve();
      }
      if (job['state'] == 'PDF_PENDING') {
        final snapshot = job['snapshot'] as Map<String, dynamic>;
        var day = snapshot['ledger_day'] as Map<String, dynamic>?;
        if (tally && snapshot['requires_day'] == true && day == null) {
          recovery =
              'Voucher confirmed. Check Tally balances and retry the PDF. Do not repost.';
          final cfg = capability.tallyConfig;
          if (cfg == null ||
              cfg.companyName != job['company'] ||
              cfg.configVersion != job['config_version']) {
            throw BillingFailure(recovery);
          }
          final gateway = TallyGateway.forConfig(cfg);
          if (gateway is! DirectTallyGateway) throw BillingFailure(recovery);
          final observed = await gateway.readLedgerDay(
            cfg.companyName,
            snapshot['customer']['tally_guid'],
            job['evidence'],
          );
          // Another device may already have frozen the original statement.
          day = Map<String, dynamic>.from(
            await supabase.rpc(
                  'freeze_invoice_day',
                  params: {
                    'p_order': order.id,
                    'p_job': job['id'],
                    'p_version': cfg.configVersion,
                    'p_day': observed,
                  },
                )
                as Map,
          );
        }
        recovery =
            'Invoice reserved. Resume PDF publication for this order only.';
        final bytes = await TallyInvoicePdf.build(
          invoiceNumber: job['number'],
          order: frozen,
          customer: customer,
          lineItems: frozen.lineItems,
          variantsById: variants,
          settings: settings,
          invoiceDate: frozen.invoicedAt,
          standalone: !tally,
          ledgerDay: day,
          details: Map<String, String>.from(snap['print'] as Map? ?? const {}),
        );
        final response = await supabase.functions.invoke(
          'generate-invoice',
          body: {
            'order_id': order.id,
            'revision': order.currentPriceRevision,
            'job_id': job['id'],
            'document': base64Encode(bytes),
          },
        );
        if (response.status != 200) {
          throw StateError('PDF pending. Retry publication.');
        }
      } else if (job['state'] != 'READY') {
        throw StateError('Invoice pending.');
      }
      recovery =
          'Invoice issued. Reprint from the order without issuing again.';
      final bytes = await StorageService.downloadOrderInvoiceBytes(order.id);

      return bytes;
    } on BillingFailure {
      rethrow;
    } catch (_) {
      throw BillingFailure(recovery);
    }
  }
}

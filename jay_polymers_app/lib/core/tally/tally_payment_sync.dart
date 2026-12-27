import '../../shared/models/models.dart';
import '../supabase/supabase_client.dart';
import 'tally_client.dart';

class TallyPaymentProposal {
  final String orderId;
  final String invoiceNumber;
  final String currentStatus;
  final String proposedStatus;
  final double grandTotal;
  final double proposedPaidAmount;

  const TallyPaymentProposal({
    required this.orderId,
    required this.invoiceNumber,
    required this.currentStatus,
    required this.proposedStatus,
    required this.grandTotal,
    required this.proposedPaidAmount,
  });
}

class TallyPaymentSyncResult {
  final int checkedCount;
  final int markedPaid;
  final int markedPartial;
  final int wouldMarkPaid;
  final int wouldMarkPartial;
  final bool previewOnly;
  final String? error;
  final List<TallyPaymentProposal> proposals;

  const TallyPaymentSyncResult({
    required this.checkedCount,
    this.markedPaid = 0,
    this.markedPartial = 0,
    this.wouldMarkPaid = 0,
    this.wouldMarkPartial = 0,
    this.previewOnly = true,
    this.error,
    this.proposals = const [],
  });
}

class TallyPaymentSyncService {
  TallyPaymentSyncService._();

  /// Computes the rounded grand total for an order using each line item's
  /// `variants.gst_rate_pct` (falling back to 18% if missing), matching
  /// `TallyClient.postSalesVoucher` and `TallyInvoicePdf.build`.
  static double computeOrderGrandTotal({
    required List<dynamic> lineItems,
    required double orderDiscountPct,
  }) {
    double taxableTotal = 0;
    double totalTax = 0;

    for (final item in lineItems) {
      final mrp = (item['mrp_snapshot'] as num).toDouble();
      final stdDisc = (item['std_discount_rate_snapshot'] as num?)?.toDouble() ?? 0;
      final addlDisc = (item['additional_discount_rate'] as num?)?.toDouble() ?? 0;
      final qty = (item['qty'] as int?) ?? 0;
      final variantMap = item['variants'] as Map<String, dynamic>?;
      final gstRate = (variantMap?['gst_rate_pct'] as num?)?.toDouble() ?? 18.0;

      final effectiveRate =
          mrp * (1 - stdDisc / 100) * (1 - addlDisc / 100) * (1 - orderDiscountPct / 100);
      final lineAmount = double.parse((effectiveRate * qty).toStringAsFixed(2));
      taxableTotal += lineAmount;
      totalTax += lineAmount * (gstRate / 100);
    }

    taxableTotal = double.parse(taxableTotal.toStringAsFixed(2));
    totalTax = double.parse(totalTax.toStringAsFixed(2));
    return (taxableTotal + totalTax).roundToDouble();
  }

  /// Phase 1: Strictly PREVIEW-ONLY reconciliation against Tally's `Bills Receivable`.
  /// Never writes to `orders.payment_status` or `orders.paid_amount`.
  static Future<TallyPaymentSyncResult> syncPayments(TallyConfig cfg) async {
    if (!cfg.isEnabled) {
      return const TallyPaymentSyncResult(
        checkedCount: 0,
        error: 'Tally mode is disabled.',
      );
    }

    try {
      final pendingBills = await TallyClient.fetchPendingBills(cfg.host, cfg.companyName);
      final billsByRef = <String, TallyPendingBill>{
        for (final b in pendingBills) b.billRef.toLowerCase(): b,
      };

      final ordersData = await supabase
          .from('orders')
          .select(
            'id, invoice_number, payment_status, paid_amount, order_discount_pct, '
            'order_line_items(qty, mrp_snapshot, std_discount_rate_snapshot, additional_discount_rate, variants(gst_rate_pct))',
          )
          .eq('tally_sync_status', 'POSTED')
          .neq('payment_status', 'PAID');

      int checked = 0;
      int wouldPaid = 0;
      int wouldPartial = 0;
      final proposals = <TallyPaymentProposal>[];

      for (final row in (ordersData as List)) {
        final orderId = row['id'] as String;
        final invNum = (row['invoice_number'] as String?)?.trim();
        if (invNum == null || invNum.isEmpty) continue;

        checked++;

        final items = (row['order_line_items'] as List? ?? []);
        final orderDisc = (row['order_discount_pct'] as num?)?.toDouble() ?? 0;
        final grandTotal = computeOrderGrandTotal(
          lineItems: items,
          orderDiscountPct: orderDisc,
        );

        final pending = billsByRef[invNum.toLowerCase()];
        final currentStatus = row['payment_status'] as String? ?? 'UNPAID';

        if (pending == null || pending.pendingAmount <= 0.5) {
          wouldPaid++;
          proposals.add(TallyPaymentProposal(
            orderId: orderId,
            invoiceNumber: invNum,
            currentStatus: currentStatus,
            proposedStatus: 'PAID',
            grandTotal: grandTotal,
            proposedPaidAmount: grandTotal,
          ));
        } else if (pending.pendingAmount < grandTotal - 1.0) {
          final paidAmt = double.parse((grandTotal - pending.pendingAmount).toStringAsFixed(2));
          final currentPaid = (row['paid_amount'] as num?)?.toDouble() ?? 0;
          if (currentStatus != 'PARTIAL' || (paidAmt - currentPaid).abs() > 0.5) {
            wouldPartial++;
            proposals.add(TallyPaymentProposal(
              orderId: orderId,
              invoiceNumber: invNum,
              currentStatus: currentStatus,
              proposedStatus: 'PARTIAL',
              grandTotal: grandTotal,
              proposedPaidAmount: paidAmt,
            ));
          }
        }
      }

      return TallyPaymentSyncResult(
        checkedCount: checked,
        markedPaid: 0,
        markedPartial: 0,
        wouldMarkPaid: wouldPaid,
        wouldMarkPartial: wouldPartial,
        previewOnly: true,
        proposals: proposals,
      );
    } catch (e) {
      return TallyPaymentSyncResult(
        checkedCount: 0,
        markedPaid: 0,
        markedPartial: 0,
        previewOnly: true,
        error: e.toString(),
      );
    }
  }
}

import '../../shared/models/models.dart';
import '../pricing/money_engine.dart';
import '../supabase/supabase_client.dart';
import 'tally_client.dart';
import 'tally_gateway.dart';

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

  /// Computes the rounded grand total for an order using `MoneyEngine`
  /// (fixed-precision paise arithmetic matching PostgreSQL `compute_order_quote_internal`).
  static double computeOrderGrandTotal({
    required List<dynamic> lineItems,
    required double orderDiscountPct,
    bool roundOffEnabled = true,
  }) {
    final quote = MoneyEngine.computeQuote(
      orderDiscountPct: orderDiscountPct,
      roundOffEnabled: roundOffEnabled,
      lines: lineItems.map((item) {
        final variantMap = item['variants'] as Map<String, dynamic>?;
        final gstRate = (item['gst_rate_pct_snapshot'] as num?)?.toDouble() ??
            (variantMap?['gst_rate_pct'] as num?)?.toDouble() ??
            18.0;
        return MoneyLineInput(
          variantId: (item['variant_id'] as String?) ?? '',
          qty: (item['qty'] as int?) ?? 0,
          mrp: (item['mrp_snapshot'] as num).toDouble(),
          stdDiscountPct: (item['std_discount_rate_snapshot'] as num?)?.toDouble() ?? 0,
          additionalDiscountPct: (item['additional_discount_rate'] as num?)?.toDouble() ?? 0,
          gstRatePct: gstRate,
        );
      }).toList(),
    );
    return quote.payableRupees;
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
      final gateway = TallyGateway.forConfig(cfg);
      final pendingBills = await gateway.fetchPendingBills(cfg.companyName);
      final billsByRef = <String, TallyPendingBill>{
        for (final b in pendingBills) b.billRef.toLowerCase(): b,
      };

      final ordersData = await supabase
          .from('orders')
          .select(
            'id, invoice_number, payment_status, paid_amount, order_discount_pct, '
            'payable_paise, taxable_paise, total_tax_paise, round_off_paise, '
            'order_line_items(variant_id, qty, mrp_snapshot, std_discount_rate_snapshot, additional_discount_rate, gst_rate_pct_snapshot, variants(gst_rate_pct))',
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

        final storedPayable = (row['payable_paise'] as num?)?.toInt();
        final items = (row['order_line_items'] as List? ?? []);
        final orderDisc = (row['order_discount_pct'] as num?)?.toDouble() ?? 0;
        final grandTotal = storedPayable != null
            ? storedPayable / 100.0
            : computeOrderGrandTotal(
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

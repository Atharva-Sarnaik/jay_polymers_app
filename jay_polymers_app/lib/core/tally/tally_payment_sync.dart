import '../../shared/models/models.dart';
import '../supabase/supabase_client.dart';
import 'tally_client.dart';

class TallyPaymentSyncResult {
  final int checkedCount;
  final int markedPaid;
  final int markedPartial;

  const TallyPaymentSyncResult({
    required this.checkedCount,
    required this.markedPaid,
    required this.markedPartial,
  });
}

class TallyPaymentSyncService {
  TallyPaymentSyncService._();

  /// Reconciles unpaid/partial Tally-posted orders in Supabase against
  /// Tally's live `Bills Receivable` report.
  static Future<TallyPaymentSyncResult> syncPayments(TallyConfig cfg) async {
    final pendingBills = await TallyClient.fetchPendingBills(cfg.host, cfg.companyName);
    final billsByRef = <String, TallyPendingBill>{
      for (final b in pendingBills) b.billRef.toLowerCase(): b,
    };

    final ordersData = await supabase
        .from('orders')
        .select(
          'id, invoice_number, payment_status, paid_amount, order_discount_pct, '
          'order_line_items(qty, mrp_snapshot, std_discount_rate_snapshot, additional_discount_rate)',
        )
        .eq('tally_sync_status', 'POSTED')
        .neq('payment_status', 'PAID');

    int checked = 0;
    int markedPaid = 0;
    int markedPartial = 0;

    for (final row in (ordersData as List)) {
      final orderId = row['id'] as String;
      final invNum = (row['invoice_number'] as String?)?.trim();
      if (invNum == null || invNum.isEmpty) continue;

      checked++;

      // Compute order grand total (incl. 18% GST, rounded)
      final items = (row['order_line_items'] as List? ?? []);
      double subtotal = 0;
      for (final item in items) {
        final mrp = (item['mrp_snapshot'] as num).toDouble();
        final stdDisc = (item['std_discount_rate_snapshot'] as num?)?.toDouble() ?? 0;
        final addlDisc = (item['additional_discount_rate'] as num?)?.toDouble() ?? 0;
        final qty = (item['qty'] as int?) ?? 0;
        subtotal += mrp * (1 - stdDisc / 100) * (1 - addlDisc / 100) * qty;
      }
      final orderDisc = (row['order_discount_pct'] as num?)?.toDouble() ?? 0;
      final grandTotal = (subtotal * (1 - orderDisc / 100) * 1.18).roundToDouble();

      final pending = billsByRef[invNum.toLowerCase()];

      if (pending == null || pending.pendingAmount <= 0.5) {
        // Bill no longer outstanding in Tally -> Paid in full
        await supabase.from('orders').update({
          'payment_status': 'PAID',
          'paid_amount': grandTotal,
        }).eq('id', orderId);
        markedPaid++;
      } else if (pending.pendingAmount < grandTotal - 1.0) {
        final paidAmt = double.parse((grandTotal - pending.pendingAmount).toStringAsFixed(2));
        final currentPaid = (row['paid_amount'] as num?)?.toDouble() ?? 0;
        if (row['payment_status'] != 'PARTIAL' || (paidAmt - currentPaid).abs() > 0.5) {
          await supabase.from('orders').update({
            'payment_status': 'PARTIAL',
            'paid_amount': paidAmt,
          }).eq('id', orderId);
          markedPartial++;
        }
      }
    }

    return TallyPaymentSyncResult(
      checkedCount: checked,
      markedPaid: markedPaid,
      markedPartial: markedPartial,
    );
  }
}

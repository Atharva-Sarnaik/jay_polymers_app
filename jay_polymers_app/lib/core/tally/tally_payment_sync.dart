import '../../shared/models/models.dart';
import '../pricing/money_engine.dart';
import '../supabase/supabase_client.dart';
import 'tally_client.dart';
import 'tally_gateway.dart';

class TallyPaymentSyncResult {
  final int checkedCount;
  final int unknown;
  final int discrepancies;
  final String? error;
  const TallyPaymentSyncResult({
    required this.checkedCount,
    this.unknown = 0,
    this.discrepancies = 0,
    this.error,
  });
  bool get previewOnly => true;
  int get markedPaid => 0;
  int get markedPartial => 0;
  int get wouldMarkPaid => 0;
  int get wouldMarkPartial => 0;
  String get summary =>
      'Read-only comparison · $checkedCount checked · $unknown unknown · $discrepancies differences. No payments applied.';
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
        final gstRate =
            (item['gst_rate_pct_snapshot'] as num?)?.toDouble() ??
            (variantMap?['gst_rate_pct'] as num?)?.toDouble() ??
            18.0;
        return MoneyLineInput(
          variantId: (item['variant_id'] as String?) ?? '',
          qty: (item['qty'] as int?) ?? 0,
          mrp: (item['mrp_snapshot'] as num).toDouble(),
          stdDiscountPct:
              (item['std_discount_rate_snapshot'] as num?)?.toDouble() ?? 0,
          additionalDiscountPct:
              (item['additional_discount_rate'] as num?)?.toDouble() ?? 0,
          gstRatePct: gstRate,
        );
      }).toList(),
    );
    return quote.payableRupees;
  }

  // The pending report lacks allocation IDs and coverage. Even a zero
  // balance is a comparison only, never a proposed settlement.
  static TallyPaymentSyncResult compare(
    List orders,
    List<TallyPendingBill> bills,
  ) {
    final byBill = <String, TallyPendingBill>{};
    for (final bill in bills) {
      final key = bill.billRef.trim().toLowerCase();
      if (key.isEmpty ||
          bill.partyName.trim().isEmpty ||
          !bill.pendingAmount.isFinite ||
          bill.pendingAmount < 0 ||
          byBill.containsKey(key)) {
        throw const FormatException('Invalid or ambiguous pending bill');
      }
      byBill[key] = bill;
    }
    var unknown = 0;
    var discrepancies = 0;
    for (final order in orders) {
      final bill = byBill[order['bill']?.toString().trim().toLowerCase()];
      if (bill == null ||
          order['state'] != 'READY' ||
          order['balance'] == null ||
          order['party'] != bill.partyName ||
          order['bill'] != bill.billRef) {
        unknown++;
      } else if ((bill.pendingAmount * 100).round() != order['balance']) {
        discrepancies++;
      }
    }
    return TallyPaymentSyncResult(
      checkedCount: orders.length,
      unknown: unknown,
      discrepancies: discrepancies,
    );
  }

  static Future<TallyPaymentSyncResult> syncPayments(TallyConfig cfg) async {
    if (!cfg.isEnabled) {
      return const TallyPaymentSyncResult(
        checkedCount: 0,
        error: 'Tally mode is disabled.',
      );
    }
    try {
      final bills = await TallyGateway.forConfig(
        cfg,
      ).fetchPendingBills(cfg.companyName);
      final rows = await supabase.rpc(
        'payment_comparison',
        params: {'p_company': cfg.companyName},
      );
      return compare(rows as List, bills);
    } catch (e) {
      return TallyPaymentSyncResult(checkedCount: 0, error: e.toString());
    }
  }
}

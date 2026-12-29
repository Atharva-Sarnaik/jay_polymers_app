import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../pricing/money_engine.dart';
import '../supabase/order_submission_service.dart';
import '../supabase/supabase_client.dart';

typedef ReviewCheckout =
    Future<MoneyQuote?> Function(
      BuildContext,
      String,
      String,
      List<OrderLinePayload>,
      bool Function(),
    );

final checkoutReviewProvider = Provider<ReviewCheckout?>((_) => reviewCheckout);

Future<MoneyQuote?> reviewCheckout(
  BuildContext context,
  String dealer,
  String draft,
  List<OrderLinePayload> items,
  bool Function() valid,
) async {
  final args = {
    'p_customer_id': dealer,
    'p_items': OrderSubmissionService.encodeItems(items),
  };
  final data =
      await supabase.rpc('preview_order_quote', params: args)
          as Map<String, dynamic>;
  final quote = MoneyQuote.fromRpc(data);
  if (!context.mounted || !valid()) return null;
  final accepted = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Confirm order total'),
      content: Text(quoteSummary(quote)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Back to cart'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Confirm order'),
        ),
      ],
    ),
  );
  if (accepted != true || !context.mounted || !valid()) return null;
  await supabase.rpc(
    'approve_checkout',
    params: {
      ...args,
      'p_draft': draft,
      'p_version': data['quote_version'] as String,
    },
  );
  return quote;
}

String quoteSummary(MoneyQuote q) {
  String money(int p) => '₹${(p / 100).toStringAsFixed(2)}';
  return 'Taxable  ${money(q.taxablePaise)}\nGST  ${money(q.totalTaxPaise)}\n'
      'Round off  ${money(q.roundOffPaise)}\nPayable  ${money(q.payablePaise)}';
}

import 'dart:convert';

import 'package:flutter/material.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../shared/models/models.dart';

int parseReceiptPaise(String text) {
  final parts = RegExp(r'^(\d{1,10})(?:\.(\d{1,2}))?$').firstMatch(text.trim());
  if (parts == null) {
    throw const FormatException('Use rupees with up to two decimal places.');
  }
  final amount =
      int.parse(parts[1]!) * 100 + int.parse((parts[2] ?? '').padRight(2, '0'));
  if (amount == 0) throw const FormatException('Enter a positive amount.');
  return amount;
}

String money(int paise) => '₹${(paise / 100).toStringAsFixed(2)}';

Future<Map<String, String>?> _fields(
  BuildContext context,
  String title,
  String prompt,
  List<String> labels,
  String button,
) {
  final values = <String, String>{};
  final form = GlobalKey<FormState>();
  return showDialog<Map<String, String>>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: Form(
          key: form,
          child: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(prompt),
                for (final label in labels)
                  TextFormField(
                    decoration: InputDecoration(labelText: label),
                    minLines: label == 'Report JSON' ? 5 : 1,
                    maxLines: label == 'Report JSON' ? 10 : 2,
                    onChanged: (v) => values[label] = v.trim(),
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) return 'Required';
                      if (label == 'Amount (₹)') {
                        try {
                          parseReceiptPaise(v);
                        } on FormatException catch (e) {
                          return e.message;
                        }
                      }
                      return null;
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Back'),
        ),
        FilledButton(
          onPressed: () {
            if (form.currentState!.validate()) Navigator.pop(context, values);
          },
          child: Text(button),
        ),
      ],
    ),
  );
}

void _message(BuildContext context, String text) {
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }
}

Future<void> reviewReceiptReport(
  BuildContext context, {
  VoidCallback? onChanged,
}) async {
  try {
    final pending = await supabase
        .from('receipt_runs')
        .select('id, company, fiscal_year, revision')
        .isFilter('reviewed_at', null)
        .eq('complete', true)
        .order('staged_at', ascending: false)
        .limit(5);
    if (!context.mounted) return;
    final recent = pending
        .map(
          (r) =>
              "${r['company']} · FY ${r['fiscal_year']} · ${r['revision']}\n${r['id']}",
        )
        .join('\n');
    final input = await _fields(
      context,
      'Stage Tally evidence',
      'Paste the allocation report from accounting, or a previously staged run ID. A pending-bills report cannot settle an invoice.'
          '${recent.isEmpty ? "" : "\n\nRecent unreviewed reports\n$recent"}',
      ['Report JSON'],
      'Inspect report',
    );
    if (input == null) return;
    final raw = input['Report JSON']!;
    String id;
    if (raw.startsWith('{')) {
      final report = jsonDecode(raw) as Map<String, dynamic>;
      id =
          await supabase.rpc(
                'stage_receipts',
                params: {
                  'p_company': report['company'],
                  'p_year': report['fiscal_year'],
                  'p_revision': report['revision'],
                  'p_coverage': report['coverage'],
                  'p_complete': report['complete'],
                  'p_rows': report['rows'],
                },
              )
              as String;
    } else {
      id = raw;
    }
    final run = await supabase
        .from('receipt_runs')
        .select()
        .eq('id', id)
        .single();
    if (!context.mounted) return;
    if (run['reviewed_at'] != null) {
      _message(context, 'This report was already applied.');
      return;
    }
    final rows = run['rows_json'] as List;
    if (run['complete'] != true || rows.isEmpty) {
      _message(
        context,
        'Incomplete or empty report held for review. No balances changed.',
      );
      return;
    }
    final decision = await _fields(
      context,
      'Review ${rows.length} allocations',
      'Run $id\n${run['company']} · FY ${run['fiscal_year']} · ${run['coverage']}\nRevision ${run['revision']}\n\n'
          'Check every signed amount in paise, party, voucher and allocation against the original Tally evidence. Applying this report changes balances.\n\n'
          '${const JsonEncoder.withIndent("  ").convert(rows)}',
      ['Verification reason'],
      'Apply verified report',
    );
    if (decision == null) return;
    await supabase.rpc(
      'review_receipts',
      params: {'p_run': id, 'p_reason': decision['Verification reason']},
    );
    if (context.mounted) {
      onChanged?.call();
      _message(
        context,
        'Report reconciled. Repeated allocations were counted once.',
      );
    }
  } catch (e) {
    if (!context.mounted) return;
    _message(context, 'Report unavailable. Verify the company and report format. [PAY-01]');
  }
}

class SettlementActions extends StatelessWidget {
  const SettlementActions({
    super.key,
    required this.order,
    required this.refresh,
  });
  final Order order;
  final VoidCallback refresh;

  Future<void> _record(BuildContext context, String kind, String title) async {
    final finance = const ['RECEIPT', 'CREDIT', 'REVERSAL'].contains(kind);
    final provisional = finance && order.tallySyncStatus == 'POSTED';
    final stock = kind == 'STOCK_MATCHED';
    final reason = stock ? 'Tally voucher GUID' : 'Reason';
    final values = await _fields(
      context,
      title,
      stock
          ? 'Confirm the movement appears in refreshed Tally stock for every line.'
          : provisional
          ? 'Use the external allocation ID. This entry remains provisional until the matching receipt is verified.'
          : finance
          ? 'Use a unique allocation ID. Enter the amount as a positive value.'
          : 'This records a permanent order event. Check the order before continuing.',
      [
        if (finance) ...['Allocation ID', 'Amount (₹)'],
        if (kind == 'REVERSAL') 'Original receipt ID',
        reason,
      ],
      'Confirm',
    );
    if (values == null) return;
    try {
      if (finance) {
        await supabase.rpc(
          'record_manual_allocation',
          params: {
            'p_order': order.id,
            'p_kind': kind,
            'p_source': values['Allocation ID'],
            'p_paise':
                parseReceiptPaise(values['Amount (₹)']!) *
                (kind == 'REVERSAL' ? -1 : 1),
            'p_original': values['Original receipt ID'],
            'p_reason': values[reason],
          },
        );
      } else {
        await supabase.rpc(
          'fulfil_order',
          params: {
            'p_order': order.id,
            'p_revision': order.currentPriceRevision,
            'p_action': kind,
            'p_reason': values[reason],
          },
        );
      }
      if (context.mounted) {
        refresh();
        _message(
          context,
          provisional
              ? 'Provisional receipt saved. Balance unchanged.'
              : 'Order updated.',
        );
      }
    } catch (e) {
      if (!context.mounted) return;
      _message(context, 'Result unknown. Check settlement history before retrying. [PAY-02]');
    }
  }

  Future<void> _history(BuildContext context) async {
    try {
      final entries = <Map<String, dynamic>>[
        ...await supabase
            .from('settlement_events')
            .select()
            .eq('order_id', order.id),
        ...await supabase
            .from('fulfilment_events')
            .select()
            .eq('order_id', order.id),
      ]..sort((a, b) => b['recorded_at'].compareTo(a['recorded_at']));
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Order history'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (entries.isEmpty)
                  const Text('No payment or fulfilment events recorded.'),
                for (final e in entries)
                  ListTile(
                    title: Text(
                      "${e['kind'] ?? e['action']} ${e['paise'] == null ? '' : money(e['paise'])}",
                    ),
                    subtitle: SelectableText(
                      "${e['recorded_at']}\n${e['source_id'] ?? ''} ${e['reason']}\nBy ${e['actor']}"
                      "${e['matches'] == null ? '' : '\nMatched provisional receipt'}"
                      "${e['reverses'] == null ? '' : '\nReverses ${e['reverses']}'}",
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (!context.mounted) return;
      _message(context, 'History unavailable. Check your connection. [PAY-03]');
    }
  }

  @override
  Widget build(BuildContext context) {
    final tally = order.tallySyncStatus == 'POSTED';
    final active = order.invoiceStage == 'READY';
    final canClose =
        order.invoiceStage == null &&
        order.tallySyncStatus == 'NOT_POSTED' &&
        const [
          'SUBMITTED',
          'CHIT_GENERATED',
          'DISCOUNTED',
        ].contains(order.status);
    Widget action(String code, String title) => OutlinedButton(
      onPressed: () => _record(context, code, title),
      child: Text(title),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (order.dispatchedAt != null)
          Text('Dispatched ${order.dispatchedAt!.toLocal()}'),
        if (order.invoiceNumber != null) ...[
          if (tally && order.tallyVoucherGuid != null)
            SelectableText('Voucher GUID ${order.tallyVoucherGuid}'),
          Text(
            '${order.paymentStatus} · Received ${money((order.paidAmount * 100).round())}',
          ),
          if (order.creditPaise > 0)
            Text('Credit notes ${money(order.creditPaise)}'),
          if (order.outstandingPaise != null)
            Text('Outstanding ${money(order.outstandingPaise!)}'),
        ],
        for (final line in order.lineItems.where((l) => l.stockNotice != null))
          Text(
            '${line.variantName ?? line.variantId} · ${line.stockNotice == "SHORT" ? "Stock short" : "Stock unverified"} at acceptance. Availability not guaranteed.',
          ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (canClose) ...[
              action('REJECTED', 'Reject order'),
              action('CANCELLED', 'Cancel order'),
            ],
            if (active) ...[
              if (order.dispatchedAt == null && order.creditPaise == 0)
                action('DISPATCHED', 'Record dispatch'),
              if (order.dispatchedAt != null && tally)
                action('STOCK_MATCHED', 'Verify stock movement'),
              if ((order.outstandingPaise ?? 0) > 0)
                action(
                  'RECEIPT',
                  tally ? 'Log provisional receipt' : 'Record receipt',
                ),
              if (tally)
                OutlinedButton(
                  onPressed: () =>
                      reviewReceiptReport(context, onChanged: refresh),
                  child: const Text('Review Tally allocations'),
                ),
              if (!tally && order.paidAmount > 0)
                action('REVERSAL', 'Reverse receipt'),
              if (!tally && (order.outstandingPaise ?? 0) > 0)
                action('CREDIT', 'Record credit note'),
            ],
            TextButton(
              onPressed: () => _history(context),
              child: const Text('Order history'),
            ),
          ],
        ),
      ],
    );
  }
}

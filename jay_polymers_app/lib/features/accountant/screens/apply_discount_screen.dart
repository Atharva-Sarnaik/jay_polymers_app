// ─────────────────────────────────────────────────────────────
// apply_discount_screen.dart — Accountant: set discounts
// Supports BOTH flat order % and per-line-item %
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import 'order_detail_screen.dart';

class ApplyDiscountScreen extends ConsumerStatefulWidget {
  final String orderId;
  const ApplyDiscountScreen({super.key, required this.orderId});

  @override
  ConsumerState<ApplyDiscountScreen> createState() => _ApplyDiscountScreenState();
}

class _ApplyDiscountScreenState extends ConsumerState<ApplyDiscountScreen> {
  bool _useOrderFlat = true; // toggle: flat vs per-line-item
  final _flatRateCtrl = TextEditingController();
  final Map<String, TextEditingController> _lineCtrlMap = {};
  bool _saving = false;
  final _currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

  @override
  void dispose() {
    _flatRateCtrl.dispose();
    for (final c in _lineCtrlMap.values) c.dispose();
    super.dispose();
  }

  double _computeFinalTotal(Order order) {
    double lineSubtotal = 0;
    for (final item in order.lineItems) {
      double lineAddlRate = 0;
      if (!_useOrderFlat) {
        lineAddlRate = double.tryParse(_lineCtrlMap[item.id]?.text ?? '') ?? item.additionalDiscountRate;
      }
      lineSubtotal += item.mrpSnapshot * (1 - item.stdDiscountRateSnapshot / 100) * (1 - lineAddlRate / 100) * item.qty;
    }
    if (_useOrderFlat) {
      final flatRate = double.tryParse(_flatRateCtrl.text) ?? 0;
      return lineSubtotal * (1 - flatRate / 100);
    }
    return lineSubtotal;
  }

  Future<void> _save(Order order) async {
    setState(() => _saving = true);
    try {
      if (_useOrderFlat) {
        final rate = double.tryParse(_flatRateCtrl.text) ?? 0;
        await supabase.from('orders').update({
          'order_discount_pct': rate,
          'status': 'DISCOUNTED',
          'discounted_at': DateTime.now().toIso8601String(),
        }).eq('id', widget.orderId);
      } else {
        // Per-line item
        for (final item in order.lineItems) {
          final rate = double.tryParse(_lineCtrlMap[item.id]?.text ?? '') ?? 0;
          await supabase.from('order_line_items')
              .update({'additional_discount_rate': rate})
              .eq('id', item.id);
        }
        await supabase.from('orders').update({
          'order_discount_pct': null,
          'status': 'DISCOUNTED',
          'discounted_at': DateTime.now().toIso8601String(),
        }).eq('id', widget.orderId);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Discounts saved'), backgroundColor: AppTheme.successGreen),
        );
        context.go(AppRoutes.accountantQueue);
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e'), backgroundColor: AppTheme.errorRed));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final orderAsync = ref.watch(orderDetailProvider(widget.orderId));

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: orderAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
        data: (order) {
          if (order == null) return const Center(child: Text('Order not found'));

          // Init line item controllers once
          for (final item in order.lineItems) {
            _lineCtrlMap.putIfAbsent(item.id, () => TextEditingController(text: item.additionalDiscountRate > 0 ? item.additionalDiscountRate.toString() : ''));
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                child: Row(children: [
                  IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context)),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Apply Discount', style: Theme.of(context).textTheme.displayMedium),
                    Text(order.customerName ?? '', style: Theme.of(context).textTheme.bodyMedium),
                  ])),
                ]),
              ),
              const SizedBox(height: 16),

              // Mode toggle
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Row(children: [
                      Expanded(
                        child: _ModeBtn(
                          label: 'Flat Order %',
                          icon: Icons.percent,
                          selected: _useOrderFlat,
                          onTap: () => setState(() => _useOrderFlat = true),
                        ),
                      ),
                      Expanded(
                        child: _ModeBtn(
                          label: 'Per Line Item',
                          icon: Icons.list_alt_outlined,
                          selected: !_useOrderFlat,
                          onTap: () => setState(() => _useOrderFlat = false),
                        ),
                      ),
                    ]),
                  ),
                ),
              ),
              const SizedBox(height: 12),

              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_useOrderFlat) ...[
                        // Flat rate input
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('Additional Flat Discount', style: Theme.of(context).textTheme.titleMedium),
                              Text('Applied to entire order subtotal after standard discount.', style: Theme.of(context).textTheme.bodySmall),
                              const SizedBox(height: 12),
                              TextField(
                                controller: _flatRateCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                style: const TextStyle(color: AppTheme.textPrimary, fontSize: 28, fontWeight: FontWeight.w700),
                                decoration: const InputDecoration(
                                  labelText: 'Discount %',
                                  suffixText: '%',
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                            ]),
                          ),
                        ),
                      ] else ...[
                        // Per-line-item inputs
                        Text('Per Line Item Discount', style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        ...order.lineItems.map((item) => Card(
                          margin: const EdgeInsets.only(bottom: 10),
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Row(children: [
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text(item.variantName ?? '', style: Theme.of(context).textTheme.titleSmall),
                                  Text('MRP: ${_currencyFmt.format(item.mrpSnapshot)} × ${item.qty}  |  Std: ${item.stdDiscountRateSnapshot.toStringAsFixed(1)}%',
                                      style: Theme.of(context).textTheme.bodySmall),
                                ]),
                              ),
                              SizedBox(
                                width: 80,
                                child: TextField(
                                  controller: _lineCtrlMap[item.id],
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w600),
                                  decoration: const InputDecoration(labelText: '%', isDense: true),
                                  onChanged: (_) => setState(() {}),
                                ),
                              ),
                            ]),
                          ),
                        )),
                      ],

                      // Total preview
                      const SizedBox(height: 12),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                            Text('Estimated Total', style: Theme.of(context).textTheme.titleMedium),
                            Text(
                              _currencyFmt.format(_computeFinalTotal(order)),
                              style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 22),
                            ),
                          ]),
                        ),
                      ),

                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        height: 52,
                        child: ElevatedButton(
                          onPressed: _saving ? null : () => _save(order),
                          child: _saving
                              ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, valueColor: AlwaysStoppedAnimation(AppTheme.pageBackground)))
                              : const Text('Save Discounts & Mark Ready'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ModeBtn extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _ModeBtn({required this.label, required this.icon, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: selected ? AppTheme.accentPrimary : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, size: 18, color: selected ? AppTheme.pageBackground : AppTheme.textSecondary),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(
            color: selected ? AppTheme.pageBackground : AppTheme.textSecondary,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
            fontSize: 13,
          )),
        ]),
      ),
    );
  }
}

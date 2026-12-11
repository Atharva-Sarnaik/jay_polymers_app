// ─────────────────────────────────────────────────────────────
// apply_discount_screen.dart — Accountant: set discounts
// Supports flat order % and per-line-item %
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/config/app_settings_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import 'order_detail_screen.dart';

class ApplyDiscountScreen extends ConsumerStatefulWidget {
  final String orderId;
  const ApplyDiscountScreen({super.key, required this.orderId});

  @override
  ConsumerState<ApplyDiscountScreen> createState() => _ApplyDiscountScreenState();
}

class _ApplyDiscountScreenState extends ConsumerState<ApplyDiscountScreen> {
  bool _useOrderFlat = true;
  final _flatRateCtrl = TextEditingController();
  final Map<String, TextEditingController> _lineCtrlMap = {};
  bool _saving = false;
  final _currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

  @override
  void dispose() {
    _flatRateCtrl.dispose();
    for (final c in _lineCtrlMap.values) {
      c.dispose();
    }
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
    final settings = ref.read(appSettingsProvider).valueOrNull;
    final maxDisc = settings?.maxAccountantDiscountPct ?? 100.0;
    final allowStacking = settings?.allowDiscountStacking ?? false;

    if (_useOrderFlat) {
      final rate = double.tryParse(_flatRateCtrl.text) ?? 0;
      if (rate < 0 || rate > maxDisc) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Order discount cannot exceed ${maxDisc.toStringAsFixed(0)}% (configured limit).'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
        return;
      }
    } else {
      for (final item in order.lineItems) {
        final rate = double.tryParse(_lineCtrlMap[item.id]?.text ?? '') ?? 0;
        if (rate < 0 || rate > maxDisc) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Line discount cannot exceed ${maxDisc.toStringAsFixed(0)}% (configured limit).'),
              backgroundColor: AppTheme.errorRed,
            ),
          );
          return;
        }
      }
    }

    setState(() => _saving = true);
    try {
      if (_useOrderFlat) {
        final rate = double.tryParse(_flatRateCtrl.text) ?? 0;
        if (!allowStacking) {
          // Clear any prior per-line discounts so they don't stack with flat order discount
          await supabase
              .from('order_line_items')
              .update({'additional_discount_rate': 0})
              .eq('order_id', widget.orderId);
        }
        await supabase.from('orders').update({
          'order_discount_pct': rate,
          'status': 'DISCOUNTED',
          'discounted_at': DateTime.now().toIso8601String(),
        }).eq('id', widget.orderId);
      } else {
        await Future.wait(
          order.lineItems.map((item) {
            final rate = double.tryParse(_lineCtrlMap[item.id]?.text ?? '') ?? 0;
            return supabase
                .from('order_line_items')
                .update({'additional_discount_rate': rate})
                .eq('id', item.id);
          }),
        );
        await supabase.from('orders').update({
          'order_discount_pct': null,
          'status': 'DISCOUNTED',
          'discounted_at': DateTime.now().toIso8601String(),
        }).eq('id', widget.orderId);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Discounts saved'), backgroundColor: AppTheme.statusSuccess),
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
        loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
        error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
        data: (order) {
          if (order == null) return const Center(child: Text('Order not found'));

          for (final item in order.lineItems) {
            _lineCtrlMap.putIfAbsent(item.id, () => TextEditingController(text: item.additionalDiscountRate > 0 ? item.additionalDiscountRate.toString() : ''));
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(20, 16, 24, 12),
                decoration: const BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
                ),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back_rounded, size: 20),
                      onPressed: () => Navigator.pop(context),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Apply Discount',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textPrimary,
                              letterSpacing: -0.3,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            order.customerName ?? '',
                            style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Mode toggle tabs
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.cardBorder, width: 0.5),
                  ),
                  child: Row(
                    children: [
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
                          icon: Icons.list_alt_rounded,
                          selected: !_useOrderFlat,
                          onTap: () => setState(() => _useOrderFlat = false),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),

              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_useOrderFlat) ...[
                        AppCard(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Additional Flat Discount', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary)),
                              const SizedBox(height: 2),
                              const Text('Applied across entire order after standard brand discount.', style: TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
                              const SizedBox(height: 14),
                              TextField(
                                controller: _flatRateCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                style: const TextStyle(color: AppTheme.textPrimary, fontSize: 24, fontWeight: FontWeight.w700),
                                decoration: const InputDecoration(
                                  labelText: 'Discount %',
                                  suffixText: '%',
                                ),
                                onChanged: (val) {
                                  final d = double.tryParse(val) ?? 0;
                                  if (d > 100) {
                                    _flatRateCtrl.text = '100';
                                  } else if (d < 0) {
                                    _flatRateCtrl.text = '0';
                                  }
                                  setState(() {});
                                },
                              ),
                            ],
                          ),
                        ),
                      ] else ...[
                        const Text('Per Line Item Discount', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary)),
                        const SizedBox(height: 8),
                        ...order.lineItems.map((item) => AppCard(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(item.variantName ?? '', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary)),
                                    const SizedBox(height: 2),
                                    Text(
                                      'MRP: ${_currencyFmt.format(item.mrpSnapshot)} × ${item.qty} (Std: ${item.stdDiscountRateSnapshot.toStringAsFixed(1)}%)',
                                      style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                                    ),
                                  ],
                                ),
                              ),
                              SizedBox(
                                width: 80,
                                child: TextField(
                                  controller: _lineCtrlMap[item.id],
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w600, fontSize: 13),
                                  decoration: const InputDecoration(labelText: 'Addl %', isDense: true),
                                  onChanged: (val) {
                                    final d = double.tryParse(val) ?? 0;
                                    if (d > 100) {
                                      _lineCtrlMap[item.id]!.text = '100';
                                    } else if (d < 0) {
                                      _lineCtrlMap[item.id]!.text = '0';
                                    }
                                    setState(() {});
                                  },
                                ),
                              ),
                            ],
                          ),
                        )),
                      ],

                      const SizedBox(height: 12),
                      AppCard(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Estimated Order Total', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary)),
                            Text(
                              _currencyFmt.format(_computeFinalTotal(order)),
                              style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 18),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 16),
                      AppPrimaryButton(
                        label: 'Save Discounts & Mark Ready',
                        width: double.infinity,
                        height: 48,
                        isLoading: _saving,
                        onPressed: () => _save(order),
                      ),
                      const SizedBox(height: 24),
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
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: selected ? AppTheme.accentPrimary : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: selected ? AppTheme.accentText : AppTheme.textSecondary),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: selected ? AppTheme.accentText : AppTheme.textSecondary,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

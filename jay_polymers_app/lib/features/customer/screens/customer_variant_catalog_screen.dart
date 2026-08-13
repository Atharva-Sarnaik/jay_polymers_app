// ─────────────────────────────────────────────────────────────
// customer_variant_catalog_screen.dart — Customer: pick variants and set qty
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:badges/badges.dart' as bdg;

import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../rep/providers/cart_provider.dart';
import 'package:intl/intl.dart';

final variantsForSeriesCustomerProvider = FutureProvider.autoDispose.family<List<Variant>, String>((ref, seriesId) async {
  final data = await supabase
      .from('variants')
      .select('*, variant_spec_attributes(*), discount_rate_history(rate_pct, effective_from)')
      .eq('series_id', seriesId)
      .eq('is_active', true)
      .order('name');

  return (data as List).map((j) {
    final rates = (j['discount_rate_history'] as List? ?? []);
    rates.sort((a, b) => b['effective_from'].compareTo(a['effective_from']));
    j['current_discount_rate'] = rates.isNotEmpty ? (rates.first['rate_pct'] as num).toDouble() : 0.0;
    return Variant.fromJson(j);
  }).toList();
});

class CustomerVariantCatalogScreen extends ConsumerWidget {
  final String seriesId;
  const CustomerVariantCatalogScreen({super.key, required this.seriesId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final variantsAsync = ref.watch(variantsForSeriesCustomerProvider(seriesId));
    final cart = ref.watch(cartProvider);
    final currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: Row(children: [
              IconButton(
                icon: const Icon(Icons.arrow_back), 
                onPressed: () {
                  if (context.canPop()) context.pop();
                  else context.go(AppRoutes.customerCatalog);
                }
              ),
              Expanded(child: Text('Add to Order', style: Theme.of(context).textTheme.displayMedium)),
              IconButton(
                icon: const Icon(Icons.search),
                onPressed: () => context.push(AppRoutes.customerSearch),
              ),
              if (cart.isNotEmpty) ...[
                bdg.Badge(
                  badgeContent: Text('${cart.length}', style: const TextStyle(color: AppTheme.accentText, fontSize: 11)),
                  badgeStyle: const bdg.BadgeStyle(badgeColor: AppTheme.accentPrimary),
                  child: IconButton(
                    icon: const Icon(Icons.shopping_cart_outlined),
                    onPressed: () => context.push(AppRoutes.customerCart),
                  ),
                ),
              ],
            ]),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: variantsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (variants) => ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
                itemCount: variants.length,
                itemBuilder: (_, i) => _VariantRow(
                  variant: variants[i],
                  qty: ref.watch(cartProvider.notifier).qtyFor(variants[i].id),
                  currencyFmt: currencyFmt,
                  onIncrement: () => ref.read(cartProvider.notifier).addItem(variants[i]),
                  onDecrement: () {
                    final current = ref.read(cartProvider.notifier).qtyFor(variants[i].id);
                    ref.read(cartProvider.notifier).setQty(variants[i].id, current - 1);
                  },
                  onQtyChanged: (q) => ref.read(cartProvider.notifier).setQty(variants[i].id, q),
                ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: cart.isNotEmpty
          ? Container(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              color: AppTheme.surfaceElevated,
              child: SafeArea(
                child: ElevatedButton(
                  onPressed: () => context.push(AppRoutes.customerCart),
                  style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    const Icon(Icons.shopping_cart_checkout),
                    const SizedBox(width: 8),
                    Text('Review Order (${cart.length} items)'),
                  ]),
                ),
              ),
            )
          : null,
    );
  }
}

class _VariantRow extends ConsumerStatefulWidget {
  final Variant variant;
  final int qty;
  final NumberFormat currencyFmt;
  final VoidCallback onIncrement;
  final VoidCallback onDecrement;
  final ValueChanged<int> onQtyChanged;

  const _VariantRow({
    required this.variant,
    required this.qty,
    required this.currencyFmt,
    required this.onIncrement,
    required this.onDecrement,
    required this.onQtyChanged,
  });

  @override
  ConsumerState<_VariantRow> createState() => _VariantRowState();
}

class _VariantRowState extends ConsumerState<_VariantRow> {
  late TextEditingController _qtyCtrl;

  @override
  void initState() {
    super.initState();
    _qtyCtrl = TextEditingController(text: widget.qty > 0 ? widget.qty.toString() : '');
  }

  @override
  void didUpdateWidget(_VariantRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.qty != widget.qty) {
      _qtyCtrl.text = widget.qty > 0 ? widget.qty.toString() : '';
    }
  }

  @override
  void dispose() {
    _qtyCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.variant;
    final isInCart = widget.qty > 0;
    final discountedPrice = v.discountedMrp;
    final hasDiscount = v.currentDiscountRate > 0;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: isInCart ? AppTheme.accentPrimary.withOpacity(0.06) : AppTheme.surfacePrimary,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isInCart ? AppTheme.accentPrimary.withOpacity(0.4) : AppTheme.divider,
          width: isInCart ? 1.5 : 1.0,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(children: [
          // Variant info
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(v.name, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              Row(children: [
                if (hasDiscount) ...[
                  Text(widget.currencyFmt.format(v.mrp),
                      style: const TextStyle(color: AppTheme.textMuted, fontSize: 12, decoration: TextDecoration.lineThrough)),
                  const SizedBox(width: 8),
                  Text(widget.currencyFmt.format(discountedPrice),
                      style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w600, fontSize: 15)),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppTheme.accentPrimary.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text('${v.currentDiscountRate.toStringAsFixed(0)}% off',
                        style: const TextStyle(color: AppTheme.accentPrimary, fontSize: 11, fontWeight: FontWeight.w600)),
                  ),
                ] else
                  Text('MRP: ${widget.currencyFmt.format(v.mrp)}',
                      style: const TextStyle(color: AppTheme.textSecondary, fontSize: 13)),
              ]),
              if (v.specs.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(v.specs.map((s) => '${s.key}: ${s.value}').join(' · '),
                    style: Theme.of(context).textTheme.bodySmall),
              ],
              Text('Std pkg: ${v.stdPkgQty} pcs', style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),

          // Qty stepper
          _QtyStepper(
            qty: widget.qty,
            onIncrement: widget.onIncrement,
            onDecrement: widget.onDecrement,
            onQtyChanged: widget.onQtyChanged,
          ),
        ]),
      ),
    );
  }
}

class _QtyStepper extends StatefulWidget {
  final int qty;
  final VoidCallback onIncrement;
  final VoidCallback onDecrement;
  final ValueChanged<int> onQtyChanged;

  const _QtyStepper({required this.qty, required this.onIncrement, required this.onDecrement, required this.onQtyChanged});

  @override
  State<_QtyStepper> createState() => _QtyStepperState();
}

class _QtyStepperState extends State<_QtyStepper> {
  final _ctrl = TextEditingController();
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _ctrl.text = widget.qty > 0 ? widget.qty.toString() : '';
  }

  @override
  void didUpdateWidget(_QtyStepper old) {
    super.didUpdateWidget(old);
    if (!_editing) _ctrl.text = widget.qty > 0 ? widget.qty.toString() : '';
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (widget.qty > 0) ...[
        // Decrement
        _StepBtn(icon: Icons.remove, onTap: widget.onDecrement),
        const SizedBox(width: 4),
        // Qty field
        SizedBox(
          width: 44,
          child: TextField(
            controller: _ctrl,
            keyboardType: TextInputType.number,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppTheme.textPrimary, fontWeight: FontWeight.w700, fontSize: 16),
            decoration: const InputDecoration(
              border: InputBorder.none,
              contentPadding: EdgeInsets.zero,
              isDense: true,
            ),
            onTap: () => setState(() => _editing = true),
            onSubmitted: (v) {
              setState(() => _editing = false);
              final q = int.tryParse(v) ?? 1;
              widget.onQtyChanged(q);
            },
          ),
        ),
        const SizedBox(width: 4),
      ],
      // Increment
      _StepBtn(icon: widget.qty == 0 ? Icons.add_shopping_cart_outlined : Icons.add, onTap: widget.onIncrement, filled: widget.qty == 0),
    ]);
  }
}

class _StepBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final bool filled;

  const _StepBtn({required this.icon, required this.onTap, this.filled = false});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: filled ? AppTheme.accentPrimary : AppTheme.accentPrimary.withOpacity(0.15),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppTheme.accentPrimary.withOpacity(0.5)),
        ),
        child: Icon(icon, size: 18, color: filled ? AppTheme.pageBackground : AppTheme.accentPrimary),
      ),
    );
  }
}

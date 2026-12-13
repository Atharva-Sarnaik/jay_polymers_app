// ─────────────────────────────────────────────────────────────
// customer_variant_catalog_screen.dart — Customer: pick variants and set qty
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:badges/badges.dart' as bdg;
import 'package:intl/intl.dart';

import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/product_thumbnail.dart';
import '../../rep/providers/cart_provider.dart';

final variantsForSeriesCustomerProvider = FutureProvider.autoDispose.family<List<Variant>, String>((ref, seriesId) async {
  final data = await supabase
      .from('variants')
      .select('*, series(hero_image_url), variant_spec_attributes(*), discount_rate_history(rate_pct, effective_from)')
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
          Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
            ),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                  onPressed: () {
                    if (context.canPop()) {
                      context.pop();
                    } else {
                      context.go(AppRoutes.customerCatalog);
                    }
                  },
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Select Products',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.search_rounded, size: 20, color: AppTheme.textSecondary),
                  onPressed: () => context.push(AppRoutes.customerSearch),
                ),
                if (cart.isNotEmpty)
                  bdg.Badge(
                    badgeContent: Text('${cart.length}', style: const TextStyle(color: AppTheme.accentText, fontSize: 11, fontWeight: FontWeight.w600)),
                    badgeStyle: const bdg.BadgeStyle(badgeColor: AppTheme.accentPrimary),
                    child: IconButton(
                      icon: const Icon(Icons.shopping_cart_outlined, size: 20, color: AppTheme.textPrimary),
                      onPressed: () => context.push(AppRoutes.customerCart),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: variantsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
              data: (variants) => ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
                itemCount: variants.length,
                itemBuilder: (_, i) => _CustomerVariantRow(
                  variant: variants[i],
                  qty: ref.watch(cartProvider.notifier).qtyFor(variants[i].id),
                  currencyFmt: currencyFmt,
                  onQtyChanged: (q) => ref.read(cartProvider.notifier).setVariantQty(variants[i], q),
                ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: cart.isNotEmpty
          ? Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              decoration: const BoxDecoration(
                color: AppTheme.surfaceElevated,
                border: Border(top: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
              ),
              child: SafeArea(
                child: AppPrimaryButton(
                  label: 'Review Order (${cart.length} items)',
                  icon: Icons.shopping_cart_checkout_rounded,
                  height: 48,
                  onPressed: () => context.push(AppRoutes.customerCart),
                ),
              ),
            )
          : null,
    );
  }
}

class _CustomerVariantRow extends StatelessWidget {
  final Variant variant;
  final int qty;
  final NumberFormat currencyFmt;
  final ValueChanged<int> onQtyChanged;

  const _CustomerVariantRow({
    required this.variant,
    required this.qty,
    required this.currencyFmt,
    required this.onQtyChanged,
  });

  @override
  Widget build(BuildContext context) {
    final v = variant;
    final isInCart = qty > 0;
    final discountedPrice = v.discountedMrp;
    final hasDiscount = v.currentDiscountRate > 0;

    return AppCard(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      backgroundColor: isInCart ? AppTheme.accentTint.withValues(alpha: 0.4) : AppTheme.surfacePrimary,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          ProductThumbnail(
            imageUrl: variant.imageUrl,
            productName: variant.name,
            size: 76,
            borderRadius: 12,
            innerPadding: 6,
            enableLightbox: true,
            memCacheSize: 280,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  v.name,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (hasDiscount) ...[
                      Text(
                        currencyFmt.format(v.mrp),
                        style: const TextStyle(color: AppTheme.textMuted, fontSize: 11, decoration: TextDecoration.lineThrough),
                      ),
                      Text(
                        currencyFmt.format(discountedPrice),
                        style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w700, fontSize: 13),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: AppTheme.accentTint,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '${v.currentDiscountRate.toStringAsFixed(0)}% Off',
                          style: const TextStyle(color: AppTheme.accentPrimary, fontSize: 10, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ] else
                      Text(
                        'MRP ${currencyFmt.format(v.mrp)}',
                        style: const TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textPrimary, fontSize: 13),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  'Pkg: ${v.stdPkgQty} pcs / Box: ${v.boxPkgQty}',
                  style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          AppQtyStepper(
            value: qty,
            step: v.stdPkgQty > 0 ? v.stdPkgQty : 1,
            onChanged: onQtyChanged,
          ),
        ],
      ),
    );
  }
}

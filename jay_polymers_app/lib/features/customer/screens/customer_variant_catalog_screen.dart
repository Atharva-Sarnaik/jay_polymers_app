// ─────────────────────────────────────────────────────────────
// customer_variant_catalog_screen.dart — Customer: pick variants and set qty
// ─────────────────────────────────────────────────────────────
import 'package:badges/badges.dart' as bdg;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/catalog_helpers.dart';
import '../../../shared/widgets/catalog_variant_tile.dart';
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

class CustomerVariantCatalogScreen extends ConsumerStatefulWidget {
  final String seriesId;
  const CustomerVariantCatalogScreen({super.key, required this.seriesId});

  @override
  ConsumerState<CustomerVariantCatalogScreen> createState() => _CustomerVariantCatalogScreenState();
}

class _CustomerVariantCatalogScreenState extends ConsumerState<CustomerVariantCatalogScreen> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final variantsAsync = ref.watch(variantsForSeriesCustomerProvider(widget.seriesId));
    final header = ref.watch(seriesHeaderProvider(widget.seriesId)).valueOrNull;
    final cart = ref.watch(cartProvider);
    final cartTotal = ref.watch(cartProvider.notifier).totalAfterDiscount;
    final currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: Responsive.headerPadding(context),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 1)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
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
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            header?.seriesName ?? 'Select Products',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textPrimary,
                              letterSpacing: -0.3,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (header?.brandName != null)
                            Text(
                              '${header!.brandName} · Select Products',
                              style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.search_rounded, size: 20, color: AppTheme.textSecondary),
                      tooltip: 'Global Catalog Search',
                      onPressed: () => context.push(AppRoutes.customerSearch),
                    ),
                    if (cart.isNotEmpty)
                      bdg.Badge(
                        badgeContent: Text(
                          '${cart.length}',
                          style: const TextStyle(color: AppTheme.accentText, fontSize: 11, fontWeight: FontWeight.w600),
                        ),
                        badgeStyle: const bdg.BadgeStyle(badgeColor: AppTheme.accentPrimary),
                        child: IconButton(
                          icon: const Icon(Icons.shopping_cart_outlined, size: 20, color: AppTheme.textPrimary),
                          onPressed: () => context.push(AppRoutes.customerCart),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
                  style: const TextStyle(fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText: 'Filter products in this series...',
                    prefixIcon: const Icon(Icons.filter_list_rounded, size: 18, color: AppTheme.textMuted),
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close_rounded, size: 17),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                          )
                        : null,
                    filled: true,
                    fillColor: AppTheme.pageBackground,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: variantsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
              data: (variants) {
                final filtered = _query.isEmpty
                    ? variants
                    : variants.where((v) {
                        return v.name.toLowerCase().contains(_query) ||
                            (v.hsnCode?.toLowerCase().contains(_query) ?? false);
                      }).toList();
                if (filtered.isEmpty) {
                  return const Center(
                    child: Text('No matching products found.', style: TextStyle(color: AppTheme.textSecondary)),
                  );
                }
                return ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
                  itemCount: filtered.length,
                  itemBuilder: (_, i) => CatalogVariantTile(
                    variant: filtered[i],
                    qty: ref.watch(cartProvider.notifier).qtyFor(filtered[i].id),
                    currencyFmt: currencyFmt,
                    onQtyChanged: (q) => ref.read(cartProvider.notifier).setVariantQty(filtered[i], q),
                  ),
                );
              },
            ),
          ),
        ],
      ),
      bottomNavigationBar: cart.isNotEmpty
          ? Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              decoration: const BoxDecoration(
                color: AppTheme.surfaceElevated,
                border: Border(top: BorderSide(color: AppTheme.cardBorder, width: 1)),
              ),
              child: SafeArea(
                child: AppPrimaryButton(
                  label: 'View Cart (${cart.length}) · ${currencyFmt.format(cartTotal)}',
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

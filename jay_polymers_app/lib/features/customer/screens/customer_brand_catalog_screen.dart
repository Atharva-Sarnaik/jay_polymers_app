// ─────────────────────────────────────────────────────────────
// customer_brand_catalog_screen.dart — Customer: pick a brand
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:badges/badges.dart' as bdg;

import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/catalog_helpers.dart';
import '../../rep/providers/cart_provider.dart';

final brandsForCustomerProvider = FutureProvider.autoDispose<List<Brand>>((ref) async {
  final data = await supabase.from('brands').select().isFilter('archived_at',null).order('name');
  return (data as List).map((j) => Brand.fromJson(j)).toList();
});

class CustomerBrandCatalogScreen extends ConsumerStatefulWidget {
  final String customerId;
  const CustomerBrandCatalogScreen({super.key, required this.customerId});

  @override
  ConsumerState<CustomerBrandCatalogScreen> createState() => _CustomerBrandCatalogScreenState();
}

class _CustomerBrandCatalogScreenState extends ConsumerState<CustomerBrandCatalogScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brandsAsync = ref.watch(brandsForCustomerProvider);
    final cart = ref.watch(cartProvider);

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
                const Expanded(
                  child: Text(
                    'Product Catalog',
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
                  )
                else
                  IconButton(
                    icon: const Icon(Icons.shopping_cart_outlined, size: 20, color: AppTheme.textSecondary),
                    onPressed: () => context.push(AppRoutes.customerCart),
                  ),
              ],
            ),
          ),
          Expanded(
            child: brandsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]', style: const TextStyle(color: AppTheme.errorRed))),
              data: (brands) {
                if (brands.isEmpty) {
                  return const Center(
                    child: Text('No brands available', style: TextStyle(color: AppTheme.textSecondary)),
                  );
                }
                final q = _query.trim().toLowerCase();
                final filtered = q.isEmpty
                    ? brands
                    : brands.where((b) => b.name.toLowerCase().contains(q)).toList();
                return Column(
                  children: [
                    CatalogSearchField(
                      controller: _searchCtrl,
                      query: _query,
                      hintText: 'Search brands...',
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                    Expanded(
                      child: filtered.isEmpty
                          ? Center(
                              child: Text(
                                'No brands matching "$_query"',
                                style: const TextStyle(fontSize: 14, color: AppTheme.textSecondary),
                              ),
                            )
                          : LayoutBuilder(
                              builder: (context, constraints) {
                                int crossAxisCount = 2;
                                if (constraints.maxWidth > 1200) {
                                  crossAxisCount = 5;
                                } else if (constraints.maxWidth > 900) {
                                  crossAxisCount = 4;
                                } else if (constraints.maxWidth > 600) {
                                  crossAxisCount = 3;
                                }

                                return GridView.builder(
                                  padding: const EdgeInsets.all(16),
                                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: crossAxisCount,
                                    crossAxisSpacing: 14,
                                    mainAxisSpacing: 14,
                                    childAspectRatio: 0.9,
                                  ),
                                  itemCount: filtered.length,
                                  itemBuilder: (context, index) {
                                    final brand = filtered[index];
                                    return AppCard(
                        padding: EdgeInsets.zero,
                        onTap: () => context.push(AppRoutes.customerCategories.replaceFirst(':brandId', brand.id)),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: brand.logoUrl != null
                                    ? CachedNetworkImage(
                                        imageUrl: brand.logoUrl!,
                                        fit: BoxFit.contain,
                                        placeholder: (_, _) => const Center(child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.accentPrimary)),
                                      )
                                    : const Center(
                                        child: Icon(Icons.water_damage_outlined, color: AppTheme.accentPrimary, size: 40),
                                      ),
                              ),
                            ),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                              decoration: const BoxDecoration(
                                color: AppTheme.pageBackground,
                                borderRadius: BorderRadius.only(
                                  bottomLeft: Radius.circular(12),
                                  bottomRight: Radius.circular(12),
                                ),
                              ),
                              child: Text(
                                brand.name,
                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary),
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                                    );
                                  },
                                );
                              },
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

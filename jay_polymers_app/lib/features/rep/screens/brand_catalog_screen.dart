// ─────────────────────────────────────────────────────────────
// brand_catalog_screen.dart — Rep: pick a brand
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:badges/badges.dart' as bdg;

import '../../../core/router/app_router.dart';
import '../../../core/auth/auth_provider.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../providers/cart_provider.dart';

final brandsForRepProvider = FutureProvider.autoDispose<List<Brand>>((ref) async {
  final data = await supabase.from('brands').select().order('name');
  return (data as List).map((j) => Brand.fromJson(j)).toList();
});

class BrandCatalogScreen extends ConsumerWidget {
  final String customerId;
  const BrandCatalogScreen({super.key, required this.customerId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final brandsAsync = ref.watch(brandsForRepProvider);
    final cart = ref.watch(cartProvider);
    final customer = ref.watch(activeCustomerProvider);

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
                onPressed: () => context.go(AppRoutes.repCustomers),
              ),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Browse Catalog', style: Theme.of(context).textTheme.displayMedium),
                if (customer != null)
                  Text('For: ${customer.name}', style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w500, fontSize: 14)),
              ])),
              IconButton(
                icon: const Icon(Icons.search),
                onPressed: () => context.push(AppRoutes.repSearch.replaceFirst(':customerId', customerId)),
              ),
              if (cart.isNotEmpty)
                bdg.Badge(
                  badgeContent: Text('${cart.length}', style: const TextStyle(color: AppTheme.accentText, fontSize: 11)),
                  badgeStyle: const bdg.BadgeStyle(badgeColor: AppTheme.accentPrimary),
                  child: IconButton(
                    icon: const Icon(Icons.shopping_cart_outlined),
                    onPressed: () => context.push(AppRoutes.repCart.replaceFirst(':customerId', customerId)),
                  ),
                )
              else
                IconButton(
                  icon: const Icon(Icons.shopping_cart_outlined),
                  onPressed: () => context.push(AppRoutes.repCart.replaceFirst(':customerId', customerId)),
                ),
            ]),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: brandsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (brands) => GridView.builder(
                padding: const EdgeInsets.all(16),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 200,
                  childAspectRatio: 1.0,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                ),
                itemCount: brands.length,
                itemBuilder: (_, i) {
                  final b = brands[i];
                  return _BrandTile(
                    brand: b,
                    onTap: () => context.push(
                      AppRoutes.repSeriesCatalog
                          .replaceFirst(':customerId', customerId)
                          .replaceFirst(':brandId', b.id),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BrandTile extends StatelessWidget {
  final Brand brand;
  final VoidCallback onTap;

  const _BrandTile({required this.brand, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Expanded(
              child: brand.logoUrl != null
                  ? CachedNetworkImage(
                      imageUrl: brand.logoUrl!,
                      fit: BoxFit.contain,
                      placeholder: (_, __) => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  : Container(
                      color: AppTheme.surfaceHover,
                      child: const Icon(Icons.category_outlined, color: AppTheme.textMuted, size: 40),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(brand.name,
                  style: Theme.of(context).textTheme.titleSmall,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
      ),
    );
  }
}

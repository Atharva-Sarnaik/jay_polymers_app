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
import '../../rep/providers/cart_provider.dart';

final brandsForCustomerProvider = FutureProvider.autoDispose<List<Brand>>((ref) async {
  final data = await supabase.from('brands').select().order('name');
  return (data as List).map((j) => Brand.fromJson(j)).toList();
});

class CustomerBrandCatalogScreen extends ConsumerWidget {
  final String customerId;
  const CustomerBrandCatalogScreen({super.key, required this.customerId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final brandsAsync = ref.watch(brandsForCustomerProvider);
    final cart = ref.watch(cartProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Browse Catalog', style: Theme.of(context).textTheme.displayMedium),
              ])),
              IconButton(
                icon: const Icon(Icons.search),
                onPressed: () => context.push(AppRoutes.customerSearch),
              ),
              if (cart.isNotEmpty)
                bdg.Badge(
                  badgeContent: Text('${cart.length}', style: const TextStyle(color: AppTheme.accentText, fontSize: 11)),
                  badgeStyle: const bdg.BadgeStyle(badgeColor: AppTheme.accentPrimary),
                  child: IconButton(
                    icon: const Icon(Icons.shopping_cart_outlined),
                    onPressed: () => context.push(AppRoutes.customerCart),
                  ),
                )
              else
                IconButton(
                  icon: const Icon(Icons.shopping_cart_outlined),
                  onPressed: () => context.push(AppRoutes.customerCart),
                ),
            ]),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: brandsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (brands) => LayoutBuilder(
                builder: (context, constraints) {
                  // Determine number of columns based on available width
                  int crossAxisCount = 2; // mobile default
                  if (constraints.maxWidth > 1200) {
                    crossAxisCount = 5;
                  } else if (constraints.maxWidth > 900) {
                    crossAxisCount = 4;
                  } else if (constraints.maxWidth > 600) {
                    crossAxisCount = 3;
                  }

                  return GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: crossAxisCount,
                      crossAxisSpacing: 16,
                      mainAxisSpacing: 16,
                      childAspectRatio: 0.85,
                    ),
                    itemCount: brands.length,
                    itemBuilder: (context, index) {
                      final brand = brands[index];
                      return InkWell(
                        onTap: () => context.push(AppRoutes.customerSeries.replaceFirst(':brandId', brand.id)),
                        child: Card(
                          elevation: 2,
                          shadowColor: Colors.black12,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                flex: 3,
                                child: ClipRRect(
                                  borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
                                  child: brand.logoUrl != null
                                      ? CachedNetworkImage(
                                          imageUrl: brand.logoUrl!,
                                          fit: BoxFit.contain,
                                          placeholder: (context, url) => Container(
                                            color: AppTheme.surfaceElevated,
                                            child: const Center(child: CircularProgressIndicator()),
                                          ),
                                          errorWidget: (context, url, error) => Container(
                                            color: AppTheme.surfaceElevated,
                                            child: const Icon(Icons.image_not_supported, color: AppTheme.textMuted),
                                          ),
                                        )
                                      : Container(
                                          color: AppTheme.surfaceElevated,
                                          child: const Icon(Icons.image_not_supported, color: AppTheme.textMuted),
                                        ),
                                ),
                              ),
                              Expanded(
                                flex: 1,
                                child: Container(
                                  alignment: Alignment.center,
                                  padding: const EdgeInsets.symmetric(horizontal: 8),
                                  child: Text(
                                    brand.name,
                                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                                    textAlign: TextAlign.center,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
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

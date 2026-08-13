// ─────────────────────────────────────────────────────────────
// customer_series_catalog_screen.dart — Customer: pick a series within a brand
// ─────────────────────────────────────────────────────────────
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:badges/badges.dart' as bdg;

import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../rep/providers/cart_provider.dart';

final seriesForBrandCustomerProvider = FutureProvider.autoDispose.family<List<Series>, String>((ref, brandId) async {
  final data = await supabase.from('series').select().eq('brand_id', brandId).order('name');
  return (data as List).map((j) => Series.fromJson(j)).toList();
});

class CustomerSeriesCatalogScreen extends ConsumerWidget {
  final String brandId;
  const CustomerSeriesCatalogScreen({super.key, required this.brandId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seriesAsync = ref.watch(seriesForBrandCustomerProvider(brandId));
    final cart = ref.watch(cartProvider);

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
                },
              ),
              Expanded(child: Text('Select Series', style: Theme.of(context).textTheme.displayMedium)),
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
            child: seriesAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (seriesList) => GridView.builder(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 220,
                  childAspectRatio: 0.9,
                  crossAxisSpacing: 16,
                  mainAxisSpacing: 16,
                ),
                itemCount: seriesList.length,
                itemBuilder: (_, i) {
                  final series = seriesList[i];
                  return InkWell(
                    onTap: () => context.push(AppRoutes.customerVariants.replaceFirst(':seriesId', series.id)),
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
                              child: series.heroImageUrl != null
                                  ? CachedNetworkImage(
                                      imageUrl: series.heroImageUrl!,
                                      fit: BoxFit.cover,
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
                                series.name,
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
              ),
            ),
          ),
        ],
      ),
    );
  }
}

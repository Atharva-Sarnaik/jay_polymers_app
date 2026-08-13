// ─────────────────────────────────────────────────────────────
// series_catalog_screen.dart — Rep: pick a series within a brand
// ─────────────────────────────────────────────────────────────
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:badges/badges.dart' as bdg;

import '../../../core/router/app_router.dart';
import '../../../core/auth/auth_provider.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../providers/cart_provider.dart';

final seriesForBrandRepProvider = FutureProvider.autoDispose.family<List<Series>, String>((ref, brandId) async {
  final data = await supabase.from('series').select().eq('brand_id', brandId).order('name');
  return (data as List).map((j) => Series.fromJson(j)).toList();
});

class SeriesCatalogScreen extends ConsumerWidget {
  final String customerId;
  final String brandId;
  const SeriesCatalogScreen({super.key, required this.customerId, required this.brandId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seriesAsync = ref.watch(seriesForBrandRepProvider(brandId));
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
                  context.go(AppRoutes.repBrandCatalog.replaceFirst(':customerId', customerId));
                },
              ),
              Expanded(child: Text('Select Series', style: Theme.of(context).textTheme.displayMedium)),
              if (cart.isNotEmpty)
                bdg.Badge(
                  badgeContent: Text('${cart.length}', style: const TextStyle(color: AppTheme.accentText, fontSize: 11)),
                  badgeStyle: const bdg.BadgeStyle(badgeColor: AppTheme.accentPrimary),
                  child: IconButton(
                    icon: const Icon(Icons.shopping_cart_outlined),
                    onPressed: () => context.push(AppRoutes.repCart.replaceFirst(':customerId', customerId)),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: seriesAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (seriesList) => GridView.builder(
                padding: const EdgeInsets.all(16),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 200,
                  childAspectRatio: 0.8,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                ),
                itemCount: seriesList.length,
                itemBuilder: (_, i) {
                  final s = seriesList[i];
                  return Card(
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => context.push(
                        AppRoutes.repVariantCatalog
                            .replaceFirst(':customerId', customerId)
                            .replaceFirst(':seriesId', s.id),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: s.heroImageUrl != null
                                ? CachedNetworkImage(imageUrl: s.heroImageUrl!, fit: BoxFit.cover)
                                : Container(
                                    color: AppTheme.surfaceHover,
                                    child: const Icon(Icons.image_outlined, color: AppTheme.textMuted, size: 40),
                                  ),
                          ),
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(s.name, style: Theme.of(context).textTheme.titleSmall, maxLines: 2, overflow: TextOverflow.ellipsis),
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

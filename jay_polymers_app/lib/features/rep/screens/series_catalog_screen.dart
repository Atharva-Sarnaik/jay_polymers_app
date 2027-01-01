import '../../../core/supabase/pages.dart';
// ─────────────────────────────────────────────────────────────
// series_catalog_screen.dart — Rep: pick a series within a brand
// ─────────────────────────────────────────────────────────────
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:badges/badges.dart' as bdg;

import '../../../core/auth/auth_provider.dart';
import '../../../core/db/offline_repository.dart';
import '../../../core/providers/connectivity_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/catalog_category_commands.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/catalog_helpers.dart';
import '../../../shared/widgets/series_category_bar.dart';
import '../providers/cart_provider.dart';

final seriesForBrandRepProvider = FutureProvider.autoDispose.family<List<Series>, String>((ref, brandId) async {
  final ownerId = ref.watch(authProvider.select((s) => s.user?.id));
  final isOnline = ref.watch(isOnlineProvider);

  Future<List<Series>> loadCached() async {
    if (ownerId == null || ownerId.isEmpty) return const [];
    final fresh = await OfflineRepository.isCacheFresh(
      ownerUserId: ownerId,
      resource: 'series:$brandId',
      maxAge: OfflineRepository.defaultOfflineAccessWindow,
    );
    if (!fresh) return const [];
    return OfflineRepository.getCachedSeries(brandId);
  }

  if (!isOnline) return loadCached();
  try {
    final data = await allRows(supabase.from('series').select().isFilter('archived_at',null).eq('brand_id', brandId),sortBy:'name');
    final list = (data as List).map((j) => Series.fromJson(j)).toList();
    try {
      if(ownerId!=null) await OfflineRepository.cacheSeries(list,brandId:brandId,ownerUserId:ownerId);
    } catch (_) {}
    return list;
  } catch (_) {
    return loadCached();
  }
});

final seriesForCategoryRepProvider = FutureProvider.autoDispose
    .family<List<Series>, (String, String)>((ref, args) async {
  return CatalogCategoryCommands.getCategorySeries(
    brandId: args.$1,
    categoryId: args.$2,
  );
});

class SeriesCatalogScreen extends ConsumerStatefulWidget {
  final String customerId;
  final String brandId;
  final String? categoryId;
  const SeriesCatalogScreen({
    super.key,
    required this.customerId,
    required this.brandId,
    this.categoryId,
  });

  @override
  ConsumerState<SeriesCatalogScreen> createState() => _SeriesCatalogScreenState();
}

class _SeriesCatalogScreenState extends ConsumerState<SeriesCatalogScreen> {
  String _selectedCategory = 'All';
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seriesAsync = widget.categoryId != null
        ? ref.watch(seriesForCategoryRepProvider((widget.brandId, widget.categoryId!)))
        : ref.watch(seriesForBrandRepProvider(widget.brandId));
    final brandName = ref.watch(brandTitleProvider(widget.brandId)).valueOrNull;
    final categoryName = widget.categoryId != null
        ? ref.watch(categoryTitleProvider(widget.categoryId!)).valueOrNull
        : null;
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
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                  onPressed: () {
                    if (context.canPop()) {
                      context.pop();
                    } else {
                      context.go(AppRoutes.repBrandCatalog.replaceFirst(':customerId', widget.customerId));
                    }
                  },
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        categoryName ?? (brandName != null ? '$brandName — Series' : 'Select Series'),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                          letterSpacing: -0.3,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (brandName != null && categoryName != null)
                        Text(
                          'Catalog → $brandName → $categoryName',
                          style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                if (cart.isNotEmpty)
                  bdg.Badge(
                    badgeContent: Text('${cart.length}', style: const TextStyle(color: AppTheme.accentText, fontSize: 11, fontWeight: FontWeight.w600)),
                    badgeStyle: const bdg.BadgeStyle(badgeColor: AppTheme.accentPrimary),
                    child: IconButton(
                      icon: const Icon(Icons.shopping_cart_outlined, size: 20, color: AppTheme.textPrimary),
                      onPressed: () => context.push(AppRoutes.repCart.replaceFirst(':customerId', widget.customerId)),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: seriesAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]', style: const TextStyle(color: AppTheme.errorRed))),
              data: (seriesList) {
                final categoryFiltered = widget.categoryId != null
                    ? seriesList
                    : filterSeriesByCategory(seriesList, _selectedCategory);
                final q = _query.trim().toLowerCase();
                final filtered = q.isEmpty
                    ? categoryFiltered
                    : categoryFiltered.where((s) => s.name.toLowerCase().contains(q)).toList();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CatalogSearchField(
                      controller: _searchCtrl,
                      query: _query,
                      hintText: 'Search series...',
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                    if (widget.categoryId == null)
                      SeriesCategoryBar(
                        seriesList: seriesList,
                        selectedCategory: _selectedCategory,
                        onSelected: (cat) => setState(() => _selectedCategory = cat),
                      ),
                    Expanded(
                      child: filtered.isEmpty
                          ? Center(
                              child: Text(
                                q.isNotEmpty
                                    ? 'No series matching "$_query"'
                                    : 'No $_selectedCategory series in this brand',
                                style: const TextStyle(fontSize: 14, color: AppTheme.textSecondary),
                              ),
                            )
                          : LayoutBuilder(
                              builder: (context, constraints) => GridView.builder(
                                padding: Responsive.pagePadding(context),
                                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: Responsive.gridColumns(constraints.maxWidth),
                                  childAspectRatio: 0.85,
                                  crossAxisSpacing: 12,
                                  mainAxisSpacing: 12,
                                ),
                                itemCount: filtered.length,
                              itemBuilder: (_, i) {
                                final s = filtered[i];
                                return AppCard(
                                  padding: EdgeInsets.zero,
                                  onTap: () => context.push(
                                    widget.categoryId != null
                                        ? AppRoutes.repCategoryVariantCatalog
                                            .replaceFirst(':customerId', widget.customerId)
                                            .replaceFirst(':brandId', widget.brandId)
                                            .replaceFirst(':categoryId', widget.categoryId!)
                                            .replaceFirst(':seriesId', s.id)
                                        : AppRoutes.repVariantCatalog
                                            .replaceFirst(':customerId', widget.customerId)
                                            .replaceFirst(':seriesId', s.id),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Expanded(
                                        child: Container(
                                          color: s.heroImageUrl != null ? Colors.white : AppTheme.pageBackground,
                                          padding: s.heroImageUrl != null ? const EdgeInsets.all(10) : EdgeInsets.zero,
                                          child: s.heroImageUrl != null
                                              ? CachedNetworkImage(
                                                  imageUrl: s.heroImageUrl!,
                                                  fit: BoxFit.contain,
                                                  memCacheWidth: 420,
                                                  memCacheHeight: 420,
                                                  fadeInDuration: const Duration(milliseconds: 160),
                                                  placeholder: (_, _) => const Center(child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.accentPrimary)),
                                                  errorWidget: (_, _, _) => const Center(
                                                    child: Icon(Icons.inventory_2_outlined, color: AppTheme.accentPrimary, size: 36),
                                                  ),
                                                )
                                              : const Center(
                                                  child: Icon(Icons.inventory_2_outlined, color: AppTheme.accentPrimary, size: 36),
                                                ),
                                        ),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.all(10),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              s.name,
                                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            const SizedBox(height: 4),
                                            if (s.productCount != null)
                                              Text(
                                                '${s.productCount} ${s.productCount == 1 ? 'product' : 'products'}',
                                                style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                                              )
                                            else
                                              SeriesCategoryBadge(category: s.category),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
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

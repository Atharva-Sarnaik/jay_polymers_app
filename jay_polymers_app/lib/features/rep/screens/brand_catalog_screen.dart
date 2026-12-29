import '../../../core/supabase/pages.dart';
// ─────────────────────────────────────────────────────────────
// brand_catalog_screen.dart — Rep: pick a brand
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:badges/badges.dart' as bdg;

import '../../../core/auth/auth_provider.dart';
import '../../../core/db/offline_repository.dart';
import '../../../core/providers/connectivity_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/catalog_helpers.dart';
import '../providers/cart_provider.dart';

final brandsForRepProvider = FutureProvider.autoDispose<List<Brand>>((ref) async {
  final ownerId = ref.watch(authProvider.select((s) => s.user?.id));
  final isOnline = ref.watch(isOnlineProvider);

  Future<List<Brand>> loadCached() async {
    if (ownerId == null || ownerId.isEmpty) return const [];
    final fresh = await OfflineRepository.isCacheFresh(
      ownerUserId: ownerId,
      resource: 'brands',
      maxAge: OfflineRepository.defaultOfflineAccessWindow,
    );
    if (!fresh) return const [];
    return OfflineRepository.getCachedBrands();
  }

  if (!isOnline) return loadCached();
  try {
    final data = await allRows(supabase.from('brands').select().isFilter('archived_at',null),sortBy:'name');
    final list = (data as List).map((j) => Brand.fromJson(j)).toList();
    try {
      if (ownerId != null) await OfflineRepository.cacheBrands(list, ownerUserId: ownerId);
    } catch (_) {}
    return list;
  } catch (_) {
    return loadCached();
  }
});

class BrandCatalogScreen extends ConsumerStatefulWidget {
  final String customerId;
  const BrandCatalogScreen({super.key, required this.customerId});

  @override
  ConsumerState<BrandCatalogScreen> createState() => _BrandCatalogScreenState();
}

class _BrandCatalogScreenState extends ConsumerState<BrandCatalogScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brandsAsync = ref.watch(brandsForRepProvider);
    final cart = ref.watch(cartProvider);
    final customer = ref.watch(activeCustomerProvider);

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
                  onPressed: () => context.go(AppRoutes.repCustomers),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Select Brand',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                          letterSpacing: -0.3,
                        ),
                      ),
                      if (customer != null)
                        Text(
                          'Ordering for: ${customer.name}',
                          style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w500, fontSize: 12),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.search_rounded, size: 20, color: AppTheme.textSecondary),
                  onPressed: () => context.push(AppRoutes.repSearch.replaceFirst(':customerId', widget.customerId)),
                ),
                if (cart.isNotEmpty)
                  bdg.Badge(
                    badgeContent: Text('${cart.length}', style: const TextStyle(color: AppTheme.accentText, fontSize: 11, fontWeight: FontWeight.w600)),
                    badgeStyle: const bdg.BadgeStyle(badgeColor: AppTheme.accentPrimary),
                    child: IconButton(
                      icon: const Icon(Icons.shopping_cart_outlined, size: 20, color: AppTheme.textPrimary),
                      onPressed: () => context.push(AppRoutes.repCart.replaceFirst(':customerId', widget.customerId)),
                    ),
                  )
                else
                  IconButton(
                    icon: const Icon(Icons.shopping_cart_outlined, size: 20, color: AppTheme.textSecondary),
                    onPressed: () => context.push(AppRoutes.repCart.replaceFirst(':customerId', widget.customerId)),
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
                                final cols = Responsive.gridColumns(
                                  constraints.maxWidth,
                                  mobile: 2,
                                  tablet: 3,
                                  desktop: 4,
                                  wideDesktop: 5,
                                );
                                return GridView.builder(
                                  padding: Responsive.pagePadding(context),
                                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: cols,
                                    childAspectRatio: cols <= 2 ? 0.95 : 1.0,
                                    crossAxisSpacing: 12,
                                    mainAxisSpacing: 12,
                                  ),
                                  itemCount: filtered.length,
                                  itemBuilder: (_, i) {
                                    final b = filtered[i];
                                    return _BrandTile(
                                      brand: b,
                                      onTap: () => context.push(
                                        AppRoutes.repSeriesCatalog
                                            .replaceFirst(':customerId', widget.customerId)
                                            .replaceFirst(':brandId', b.id),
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

class _BrandTile extends StatelessWidget {
  final Brand brand;
  final VoidCallback onTap;

  const _BrandTile({required this.brand, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: EdgeInsets.zero,
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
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
  }
}

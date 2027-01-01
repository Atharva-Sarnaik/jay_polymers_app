import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/router/app_router.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/responsive.dart';
import '../../../../shared/models/models.dart';
import '../../../../shared/widgets/app_card.dart';
import '../../../../shared/widgets/catalog_helpers.dart';
import '../../../admin/screens/brand_list_screen.dart' show brandsProvider;

class AccountantBrandListScreen extends ConsumerStatefulWidget {
  const AccountantBrandListScreen({super.key});

  @override
  ConsumerState<AccountantBrandListScreen> createState() => _AccountantBrandListScreenState();
}

class _AccountantBrandListScreenState extends ConsumerState<AccountantBrandListScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brandsAsync = ref.watch(brandsProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
            child: Row(
              children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Catalog', style: Theme.of(context).textTheme.displayMedium),
                    const SizedBox(height: 4),
                    Text('Select a brand to manage discounts', style: Theme.of(context).textTheme.bodyMedium),
                  ]),
                ),
                IconButton(
                  icon: const Icon(Icons.search),
                  onPressed: () => context.push(AppRoutes.accountantSearch),
                ),
              ],
            ),
          ),
          Expanded(
            child: brandsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]')),
              data: (brands) {
                if (brands.isEmpty) {
                  return Center(child: Text('No brands available', style: Theme.of(context).textTheme.bodyMedium));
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
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                    Expanded(
                      child: filtered.isEmpty
                          ? Center(
                              child: Text(
                                'No brands matching "$_query"',
                                style: Theme.of(context).textTheme.bodyMedium,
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
                                final pad = Responsive.pagePadding(context);
                                return GridView.builder(
                                  padding: pad,
                                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: cols,
                                    childAspectRatio: cols <= 2 ? 0.95 : 1.0,
                                    crossAxisSpacing: 12,
                                    mainAxisSpacing: 12,
                                  ),
                                  itemCount: filtered.length,
                                  itemBuilder: (_, i) => _BrandCard(
                                    brand: filtered[i],
                                    onTapSeries: () => context.push(
                                      AppRoutes.accountantCategories.replaceFirst(':brandId', filtered[i].id),
                                    ),
                                  ),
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

class _BrandCard extends StatelessWidget {
  final Brand brand;
  final VoidCallback onTapSeries;

  const _BrandCard({required this.brand, required this.onTapSeries});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: EdgeInsets.zero,
      onTap: onTapSeries,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(14),
              child: brand.logoUrl != null
                  ? CachedNetworkImage(
                      imageUrl: brand.logoUrl!,
                      fit: BoxFit.contain,
                      memCacheWidth: 420,
                      memCacheHeight: 420,
                      placeholder: (_, _) => const Center(
                        child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.accentPrimary),
                      ),
                      errorWidget: (_, _, _) => const Center(
                        child: Icon(Icons.category_outlined, color: AppTheme.accentPrimary, size: 36),
                      ),
                    )
                  : const Center(
                      child: Icon(Icons.category_outlined, color: AppTheme.accentPrimary, size: 36),
                    ),
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            decoration: const BoxDecoration(
              color: AppTheme.pageBackground,
              border: Border(top: BorderSide(color: AppTheme.cardBorder, width: 1)),
              borderRadius: BorderRadius.only(
                bottomLeft: Radius.circular(12),
                bottomRight: Radius.circular(12),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  brand.name,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, color: AppTheme.textPrimary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const Text('View series →', style: TextStyle(fontSize: 10.5, color: AppTheme.textMuted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

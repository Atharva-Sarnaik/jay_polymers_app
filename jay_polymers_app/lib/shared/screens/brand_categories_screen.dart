// ─────────────────────────────────────────────────────────────
// brand_categories_screen.dart — Shared Brand -> Category square
// tiles grid for Admin, Accountant, Customer, and Sales Rep.
// Hierarchy: Catalog -> Brand -> Category -> Series -> Products
// ─────────────────────────────────────────────────────────────
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/auth_provider.dart';
import '../../core/catalog/catalog_refresh.dart';
import '../../core/router/app_router.dart';
import '../../core/supabase/catalog_category_commands.dart';
import '../../core/supabase/supabase_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/responsive.dart';
import '../models/models.dart';
import '../widgets/app_card.dart';
import '../widgets/catalog_helpers.dart';
import '../widgets/category_management_dialogs.dart';

final brandCategoriesProvider = FutureProvider.autoDispose
    .family<List<CatalogCategory>, String>((ref, brandId) async {
  return CatalogCategoryCommands.getBrandCategories(brandId);
});

final _brandSeriesListForPickerProvider = FutureProvider.autoDispose
    .family<List<Series>, String>((ref, brandId) async {
  final rows = await supabase
      .from('series')
      .select()
      .isFilter('archived_at', null)
      .eq('brand_id', brandId)
      .order('name');
  return (rows as List)
      .map((e) => Series.fromJson(Map<String, dynamic>.from(e as Map)))
      .toList();
});

class BrandCategoriesScreen extends ConsumerWidget {
  final String brandId;
  final String? customerId; // Sales Rep dealer context
  final AppRole role;

  const BrandCategoriesScreen({
    super.key,
    required this.brandId,
    required this.role,
    this.customerId,
  });

  bool get _isAdmin => role == AppRole.admin;

  void _openCategorySeries(BuildContext context, CatalogCategory cat) {
    switch (role) {
      case AppRole.admin:
        context.push(
          AppRoutes.adminCategorySeries
              .replaceFirst(':brandId', brandId)
              .replaceFirst(':categoryId', cat.id),
        );
        break;
      case AppRole.accountant:
        context.push(
          AppRoutes.accountantCategorySeries
              .replaceFirst(':brandId', brandId)
              .replaceFirst(':categoryId', cat.id),
        );
        break;
      case AppRole.customer:
        context.push(
          AppRoutes.customerCategorySeries
              .replaceFirst(':brandId', brandId)
              .replaceFirst(':categoryId', cat.id),
        );
        break;
      case AppRole.employee:
        context.push(
          AppRoutes.repCategorySeriesCatalog
              .replaceFirst(':customerId', customerId ?? '')
              .replaceFirst(':brandId', brandId)
              .replaceFirst(':categoryId', cat.id),
        );
        break;
    }
  }

  void _openSearch(BuildContext context) {
    switch (role) {
      case AppRole.admin:
        context.push(AppRoutes.adminSearch);
        break;
      case AppRole.accountant:
        context.push(AppRoutes.accountantSearch);
        break;
      case AppRole.customer:
        context.push(AppRoutes.customerSearch);
        break;
      case AppRole.employee:
        if (customerId != null) {
          context.push(
            AppRoutes.repSearch.replaceFirst(':customerId', customerId!),
          );
        }
        break;
    }
  }

  void _goBack(BuildContext context) {
    if (context.canPop()) {
      context.pop();
      return;
    }
    switch (role) {
      case AppRole.admin:
        context.go(AppRoutes.adminBrands);
        break;
      case AppRole.accountant:
        context.go(AppRoutes.accountantBrands);
        break;
      case AppRole.customer:
        context.go(AppRoutes.customerCatalog);
        break;
      case AppRole.employee:
        if (customerId != null) {
          context.go(
            AppRoutes.repBrandCatalog.replaceFirst(':customerId', customerId!),
          );
        } else {
          context.go(AppRoutes.repCustomers);
        }
        break;
    }
  }

  Future<void> _openCreateOrEdit(
    BuildContext context,
    WidgetRef ref,
    String brandName,
    List<CatalogCategory> categories, {
    CatalogCategory? existing,
  }) async {
    final seriesList =
        await ref.read(_brandSeriesListForPickerProvider(brandId).future);
    if (!context.mounted) return;
    await showDialog<bool>(
      context: context,
      builder: (_) => CategoryEditorDialog(
        brandId: brandId,
        brandName: brandName,
        existing: existing,
        brandSeries: seriesList,
        existingCategories: categories,
        onSaved: () =>
            invalidateCatalogAfterCategoryChange(ref, brandId: brandId),
      ),
    );
  }

  Future<void> _handleMenuAction(
    BuildContext context,
    WidgetRef ref,
    String brandName,
    List<CatalogCategory> categories,
    CatalogCategory cat,
    String action,
  ) async {
    switch (action) {
      case 'edit':
      case 'image':
        await _openCreateOrEdit(context, ref, brandName, categories, existing: cat);
        break;
      case 'products':
        final seriesList =
            await ref.read(_brandSeriesListForPickerProvider(brandId).future);
        if (!context.mounted) return;
        await showDialog<bool>(
          context: context,
          builder: (_) => CategoryProductsDialog(
            category: cat,
            brandName: brandName,
            brandSeries: seriesList,
            categories: categories,
            onSaved: () =>
                invalidateCatalogAfterCategoryChange(ref, brandId: brandId),
          ),
        );
        break;
      case 'discount':
        await showDialog<bool>(
          context: context,
          builder: (_) => CategoryDiscountDialog(
            category: cat,
            brandName: brandName,
            onApplied: () =>
                invalidateCatalogAfterDiscountChange(ref, brandId: brandId),
          ),
        );
        break;
      case 'remove_discount':
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Remove Discount — ${cat.name}?'),
            content: const Text(
              'Deactivating this category discount restores each product’s next most recent applicable discount (or 0%). History is preserved.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Remove Discount'),
              ),
            ],
          ),
        );
        if (ok == true) {
          try {
            await CatalogCategoryCommands.removeCategoryDiscount(categoryId: cat.id);
            invalidateCatalogAfterDiscountChange(ref, brandId: brandId);
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Category discount removed.')),
              );
            }
          } catch (e) {
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(describeCategoryError(e)),
                  backgroundColor: AppTheme.errorRed,
                ),
              );
            }
          }
        }
        break;
      case 'history':
        await showDialog<void>(
          context: context,
          builder: (_) => CategoryDiscountHistoryDialog(category: cat),
        );
        break;
      case 'reorder':
        await showDialog<bool>(
          context: context,
          builder: (_) => CategoryReorderDialog(
            brandId: brandId,
            categories: categories,
            onSaved: () =>
                invalidateCatalogAfterCategoryChange(ref, brandId: brandId),
          ),
        );
        break;
      case 'toggle_visibility':
        try {
          await CatalogCategoryCommands.setCategoryVisibility(
            categoryId: cat.id,
            isPublished: !cat.isPublished,
          );
          invalidateCatalogAfterCategoryChange(ref, brandId: brandId);
        } catch (e) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(describeCategoryError(e)),
                backgroundColor: AppTheme.errorRed,
              ),
            );
          }
        }
        break;
      case 'archive':
        await showDialog<bool>(
          context: context,
          builder: (_) => CategoryArchivePreviewDialog(
            category: cat,
            onArchived: () =>
                invalidateCatalogAfterCategoryChange(ref, brandId: brandId),
          ),
        );
        break;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catsAsync = ref.watch(brandCategoriesProvider(brandId));
    final brandName = ref.watch(brandTitleProvider(brandId)).valueOrNull ?? 'Brand';

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: Responsive.headerPadding(context),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(
                bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5),
              ),
            ),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                  onPressed: () => _goBack(context),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        brandName,
                        style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                          letterSpacing: -0.3,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        'Catalog → $brandName',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppTheme.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.search_rounded, size: 20),
                  tooltip: 'Search catalog',
                  onPressed: () => _openSearch(context),
                ),
                IconButton(
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                  tooltip: 'Refresh categories',
                  onPressed: () =>
                      invalidateCatalogAfterCategoryChange(ref, brandId: brandId),
                ),
              ],
            ),
          ),
          Expanded(
            child: catsAsync.when(
              loading: () => const Center(
                child: CircularProgressIndicator(color: AppTheme.accentPrimary),
              ),
              error: (_, _) => const Center(
                child: Text(
                  'Could not load categories. Refresh and try again.',
                  style: TextStyle(color: AppTheme.errorRed),
                ),
              ),
              data: (categories) {
                final tileCount = categories.length + (_isAdmin ? 1 : 0);
                if (tileCount == 0) {
                  return const Center(
                    child: Text(
                      'No categories available for this brand.',
                      style: TextStyle(color: AppTheme.textSecondary),
                    ),
                  );
                }
                return LayoutBuilder(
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
                        childAspectRatio: cols <= 2 ? 0.94 : 1.0,
                        crossAxisSpacing: 14,
                        mainAxisSpacing: 14,
                      ),
                      itemCount: tileCount,
                      itemBuilder: (_, i) {
                        if (_isAdmin && i == categories.length) {
                          return _AddCategoryTile(
                            onTap: () => _openCreateOrEdit(
                              context,
                              ref,
                              brandName,
                              categories,
                            ),
                          );
                        }
                        final cat = categories[i];
                        return _CategoryTile(
                          category: cat,
                          isAdmin: _isAdmin,
                          onTap: () => _openCategorySeries(context, cat),
                          onMenuAction: (action) => _handleMenuAction(
                            context,
                            ref,
                            brandName,
                            categories,
                            cat,
                            action,
                          ),
                        );
                      },
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _CategoryTile extends StatelessWidget {
  final CatalogCategory category;
  final bool isAdmin;
  final VoidCallback onTap;
  final ValueChanged<String> onMenuAction;

  const _CategoryTile({
    required this.category,
    required this.isAdmin,
    required this.onTap,
    required this.onMenuAction,
  });

  @override
  Widget build(BuildContext context) {
    final discountBadge = category.discountDisplayLabel;
    return AppCard(
      padding: EdgeInsets.zero,
      onTap: onTap,
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Container(
                  color: category.imageUrl != null && category.imageUrl!.isNotEmpty
                      ? Colors.white
                      : AppTheme.pageBackground,
                  padding: const EdgeInsets.all(14),
                  child: category.imageUrl != null && category.imageUrl!.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: category.imageUrl!,
                          fit: BoxFit.contain,
                          memCacheWidth: 420,
                          memCacheHeight: 420,
                          placeholder: (_, _) => const Center(
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppTheme.accentPrimary,
                            ),
                          ),
                          errorWidget: (_, _, _) => Center(
                            child: Icon(
                              categoryIconForKey(
                                category.iconKey,
                                systemKey: category.systemKey,
                              ),
                              color: AppTheme.accentPrimary,
                              size: 40,
                            ),
                          ),
                        )
                      : Center(
                          child: Icon(
                            categoryIconForKey(
                              category.iconKey,
                              systemKey: category.systemKey,
                            ),
                            color: AppTheme.accentPrimary,
                            size: 42,
                          ),
                        ),
                ),
              ),
              Container(
                padding: const EdgeInsets.fromLTRB(12, 9, 8, 10),
                decoration: const BoxDecoration(
                  color: AppTheme.pageBackground,
                  border: Border(
                    top: BorderSide(color: AppTheme.cardBorder, width: 1),
                  ),
                  borderRadius: BorderRadius.only(
                    bottomLeft: Radius.circular(12),
                    bottomRight: Radius.circular(12),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      category.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                        color: AppTheme.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '${category.productCount} ${category.productCount == 1 ? 'item' : 'items'}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        if (discountBadge != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.accentTint,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              discountBadge,
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.accentPrimary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (isAdmin && !category.isPublished)
            Positioned(
              top: 8,
              left: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: AppTheme.statusPendingBg,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: const Text(
                  'HIDDEN',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.statusPending,
                  ),
                ),
              ),
            ),
          if (isAdmin)
            Positioned(
              top: 4,
              right: 2,
              child: PopupMenuButton<String>(
                icon: const Icon(
                  Icons.more_vert_rounded,
                  size: 19,
                  color: AppTheme.textSecondary,
                ),
                color: AppTheme.surfacePrimary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                onSelected: onMenuAction,
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'edit', child: Text('Edit Category')),
                  const PopupMenuItem(value: 'image', child: Text('Change Image')),
                  if (!category.isAllProducts)
                    const PopupMenuItem(
                      value: 'products',
                      child: Text('Manage Products'),
                    ),
                  const PopupMenuItem(value: 'discount', child: Text('Set Discount')),
                  if (category.configuredDiscountPct != null)
                    const PopupMenuItem(
                      value: 'remove_discount',
                      child: Text('Remove Discount'),
                    ),
                  const PopupMenuItem(
                    value: 'history',
                    child: Text('View Discount History'),
                  ),
                  const PopupMenuItem(
                    value: 'reorder',
                    child: Text('Reorder Categories'),
                  ),
                  if (!category.isAllProducts)
                    PopupMenuItem(
                      value: 'toggle_visibility',
                      child: Text(
                        category.isPublished ? 'Hide Category' : 'Publish Category',
                      ),
                    ),
                  if (!category.isAllProducts)
                    const PopupMenuItem(
                      value: 'archive',
                      child: Text(
                        'Archive Category',
                        style: TextStyle(color: AppTheme.errorRed),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _AddCategoryTile extends StatelessWidget {
  final VoidCallback onTap;
  const _AddCategoryTile({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(14),
      backgroundColor: AppTheme.accentTint.withValues(alpha: 0.35),
      onTap: onTap,
      child: const Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.add_circle_outline_rounded,
            size: 40,
            color: AppTheme.accentPrimary,
          ),
          SizedBox(height: 10),
          Text(
            '+ Add Custom Category',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13.5,
              color: AppTheme.accentPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

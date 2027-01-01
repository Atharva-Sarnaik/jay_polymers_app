// ─────────────────────────────────────────────────────────────
// catalog_refresh.dart — Centralized targeted Riverpod catalog
// invalidation for moves, category membership changes, and
// discount updates (Fix #5).
// ─────────────────────────────────────────────────────────────
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/accountant/screens/catalog/accountant_series_list_screen.dart'
    show accountantCategorySeriesProvider;
import '../../features/accountant/screens/catalog/accountant_variant_list_screen.dart'
    show accountantCategoryVariantsProvider;
import '../../features/admin/screens/brand_list_screen.dart' show brandsProvider;
import '../../features/admin/screens/discount_rate_screen.dart'
    show discountHistoryProvider, variantByIdProvider, variantDiscountContextProvider;
import '../../features/admin/screens/series_list_screen.dart'
    show seriesForBrandProvider, seriesForCategoryAdminProvider;
import '../../features/admin/screens/variant_list_screen.dart'
    show variantsForCategoryAdminProvider, variantsForSeriesProvider;
import '../../features/customer/screens/customer_brand_catalog_screen.dart'
    show brandsForCustomerProvider;
import '../../features/customer/screens/customer_series_catalog_screen.dart'
    show seriesForBrandCustomerProvider, seriesForCategoryCustomerProvider;
import '../../features/customer/screens/customer_variant_catalog_screen.dart'
    show variantsForCategoryCustomerProvider, variantsForSeriesCustomerProvider;
import '../../features/rep/screens/brand_catalog_screen.dart'
    show brandsForRepProvider;
import '../../features/rep/screens/series_catalog_screen.dart'
    show seriesForBrandRepProvider, seriesForCategoryRepProvider;
import '../../features/rep/screens/variant_catalog_screen.dart'
    show variantsForCategoryRepProvider, variantsForSeriesRepProvider;
import '../../shared/screens/brand_categories_screen.dart'
    show brandCategoriesProvider;
import '../../shared/screens/variant_search_screen.dart'
    show variantSearchProvider;
import '../supabase/catalog_category_commands.dart';

/// Monotonic local refresh epoch bumped whenever a catalog mutation
/// (move, category edit, membership change, discount update) completes.
/// Paged screens watch this to trigger deterministic reload without
/// resetting carts or counter drafts.
final catalogMutationEpochProvider = StateProvider<int>((ref) => 0);

/// Latest server-side catalog revision (for lightweight cross-device checks).
final catalogRevisionProvider = FutureProvider.autoDispose<int?>((ref) async {
  return CatalogCategoryCommands.getCatalogRevision();
});

/// Central invalidation after moving products between series/brands.
/// Invalidates all category-keyed, series-keyed, brand-keyed, and search
/// providers across Admin, Accountant, Customer, and Sales Rep views.
/// Never clears customer carts or accountant counter drafts.
void invalidateCatalogAfterMove(
  WidgetRef ref, {
  String? sourceBrandId,
  required String sourceSeriesId,
  required String targetBrandId,
  required String targetSeriesId,
}) {
  ref.read(catalogMutationEpochProvider.notifier).state++;
  ref.invalidate(catalogRevisionProvider);

  // Brands (all roles)
  ref.invalidate(brandsProvider);
  ref.invalidate(brandsForCustomerProvider);
  ref.invalidate(brandsForRepProvider);

  // Brand categories & counts
  if (sourceBrandId != null) {
    ref.invalidate(brandCategoriesProvider(sourceBrandId));
    ref.invalidate(seriesForBrandProvider(sourceBrandId));
    ref.invalidate(seriesForBrandCustomerProvider(sourceBrandId));
    ref.invalidate(seriesForBrandRepProvider(sourceBrandId));
  } else {
    ref.invalidate(brandCategoriesProvider);
    ref.invalidate(seriesForBrandProvider);
    ref.invalidate(seriesForBrandCustomerProvider);
    ref.invalidate(seriesForBrandRepProvider);
  }
  ref.invalidate(brandCategoriesProvider(targetBrandId));
  ref.invalidate(seriesForBrandProvider(targetBrandId));
  ref.invalidate(seriesForBrandCustomerProvider(targetBrandId));
  ref.invalidate(seriesForBrandRepProvider(targetBrandId));

  // Category-keyed series lists (all roles)
  ref.invalidate(seriesForCategoryAdminProvider);
  ref.invalidate(accountantCategorySeriesProvider);
  ref.invalidate(seriesForCategoryCustomerProvider);
  ref.invalidate(seriesForCategoryRepProvider);

  // Legacy series-keyed product lists
  ref.invalidate(variantsForSeriesProvider(sourceSeriesId));
  ref.invalidate(variantsForSeriesProvider(targetSeriesId));
  ref.invalidate(variantsForSeriesCustomerProvider(sourceSeriesId));
  ref.invalidate(variantsForSeriesCustomerProvider(targetSeriesId));
  ref.invalidate(variantsForSeriesRepProvider(sourceSeriesId));
  ref.invalidate(variantsForSeriesRepProvider(targetSeriesId));

  // Category-keyed product lists (all roles)
  ref.invalidate(variantsForCategoryAdminProvider);
  ref.invalidate(accountantCategoryVariantsProvider);
  ref.invalidate(variantsForCategoryCustomerProvider);
  ref.invalidate(variantsForCategoryRepProvider);

  // Global search & individual discount context
  ref.invalidate(variantSearchProvider);
  ref.invalidate(variantDiscountContextProvider);
}

/// Central invalidation after category creation, rename, visibility change,
/// reorder, archive, restore, or product membership update.
void invalidateCatalogAfterCategoryChange(
  WidgetRef ref, {
  String? brandId,
}) {
  ref.read(catalogMutationEpochProvider.notifier).state++;
  ref.invalidate(catalogRevisionProvider);

  if (brandId != null) {
    ref.invalidate(brandCategoriesProvider(brandId));
  } else {
    ref.invalidate(brandCategoriesProvider);
  }
  ref.invalidate(seriesForCategoryAdminProvider);
  ref.invalidate(accountantCategorySeriesProvider);
  ref.invalidate(seriesForCategoryCustomerProvider);
  ref.invalidate(seriesForCategoryRepProvider);

  ref.invalidate(variantsForCategoryAdminProvider);
  ref.invalidate(accountantCategoryVariantsProvider);
  ref.invalidate(variantsForCategoryCustomerProvider);
  ref.invalidate(variantsForCategoryRepProvider);

  ref.invalidate(variantsForSeriesProvider);
  ref.invalidate(variantsForSeriesCustomerProvider);
  ref.invalidate(variantsForSeriesRepProvider);
  ref.invalidate(variantSearchProvider);
  ref.invalidate(variantDiscountContextProvider);
}

/// Central invalidation after category, bulk, or individual discount changes.
void invalidateCatalogAfterDiscountChange(
  WidgetRef ref, {
  String? brandId,
  String? variantId,
}) {
  ref.read(catalogMutationEpochProvider.notifier).state++;
  ref.invalidate(catalogRevisionProvider);

  if (brandId != null) {
    ref.invalidate(brandCategoriesProvider(brandId));
  } else {
    ref.invalidate(brandCategoriesProvider);
  }
  if (variantId != null) {
    ref.invalidate(variantDiscountContextProvider(variantId));
    ref.invalidate(discountHistoryProvider(variantId));
    ref.invalidate(variantByIdProvider(variantId));
  } else {
    ref.invalidate(variantDiscountContextProvider);
    ref.invalidate(discountHistoryProvider);
  }
  ref.invalidate(variantsForSeriesProvider);
  ref.invalidate(variantsForSeriesCustomerProvider);
  ref.invalidate(variantsForSeriesRepProvider);
  ref.invalidate(variantsForCategoryAdminProvider);
  ref.invalidate(accountantCategoryVariantsProvider);
  ref.invalidate(variantsForCategoryCustomerProvider);
  ref.invalidate(variantsForCategoryRepProvider);
  ref.invalidate(variantSearchProvider);
}

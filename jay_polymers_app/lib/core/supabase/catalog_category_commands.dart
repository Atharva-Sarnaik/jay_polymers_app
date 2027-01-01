// ─────────────────────────────────────────────────────────────
// catalog_category_commands.dart — Typed RPC wrappers for
// Brand Categories, Multi-Category Membership, Latest-Update-Wins
// Discounts, and Safe Move Products (`053`–`056`).
// ─────────────────────────────────────────────────────────────
import '../../shared/models/models.dart';
import 'supabase_client.dart';

/// Typed paginated response contract for category and picker RPCs (`057`).
/// Guarantees zero lookahead overlap (`items.length <= pageSize`).
class CatalogPage<T> {
  final List<T> items;
  final int page;
  final int pageSize;
  final bool hasMore;
  final int totalCount;
  final int catalogRevision;

  const CatalogPage({
    required this.items,
    required this.page,
    required this.pageSize,
    required this.hasMore,
    required this.totalCount,
    this.catalogRevision = 0,
  });
}

/// Structured mutation result returned after a successful Move Products commit.
class CatalogMoveResult {
  final List<String> movedVariantIds;
  final String? sourceBrandId;
  final String sourceSeriesId;
  final String targetBrandId;
  final String targetSeriesId;
  final int movedCount;
  final int? catalogRevision;

  const CatalogMoveResult({
    required this.movedVariantIds,
    this.sourceBrandId,
    required this.sourceSeriesId,
    required this.targetBrandId,
    required this.targetSeriesId,
    required this.movedCount,
    this.catalogRevision,
  });
}

/// Typed command wrapper for Admin Move Products (`055`).
/// Replaces retired Bulk Copy Products; preserves UUID, SKU, MRP,
/// stock balances, Tally GUID/name, images, orders, and carts.
abstract final class CatalogMoveCommands {
  static Future<Map<String, dynamic>> previewMove(
    Map<String, dynamic> request,
  ) async {
    final res = await supabase.rpc(
      'preview_move_variants',
      params: {'p_request': request},
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>> commitMoveFromPreview({
    required String operationId,
    required String previewToken,
    bool ackConflicts = false,
  }) async {
    final res = await supabase.rpc(
      'commit_move_variants_from_preview',
      params: {
        'p_operation_id': operationId,
        'p_preview_token': previewToken,
        'p_ack_conflicts': ackConflicts,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<List<Map<String, dynamic>>> duplicateCopyReport() async {
    final res = await supabase.rpc('catalog_copy_duplicate_report');
    return (res as List<dynamic>? ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }
}

/// Typed command wrapper for Brand-Specific Category Segmentation
/// & Category-Level Latest-Update-Wins Discounts (`053`–`056`).
abstract final class CatalogCategoryCommands {
  static Future<List<CatalogCategory>> getBrandCategories(String brandId) async {
    final res = await supabase.rpc(
      'get_brand_categories',
      params: {'p_brand_id': brandId},
    );
    return (res as List<dynamic>? ?? const [])
        .map((e) => CatalogCategory.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  static Future<List<Series>> getCategorySeries({
    required String categoryId,
    String? brandId,
  }) async {
    final res = await supabase.rpc(
      'get_category_series',
      params: {
        'p_category_id': categoryId,
        if (brandId != null) 'p_brand_id': brandId,
      },
    );
    return (res as List<dynamic>? ?? const [])
        .map((e) => Series.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  static Future<List<Variant>> getCategorySeriesProducts({
    required String categoryId,
    required String seriesId,
    String? brandId,
    String? query,
    int page = 0,
    int pageSize = 50,
    bool activeOnly = true,
  }) async {
    final paged = await getCategorySeriesProductsPage(
      categoryId: categoryId,
      seriesId: seriesId,
      brandId: brandId,
      query: query,
      page: page,
      pageSize: pageSize,
      activeOnly: activeOnly,
    );
    return paged.items;
  }

  /// Deterministic paginated category product loader (`057`).
  /// Returns exact `<= pageSize` items with zero page-boundary overlap,
  /// `hasMore`, `totalCount`, and `catalogRevision`.
  static Future<CatalogPage<Variant>> getCategorySeriesProductsPage({
    required String categoryId,
    required String seriesId,
    String? brandId,
    String? query,
    int page = 0,
    int pageSize = 50,
    bool activeOnly = true,
  }) async {
    final res = await supabase.rpc(
      'get_category_series_products_page',
      params: {
        'p_category_id': categoryId,
        'p_series_id': seriesId,
        if (brandId != null) 'p_brand_id': brandId,
        if (query != null && query.trim().isNotEmpty) 'p_query': query.trim(),
        'p_page': page,
        'p_page_size': pageSize,
        'p_active_only': activeOnly,
      },
    );
    final map = Map<String, dynamic>.from(res as Map);
    final rawItems = (map['items'] as List<dynamic>? ?? const []);
    final items = rawItems
        .map((e) => Variant.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    return CatalogPage<Variant>(
      items: items,
      page: (map['page'] as num?)?.toInt() ?? page,
      pageSize: (map['page_size'] as num?)?.toInt() ?? pageSize,
      hasMore: map['has_more'] as bool? ?? false,
      totalCount: (map['total_count'] as num?)?.toInt() ?? items.length,
      catalogRevision: (map['catalog_revision'] as num?)?.toInt() ?? 0,
    );
  }

  /// Admin-only: resolves ALL matching variant UUIDs across every page
  /// for Select All Filtered (`057`).
  static Future<({List<String> ids, int totalCount, int catalogRevision})>
      getCategorySeriesProductIds({
    required String categoryId,
    required String seriesId,
    String? brandId,
    String? query,
    bool activeOnly = true,
  }) async {
    final res = await supabase.rpc(
      'get_category_series_product_ids',
      params: {
        'p_category_id': categoryId,
        'p_series_id': seriesId,
        if (brandId != null) 'p_brand_id': brandId,
        if (query != null && query.trim().isNotEmpty) 'p_query': query.trim(),
        'p_active_only': activeOnly,
      },
    );
    final map = Map<String, dynamic>.from(res as Map);
    final ids = (map['ids'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();
    return (
      ids: ids,
      totalCount: (map['total_count'] as num?)?.toInt() ?? ids.length,
      catalogRevision: (map['catalog_revision'] as num?)?.toInt() ?? 0,
    );
  }

  static Future<List<Map<String, dynamic>>> getBrandProductsForPicker({
    required String brandId,
    String? seriesId,
    String? categoryId,
    String? query,
    int page = 0,
    int pageSize = 100,
  }) async {
    final paged = await getBrandProductsForPickerPage(
      brandId: brandId,
      seriesId: seriesId,
      categoryId: categoryId,
      query: query,
      page: page,
      pageSize: pageSize,
    );
    return paged.items;
  }

  /// Deterministic paginated picker loader for brand products (`057`).
  static Future<CatalogPage<Map<String, dynamic>>> getBrandProductsForPickerPage({
    required String brandId,
    String? seriesId,
    String? categoryId,
    String? query,
    int page = 0,
    int pageSize = 100,
  }) async {
    final res = await supabase.rpc(
      'get_brand_products_for_picker_page',
      params: {
        'p_brand_id': brandId,
        if (seriesId != null) 'p_series_id': seriesId,
        if (categoryId != null) 'p_category_id': categoryId,
        if (query != null && query.trim().isNotEmpty) 'p_query': query.trim(),
        'p_page': page,
        'p_page_size': pageSize,
      },
    );
    final map = Map<String, dynamic>.from(res as Map);
    final items = (map['items'] as List<dynamic>? ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    return CatalogPage<Map<String, dynamic>>(
      items: items,
      page: (map['page'] as num?)?.toInt() ?? page,
      pageSize: (map['page_size'] as num?)?.toInt() ?? pageSize,
      hasMore: map['has_more'] as bool? ?? false,
      totalCount: (map['total_count'] as num?)?.toInt() ?? items.length,
      catalogRevision: (map['catalog_revision'] as num?)?.toInt() ?? 0,
    );
  }

  /// Admin-only: resolves ALL matching variant UUIDs for brand picker Select All Filtered (`057`).
  static Future<List<String>> getBrandProductIdsForPicker({
    required String brandId,
    String? seriesId,
    String? categoryId,
    String? query,
  }) async {
    final res = await supabase.rpc(
      'get_brand_product_ids_for_picker',
      params: {
        'p_brand_id': brandId,
        if (seriesId != null) 'p_series_id': seriesId,
        if (categoryId != null) 'p_category_id': categoryId,
        if (query != null && query.trim().isNotEmpty) 'p_query': query.trim(),
      },
    );
    final map = Map<String, dynamic>.from(res as Map);
    return (map['ids'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();
  }

  /// Lightweight shared catalog revision lookup for cross-device freshness (`057`).
  static Future<int?> getCatalogRevision() async {
    final res = await supabase.rpc('get_catalog_revision');
    return (res as num?)?.toInt();
  }

  /// Read-only admin diagnostic listing any deactivated BULK discount rows (`057`).
  static Future<List<Map<String, dynamic>>> diagnoseDeactivatedBulkDiscounts() async {
    final res = await supabase.rpc('diagnose_deactivated_bulk_discounts');
    return (res as List<dynamic>? ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  static Future<Map<String, dynamic>> saveCategory({
    String? id,
    int? expectedVersion,
    required String brandId,
    required String name,
    String? description,
    String? imageUrl,
    String? iconKey,
    int sortOrder = 100,
    bool isPublished = true,
    List<String>? variantIds,
    double? initialDiscountPct,
    String? operationId,
  }) async {
    final res = await supabase.rpc(
      'save_catalog_category',
      params: {
        'p_id': id,
        'p_expected_version': expectedVersion,
        'p_brand_id': brandId,
        'p_name': name,
        'p_description': description,
        'p_image_url': imageUrl,
        'p_icon_key': iconKey,
        'p_sort_order': sortOrder,
        'p_is_published': isPublished,
        'p_variant_ids': variantIds,
        'p_initial_discount_pct': initialDiscountPct,
        'p_operation_id': operationId,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>> manageCategoryProducts({
    required String categoryId,
    List<String> addVariantIds = const [],
    List<String> removeVariantIds = const [],
  }) async {
    final res = await supabase.rpc(
      'manage_category_products',
      params: {
        'p_category_id': categoryId,
        'p_add_variant_ids': addVariantIds,
        'p_remove_variant_ids': removeVariantIds,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>> setCategoryVisibility({
    required String categoryId,
    required bool isPublished,
  }) async {
    final res = await supabase.rpc(
      'set_category_visibility',
      params: {
        'p_category_id': categoryId,
        'p_is_published': isPublished,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<int> reorderCategories({
    required String brandId,
    required List<String> orderedIds,
  }) async {
    final res = await supabase.rpc(
      'reorder_catalog_categories',
      params: {
        'p_brand_id': brandId,
        'p_ordered_ids': orderedIds,
      },
    );
    return (res as num).toInt();
  }

  static Future<Map<String, dynamic>> previewArchiveCategory(
    String categoryId,
  ) async {
    final res = await supabase.rpc(
      'preview_archive_category',
      params: {'p_category_id': categoryId},
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>> archiveCategory({
    required String categoryId,
    int? expectedVersion,
  }) async {
    final res = await supabase.rpc(
      'archive_catalog_category',
      params: {
        'p_category_id': categoryId,
        'p_expected_version': expectedVersion,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>> restoreCategory(String categoryId) async {
    final res = await supabase.rpc(
      'restore_catalog_category',
      params: {'p_category_id': categoryId},
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>> previewCategoryDiscount({
    required String categoryId,
    required double ratePct,
    DateTime? expiresAt,
  }) async {
    final res = await supabase.rpc(
      'preview_category_discount',
      params: {
        'p_category_id': categoryId,
        'p_rate_pct': ratePct,
        'p_expires_at': expiresAt?.toUtc().toIso8601String(),
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>> commitCategoryDiscount({
    required String operationId,
    required String previewToken,
  }) async {
    final res = await supabase.rpc(
      'commit_category_discount_from_preview',
      params: {
        'p_operation_id': operationId,
        'p_preview_token': previewToken,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>> removeCategoryDiscount({
    required String categoryId,
    String? operationId,
  }) async {
    final res = await supabase.rpc(
      'remove_category_discount',
      params: {
        'p_category_id': categoryId,
        'p_operation_id': operationId,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<List<CategoryDiscountEntry>> getCategoryDiscountHistory(
    String categoryId,
  ) async {
    final res = await supabase.rpc(
      'get_category_discount_history',
      params: {'p_category_id': categoryId},
    );
    return (res as List<dynamic>? ?? const [])
        .map((e) =>
            CategoryDiscountEntry.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  static Future<Map<String, dynamic>> setVariantIndividualDiscount({
    required String variantId,
    required double ratePct,
    String? operationId,
  }) async {
    final res = await supabase.rpc(
      'set_variant_individual_discount',
      params: {
        'p_variant_id': variantId,
        'p_rate_pct': ratePct,
        'p_operation_id': operationId,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>> removeVariantIndividualDiscount(
    String variantId,
  ) async {
    final res = await supabase.rpc(
      'remove_variant_individual_discount',
      params: {'p_variant_id': variantId},
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>> getVariantDiscountContext(
    String variantId,
  ) async {
    final res = await supabase.rpc(
      'get_variant_discount_context',
      params: {'p_variant_id': variantId},
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>> previewProductCategoriesDiscount({
    required String brandId,
    required List<String> categoryIds,
    double? mrp,
    double? individualRate,
    String? variantId,
  }) async {
    final res = await supabase.rpc(
      'preview_product_categories_discount',
      params: {
        'p_brand_id': brandId,
        'p_category_ids': categoryIds,
        'p_mrp': mrp,
        'p_individual_rate': individualRate,
        'p_variant_id': variantId,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<String> saveVariantWithCategories({
    String? id,
    int? version,
    required Map<String, dynamic> data,
    required List<Map<String, dynamic>> specs,
    List<String>? categoryIds,
    double? individualDiscountPct,
  }) async {
    final res = await supabase.rpc(
      'save_catalog_variant',
      params: {
        'p_id': id,
        'p_version': version,
        'p_data': data,
        'p_specs': specs,
        'p_category_ids': categoryIds,
        'p_individual_discount_pct': individualDiscountPct,
      },
    );
    return res as String;
  }
}

/// Safe user-facing error mapper for Move Products operations.
String describeMoveError(Object error) {
  final lower = error.toString().toLowerCase();
  if (lower.contains('forbidden') || lower.contains('42501')) {
    return 'Only active Admin accounts can move products.';
  }
  if (lower.contains('copy_retired')) {
    return 'Bulk Copy Products has been retired and replaced by Move Products.';
  }
  if (lower.contains('preview_expired')) {
    return 'This move preview expired. Run Preview Move again before committing.';
  }
  if (lower.contains('preview_not_found') || lower.contains('preview_already_used')) {
    return 'Preview token is missing or already used. Run a fresh Preview Move.';
  }
  if (lower.contains('conflict_ack_required')) {
    return 'Confirm the destination same-name conflict warning(s) before moving.';
  }
  if (lower.contains('preview_has_errors')) {
    return 'Resolve all errors and run Preview Move again.';
  }
  if (lower.contains('stale_preview') || lower.contains('stale_product')) {
    return 'Catalog changed since the preview. Click Preview again to review the latest state.';
  }
  if (lower.contains('move_conflict')) {
    return 'This move operation ID was already used with different details. Refresh and start a new move.';
  }
  if (lower.contains('cross_brand_category')) {
    return 'Selected category belongs to a different brand than the destination.';
  }
  if (lower.contains('no_change')) {
    return 'Selected products are already in the destination series with those exact categories.';
  }
  if (lower.contains('archived')) {
    return 'Destination brand, series, or category is archived. Choose an active target.';
  }
  if (lower.contains('different brand')) {
    return 'Destination series does not belong to the selected brand.';
  }
  if (lower.contains('duplicate product id')) {
    return 'Duplicate product IDs were found in the move selection.';
  }
  return 'Could not move products. No changes were saved. Review your preview and retry.';
}

/// Safe user-facing error mapper for Category & Discount operations.
String describeCategoryError(Object error) {
  final lower = error.toString().toLowerCase();
  if (lower.contains('forbidden') || lower.contains('42501')) {
    return 'Only active Admin accounts can manage categories and catalog discounts.';
  }
  if (lower.contains('duplicate_category')) {
    return 'A category with that name already exists in this brand.';
  }
  if (lower.contains('cross_brand_category')) {
    return 'A selected product or category belongs to a different brand.';
  }
  if (lower.contains('all products')) {
    return 'All Products is a protected system category and cannot be archived, hidden, or manually altered.';
  }
  if (lower.contains('stale_preview') || lower.contains('stale_category')) {
    return 'Catalog or pricing changed since your preview. Refresh and preview again.';
  }
  if (lower.contains('preview_expired')) {
    return 'This pricing preview expired. Run Preview again before applying.';
  }
  if (lower.contains('preview_already_used') || lower.contains('preview_not_found')) {
    return 'Preview token is missing or already used. Run a fresh preview.';
  }
  if (lower.contains('discount_conflict')) {
    return 'This operation ID was already used with a different discount.';
  }
  if (lower.contains('between 0 and 100')) {
    return 'Enter a valid discount percentage between 0 and 100 with up to 2 decimal places.';
  }
  return 'Unable to save category change. Refresh and try again.';
}

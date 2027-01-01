import '../../../core/supabase/pages.dart';
// ─────────────────────────────────────────────────────────────
// variant_list_screen.dart — Admin: manage variants within a series
// ─────────────────────────────────────────────────────────────
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/catalog/catalog_refresh.dart';
import '../../../core/catalog/paged_category_products.dart';
import '../../../core/config/app_config.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/catalog_category_commands.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/screens/brand_categories_screen.dart' show brandCategoriesProvider;
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/catalog_helpers.dart';
import '../../../shared/widgets/product_thumbnail.dart';

final variantsForSeriesProvider = FutureProvider.autoDispose.family<List<Variant>, String>((ref, seriesId) async {
  return (await seriesVariants(seriesId,activeOnly:false)).map(Variant.fromJson).toList();
});

final variantsForCategoryAdminProvider = FutureProvider.autoDispose
    .family<List<Variant>, (String, String, String?)>((ref, args) async {
  return CatalogCategoryCommands.getCategorySeriesProducts(
    categoryId: args.$1,
    seriesId: args.$2,
    brandId: args.$3,
    activeOnly: false,
    pageSize: 250,
  );
});

class VariantListScreen extends ConsumerStatefulWidget {
  final String seriesId;
  final String? brandId;
  final String? categoryId;
  const VariantListScreen({
    super.key,
    required this.seriesId,
    this.brandId,
    this.categoryId,
  });

  @override
  ConsumerState<VariantListScreen> createState() => _VariantListScreenState();
}

class _VariantListScreenState extends ConsumerState<VariantListScreen> {
  bool _selectionMode = false;
  bool _deletingBulk = false;
  bool _selectingAllFiltered = false;
  final Set<String> _selectedIds = {};
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  String _query = '';
  PagedCatalogController<Variant>? _paged;
  int _lastSeenEpoch = 0;

  @override
  void initState() {
    super.initState();
    _initPagedIfNeeded();
    _scrollCtrl.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant VariantListScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.categoryId != widget.categoryId ||
        oldWidget.seriesId != widget.seriesId ||
        oldWidget.brandId != widget.brandId) {
      _selectedIds.clear();
      _selectionMode = false;
      _paged?.dispose();
      _paged = null;
      _initPagedIfNeeded();
    }
  }

  void _initPagedIfNeeded() {
    if (widget.categoryId == null) return;
    final ctrl = PagedCatalogController<Variant>(
      pageSize: 50,
      idOf: (v) => v.id,
      fetcher: ({required query, required page, required pageSize}) =>
          CatalogCategoryCommands.getCategorySeriesProductsPage(
        categoryId: widget.categoryId!,
        seriesId: widget.seriesId,
        brandId: widget.brandId,
        query: query,
        page: page,
        pageSize: pageSize,
        activeOnly: false,
      ),
    );
    ctrl.addListener(_onPagedChanged);
    _paged = ctrl;
    _lastSeenEpoch = ref.read(catalogMutationEpochProvider);
    ctrl.loadInitial();
  }

  void _onPagedChanged() {
    if (mounted) setState(() {});
  }

  void _onScroll() {
    final p = _paged;
    if (p == null || !_scrollCtrl.hasClients) return;
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 240) {
      p.loadMore();
    }
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _paged?.removeListener(_onPagedChanged);
    _paged?.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
        if (_selectedIds.isEmpty) _selectionMode = false;
      } else {
        _selectionMode = true;
        _selectedIds.add(id);
      }
    });
  }

  void _exitSelection() => setState(() {
        _selectionMode = false;
        _selectedIds.clear();
      });

  Future<void> _selectAllFiltered(Set<String> loadedFilteredIds) async {
    final p = _paged;
    if (p == null) {
      setState(() => _selectedIds.addAll(loadedFilteredIds));
      return;
    }
    setState(() => _selectingAllFiltered = true);
    try {
      final res = await CatalogCategoryCommands.getCategorySeriesProductIds(
        categoryId: widget.categoryId!,
        seriesId: widget.seriesId,
        brandId: widget.brandId,
        query: _query,
        activeOnly: false,
      );
      if (!mounted) return;
      setState(() {
        _selectionMode = true;
        _selectedIds.addAll(res.ids);
      });
      if (res.totalCount > 500) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Selected all ${res.totalCount} matching products. Note: Move Products supports up to 500 per batch.',
            ),
            backgroundColor: AppTheme.warningOrange,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(describeCategoryError(e)),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _selectingAllFiltered = false);
    }
  }

  void _refreshAll(String? resolvedBrandId) {
    invalidateCatalogAfterCategoryChange(ref, brandId: resolvedBrandId);
    _paged?.loadInitial();
  }

  @override
  Widget build(BuildContext context) {
    final epoch = ref.watch(catalogMutationEpochProvider);
    if (_paged != null && epoch != _lastSeenEpoch) {
      _lastSeenEpoch = epoch;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _paged?.loadInitial();
      });
    }

    final isPaged = _paged != null;
    final legacyAsync = isPaged ? null : ref.watch(variantsForSeriesProvider(widget.seriesId));
    final seriesHeader = ref.watch(seriesHeaderProvider(widget.seriesId)).valueOrNull;
    final categoryName = widget.categoryId != null
        ? ref.watch(categoryTitleProvider(widget.categoryId!)).valueOrNull
        : null;
    final resolvedBrandId = widget.brandId ?? seriesHeader?.brandId;
    final variantsList = isPaged
        ? _paged!.items
        : (legacyAsync!.valueOrNull ?? const <Variant>[]);
    final titleText = seriesHeader?.seriesName != null
        ? '${seriesHeader!.seriesName} — Variants'
        : 'Variants & Products';
    final subtitleText = categoryName != null && seriesHeader?.brandName != null
        ? 'Catalog → ${seriesHeader!.brandName} → $categoryName → ${seriesHeader.seriesName ?? ''}'
        : seriesHeader?.brandName != null
            ? '${seriesHeader!.brandName} · Manage sizes, MRP, and packaging units'
            : 'Manage individual sizes, MRP, and packaging units';

    final q = _query.trim().toLowerCase();
    final filteredVariants = isPaged
        ? variantsList
        : (q.isEmpty
            ? variantsList
            : variantsList
                .where((v) =>
                    v.name.toLowerCase().contains(q) ||
                    (v.sku?.toLowerCase().contains(q) ?? false) ||
                    (v.hsnCode?.toLowerCase().contains(q) ?? false))
                .toList());
    final filteredIds = filteredVariants.map((v) => v.id).toSet();
    final totalMatchingCount =
        isPaged ? _paged!.totalCount : filteredVariants.length;
    final hiddenSelectedIds =
        _selectedIds.where((id) => !filteredIds.contains(id)).toSet();

    Future<List<String>?> resolveSelectedForAction(String actionLabel) async {
      if (_selectedIds.isEmpty) return null;
      var chosen = _selectedIds.toList();
      if (hiddenSelectedIds.isNotEmpty) {
        final decision = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('${hiddenSelectedIds.length} Selected Item(s) Not on Screen'),
            content: Text(
              'You have ${_selectedIds.length} selected (${_selectedIds.length - hiddenSelectedIds.length} loaded & visible, '
              '${hiddenSelectedIds.length} hidden by filter or on unloaded pages).\n\n'
              'Choose which items to $actionLabel:',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'visible'),
                child: Text('Loaded Visible Only (${_selectedIds.length - hiddenSelectedIds.length})'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, 'all'),
                child: Text('Include All Selected (${_selectedIds.length})'),
              ),
            ],
          ),
        );
        if (decision == null) return null;
        if (decision == 'visible') {
          chosen = _selectedIds.where(filteredIds.contains).toList();
        }
      }
      if (chosen.isEmpty) return null;
      if (actionLabel == 'move' && chosen.length > 500) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Cannot move ${chosen.length} products in one batch (maximum 500 per move operation). Narrow your filter.',
              ),
              backgroundColor: AppTheme.warningOrange,
            ),
          );
        }
        return null;
      }
      return chosen;
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 24, 12),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
            ),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                  onPressed: () => Navigator.of(context).pop(),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        titleText,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                          letterSpacing: -0.3,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        subtitleText,
                        style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                if (!_selectionMode)
                  IconButton(
                    tooltip: 'New Bill',
                    icon: const Icon(Icons.point_of_sale_outlined),
                    onPressed: () => context.push(BillingPaths.admin.newBill),
                  ),
                if (variantsList.isNotEmpty)
                  IconButton(
                    icon: Icon(
                      Icons.checklist_rounded,
                      size: 20,
                      color: _selectionMode ? AppTheme.accentPrimary : AppTheme.textSecondary,
                    ),
                    tooltip: _selectionMode ? 'Cancel selection' : 'Bulk select & move/archive',
                    onPressed: () => setState(() {
                      _selectionMode = !_selectionMode;
                      if (!_selectionMode) _selectedIds.clear();
                    }),
                  ),
                IconButton(
                  icon: const Icon(Icons.refresh_rounded, size: 20, color: AppTheme.textSecondary),
                  tooltip: 'Refresh products',
                  onPressed: () => _refreshAll(resolvedBrandId),
                ),
              ],
            ),
          ),
          if (_selectionMode)
            CatalogBulkActionBar(
              selectedCount: _selectedIds.length,
              totalCount: totalMatchingCount,
              hiddenSelectedCount: hiddenSelectedIds.length,
              busy: _deletingBulk || _selectingAllFiltered,
              onSelectAll: () => _selectAllFiltered(filteredIds),
              onClearSelection: () => setState(() => _selectedIds.clear()),
              onCancel: _exitSelection,
              onDeleteSelected: () async {
                final chosen = await resolveSelectedForAction('archive');
                if (chosen == null || !mounted) return;
                setState(() => _deletingBulk = true);
                try {
                  final didDelete = await bulkDeleteCatalogRows(
                    context: context,
                    table: 'variants',
                    singularLabel: 'Variant',
                    pluralLabel: 'Variants',
                    ids: chosen,
                  );
                  if (didDelete) {
                    _exitSelection();
                    _refreshAll(resolvedBrandId);
                  }
                } finally {
                  if (mounted) setState(() => _deletingBulk = false);
                }
              },
              onMoveSelected: _selectedIds.isEmpty
                  ? null
                  : () async {
                      final chosen = await resolveSelectedForAction('move');
                      if (chosen == null || !mounted) return;
                      final result = await context.push<Object?>(
                        AppRoutes.adminMoveVariants.replaceFirst(
                          ':seriesId',
                          widget.seriesId,
                        ),
                        extra: chosen,
                      );
                      if (!mounted) return;
                      if (result is CatalogMoveResult) {
                        _exitSelection();
                        _paged?.removeItemsById(result.movedVariantIds);
                        invalidateCatalogAfterMove(
                          ref,
                          sourceBrandId: result.sourceBrandId ?? resolvedBrandId,
                          sourceSeriesId: result.sourceSeriesId,
                          targetBrandId: result.targetBrandId,
                          targetSeriesId: result.targetSeriesId,
                        );
                        await _paged?.loadInitial();
                      }
                    },
            ),
          Expanded(
            child: isPaged
                ? _buildPagedBody(resolvedBrandId)
                : legacyAsync!.when(
                    loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
                    error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]', style: const TextStyle(color: AppTheme.errorRed))),
                    data: (variants) {
                      if (variants.isEmpty) {
                        return _buildEmptyState(resolvedBrandId);
                      }
                      final filtered = q.isEmpty
                          ? variants
                          : variants
                              .where((v) =>
                                  v.name.toLowerCase().contains(q) ||
                                  (v.sku?.toLowerCase().contains(q) ?? false) ||
                                  (v.hsnCode?.toLowerCase().contains(q) ?? false))
                              .toList();
                      return Column(
                        children: [
                          CatalogSearchField(
                            controller: _searchCtrl,
                            query: _query,
                            hintText: 'Search variants, SKU or HSN...',
                            padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                            onChanged: (v) => setState(() => _query = v),
                          ),
                          Expanded(
                            child: filtered.isEmpty
                                ? Center(
                                    child: Text(
                                      'No variants matching "$_query"',
                                      style: const TextStyle(fontSize: 14, color: AppTheme.textSecondary),
                                    ),
                                  )
                                : ListView.builder(
                                    padding: Responsive.pagePadding(context),
                                    itemCount: filtered.length,
                                    itemBuilder: (_, i) {
                                      final v = filtered[i];
                                      return _VariantCard(
                                        variant: v,
                                        selectionMode: _selectionMode,
                                        selected: _selectedIds.contains(v.id),
                                        onTap: _selectionMode ? () => _toggleSelection(v.id) : null,
                                        onLongPress: () => _toggleSelection(v.id),
                                        onEdit: () => _showDialog(context, ref, variant: v, brandId: resolvedBrandId),
                                        onDelete: () => _delete(context, ref, v.id, resolvedBrandId),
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
      floatingActionButton: _selectionMode
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _showDialog(context, ref, brandId: resolvedBrandId),
              backgroundColor: AppTheme.accentPrimary,
              foregroundColor: AppTheme.accentText,
              icon: const Icon(Icons.add_rounded, size: 20),
              label: const Text('Add Variant', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
    );
  }

  Widget _buildEmptyState(String? resolvedBrandId) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.tune_outlined, size: 56, color: AppTheme.textMuted),
          const SizedBox(height: 14),
          const Text('No variants yet', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.textPrimary)),
          const SizedBox(height: 16),
          AppPrimaryButton(
            label: 'Add Variant',
            icon: Icons.add_rounded,
            onPressed: () => _showDialog(context, ref, brandId: resolvedBrandId),
          ),
        ],
      ),
    );
  }

  Widget _buildPagedBody(String? resolvedBrandId) {
    final p = _paged!;
    return Column(
      children: [
        CatalogSearchField(
          controller: _searchCtrl,
          query: _query,
          hintText: 'Search all products, SKU or HSN...',
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
          onChanged: (v) {
            setState(() => _query = v);
            p.setQuery(v);
          },
        ),
        if (!p.isInitialLoading && p.totalCount > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Loaded ${p.items.length} of ${p.totalCount} product${p.totalCount == 1 ? '' : 's'}',
                style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
              ),
            ),
          ),
        Expanded(
          child: p.isInitialLoading
              ? const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary))
              : p.error != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Unable to load products. Check connection and retry.',
                            style: TextStyle(color: AppTheme.errorRed),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: p.retry,
                            icon: const Icon(Icons.refresh, size: 16),
                            label: const Text('Retry'),
                          ),
                        ],
                      ),
                    )
                  : p.items.isEmpty
                      ? (_query.trim().isNotEmpty
                          ? Center(
                              child: Text(
                                'No variants matching "$_query"',
                                style: const TextStyle(fontSize: 14, color: AppTheme.textSecondary),
                              ),
                            )
                          : _buildEmptyState(resolvedBrandId))
                      : ListView.builder(
                          controller: _scrollCtrl,
                          padding: Responsive.pagePadding(context),
                          itemCount: p.items.length + 1,
                          itemBuilder: (_, i) {
                            if (i == p.items.length) {
                              return CatalogPaginationFooter(
                                loadedCount: p.items.length,
                                totalCount: p.totalCount,
                                hasMore: p.hasMore,
                                isLoadingMore: p.isLoadingMore,
                                loadMoreError: p.loadMoreError,
                                onLoadMore: p.loadMore,
                                onRetry: p.retry,
                              );
                            }
                            final v = p.items[i];
                            return _VariantCard(
                              variant: v,
                              selectionMode: _selectionMode,
                              selected: _selectedIds.contains(v.id),
                              onTap: _selectionMode ? () => _toggleSelection(v.id) : null,
                              onLongPress: () => _toggleSelection(v.id),
                              onEdit: () => _showDialog(context, ref, variant: v, brandId: resolvedBrandId),
                              onDelete: () => _delete(context, ref, v.id, resolvedBrandId),
                            );
                          },
                        ),
        ),
      ],
    );
  }

  void _showDialog(BuildContext context, WidgetRef ref, {Variant? variant, String? brandId}) {
    showDialog(
      context: context,
      builder: (_) => _VariantDialog(
        seriesId: widget.seriesId,
        brandId: brandId,
        initialCategoryId: widget.categoryId,
        variant: variant,
        onSaved: () {
          _refreshAll(brandId);
          if (brandId != null) {
            ref.invalidate(brandCategoriesProvider(brandId));
          }
        },
      ),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, String id, String? brandId) async {
    final archived=await bulkDeleteCatalogRows(context:context,table:'variants',ids:[id],
      singularLabel:'Variant',pluralLabel:'Variants',
      extraWarning:'Archive this variant and remove affected products from new orders? History and mappings will be kept.');
    if(archived && context.mounted){
      _refreshAll(brandId);
    }
  }
}

class _VariantCard extends StatelessWidget {
  final Variant variant;
  final bool selectionMode;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback onLongPress;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _VariantCard({
    required this.variant,
    required this.selectionMode,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final discountedPrice = variant.mrp * (1 - variant.currentDiscountRate / 100);
    return GestureDetector(
      onLongPress: onLongPress,
      child: AppCard(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(14),
        backgroundColor: selected ? AppTheme.accentTint.withValues(alpha: 0.35) : AppTheme.surfacePrimary,
        onTap: onTap,
        child: Row(
          children: [
            if (selectionMode) ...[
              Icon(
                selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                size: 22,
                color: selected ? AppTheme.accentPrimary : AppTheme.textMuted,
              ),
              const SizedBox(width: 10),
            ],
            ProductThumbnail(
              imageUrl: variant.imageUrl,
              productName: variant.name,
              size: 64,
              borderRadius: 10,
              innerPadding: 5,
              enableLightbox: !selectionMode,
              memCacheSize: 220,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${variant.name} · ${variant.sku??"SKU unassigned"}',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppTheme.pageBackground,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: AppTheme.cardBorder, width: 0.5),
                        ),
                        child: Text(
                          'MRP ₹${variant.mrp.toStringAsFixed(2)}',
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12, color: AppTheme.textPrimary),
                        ),
                      ),
                      if (variant.currentDiscountRate > 0)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: AppTheme.accentTint,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '${variant.currentDiscountRate.toStringAsFixed(1)}% Off → ₹${discountedPrice.toStringAsFixed(2)}',
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 11, color: AppTheme.accentPrimary),
                          ),
                        ),
                      Text(
                        'Pkg: ${variant.stdPkgQty} / Box: ${variant.boxPkgQty}',
                        style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                      ),
                      if (variant.hsnCode != null)
                        Text(
                          'HSN: ${variant.hsnCode}',
                          style: AppTheme.monoCodeSmall,
                        ),
                    ],
                  ),
                ],
              ),
            ),
            if (!selectionMode)
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert, size: 18, color: AppTheme.textSecondary),
                color: AppTheme.surfacePrimary,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                onSelected: (v) {
                  if (v == 'edit') onEdit();
                  if (v == 'delete') onDelete();
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'edit', child: Text('Edit Variant', style: TextStyle(fontSize: 13))),
                  const PopupMenuItem(value: 'delete', child: Text('Archive', style: TextStyle(color: AppTheme.errorRed, fontSize: 13))),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _VariantDialog extends StatefulWidget {
  final String seriesId;
  final String? brandId;
  final String? initialCategoryId;
  final Variant? variant;
  final VoidCallback onSaved;
  const _VariantDialog({
    required this.seriesId,
    this.brandId,
    this.initialCategoryId,
    this.variant,
    required this.onSaved,
  });

  @override
  State<_VariantDialog> createState() => _VariantDialogState();
}

class _VariantDialogState extends State<_VariantDialog> {
  final _nameCtrl = TextEditingController();
  final _skuCtrl=TextEditingController();
  final _freeReason=TextEditingController();
  final _mrpCtrl = TextEditingController();
  final _stdPkgCtrl = TextEditingController(text: '1');
  final _boxPkgCtrl = TextEditingController(text: '1');
  final _hsnCtrl = TextEditingController();
  final _indDiscountCtrl = TextEditingController();
  bool _loading = false;
  String? _imageUrl;
  File? _pickedImage;
  List<Map<String, TextEditingController>> _specs = [];
  List<CatalogCategory> _brandCategories = const [];
  final Set<String> _selectedCategoryIds = {};
  String? _resolvedBrandId;
  Map<String, dynamic>? _discountPreview;
  int _previewSeq = 0;

  @override
  void initState() {
    super.initState();
    final v = widget.variant;
    _resolvedBrandId = widget.brandId;
    if (v != null) {
      _skuCtrl.text=v.sku??'';
      _nameCtrl.text = v.name;
      _mrpCtrl.text = v.mrp.toString();
      _stdPkgCtrl.text = v.stdPkgQty.toString();
      _boxPkgCtrl.text = v.boxPkgQty.toString();
      _hsnCtrl.text = v.hsnCode ?? '';
      _imageUrl = v.imageUrl;
      _selectedCategoryIds.addAll(v.categoryIds);
      _specs = v.specs.map((s) => {
        'key': TextEditingController(text: s.key),
        'value': TextEditingController(text: s.value),
      }).toList();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadCategories());
  }

  Future<void> _loadCategories() async {
    try {
      String? bId = _resolvedBrandId;
      if (bId == null) {
        final sRow = await supabase
            .from('series')
            .select('brand_id, category')
            .eq('id', widget.seriesId)
            .maybeSingle();
        bId = sRow?['brand_id'] as String?;
      }
      if (bId == null || !mounted) return;
      final cats = await CatalogCategoryCommands.getBrandCategories(bId);
      if (!mounted) return;
      setState(() {
        _resolvedBrandId = bId;
        _brandCategories = cats;
        if (widget.variant == null && _selectedCategoryIds.isEmpty) {
          if (widget.initialCategoryId != null &&
              cats.any((c) => c.id == widget.initialCategoryId && !c.isAllProducts)) {
            _selectedCategoryIds.add(widget.initialCategoryId!);
          }
        }
      });
      if (widget.variant != null && widget.variant!.categoryIds.isEmpty) {
        final ctx = await CatalogCategoryCommands.getVariantDiscountContext(widget.variant!.id);
        final memberCats = (ctx['categories'] as List<dynamic>? ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .where((c) => c['is_member'] == true && c['system_key'] != 'ALL')
            .map((c) => c['category_id'] as String)
            .toList();
        if (mounted) {
          setState(() => _selectedCategoryIds.addAll(memberCats));
        }
      }
      await _refreshDiscountPreview();
    } catch (_) {}
  }

  Future<void> _refreshDiscountPreview() async {
    final bId = _resolvedBrandId;
    if (bId == null) return;
    final seq = ++_previewSeq;
    final mrp = double.tryParse(_mrpCtrl.text.trim());
    final indRaw = _indDiscountCtrl.text.trim();
    final indRate = indRaw.isEmpty ? null : double.tryParse(indRaw);
    try {
      final res = await CatalogCategoryCommands.previewProductCategoriesDiscount(
        brandId: bId,
        categoryIds: _selectedCategoryIds.toList(),
        mrp: mrp,
        individualRate: indRate,
        variantId: widget.variant?.id,
      );
      if (mounted && seq == _previewSeq) {
        setState(() => _discountPreview = res);
      }
    } catch (_) {}
  }

  Future<void> _pickImage() async {
    final picker = ImagePicker();
    final xfile = await picker.pickImage(source: ImageSource.gallery, maxWidth: 1000, imageQuality: 88);
    if (xfile != null) setState(() => _pickedImage = File(xfile.path));
  }

  @override
  void dispose() {
    for (final c in [_skuCtrl,_freeReason,_nameCtrl, _mrpCtrl, _stdPkgCtrl, _boxPkgCtrl, _hsnCtrl, _indDiscountCtrl]) {
      c.dispose();
    }
    for (final s in _specs) { s['key']!.dispose(); s['value']!.dispose(); }
    super.dispose();
  }

  Future<void> _save() async {
    if (_nameCtrl.text.trim().isEmpty || _mrpCtrl.text.trim().isEmpty) return;
    setState(() => _loading = true);
    try {
      final mrp=double.tryParse(_mrpCtrl.text.trim());
      if(mrp==null||!mrp.isFinite||mrp<0||
        (_skuCtrl.text.trim().isEmpty && (widget.variant == null || widget.variant?.sku != null || mrp == 0))||
        (mrp==0 && _freeReason.text.trim().isEmpty)){
        throw const FormatException('Enter a verified SKU and a valid MRP. Free items require admin approval and a reason.');
      }
      final specs = [
        for (final spec in _specs)
          if (spec['key']!.text.trim().isNotEmpty || spec['value']!.text.trim().isNotEmpty)
            {'key': spec['key']!.text.trim(), 'value': spec['value']!.text.trim()},
      ];
      final uniqueKeys = specs.map((spec) => spec['key']!.toLowerCase()).toSet();
      if (uniqueKeys.length != specs.length ||
          specs.any((spec) => spec['key']!.isEmpty || spec['value']!.isEmpty)) {
        throw const FormatException('Fill in each specification and use unique names.');
      }
      String? imageUrl = _imageUrl;
      if (_pickedImage != null) {
        final ext = _pickedImage!.path.split('.').last.toLowerCase();
        final fileName = 'manual/${DateTime.now().millisecondsSinceEpoch}.$ext';
        await supabase.storage.from(AppConfig.bucketProductImages).upload(fileName, _pickedImage!);
        imageUrl = supabase.storage.from(AppConfig.bucketProductImages).getPublicUrl(fileName);
      }

      final payload = {
        'series_id': widget.seriesId,
        'name': _nameCtrl.text.trim(),
        'mrp':mrp,'sku':_skuCtrl.text.trim(),'free_reason':_freeReason.text.trim(),
        'std_pkg_qty': int.parse(_stdPkgCtrl.text),
        'box_pkg_qty': int.parse(_boxPkgCtrl.text),
        'hsn_code': _hsnCtrl.text.trim().isEmpty ? null : _hsnCtrl.text.trim(),
        'image_url': imageUrl,
      };

      final indRaw = _indDiscountCtrl.text.trim();
      final double? indRate = indRaw.isEmpty ? null : double.tryParse(indRaw);
      if (indRaw.isNotEmpty && (indRate == null || indRate < 0 || indRate > 100)) {
        throw const FormatException('Enter an individual discount between 0 and 100, or leave blank.');
      }

      await CatalogCategoryCommands.saveVariantWithCategories(
        id: widget.variant?.id,
        version: widget.variant?.catalogVersion,
        data: payload,
        specs: specs,
        categoryIds: _brandCategories.isNotEmpty ? _selectedCategoryIds.toList() : null,
        individualDiscountPct: indRate,
      );
      widget.onSaved();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]')));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      title: Text(widget.variant == null ? 'Add Variant' : 'Edit Variant', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
      content: SizedBox(
        width: Responsive.dialogWidth(context, maxWidth: 400),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            GestureDetector(
              onTap: _pickImage,
              child: Container(
                width: double.infinity,
                height: 112,
                decoration: BoxDecoration(
                  color: (_pickedImage != null || _imageUrl != null) ? Colors.white : AppTheme.pageBackground,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.cardBorder),
                ),
                clipBehavior: Clip.antiAlias,
                child: _pickedImage != null
                    ? Padding(
                        padding: const EdgeInsets.all(8),
                        child: Image.file(_pickedImage!, fit: BoxFit.contain),
                      )
                    : _imageUrl != null
                        ? Stack(
                            fit: StackFit.expand,
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: Image.network(_imageUrl!, fit: BoxFit.contain),
                              ),
                              Positioned(
                                top: 6,
                                right: 6,
                                child: IconButton(
                                  tooltip: 'Clear image',
                                  onPressed: () => setState(() => _imageUrl = null),
                                  icon: const Icon(Icons.close_rounded, size: 16, color: AppTheme.textSecondary),
                                  style: IconButton.styleFrom(
                                    backgroundColor: Colors.white.withValues(alpha: 0.9),
                                    padding: const EdgeInsets.all(4),
                                    minimumSize: const Size(26, 26),
                                  ),
                                ),
                              ),
                            ],
                          )
                        : const Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                            Icon(Icons.add_photo_alternate_outlined, color: AppTheme.textMuted, size: 28),
                            SizedBox(height: 4),
                            Text('Tap to upload product image', style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                          ]),
              ),
            ),
            const SizedBox(height: 12),
            TextField(controller:_skuCtrl,readOnly:widget.variant?.sku!=null,decoration:InputDecoration(labelText:widget.variant != null && widget.variant?.sku == null ? 'Verified SKU (optional)' : 'Verified SKU *')),
            TextField(controller:_freeReason,decoration:const InputDecoration(labelText:'Admin reason for approved free items only')),
            TextField(controller: _nameCtrl, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'Variant Name *')),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: TextField(controller: _mrpCtrl, keyboardType: TextInputType.number, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'MRP (₹) *', prefixText: '₹ '), onChanged: (_) => _refreshDiscountPreview())),
              const SizedBox(width: 12),
              Expanded(child: TextField(controller: _hsnCtrl, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'HSN Code'))),
            ]),
            if (_brandCategories.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Categories',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _brandCategories.map((c) {
                  if (c.isAllProducts) {
                    return const FilterChip(
                      label: Text('All Products — Automatic', style: TextStyle(fontSize: 11.5)),
                      selected: true,
                      onSelected: null,
                    );
                  }
                  final sel = _selectedCategoryIds.contains(c.id);
                  final rateSuffix = c.configuredDiscountPct != null
                      ? ' — ${c.configuredDiscountPct!.toStringAsFixed(c.configuredDiscountPct! % 1 == 0 ? 0 : 1)}%'
                      : '';
                  return FilterChip(
                    label: Text('${c.name}$rateSuffix', style: const TextStyle(fontSize: 11.5)),
                    selected: sel,
                    selectedColor: AppTheme.accentTint,
                    onSelected: (v) {
                      setState(() {
                        if (v) {
                          _selectedCategoryIds.add(c.id);
                        } else {
                          _selectedCategoryIds.remove(c.id);
                        }
                      });
                      _refreshDiscountPreview();
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _indDiscountCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Individual Discount % (optional — leave blank to inherit)',
                  suffixText: '%',
                  isDense: true,
                ),
                onChanged: (_) => _refreshDiscountPreview(),
              ),
              if (_discountPreview != null) ...[
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.accentTint,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Applicable Discount: ${_discountPreview!['rate_pct']}% (${_discountPreview!['source_name']})'
                    '${_discountPreview!['selling_price'] != null ? ' · Selling Price: ₹${(_discountPreview!['selling_price'] as num).toStringAsFixed(2)}' : ''}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.accentPrimary,
                    ),
                  ),
                ),
              ],
            ],
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: TextField(controller: _stdPkgCtrl, keyboardType: TextInputType.number, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'Std Pkg Qty'))),
              const SizedBox(width: 12),
              Expanded(child: TextField(controller: _boxPkgCtrl, keyboardType: TextInputType.number, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'Box Pkg Qty'))),
            ]),
            const SizedBox(height: 16),
            Row(children: [
              const Text('Spec Attributes', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary)),
              const Spacer(),
              TextButton.icon(
                onPressed: () => setState(() => _specs.add({'key': TextEditingController(), 'value': TextEditingController()})),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('Add Spec', style: TextStyle(fontSize: 12)),
              ),
            ]),
            ..._specs.asMap().entries.map((e) => Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(children: [
                Expanded(child: TextField(controller: e.value['key'], style: const TextStyle(color: AppTheme.textPrimary, fontSize: 13), decoration: const InputDecoration(labelText: 'Key', isDense: true))),
                const SizedBox(width: 8),
                Expanded(child: TextField(controller: e.value['value'], style: const TextStyle(color: AppTheme.textPrimary, fontSize: 13), decoration: const InputDecoration(labelText: 'Value', isDense: true))),
                IconButton(icon: const Icon(Icons.close_rounded, size: 16, color: AppTheme.errorRed), onPressed: () => setState(() => _specs.removeAt(e.key))),
              ]),
            )),
          ]),
        ),
      ),
      actions: [
        AppSecondaryButton(label: 'Cancel', height: 38, onPressed: () => Navigator.pop(context)),
        const SizedBox(width: 8),
        AppPrimaryButton(label: 'Save', height: 38, isLoading: _loading, onPressed: _save),
      ],
    );
  }
}

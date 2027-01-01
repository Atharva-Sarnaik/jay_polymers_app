import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/catalog/catalog_refresh.dart';
import '../../../../core/catalog/paged_category_products.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/responsive.dart';
import '../../../../core/router/app_router.dart';
import '../../../../core/supabase/catalog_category_commands.dart';
import '../../../../shared/models/models.dart';
import '../../../../shared/widgets/catalog_helpers.dart';
import '../../../../shared/widgets/product_thumbnail.dart';
import '../../../admin/screens/variant_list_screen.dart' show variantsForSeriesProvider;

final accountantCategoryVariantsProvider = FutureProvider.autoDispose
    .family<List<Variant>, (String, String, String?)>((ref, args) async {
  return CatalogCategoryCommands.getCategorySeriesProducts(
    categoryId: args.$1,
    seriesId: args.$2,
    brandId: args.$3,
    activeOnly: false,
    pageSize: 250,
  );
});

class AccountantVariantListScreen extends ConsumerStatefulWidget {
  final String seriesId;
  final String? brandId;
  final String? categoryId;
  const AccountantVariantListScreen({
    super.key,
    required this.seriesId,
    this.brandId,
    this.categoryId,
  });

  @override
  ConsumerState<AccountantVariantListScreen> createState() => _AccountantVariantListScreenState();
}

class _AccountantVariantListScreenState extends ConsumerState<AccountantVariantListScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  String _query = '';
  PagedCatalogController<Variant>? _paged;
  int _lastSeenEpoch = 0;

  @override
  void initState() {
    super.initState();
    _initPaged();
    _scrollCtrl.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant AccountantVariantListScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.categoryId != widget.categoryId ||
        oldWidget.seriesId != widget.seriesId ||
        oldWidget.brandId != widget.brandId) {
      _paged?.dispose();
      _paged = null;
      _initPaged();
    }
  }

  void _initPaged() {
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
    final header = ref.watch(seriesHeaderProvider(widget.seriesId)).valueOrNull;
    final categoryName = widget.categoryId != null
        ? ref.watch(categoryTitleProvider(widget.categoryId!)).valueOrNull
        : null;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: Responsive.headerPadding(context),
            child: Row(children: [
              IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.of(context).pop()),
              const SizedBox(width: 8),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  header?.seriesName != null ? '${header!.seriesName} — Variants' : 'Variants',
                  style: Theme.of(context).textTheme.displayMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  categoryName != null && header?.brandName != null
                      ? 'Catalog → ${header!.brandName} → $categoryName → ${header.seriesName ?? ''}'
                      : header?.brandName != null
                          ? '${header!.brandName} · Products within this series'
                          : 'Products within this series',
                  style: Theme.of(context).textTheme.bodyMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ])),
              if (isPaged)
                IconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  tooltip: 'Refresh products',
                  onPressed: () => _paged!.loadInitial(),
                ),
            ]),
          ),
          Expanded(
            child: isPaged
                ? _buildPagedBody()
                : legacyAsync!.when(
                    loading: () => const Center(child: CircularProgressIndicator()),
                    error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]')),
                    data: (variants) {
                      if (variants.isEmpty) {
                        return Center(child: Text('No variants available', style: Theme.of(context).textTheme.bodyMedium));
                      }
                      final q = _query.trim().toLowerCase();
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
                            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                            onChanged: (v) => setState(() => _query = v),
                          ),
                          Expanded(
                            child: filtered.isEmpty
                                ? Center(
                                    child: Text(
                                      'No variants matching "$_query"',
                                      style: Theme.of(context).textTheme.bodyMedium,
                                    ),
                                  )
                                : ListView.builder(
                                    padding: Responsive.pagePadding(context),
                                    itemCount: filtered.length,
                                    itemBuilder: (_, i) => _VariantCard(
                                      variant: filtered[i],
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

  Widget _buildPagedBody() {
    final p = _paged!;
    return Column(
      children: [
        CatalogSearchField(
          controller: _searchCtrl,
          query: _query,
          hintText: 'Search all variants, SKU or HSN...',
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
          onChanged: (v) {
            setState(() => _query = v);
            p.setQuery(v);
          },
        ),
        Expanded(
          child: p.isInitialLoading
              ? const Center(child: CircularProgressIndicator())
              : p.error != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Unable to load products. Refresh and retry.'),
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
                      ? Center(
                          child: Text(
                            _query.trim().isNotEmpty
                                ? 'No variants matching "$_query"'
                                : 'No variants available',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        )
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
                            return _VariantCard(variant: p.items[i]);
                          },
                        ),
        ),
      ],
    );
  }
}

class _VariantCard extends StatelessWidget {
  final Variant variant;

  const _VariantCard({required this.variant});

  @override
  Widget build(BuildContext context) {
    final discountedPrice = variant.mrp * (1 - variant.currentDiscountRate / 100);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 480;
            final details = Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ProductThumbnail(
                  imageUrl: variant.imageUrl,
                  productName: variant.name,
                  size: 60,
                  borderRadius: 10,
                  innerPadding: 5,
                  enableLightbox: true,
                  memCacheSize: 220,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(variant.name, style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          RichText(
                            text: TextSpan(
                              style: const TextStyle(color: AppTheme.textSecondary, fontSize: 13),
                              children: [
                                const TextSpan(text: 'MRP: '),
                                TextSpan(
                                  text: '₹${variant.mrp.toStringAsFixed(2)}',
                                  style: const TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textPrimary),
                                ),
                              ],
                            ),
                          ),
                          if (variant.currentDiscountRate > 0)
                            _InfoChip(
                              'Std ${variant.currentDiscountRate.toStringAsFixed(1)}% → ₹${discountedPrice.toStringAsFixed(2)}',
                              AppTheme.accentPrimary,
                            ),
                          RichText(
                            text: TextSpan(
                              style: const TextStyle(color: AppTheme.textSecondary, fontSize: 13),
                              children: [
                                const TextSpan(text: 'Std Pkg: '),
                                TextSpan(
                                  text: '${variant.stdPkgQty}',
                                  style: const TextStyle(fontWeight: FontWeight.w600, color: AppTheme.textPrimary),
                                ),
                              ],
                            ),
                          ),
                          if (variant.hsnCode != null) _InfoChip('HSN: ${variant.hsnCode}', AppTheme.textMuted),
                        ],
                      ),
                      if (variant.specs.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: variant.specs
                              .map((s) => _InfoChip('${s.key}: ${s.value}', AppTheme.surfaceHover))
                              .toList(),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            );
            final actionButton = ElevatedButton.icon(
              onPressed: () => context.push(AppRoutes.accountantNewBill),
              icon: const Icon(Icons.point_of_sale_rounded, size: 16),
              label: const Text('Counter Bill'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.surfaceHover,
                foregroundColor: AppTheme.accentPrimary,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
            );
            if (compact) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  details,
                  const SizedBox(height: 10),
                  actionButton,
                ],
              );
            }
            return Row(
              children: [
                Expanded(child: details),
                const SizedBox(width: 12),
                actionButton,
              ],
            );
          },
        ),
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  final String label;
  final Color color;
  const _InfoChip(this.label, this.color);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Text(label, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w500)),
    );
  }
}

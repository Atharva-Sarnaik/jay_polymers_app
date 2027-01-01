import '../../../core/supabase/pages.dart';
// ─────────────────────────────────────────────────────────────
// customer_variant_catalog_screen.dart — Customer: pick variants and set qty
// ─────────────────────────────────────────────────────────────
import 'package:badges/badges.dart' as bdg;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/catalog/catalog_refresh.dart';
import '../../../core/catalog/paged_category_products.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/catalog_category_commands.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/catalog_helpers.dart';
import '../../../shared/widgets/catalog_variant_tile.dart';
import '../../rep/providers/cart_provider.dart';

final variantsForSeriesCustomerProvider = FutureProvider.autoDispose.family<List<Variant>, String>((ref, seriesId) async {
  // Query customer-safe projection (masks discounts when customer_show_discounts is FALSE
  // and avoids exposing internal discount_rate_history).
  final data = await allRows(supabase
      .from('variants_with_current_discount')
      .select('*')
      .eq('series_id', seriesId)
      .eq('is_active', true)
      ,sortBy:'name');

  return (data as List).map((j) => Variant.fromJson(j as Map<String, dynamic>)).toList();
});

final variantsForCategoryCustomerProvider = FutureProvider.autoDispose
    .family<List<Variant>, (String, String, String?)>((ref, args) async {
  return CatalogCategoryCommands.getCategorySeriesProducts(
    categoryId: args.$1,
    seriesId: args.$2,
    brandId: args.$3,
    activeOnly: true,
    pageSize: 250,
  );
});

class CustomerVariantCatalogScreen extends ConsumerStatefulWidget {
  final String seriesId;
  final String? brandId;
  final String? categoryId;
  const CustomerVariantCatalogScreen({
    super.key,
    required this.seriesId,
    this.brandId,
    this.categoryId,
  });

  @override
  ConsumerState<CustomerVariantCatalogScreen> createState() => _CustomerVariantCatalogScreenState();
}

class _CustomerVariantCatalogScreenState extends ConsumerState<CustomerVariantCatalogScreen> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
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
  void didUpdateWidget(covariant CustomerVariantCatalogScreen oldWidget) {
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
        activeOnly: true,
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
    final legacyAsync = isPaged ? null : ref.watch(variantsForSeriesCustomerProvider(widget.seriesId));
    final header = ref.watch(seriesHeaderProvider(widget.seriesId)).valueOrNull;
    final categoryName = widget.categoryId != null
        ? ref.watch(categoryTitleProvider(widget.categoryId!)).valueOrNull
        : null;
    final cart = ref.watch(cartProvider);
    final cartTotal = ref.watch(cartProvider.notifier).totalAfterDiscount;
    final currencyFmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: Responsive.headerPadding(context),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 1)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back_rounded, size: 20),
                      onPressed: () {
                        if (context.canPop()) {
                          context.pop();
                        } else {
                          context.go(AppRoutes.customerCatalog);
                        }
                      },
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            header?.seriesName ?? 'Select Products',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textPrimary,
                              letterSpacing: -0.3,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (header?.brandName != null)
                            Text(
                              categoryName != null
                                  ? 'Catalog → ${header!.brandName} → $categoryName → ${header.seriesName ?? ''}'
                                  : '${header!.brandName} · Select Products',
                              style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.search_rounded, size: 20, color: AppTheme.textSecondary),
                      tooltip: 'Global Catalog Search',
                      onPressed: () => context.push(AppRoutes.customerSearch),
                    ),
                    if (cart.isNotEmpty)
                      bdg.Badge(
                        badgeContent: Text(
                          '${cart.length}',
                          style: const TextStyle(color: AppTheme.accentText, fontSize: 11, fontWeight: FontWeight.w600),
                        ),
                        badgeStyle: const bdg.BadgeStyle(badgeColor: AppTheme.accentPrimary),
                        child: IconButton(
                          icon: const Icon(Icons.shopping_cart_outlined, size: 20, color: AppTheme.textPrimary),
                          onPressed: () => context.push(AppRoutes.customerCart),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _searchCtrl,
                  onChanged: (v) {
                    setState(() => _query = v.trim().toLowerCase());
                    _paged?.setQuery(v);
                  },
                  style: const TextStyle(fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText: isPaged
                        ? 'Search all products in this category...'
                        : 'Filter products in this series...',
                    prefixIcon: const Icon(Icons.filter_list_rounded, size: 18, color: AppTheme.textMuted),
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close_rounded, size: 17),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                              _paged?.setQuery('', debounce: Duration.zero);
                            },
                          )
                        : null,
                    filled: true,
                    fillColor: AppTheme.pageBackground,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: isPaged
                ? _buildPagedBody(currencyFmt)
                : legacyAsync!.when(
                    loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
                    error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]', style: const TextStyle(color: AppTheme.errorRed))),
                    data: (variants) {
                      final filtered = _query.isEmpty
                          ? variants
                          : variants.where((v) {
                              return v.name.toLowerCase().contains(_query) ||
                                  (v.sku?.toLowerCase().contains(_query) ?? false) ||
                                  (v.hsnCode?.toLowerCase().contains(_query) ?? false);
                            }).toList();
                      if (filtered.isEmpty) {
                        return const Center(
                          child: Text('No matching products found.', style: TextStyle(color: AppTheme.textSecondary)),
                        );
                      }
                      return ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
                        itemCount: filtered.length,
                        itemBuilder: (_, i) => CatalogVariantTile(
                          variant: filtered[i],
                          qty: ref.watch(cartProvider.notifier).qtyFor(filtered[i].id),
                          currencyFmt: currencyFmt,
                          onQtyChanged: (q) => ref.read(cartProvider.notifier).setVariantQty(filtered[i], q),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
      bottomNavigationBar: cart.isNotEmpty
          ? Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              decoration: const BoxDecoration(
                color: AppTheme.surfaceElevated,
                border: Border(top: BorderSide(color: AppTheme.cardBorder, width: 1)),
              ),
              child: SafeArea(
                child: AppPrimaryButton(
                  label: 'View Cart (${cart.length}) · ${currencyFmt.format(cartTotal)}',
                  icon: Icons.shopping_cart_checkout_rounded,
                  height: 48,
                  onPressed: () => context.push(AppRoutes.customerCart),
                ),
              ),
            )
          : null,
    );
  }

  Widget _buildPagedBody(NumberFormat currencyFmt) {
    final p = _paged!;
    if (p.isInitialLoading) {
      return const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary));
    }
    if (p.error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Could not load products. Check connection and retry.',
                style: TextStyle(color: AppTheme.errorRed)),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: p.retry,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Retry'),
            ),
          ],
        ),
      );
    }
    if (p.items.isEmpty) {
      return const Center(
        child: Text('No matching products found.', style: TextStyle(color: AppTheme.textSecondary)),
      );
    }
    return ListView.builder(
      controller: _scrollCtrl,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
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
        return CatalogVariantTile(
          variant: v,
          qty: ref.watch(cartProvider.notifier).qtyFor(v.id),
          currencyFmt: currencyFmt,
          onQtyChanged: (q) => ref.read(cartProvider.notifier).setVariantQty(v, q),
        );
      },
    );
  }
}

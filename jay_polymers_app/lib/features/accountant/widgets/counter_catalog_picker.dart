// ─────────────────────────────────────────────────────────────
// counter_catalog_picker.dart — Accountant Counter Billing
// category-based product picker (Brand -> Category -> Series ->
// Products). Reuses existing catalog RPCs (`053`–`057`),
// supports desktop dialog & mobile full-screen modal, complete
// pagination, and merges selections directly into the active
// CounterDraft basket without creating any duplicate lines.
// ─────────────────────────────────────────────────────────────
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/catalog/paged_category_products.dart';
import '../../../core/supabase/catalog_category_commands.dart';
import '../../../core/supabase/counter_commands.dart';
import '../../../core/supabase/pages.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/category_management_dialogs.dart'
    show categoryIconForKey;
import '../../../shared/widgets/product_thumbnail.dart';

/// Abstraction over catalog queries so the picker stays decoupled from
/// global Supabase state and is directly widget-testable.
abstract class CounterCatalogDataSource {
  Future<List<Brand>> loadBrands();
  Future<List<CatalogCategory>> loadCategories(String brandId);
  Future<List<Series>> loadSeries(String brandId, String categoryId);
  Future<CatalogPage<Variant>> loadProductsPage({
    required String brandId,
    required String categoryId,
    required String seriesId,
    required String query,
    required int page,
    required int pageSize,
  });
}

class SupabaseCounterCatalogDataSource implements CounterCatalogDataSource {
  const SupabaseCounterCatalogDataSource();

  @override
  Future<List<Brand>> loadBrands() async {
    final rows = await allRows(
      supabase.from('brands').select().isFilter('archived_at', null),
      sortBy: 'name',
    );
    return rows
        .map((j) => Brand.fromJson(Map<String, dynamic>.from(j)))
        .toList();
  }

  @override
  Future<List<CatalogCategory>> loadCategories(String brandId) {
    return CatalogCategoryCommands.getBrandCategories(brandId);
  }

  @override
  Future<List<Series>> loadSeries(String brandId, String categoryId) {
    return CatalogCategoryCommands.getCategorySeries(
      brandId: brandId,
      categoryId: categoryId,
    );
  }

  @override
  Future<CatalogPage<Variant>> loadProductsPage({
    required String brandId,
    required String categoryId,
    required String seriesId,
    required String query,
    required int page,
    required int pageSize,
  }) {
    return CatalogCategoryCommands.getCategorySeriesProductsPage(
      brandId: brandId,
      categoryId: categoryId,
      seriesId: seriesId,
      query: query,
      page: page,
      pageSize: pageSize,
      activeOnly: true,
    );
  }
}

enum _PickerLevel { brands, categories, series, products }

/// Batched stock loader callback so newly browsed products display
/// authoritative availability without querying live Tally or N+1 requests.
typedef StockAvailabilityLoader = Future<Map<String, CounterStockAvailability>>
    Function(List<String> variantIds);

class CounterCatalogPicker extends StatefulWidget {
  final CounterCatalogDataSource dataSource;
  final StockAvailabilityLoader? loadStockAvailability;
  final bool isTallyMode;
  final bool readOnly;
  final Map<String, CounterStockAvailability> stockAvail;
  final int Function(String variantId) qtyInBasket;
  final Future<bool> Function(Variant variant, int qty) onAddVariant;
  final int pageSize;

  const CounterCatalogPicker({
    super.key,
    this.dataSource = const SupabaseCounterCatalogDataSource(),
    this.loadStockAvailability,
    this.isTallyMode = false,
    this.readOnly = false,
    this.stockAvail = const {},
    required this.qtyInBasket,
    required this.onAddVariant,
    this.pageSize = 50,
  });

  /// Shows the picker as a large dialog on desktop and full-screen modal on mobile.
  static Future<void> show(
    BuildContext context, {
    CounterCatalogDataSource dataSource = const SupabaseCounterCatalogDataSource(),
    StockAvailabilityLoader? loadStockAvailability =
        CounterCommands.fetchStockAvailability,
    bool isTallyMode = false,
    bool readOnly = false,
    Map<String, CounterStockAvailability> stockAvail = const {},
    required int Function(String variantId) qtyInBasket,
    required Future<bool> Function(Variant variant, int qty) onAddVariant,
    int pageSize = 50,
  }) {
    final width = MediaQuery.sizeOf(context).width;
    final picker = CounterCatalogPicker(
      dataSource: dataSource,
      loadStockAvailability: loadStockAvailability,
      isTallyMode: isTallyMode,
      readOnly: readOnly,
      stockAvail: stockAvail,
      qtyInBasket: qtyInBasket,
      onAddVariant: onAddVariant,
      pageSize: pageSize,
    );
    if (width < 720) {
      return Navigator.of(context).push<void>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => Scaffold(
            backgroundColor: AppTheme.pageBackground,
            body: SafeArea(child: picker),
          ),
        ),
      );
    }
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => Dialog(
        backgroundColor: AppTheme.surfacePrimary,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960, maxHeight: 700),
          child: picker,
        ),
      ),
    );
  }

  @override
  State<CounterCatalogPicker> createState() => _CounterCatalogPickerState();
}

class _CounterCatalogPickerState extends State<CounterCatalogPicker> {
  final _currencyFmt =
      NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);
  final _filterCtrl = TextEditingController();
  final _productSearchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  _PickerLevel _level = _PickerLevel.brands;
  String _filterQuery = '';

  List<Brand> _brands = const [];
  List<CatalogCategory> _categories = const [];
  List<Series> _series = const [];

  Brand? _selectedBrand;
  CatalogCategory? _selectedCategory;
  Series? _selectedSeries;

  bool _loading = false;
  Object? _error;
  int _loadSeq = 0;

  PagedCatalogController<Variant>? _paged;
  final Map<String, int> _pendingQtys = {};
  final Set<String> _addingIds = {};
  int _basketAddsCount = 0;

  // Independent batched stock availability state for browsed products (Issue 3).
  static const int _stockBatchSize = 50;
  final Map<String, CounterStockAvailability> _pickerStockAvail = {};
  final Set<String> _stockLoadingIds = {};
  final Set<String> _stockFailedIds = {};
  int _stockLoadGen = 0;
  bool _stockBatchError = false;
  String _lastObservedPagedKey = '';

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _loadBrands();
  }

  void _onScroll() {
    final p = _paged;
    if (p == null || !_scrollCtrl.hasClients) return;
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 240) {
      p.loadMore();
    }
  }

  void _disposePaged() {
    _stockLoadGen++;
    _stockLoadingIds.clear();
    _stockFailedIds.clear();
    _stockBatchError = false;
    _lastObservedPagedKey = '';
    _paged?.removeListener(_onPagedChanged);
    _paged?.dispose();
    _paged = null;
  }

  void _onPagedChanged() {
    if (!mounted) return;
    setState(() {});
    final p = _paged;
    if (p != null) {
      final key = p.items.map((v) => v.id).join(',');
      if (key != _lastObservedPagedKey) {
        _lastObservedPagedKey = key;
        if (p.items.isNotEmpty) {
          _fetchStockForMissing(p.items.map((v) => v.id));
        }
      }
    }
  }

  Future<void> _fetchStockForMissing(
    Iterable<String> candidateIds, {
    bool forceRefresh = false,
  }) async {
    final loader = widget.loadStockAvailability;
    if (loader == null) return;
    final ids = candidateIds
        .where((id) =>
            id.isNotEmpty &&
            !_stockLoadingIds.contains(id) &&
            (forceRefresh || !_pickerStockAvail.containsKey(id)))
        .toSet()
        .toList();
    if (ids.isEmpty) return;

    final gen = _stockLoadGen;
    if (mounted) {
      setState(() {
        _stockLoadingIds.addAll(ids);
        _stockFailedIds.removeAll(ids);
        _stockBatchError = false;
      });
    }

    for (var i = 0; i < ids.length; i += _stockBatchSize) {
      if (!mounted || gen != _stockLoadGen) return;
      final chunk = ids.sublist(
        i,
        (i + _stockBatchSize).clamp(0, ids.length),
      );
      try {
        final result = await loader(chunk);
        if (!mounted || gen != _stockLoadGen) return;
        setState(() {
          _stockLoadingIds.removeAll(chunk);
          _stockFailedIds.removeAll(chunk);
          _pickerStockAvail.addAll(result);
        });
      } catch (_) {
        if (!mounted || gen != _stockLoadGen) return;
        setState(() {
          _stockLoadingIds.removeAll(chunk);
          _stockFailedIds.addAll(chunk);
          _stockBatchError = true;
        });
      }
    }
  }

  void _refreshVisibleStock() {
    final p = _paged;
    if (p == null || p.items.isEmpty) return;
    final ids = p.items.map((v) => v.id).toList();
    _stockLoadGen++;
    _stockLoadingIds.clear();
    _stockFailedIds.clear();
    for (final id in ids) {
      _pickerStockAvail.remove(id);
    }
    _fetchStockForMissing(ids, forceRefresh: true);
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _disposePaged();
    _filterCtrl.dispose();
    _productSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadBrands() async {
    final seq = ++_loadSeq;
    _disposePaged();
    setState(() {
      _level = _PickerLevel.brands;
      _selectedBrand = null;
      _selectedCategory = null;
      _selectedSeries = null;
      _loading = true;
      _error = null;
      _filterCtrl.clear();
      _filterQuery = '';
    });
    try {
      final brands = await widget.dataSource.loadBrands();
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _brands = brands;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _selectBrand(Brand brand) async {
    final seq = ++_loadSeq;
    _disposePaged();
    setState(() {
      _selectedBrand = brand;
      _selectedCategory = null;
      _selectedSeries = null;
      _categories = const [];
      _level = _PickerLevel.categories;
      _loading = true;
      _error = null;
      _filterCtrl.clear();
      _filterQuery = '';
    });
    try {
      final cats = await widget.dataSource.loadCategories(brand.id);
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _categories = cats;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _selectCategory(CatalogCategory cat) async {
    final brand = _selectedBrand;
    if (brand == null) return;
    final seq = ++_loadSeq;
    _disposePaged();
    setState(() {
      _selectedCategory = cat;
      _selectedSeries = null;
      _series = const [];
      _level = _PickerLevel.series;
      _loading = true;
      _error = null;
      _filterCtrl.clear();
      _filterQuery = '';
    });
    try {
      final list = await widget.dataSource.loadSeries(brand.id, cat.id);
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _series = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  void _selectSeries(Series s) {
    final brand = _selectedBrand;
    final cat = _selectedCategory;
    if (brand == null || cat == null) return;
    _loadSeq++;
    _disposePaged();
    _productSearchCtrl.clear();
    final ctrl = PagedCatalogController<Variant>(
      pageSize: widget.pageSize,
      idOf: (v) => v.id,
      fetcher: ({required query, required page, required pageSize}) =>
          widget.dataSource.loadProductsPage(
        brandId: brand.id,
        categoryId: cat.id,
        seriesId: s.id,
        query: query,
        page: page,
        pageSize: pageSize,
      ),
    );
    ctrl.addListener(_onPagedChanged);
    setState(() {
      _selectedSeries = s;
      _level = _PickerLevel.products;
      _loading = false;
      _error = null;
      _paged = ctrl;
    });
    ctrl.loadInitial();
  }

  void _goBackOneLevel() {
    switch (_level) {
      case _PickerLevel.products:
        final cat = _selectedCategory;
        if (cat != null) {
          _selectCategory(cat);
        } else if (_selectedBrand != null) {
          _selectBrand(_selectedBrand!);
        } else {
          _loadBrands();
        }
        break;
      case _PickerLevel.series:
        final brand = _selectedBrand;
        if (brand != null) {
          _selectBrand(brand);
        } else {
          _loadBrands();
        }
        break;
      case _PickerLevel.categories:
        _loadBrands();
        break;
      case _PickerLevel.brands:
        Navigator.of(context).pop();
        break;
    }
  }

  void _retryCurrent() {
    switch (_level) {
      case _PickerLevel.brands:
        _loadBrands();
        break;
      case _PickerLevel.categories:
        if (_selectedBrand != null) _selectBrand(_selectedBrand!);
        break;
      case _PickerLevel.series:
        if (_selectedCategory != null) _selectCategory(_selectedCategory!);
        break;
      case _PickerLevel.products:
        _paged?.retry();
        break;
    }
  }

  int _qtyFor(Variant v) {
    final step = v.stdPkgQty > 0 ? v.stdPkgQty : 1;
    return _pendingQtys[v.id] ?? step;
  }

  void _adjustQty(Variant v, int deltaSteps) {
    final step = v.stdPkgQty > 0 ? v.stdPkgQty : 1;
    final curr = _qtyFor(v);
    final next = curr + (deltaSteps * step);
    if (next < step) return;
    setState(() => _pendingQtys[v.id] = next);
  }

  Future<void> _addToBill(Variant v) async {
    if (widget.readOnly || _addingIds.contains(v.id)) return;
    final qty = _qtyFor(v);
    setState(() => _addingIds.add(v.id));
    try {
      final added = await widget.onAddVariant(v, qty);
      if (!mounted) return;
      if (added) {
        setState(() {
          _basketAddsCount++;
          _pendingQtys.remove(v.id);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Added $qty × ${v.name} to bill'),
            duration: const Duration(milliseconds: 1400),
            backgroundColor: AppTheme.statusSuccess,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _addingIds.remove(v.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _level == _PickerLevel.brands,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _level != _PickerLevel.brands) {
          _goBackOneLevel();
        }
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(),
          _buildBreadcrumbs(),
          Expanded(child: _buildBody()),
          _buildFooter(),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    final title = switch (_level) {
      _PickerLevel.brands => 'Browse Catalog — Select Brand',
      _PickerLevel.categories => '${_selectedBrand?.name ?? 'Brand'} — Categories',
      _PickerLevel.series => '${_selectedCategory?.name ?? 'Category'} — Series',
      _PickerLevel.products => '${_selectedSeries?.name ?? 'Series'} — Products',
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      decoration: const BoxDecoration(
        color: AppTheme.surfaceElevated,
        border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 1)),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: _level == _PickerLevel.brands ? 'Close picker' : 'Back',
            icon: Icon(
              _level == _PickerLevel.brands
                  ? Icons.close_rounded
                  : Icons.arrow_back_rounded,
            ),
            onPressed: _goBackOneLevel,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (_level == _PickerLevel.products && widget.loadStockAvailability != null)
            IconButton(
              tooltip: 'Refresh stock availability',
              icon: const Icon(Icons.inventory_2_outlined, size: 20),
              onPressed: _refreshVisibleStock,
            ),
          if (_level != _PickerLevel.brands)
            IconButton(
              tooltip: 'Close catalog picker',
              icon: const Icon(Icons.close_rounded),
              onPressed: () => Navigator.of(context).pop(),
            ),
        ],
      ),
    );
  }

  Widget _buildBreadcrumbs() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: AppTheme.pageBackground,
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _Crumb(
            label: 'Catalog',
            active: _level == _PickerLevel.brands,
            onTap: _level == _PickerLevel.brands ? null : _loadBrands,
          ),
          if (_selectedBrand != null) ...[
            const Icon(Icons.chevron_right, size: 15, color: AppTheme.textMuted),
            _Crumb(
              label: _selectedBrand!.name,
              active: _level == _PickerLevel.categories,
              onTap: _level == _PickerLevel.categories
                  ? null
                  : () => _selectBrand(_selectedBrand!),
            ),
          ],
          if (_selectedCategory != null) ...[
            const Icon(Icons.chevron_right, size: 15, color: AppTheme.textMuted),
            _Crumb(
              label: _selectedCategory!.name,
              active: _level == _PickerLevel.series,
              onTap: _level == _PickerLevel.series
                  ? null
                  : () => _selectCategory(_selectedCategory!),
            ),
          ],
          if (_selectedSeries != null) ...[
            const Icon(Icons.chevron_right, size: 15, color: AppTheme.textMuted),
            _Crumb(
              label: _selectedSeries!.name,
              active: true,
              onTap: null,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: AppTheme.accentPrimary),
      );
    }
    if (_error != null && _level != _PickerLevel.products) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Could not load catalog data. Check connection and retry.',
              style: TextStyle(color: AppTheme.errorRed),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _retryCurrent,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Retry'),
            ),
          ],
        ),
      );
    }

    return switch (_level) {
      _PickerLevel.brands => _buildBrandsGrid(),
      _PickerLevel.categories => _buildCategoriesGrid(),
      _PickerLevel.series => _buildSeriesGrid(),
      _PickerLevel.products => _buildProductsList(),
    };
  }

  Widget _buildBrandsGrid() {
    final q = _filterQuery.toLowerCase();
    final filtered = q.isEmpty
        ? _brands
        : _brands.where((b) => b.name.toLowerCase().contains(q)).toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: TextField(
            controller: _filterCtrl,
            decoration: const InputDecoration(
              hintText: 'Filter brands...',
              prefixIcon: Icon(Icons.search, size: 18),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _filterQuery = v.trim()),
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(child: Text('No brands found.'))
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
                      padding: const EdgeInsets.all(16),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        childAspectRatio: 1.0,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                      ),
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final b = filtered[i];
                        return AppCard(
                          padding: EdgeInsets.zero,
                          onTap: () => _selectBrand(b),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: b.logoUrl != null && b.logoUrl!.isNotEmpty
                                      ? CachedNetworkImage(
                                          imageUrl: b.logoUrl!,
                                          fit: BoxFit.contain,
                                          errorWidget: (_, _, _) => const Icon(
                                            Icons.business_outlined,
                                            size: 38,
                                            color: AppTheme.accentPrimary,
                                          ),
                                        )
                                      : const Center(
                                          child: Icon(
                                            Icons.business_outlined,
                                            size: 38,
                                            color: AppTheme.accentPrimary,
                                          ),
                                        ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: const BoxDecoration(
                                  color: AppTheme.pageBackground,
                                  border: Border(
                                    top: BorderSide(color: AppTheme.cardBorder),
                                  ),
                                ),
                                child: Text(
                                  b.name,
                                  textAlign: TextAlign.center,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildCategoriesGrid() {
    final q = _filterQuery.toLowerCase();
    final filtered = q.isEmpty
        ? _categories
        : _categories.where((c) => c.name.toLowerCase().contains(q)).toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: TextField(
            controller: _filterCtrl,
            decoration: const InputDecoration(
              hintText: 'Filter categories...',
              prefixIcon: Icon(Icons.search, size: 18),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _filterQuery = v.trim()),
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(child: Text('No categories available for this brand.'))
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
                      padding: const EdgeInsets.all(16),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        childAspectRatio: 0.96,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                      ),
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final cat = filtered[i];
                        final badge = cat.discountDisplayLabel;
                        return AppCard(
                          padding: EdgeInsets.zero,
                          onTap: () => _selectCategory(cat),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: cat.imageUrl != null &&
                                          cat.imageUrl!.isNotEmpty
                                      ? CachedNetworkImage(
                                          imageUrl: cat.imageUrl!,
                                          fit: BoxFit.contain,
                                          errorWidget: (_, _, _) => Icon(
                                            categoryIconForKey(
                                              cat.iconKey,
                                              systemKey: cat.systemKey,
                                            ),
                                            size: 38,
                                            color: AppTheme.accentPrimary,
                                          ),
                                        )
                                      : Center(
                                          child: Icon(
                                            categoryIconForKey(
                                              cat.iconKey,
                                              systemKey: cat.systemKey,
                                            ),
                                            size: 38,
                                            color: AppTheme.accentPrimary,
                                          ),
                                        ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
                                decoration: const BoxDecoration(
                                  color: AppTheme.pageBackground,
                                  border: Border(
                                    top: BorderSide(color: AppTheme.cardBorder),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      cat.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 2,
                                      children: [
                                        Text(
                                          '${cat.productCount} items',
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: AppTheme.textSecondary,
                                          ),
                                        ),
                                        if (badge != null)
                                          Text(
                                            badge,
                                            style: const TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w700,
                                              color: AppTheme.accentPrimary,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildSeriesGrid() {
    final q = _filterQuery.toLowerCase();
    final filtered = q.isEmpty
        ? _series
        : _series.where((s) => s.name.toLowerCase().contains(q)).toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: TextField(
            controller: _filterCtrl,
            decoration: const InputDecoration(
              hintText: 'Filter series...',
              prefixIcon: Icon(Icons.search, size: 18),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _filterQuery = v.trim()),
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(
                  child: Text('No series contain products in this category.'),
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
                      padding: const EdgeInsets.all(16),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        childAspectRatio: 1.0,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                      ),
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final s = filtered[i];
                        return AppCard(
                          padding: EdgeInsets.zero,
                          onTap: () => _selectSeries(s),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: s.heroImageUrl != null &&
                                          s.heroImageUrl!.isNotEmpty
                                      ? CachedNetworkImage(
                                          imageUrl: s.heroImageUrl!,
                                          fit: BoxFit.contain,
                                          errorWidget: (_, _, _) => const Icon(
                                            Icons.layers_outlined,
                                            size: 38,
                                            color: AppTheme.accentPrimary,
                                          ),
                                        )
                                      : const Center(
                                          child: Icon(
                                            Icons.layers_outlined,
                                            size: 38,
                                            color: AppTheme.accentPrimary,
                                          ),
                                        ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: const BoxDecoration(
                                  color: AppTheme.pageBackground,
                                  border: Border(
                                    top: BorderSide(color: AppTheme.cardBorder),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      s.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                    if (s.productCount != null)
                                      Text(
                                        '${s.productCount} products',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: AppTheme.textSecondary,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildProductsList() {
    final p = _paged!;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: TextField(
            controller: _productSearchCtrl,
            decoration: InputDecoration(
              hintText: 'Search all products, SKU or HSN in this series...',
              prefixIcon: const Icon(Icons.search, size: 18),
              isDense: true,
              suffixIcon: _productSearchCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.close, size: 17),
                      onPressed: () {
                        _productSearchCtrl.clear();
                        p.setQuery('', debounce: Duration.zero);
                      },
                    )
                  : null,
            ),
            onChanged: (v) {
              setState(() {});
              p.setQuery(v);
            },
          ),
        ),
        if (_stockBatchError)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Stock availability could not be refreshed for some items.',
                    style: TextStyle(fontSize: 11.5, color: AppTheme.warningOrange),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => _fetchStockForMissing(
                    _stockFailedIds.isNotEmpty
                        ? _stockFailedIds.toList()
                        : p.items.map((v) => v.id),
                    forceRefresh: true,
                  ),
                  icon: const Icon(Icons.refresh, size: 15),
                  label: const Text('Retry Stock'),
                ),
              ],
            ),
          ),
        if (!p.isInitialLoading && p.totalCount > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Showing ${p.items.length} of ${p.totalCount} product${p.totalCount == 1 ? '' : 's'}',
                style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
              ),
            ),
          ),
        Expanded(
          child: p.isInitialLoading
              ? const Center(
                  child: CircularProgressIndicator(color: AppTheme.accentPrimary),
                )
              : p.error != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Could not load products. Retry.',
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
                      ? const Center(child: Text('No matching products found.'))
                      : ListView.builder(
                          controller: _scrollCtrl,
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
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
                            return _buildProductRow(p.items[i]);
                          },
                        ),
        ),
      ],
    );
  }

  String _formatStockQty(double? qty) {
    if (qty == null) return '';
    if (qty % 1 == 0) return qty.toStringAsFixed(0);
    final s = qty.toStringAsFixed(3);
    return s.replaceFirst(RegExp(r'\.?0+$'), '');
  }

  (String text, Color color)? _describeStock(Variant v) {
    if (_stockLoadingIds.contains(v.id)) {
      return ('Checking stock…', AppTheme.textMuted);
    }
    if (_stockFailedIds.contains(v.id)) {
      return ('Stock unavailable', AppTheme.warningOrange);
    }
    final avail = _pickerStockAvail[v.id] ?? widget.stockAvail[v.id];
    if (avail == null) {
      if (widget.loadStockAvailability != null) {
        return ('Stock unknown', AppTheme.textMuted);
      }
      if (widget.isTallyMode &&
          (v.tallyStockItemName == null || v.tallyStockItemName!.isEmpty)) {
        return ('Tally unmapped', AppTheme.warningOrange);
      }
      return null;
    }
    final syncSuffix = avail.sourceObservedAt != null
        ? ' · ${DateFormat('dd MMM HH:mm').format(avail.sourceObservedAt!.toLocal())}'
        : '';
    return switch (avail.status) {
      'VERIFIED' => (
          'Avail: ${_formatStockQty(avail.availableQty)} ${avail.unit}$syncSuffix',
          AppTheme.statusSuccess,
        ),
      'ZERO' => (
          'Out of stock (0 ${avail.unit})$syncSuffix',
          AppTheme.warningOrange,
        ),
      'NEGATIVE' => (
          'Negative stock (${_formatStockQty(avail.observedQty)} ${avail.unit})$syncSuffix',
          AppTheme.errorRed,
        ),
      'UNMAPPED' => ('Tally unmapped', AppTheme.warningOrange),
      'STALE' => (
          avail.observedQty != null
              ? 'Stock stale (${_formatStockQty(avail.observedQty)} ${avail.unit})$syncSuffix'
              : 'Stock stale$syncSuffix',
          AppTheme.warningOrange,
        ),
      'UNRECONCILED' => (
          'Stock unreconciled (${avail.unit})',
          AppTheme.warningOrange,
        ),
      _ => ('Stock unknown', AppTheme.textMuted),
    };
  }

  Widget _buildProductRow(Variant v) {
    final effPrice = v.mrp * (1 - v.currentDiscountRate / 100);
    final step = v.stdPkgQty > 0 ? v.stdPkgQty : 1;
    final qty = _qtyFor(v);
    final inBasket = widget.qtyInBasket(v.id);
    final stockDisplay = _describeStock(v);
    final adding = _addingIds.contains(v.id);

    return AppCard(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 520;
          final info = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ProductThumbnail(
                imageUrl: v.imageUrl,
                productName: v.name,
                size: 54,
                borderRadius: 8,
                innerPadding: 4,
                enableLightbox: false,
                memCacheSize: 160,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      v.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_selectedBrand?.name ?? v.catalogBrand ?? '—'} · '
                      '${_selectedSeries?.name ?? v.catalogSeries ?? '—'} · '
                      'SKU ${v.sku ?? 'unassigned'}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'MRP ${_currencyFmt.format(v.mrp)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: v.currentDiscountRate > 0
                                ? AppTheme.textMuted
                                : AppTheme.textPrimary,
                            decoration: v.currentDiscountRate > 0
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                        if (v.currentDiscountRate > 0)
                          Text(
                            '${v.currentDiscountRate.toStringAsFixed(v.currentDiscountRate % 1 == 0 ? 0 : 2)}% off → ${_currencyFmt.format(effPrice)}',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.accentPrimary,
                            ),
                          ),
                        Text(
                          'GST ${v.gstRatePct.toStringAsFixed(0)}% · Pack $step ${v.tallyUnit}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        if (stockDisplay != null)
                          Text(
                            stockDisplay.$1,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: stockDisplay.$2,
                            ),
                          ),
                        if (inBasket > 0)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.statusSuccessBg,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              'In Bill: $inBasket',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.statusSuccess,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          );

          final controls = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.remove_circle_outline, size: 20),
                onPressed: widget.readOnly || qty <= step
                    ? null
                    : () => _adjustQty(v, -1),
              ),
              Text(
                '$qty',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                ),
              ),
              IconButton(
                icon: const Icon(Icons.add_circle_outline, size: 20),
                onPressed: widget.readOnly ? null : () => _adjustQty(v, 1),
              ),
              const SizedBox(width: 4),
              FilledButton(
                onPressed: (widget.readOnly || adding) ? null : () => _addToBill(v),
                child: Text(adding ? 'Adding...' : 'Add to Bill'),
              ),
            ],
          );

          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                info,
                const SizedBox(height: 8),
                Align(alignment: Alignment.centerRight, child: controls),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: info),
              const SizedBox(width: 10),
              controls,
            ],
          );
        },
      ),
    );
  }

  Widget _buildFooter() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: const BoxDecoration(
        color: AppTheme.surfaceElevated,
        border: Border(top: BorderSide(color: AppTheme.cardBorder, width: 1)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _basketAddsCount == 0
                  ? 'Browse and add products directly into the active bill.'
                  : '$_basketAddsCount addition${_basketAddsCount == 1 ? '' : 's'} added to the active bill.',
              style: const TextStyle(
                fontSize: 12,
                color: AppTheme.textSecondary,
              ),
            ),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Return to Bill'),
          ),
        ],
      ),
    );
  }
}

class _Crumb extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback? onTap;

  const _Crumb({required this.label, required this.active, this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(4),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? AppTheme.textPrimary : AppTheme.accentPrimary,
          ),
        ),
      ),
    );
  }
}

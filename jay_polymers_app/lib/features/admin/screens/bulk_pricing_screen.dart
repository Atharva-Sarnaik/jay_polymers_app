import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/catalog/catalog_commands.dart';
import '../../../core/catalog/catalog_refresh.dart';
import '../../../core/supabase/catalog_category_commands.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/category_management_dialogs.dart'
    show CategoryDiscountDialog;

/// Abstraction over Supabase calls used by [BulkPricingScreen] so
/// async races, failures, retries, and stale previews are widget-testable.
abstract class BulkPricingDataSource {
  Future<List<Brand>> loadBrands();
  Future<List<Series>> loadSeries();
  Future<List<CatalogCategory>> loadBrandCategories(String brandId);
  Future<int> countScope(Map<String, dynamic> scope);
  Future<Map<String, dynamic>> preview(Map<String, dynamic> request);
  Future<int> publish(String token, Map<String, dynamic> request);
}

class SupabaseBulkPricingDataSource implements BulkPricingDataSource {
  const SupabaseBulkPricingDataSource();

  @override
  Future<List<Brand>> loadBrands() async {
    final brandsData = await supabase
        .from('brands')
        .select()
        .isFilter('archived_at', null)
        .order('name');
    return (brandsData as List)
        .map((j) => Brand.fromJson(Map<String, dynamic>.from(j as Map)))
        .toList();
  }

  @override
  Future<List<Series>> loadSeries() async {
    final seriesData = await supabase
        .from('series')
        .select()
        .isFilter('archived_at', null)
        .order('name');
    return (seriesData as List)
        .map((j) => Series.fromJson(Map<String, dynamic>.from(j as Map)))
        .toList();
  }

  @override
  Future<List<CatalogCategory>> loadBrandCategories(String brandId) {
    return CatalogCategoryCommands.getBrandCategories(brandId);
  }

  @override
  Future<int> countScope(Map<String, dynamic> scope) async {
    final count = await supabase.rpc(
      'catalog_count',
      params: {'p_scope': scope},
    );
    return (count as num).toInt();
  }

  @override
  Future<Map<String, dynamic>> preview(Map<String, dynamic> request) {
    return previewCatalog(request);
  }

  @override
  Future<int> publish(String token, Map<String, dynamic> request) {
    return publishCatalog(token, request);
  }
}

class BulkPricingScreen extends ConsumerStatefulWidget {
  final BulkPricingDataSource dataSource;
  const BulkPricingScreen({
    super.key,
    this.dataSource = const SupabaseBulkPricingDataSource(),
  });

  @override
  ConsumerState<BulkPricingScreen> createState() => _BulkPricingScreenState();
}

class _BulkPricingScreenState extends ConsumerState<BulkPricingScreen> {
  List<Brand> _brands = [];
  List<Series> _series = [];
  List<CatalogCategory> _brandCategories = [];
  bool _loadingCategories = false;
  String? _categoriesError;

  String? _selectedBrandId;
  String? _selectedSeriesId;
  String? _selectedCategoryId; // Brand-specific category UUID
  String _selectedCategory = 'All'; // Used strictly when All Brands selected
  int _matchingCount = 0;
  bool _countLoading = false;
  String? _countError;

  final _discountCtrl = TextEditingController();
  final _hsnCtrl = TextEditingController();
  double? _selectedGstSlab;

  bool _loading = true;
  bool _applying = false;
  int _categoryGen = 0;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _loadInitial();
  }

  @override
  void dispose() {
    _categoryGen++;
    _generation++;
    _discountCtrl.dispose();
    _hsnCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadInitial() async {
    setState(() => _loading = true);
    try {
      final brands = await widget.dataSource.loadBrands();
      final series = await widget.dataSource.loadSeries();
      if (!mounted) return;
      setState(() {
        _brands = brands;
        _series = series;
        _loading = false;
      });
      await _refreshMatchingCount();
    } catch (_) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not load catalog. Check your connection and refresh. [NET-01]',
            ),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    }
  }

  /// True only when the current filter selection is complete, loaded, and
  /// free of errors so invalid/incomplete scopes can NEVER reach the server.
  bool get _hasValidScope {
    if (_loading || _loadingCategories || _categoriesError != null) {
      return false;
    }
    if (_countLoading || _countError != null) {
      return false;
    }
    if (_selectedBrandId != null) {
      final cid = _selectedCategoryId?.trim() ?? '';
      return cid.isNotEmpty && _brandCategories.any((c) => c.id == cid);
    }
    return _selectedCategory == 'All' ||
        _selectedCategory == 'Pipes' ||
        _selectedCategory == 'Fittings';
  }

  /// Canonical scope map: omits null keys and NEVER mixes `category_id` with `category`.
  Map<String, dynamic> get _scope {
    if (_selectedBrandId != null) {
      final cid = _selectedCategoryId?.trim() ?? '';
      return {
        'brand_id': _selectedBrandId,
        if (_selectedSeriesId != null) 'series_id': _selectedSeriesId,
        'category_id': cid,
      };
    }
    return {
      if (_selectedSeriesId != null) 'series_id': _selectedSeriesId,
      'category': _selectedCategory,
    };
  }

  CatalogCategory? get _selectedCatalogCategory {
    final cid = _selectedCategoryId;
    if (cid == null) return null;
    for (final c in _brandCategories) {
      if (c.id == cid) return c;
    }
    return null;
  }

  String get _selectedBrandName {
    if (_selectedBrandId == null) return 'All Brands';
    for (final b in _brands) {
      if (b.id == _selectedBrandId) return b.name;
    }
    return 'Brand';
  }

  String get _selectedSeriesName {
    if (_selectedSeriesId == null) return 'All Series';
    for (final s in _series) {
      if (s.id == _selectedSeriesId) return s.name;
    }
    return 'Series';
  }

  bool get _isBroadScope {
    if (_selectedBrandId == null && _selectedSeriesId == null) return true;
    final cat = _selectedCatalogCategory;
    return _selectedSeriesId == null && (cat?.isAllProducts ?? false);
  }

  String get _scopeSummary {
    final catLabel = _selectedBrandId != null
        ? (_selectedCatalogCategory?.name ?? 'Unselected')
        : _selectedCategory;
    return 'Brand: $_selectedBrandName\nCategory: $catLabel\nSeries: $_selectedSeriesName';
  }

  Future<void> _loadBrandCategories(String? brandId) async {
    final gen = ++_categoryGen;
    // Immediately invalidate any previous matching count & preview token.
    _generation++;
    if (brandId == null) {
      setState(() {
        _brandCategories = [];
        _selectedCategoryId = null;
        _loadingCategories = false;
        _categoriesError = null;
        _matchingCount = 0;
        _countLoading = false;
        _countError = null;
      });
      await _refreshMatchingCount();
      return;
    }
    setState(() {
      _brandCategories = [];
      _selectedCategoryId = null;
      _loadingCategories = true;
      _categoriesError = null;
      _matchingCount = 0;
      _countLoading = false;
      _countError = null;
    });
    try {
      final cats = await widget.dataSource.loadBrandCategories(brandId);
      if (!mounted || gen != _categoryGen || _selectedBrandId != brandId) return;
      final allCat = cats.where((c) => c.isAllProducts).firstOrNull;
      setState(() {
        _brandCategories = cats;
        // Require explicit valid All Products selection when available;
        // if brand somehow lacks categories, keep selection null (never broaden!).
        _selectedCategoryId = allCat?.id ?? cats.firstOrNull?.id;
        _loadingCategories = false;
        _categoriesError = cats.isEmpty ? 'No categories found for this brand.' : null;
      });
      if (_selectedCategoryId != null) {
        await _refreshMatchingCount();
      }
    } catch (_) {
      if (!mounted || gen != _categoryGen || _selectedBrandId != brandId) return;
      // Fail closed: DO NOT fall back to All Products on error.
      setState(() {
        _brandCategories = [];
        _selectedCategoryId = null;
        _loadingCategories = false;
        _categoriesError = 'Could not load categories for $_selectedBrandName. Retry before applying.';
        _matchingCount = 0;
        _countLoading = false;
        _countError = null;
      });
    }
  }

  Future<void> _refreshMatchingCount() async {
    final generation = ++_generation;
    if (_selectedBrandId != null && (_selectedCategoryId?.trim().isEmpty ?? true)) {
      setState(() {
        _matchingCount = 0;
        _countLoading = false;
        _countError = null;
      });
      return;
    }
    final requestedScope = Map<String, dynamic>.from(_scope);
    setState(() {
      _matchingCount = 0;
      _countLoading = true;
      _countError = null;
    });
    try {
      final count = await widget.dataSource.countScope(requestedScope);
      if (!mounted || generation != _generation) return;
      setState(() {
        _matchingCount = count;
        _countLoading = false;
        _countError = null;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _matchingCount = 0;
        _countLoading = false;
        _countError = 'Count unavailable. Retry preview. [CAT-03]';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Count unavailable. Refresh the preview. [CAT-03]'),
        ),
      );
    }
  }

  Future<void> _openPersistentCategoryDiscount() async {
    final cat = _selectedCatalogCategory;
    if (cat == null || !_hasValidScope || _applying) return;
    final applied = await showDialog<bool>(
      context: context,
      builder: (_) => CategoryDiscountDialog(
        category: cat,
        brandName: _selectedBrandName,
        onApplied: () => invalidateCatalogAfterDiscountChange(
          ref,
          brandId: _selectedBrandId,
        ),
      ),
    );
    if (applied == true && mounted) {
      await _loadBrandCategories(_selectedBrandId);
    }
  }

  Future<void> _applyBulkDiscount() => _apply('discount');
  Future<void> _applyBulkGstHsn() => _apply('tax');

  Future<void> _apply(String kind) async {
    if (_applying || !_hasValidScope || _matchingCount == 0) return;
    final generation = _generation;
    final originBrandId = _selectedBrandId;
    final originCategoryId = _selectedCategoryId;
    final originSeriesId = _selectedSeriesId;
    final originLegacyCategory = _selectedCategory;
    final rate = double.tryParse(_discountCtrl.text.trim());
    final hsn = _hsnCtrl.text.trim();
    final gst = _selectedGstSlab;

    // Synchronous guard before any await to prevent double-click submissions.
    setState(() => _applying = true);
    try {
      if (kind == 'discount' &&
          (rate == null || !rate.isFinite || rate < 0 || rate > 100)) {
        throw const FormatException('Enter a discount from 0 to 100.');
      }
      if (kind == 'tax' && hsn.isEmpty && gst == null) {
        throw const FormatException('Select GST or enter an HSN code.');
      }
      final scopePayload = Map<String, dynamic>.from(_scope);
      final count = await confirmPricing(
        context,
        {
          'kind': kind,
          'scope': scopePayload,
          if (kind == 'discount') 'rate': rate,
          if (kind == 'tax') ...{'gst': gst, 'hsn': hsn.isEmpty ? null : hsn},
        },
        scopeSummary: _scopeSummary,
        isBroadScope: _isBroadScope,
        previewFn: widget.dataSource.preview,
        publishFn: widget.dataSource.publish,
        unchanged: () =>
            mounted &&
            generation == _generation &&
            _selectedBrandId == originBrandId &&
            _selectedCategoryId == originCategoryId &&
            _selectedSeriesId == originSeriesId &&
            _selectedCategory == originLegacyCategory &&
            _hasValidScope &&
            (kind == 'discount'
                ? rate == double.tryParse(_discountCtrl.text.trim())
                : gst == _selectedGstSlab && hsn == _hsnCtrl.text.trim()),
      );
      if (mounted && count != null) {
        if (kind == 'discount') {
          invalidateCatalogAfterDiscountChange(ref, brandId: _selectedBrandId);
        } else {
          invalidateCatalogAfterCategoryChange(ref, brandId: _selectedBrandId);
        }
        await _refreshMatchingCount();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Updated $count products.')),
          );
        }
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Check the current prices before retrying. [CAT-04]'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final filteredSeries = _selectedBrandId == null
        ? _series
        : _series.where((s) => s.brandId == _selectedBrandId).toList();
    final canApply = _hasValidScope && _matchingCount > 0 && !_applying;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 24, 14),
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
                  onPressed: () {
                    if (context.canPop()) context.pop();
                  },
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Bulk Discount, GST & HSN Manager',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      Text(
                        'Update standard discounts, GST slabs, or HSN codes across entire brands or series',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(
                      color: AppTheme.accentPrimary,
                    ),
                  )
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 680),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AppCard(
                            padding: const EdgeInsets.all(18),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  '1. Target Scope',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                DropdownButtonFormField<String?>(
                                  key: ValueKey('brand-${_selectedBrandId ?? 'all'}'),
                                  initialValue: _selectedBrandId,
                                  decoration: const InputDecoration(
                                    labelText: 'Brand',
                                  ),
                                  items: [
                                    const DropdownMenuItem(
                                      value: null,
                                      child: Text('All Brands'),
                                    ),
                                    ..._brands.map(
                                      (b) => DropdownMenuItem(
                                        value: b.id,
                                        child: Text(b.name),
                                      ),
                                    ),
                                  ],
                                  onChanged: _applying
                                      ? null
                                      : (v) {
                                          setState(() {
                                            _selectedBrandId = v;
                                            _selectedSeriesId = null;
                                            _selectedCategoryId = null;
                                            _selectedCategory = 'All';
                                            _matchingCount = 0;
                                            _countError = null;
                                            _categoriesError = null;
                                          });
                                          _loadBrandCategories(v);
                                        },
                                ),
                                const SizedBox(height: 12),
                                const Text(
                                  'Category (membership-based)',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: AppTheme.textSecondary,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                if (_loadingCategories)
                                  const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 8),
                                    child: LinearProgressIndicator(minHeight: 2),
                                  )
                                else if (_categoriesError != null)
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          _categoriesError!,
                                          style: const TextStyle(
                                            color: AppTheme.errorRed,
                                            fontSize: 12.5,
                                          ),
                                        ),
                                      ),
                                      TextButton.icon(
                                        onPressed: () =>
                                            _loadBrandCategories(_selectedBrandId),
                                        icon: const Icon(Icons.refresh, size: 16),
                                        label: const Text('Retry'),
                                      ),
                                    ],
                                  )
                                else if (_selectedBrandId != null)
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: _brandCategories.map((cat) {
                                      final selected = _selectedCategoryId == cat.id;
                                      final disc = cat.configuredDiscountPct != null
                                          ? ' · ${cat.configuredDiscountPct!.toStringAsFixed(cat.configuredDiscountPct! % 1 == 0 ? 0 : 1)}%'
                                          : '';
                                      return ChoiceChip(
                                        label: Text('${cat.name} (${cat.productCount})$disc'),
                                        selected: selected,
                                        selectedColor: AppTheme.accentTint,
                                        onSelected: _applying
                                            ? null
                                            : (_) {
                                                setState(() {
                                                  _selectedCategoryId = cat.id;
                                                  _matchingCount = 0;
                                                  _countError = null;
                                                });
                                                _refreshMatchingCount();
                                              },
                                      );
                                    }).toList(),
                                  )
                                else
                                  Wrap(
                                    spacing: 8,
                                    children: ['All', 'Pipes', 'Fittings'].map((cat) {
                                      final selected = _selectedCategory == cat;
                                      return ChoiceChip(
                                        label: Text(cat),
                                        selected: selected,
                                        selectedColor: AppTheme.accentTint,
                                        onSelected: _applying
                                            ? null
                                            : (_) {
                                                setState(() {
                                                  _selectedCategory = cat;
                                                  _matchingCount = 0;
                                                  _countError = null;
                                                });
                                                _refreshMatchingCount();
                                              },
                                      );
                                    }).toList(),
                                  ),
                                const SizedBox(height: 12),
                                DropdownButtonFormField<String?>(
                                  key: ValueKey(
                                    'series-${_selectedBrandId ?? 'all'}-${_selectedSeriesId ?? 'all'}',
                                  ),
                                  initialValue: filteredSeries.any(
                                    (s) => s.id == _selectedSeriesId,
                                  )
                                      ? _selectedSeriesId
                                      : null,
                                  decoration: const InputDecoration(
                                    labelText: 'Series (optional intersection filter)',
                                  ),
                                  items: [
                                    const DropdownMenuItem(
                                      value: null,
                                      child: Text('All Series'),
                                    ),
                                    ...filteredSeries.map(
                                      (s) => DropdownMenuItem(
                                        value: s.id,
                                        child: Text(s.name),
                                      ),
                                    ),
                                  ],
                                  onChanged: _applying
                                      ? null
                                      : (v) {
                                          setState(() {
                                            _selectedSeriesId = v;
                                            _matchingCount = 0;
                                            _countError = null;
                                          });
                                          _refreshMatchingCount();
                                        },
                                ),
                                const SizedBox(height: 12),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _countError != null
                                        ? AppTheme.errorRed.withValues(alpha: 0.08)
                                        : AppTheme.accentTint,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        _loadingCategories || _countLoading
                                            ? 'Loading matching SKUs...'
                                            : _categoriesError != null
                                                ? 'Select a valid category before applying'
                                                : _countError ??
                                                    'Matching Active SKUs: $_matchingCount',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          color: _countError != null ||
                                                  _categoriesError != null
                                              ? AppTheme.errorRed
                                              : AppTheme.accentPrimary,
                                          fontSize: 13,
                                        ),
                                      ),
                                      if (_countError != null) ...[
                                        const SizedBox(width: 8),
                                        TextButton(
                                          onPressed: _refreshMatchingCount,
                                          child: const Text('Retry'),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          AppCard(
                            padding: const EdgeInsets.all(18),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  '2. Apply Bulk Product Discount (One-Time BULK Rule)',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  'Applies VERIFIED_BULK discount events only to the currently matching products. '
                                  'Removing an individual PRODUCT discount later preserves these BULK rates.',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: AppTheme.textSecondary,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                TextField(
                                  controller: _discountCtrl,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                  decoration: const InputDecoration(
                                    labelText: 'New Standard Discount Rate (%)',
                                    hintText: 'e.g. 42.5',
                                  ),
                                ),
                                const SizedBox(height: 14),
                                AppPrimaryButton(
                                  label:
                                      'Apply Bulk Discount ($_matchingCount SKUs)',
                                  icon: Icons.percent_rounded,
                                  width: double.infinity,
                                  isLoading: _applying,
                                  onPressed: canApply ? _applyBulkDiscount : null,
                                ),
                                if (_selectedCatalogCategory != null) ...[
                                  const SizedBox(height: 10),
                                  AppSecondaryButton(
                                    label:
                                        'Category Rule (${_selectedCatalogCategory!.name})',
                                    icon: Icons.category_outlined,
                                    width: double.infinity,
                                    onPressed: (_applying || !_hasValidScope)
                                        ? null
                                        : _openPersistentCategoryDiscount,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          AppCard(
                            padding: const EdgeInsets.all(18),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  '3. Bulk GST Slab & HSN Code',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  children: [
                                    Expanded(
                                      child: DropdownButtonFormField<double?>(
                                        initialValue: _selectedGstSlab,
                                        decoration: const InputDecoration(
                                          labelText: 'GST Slab (%)',
                                        ),
                                        items: const [
                                          DropdownMenuItem(
                                            value: null,
                                            child: Text('Keep Existing'),
                                          ),
                                          DropdownMenuItem(
                                            value: 0.0,
                                            child: Text('0%'),
                                          ),
                                          DropdownMenuItem(
                                            value: 5.0,
                                            child: Text('5%'),
                                          ),
                                          DropdownMenuItem(
                                            value: 12.0,
                                            child: Text('12%'),
                                          ),
                                          DropdownMenuItem(
                                            value: 18.0,
                                            child: Text('18%'),
                                          ),
                                          DropdownMenuItem(
                                            value: 28.0,
                                            child: Text('28%'),
                                          ),
                                        ],
                                        onChanged: _applying
                                            ? null
                                            : (v) => setState(
                                                  () => _selectedGstSlab = v,
                                                ),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: TextField(
                                        controller: _hsnCtrl,
                                        decoration: const InputDecoration(
                                          labelText: 'HSN Code (optional)',
                                          hintText: 'e.g. 3917',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 14),
                                AppSecondaryButton(
                                  label:
                                      'Update GST / HSN for $_matchingCount SKUs',
                                  icon: Icons.receipt_outlined,
                                  width: double.infinity,
                                  isLoading: _applying,
                                  onPressed: canApply ? _applyBulkGstHsn : null,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

import 'package:flutter/material.dart';
import '../../../core/catalog/catalog_commands.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/app_card.dart';

class BulkPricingScreen extends ConsumerStatefulWidget {
  const BulkPricingScreen({super.key});

  @override
  ConsumerState<BulkPricingScreen> createState() => _BulkPricingScreenState();
}

class _BulkPricingScreenState extends ConsumerState<BulkPricingScreen> {
  List<Brand> _brands = [];
  List<Series> _series = [];

  String? _selectedBrandId;
  String? _selectedSeriesId;
  String _selectedCategory = 'All';
  int _matchingCount = 0;

  final _discountCtrl = TextEditingController();
  final _hsnCtrl = TextEditingController();
  double? _selectedGstSlab;

  bool _loading = true;
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    _loadInitial();
  }

  @override
  void dispose() {
    _discountCtrl.dispose();
    _hsnCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadInitial() async {
    setState(() => _loading = true);
    try {
      final brandsData = await supabase
          .from('brands')
          .select()
          .isFilter('archived_at', null)
          .order('name');
      final seriesData = await supabase
          .from('series')
          .select()
          .isFilter('archived_at', null)
          .order('name');
      if (mounted) {
        setState(() {
          _brands = (brandsData as List).map((j) => Brand.fromJson(j)).toList();
          _series = (seriesData as List)
              .map((j) => Series.fromJson(j))
              .toList();
          _loading = false;
        });
      }
      await _refreshMatchingCount();
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not load catalog. Check your connection and refresh. [NET-01]'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    }
  }

  Map<String, dynamic> get _scope => {
    'brand_id': _selectedBrandId,
    'series_id': _selectedSeriesId,
    'category': _selectedCategory,
  };
  int _generation = 0;
  Future<void> _refreshMatchingCount() async {
    final generation = ++_generation;
    setState(() => _matchingCount = 0);
    try {
      final count = await supabase.rpc(
        'catalog_count',
        params: {'p_scope': _scope},
      );
      if (mounted && generation == _generation) {
        setState(() => _matchingCount = count);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Count unavailable. Refresh the preview. [CAT-03]')));
      }
    }
  }

  Future<void> _applyBulkDiscount() => _apply('discount');
  Future<void> _applyBulkGstHsn() => _apply('tax');
  Future<void> _apply(String kind) async {
    if (_applying) return;
    final generation = _generation;
    final rate = double.tryParse(_discountCtrl.text.trim());
    final hsn = _hsnCtrl.text.trim();
    final gst = _selectedGstSlab;
    setState(() => _applying = true);
    try {
      if (kind == 'discount' &&
          (rate == null || !rate.isFinite || rate < 0 || rate > 100)) {
        throw const FormatException('Enter a discount from 0 to 100.');
      }
      if (kind == 'tax' && hsn.isEmpty && gst == null) {
        throw const FormatException('Select GST or enter an HSN code.');
      }
      final count = await confirmPricing(
        context,
        {
          'kind': kind,
          'scope': _scope,
          if (kind == 'discount') 'rate': rate,
          if (kind == 'tax') ...{'gst': gst, 'hsn': hsn.isEmpty ? null : hsn},
        },
        unchanged: () =>
            generation == _generation &&
            (kind == 'discount'
                ? rate == double.tryParse(_discountCtrl.text.trim())
                : gst == _selectedGstSlab && hsn == _hsnCtrl.text.trim()),
      );
      if (mounted && count != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Updated $count products.')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Check the current prices before retrying. [CAT-04]')));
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
                                  value: _selectedBrandId,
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
                                  onChanged: (v) {
                                    setState(() {
                                      _selectedBrandId = v;
                                      _selectedSeriesId = null;
                                    });
                                    _refreshMatchingCount();
                                  },
                                ),
                                const SizedBox(height: 12),
                                DropdownButtonFormField<String?>(
                                  value: _selectedSeriesId,
                                  decoration: const InputDecoration(
                                    labelText: 'Series',
                                  ),
                                  items: [
                                    const DropdownMenuItem(
                                      value: null,
                                      child: Text('All Series'),
                                    ),
                                    ...filteredSeries.map(
                                      (s) => DropdownMenuItem(
                                        value: s.id,
                                        child: Text(
                                          '${s.name} (${s.category})',
                                        ),
                                      ),
                                    ),
                                  ],
                                  onChanged: (v) {
                                    setState(() => _selectedSeriesId = v);
                                    _refreshMatchingCount();
                                  },
                                ),
                                const SizedBox(height: 12),
                                Wrap(
                                  spacing: 8,
                                  children: ['All', 'Pipes', 'Fittings'].map((
                                    cat,
                                  ) {
                                    final selected = _selectedCategory == cat;
                                    return ChoiceChip(
                                      label: Text(cat),
                                      selected: selected,
                                      selectedColor: AppTheme.accentTint,
                                      onSelected: (_) {
                                        setState(() => _selectedCategory = cat);
                                        _refreshMatchingCount();
                                      },
                                    );
                                  }).toList(),
                                ),
                                const SizedBox(height: 12),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppTheme.accentTint,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    'Matching Active SKUs: $_matchingCount',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: AppTheme.accentPrimary,
                                      fontSize: 13,
                                    ),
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
                                  '2. Bulk Standard Discount %',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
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
                                      'Apply Standard Discount to $_matchingCount SKUs',
                                  icon: Icons.percent_rounded,
                                  width: double.infinity,
                                  isLoading: _applying,
                                  onPressed: _matchingCount == 0
                                      ? null
                                      : _applyBulkDiscount,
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
                                        value: _selectedGstSlab,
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
                                        onChanged: (v) => setState(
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
                                  onPressed: _matchingCount == 0
                                      ? null
                                      : _applyBulkGstHsn,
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

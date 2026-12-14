import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/supabase/supabase_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/responsive.dart';
import '../../../../core/router/app_router.dart';
import '../../../../shared/models/models.dart';
import '../../../../shared/widgets/app_card.dart';
import '../../../../shared/widgets/catalog_helpers.dart';
import '../../../../shared/widgets/series_category_bar.dart';
import '../../../admin/screens/series_list_screen.dart' show seriesForBrandProvider;

class AccountantSeriesListScreen extends ConsumerStatefulWidget {
  final String brandId;
  const AccountantSeriesListScreen({super.key, required this.brandId});

  @override
  ConsumerState<AccountantSeriesListScreen> createState() => _AccountantSeriesListScreenState();
}

class _AccountantSeriesListScreenState extends ConsumerState<AccountantSeriesListScreen> {
  String _selectedCategory = 'All';
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seriesAsync = ref.watch(seriesForBrandProvider(widget.brandId));
    final brandName = ref.watch(brandTitleProvider(widget.brandId)).valueOrNull;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: Responsive.headerPadding(context),
            child: Row(children: [
              IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => context.pop(),
              ),
              const SizedBox(width: 8),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  brandName != null ? '$brandName — Series' : 'Series',
                  style: Theme.of(context).textTheme.displayMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  brandName != null ? 'Select a $brandName series to manage discounts' : 'Select a series to manage discounts',
                  style: Theme.of(context).textTheme.bodyMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ])),
            ]),
          ),
          Expanded(
            child: seriesAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (seriesList) {
                if (seriesList.isEmpty) {
                  return Center(child: Text('No series available', style: Theme.of(context).textTheme.bodyMedium));
                }
                final categoryFiltered = filterSeriesByCategory(seriesList, _selectedCategory);
                final q = _query.trim().toLowerCase();
                final filtered = q.isEmpty
                    ? categoryFiltered
                    : categoryFiltered.where((s) => s.name.toLowerCase().contains(q)).toList();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CatalogSearchField(
                      controller: _searchCtrl,
                      query: _query,
                      hintText: 'Search series...',
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                    SeriesCategoryBar(
                      seriesList: seriesList,
                      selectedCategory: _selectedCategory,
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                      onSelected: (cat) => setState(() => _selectedCategory = cat),
                    ),
                    Expanded(
                      child: filtered.isEmpty
                          ? Center(
                              child: Text(
                                q.isNotEmpty
                                    ? 'No series matching "$_query"'
                                    : 'No $_selectedCategory series available',
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                            )
                          : LayoutBuilder(
                              builder: (context, constraints) => GridView.builder(
                                padding: Responsive.pagePadding(context),
                                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: Responsive.gridColumns(constraints.maxWidth),
                                  childAspectRatio: 0.8,
                                  crossAxisSpacing: 12,
                                  mainAxisSpacing: 12,
                                ),
                                itemCount: filtered.length,
                                itemBuilder: (_, i) => _SeriesCard(
                                  series: filtered[i],
                                  onTapVariants: () => context.push(
                                    AppRoutes.accountantVariants.replaceFirst(':seriesId', filtered[i].id),
                                  ),
                                  onSetDiscount: () => _showDiscountDialog(context, filtered[i]),
                                ),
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

  void _showDiscountDialog(BuildContext context, Series series) {
    showDialog(
      context: context,
      builder: (_) => _SeriesDiscountDialog(series: series),
    );
  }
}

class _SeriesCard extends StatelessWidget {
  final Series series;
  final VoidCallback onTapVariants;
  final VoidCallback onSetDiscount;

  const _SeriesCard({required this.series, required this.onTapVariants, required this.onSetDiscount});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: EdgeInsets.zero,
      onTap: onTapVariants,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Hero image
          Expanded(
            child: Container(
              color: series.heroImageUrl != null ? Colors.white : AppTheme.pageBackground,
              padding: series.heroImageUrl != null ? const EdgeInsets.all(10) : EdgeInsets.zero,
              child: series.heroImageUrl != null
                  ? CachedNetworkImage(
                      imageUrl: series.heroImageUrl!,
                      fit: BoxFit.contain,
                      memCacheWidth: 420,
                      memCacheHeight: 420,
                      fadeInDuration: const Duration(milliseconds: 160),
                      placeholder: (_, _) => const Center(
                        child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.accentPrimary),
                      ),
                      errorWidget: (_, _, _) => const Center(
                        child: Icon(Icons.inventory_2_outlined, color: AppTheme.accentPrimary, size: 36),
                      ),
                    )
                  : const Center(
                      child: Icon(Icons.inventory_2_outlined, color: AppTheme.accentPrimary, size: 36),
                    ),
            ),
          ),
          // Name
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 6),
            child: Row(children: [
              Expanded(
                child: Text(series.name,
                    style: Theme.of(context).textTheme.titleSmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis),
              ),
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert, size: 18, color: AppTheme.textSecondary),
                color: AppTheme.surfacePrimary,
                onSelected: (v) {
                  if (v == 'discount') onSetDiscount();
                  if (v == 'variants') onTapVariants();
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'discount', child: Text('Set Series Discount')),
                  const PopupMenuItem(value: 'variants', child: Text('View Variants')),
                ],
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: SeriesCategoryBadge(category: series.category),
          ),
        ],
      ),
    );
  }
}

class _SeriesDiscountDialog extends StatefulWidget {
  final Series series;
  const _SeriesDiscountDialog({required this.series});

  @override
  State<_SeriesDiscountDialog> createState() => _SeriesDiscountDialogState();
}

class _SeriesDiscountDialogState extends State<_SeriesDiscountDialog> {
  final _rateCtrl = TextEditingController();
  bool _loading = false;

  @override
  void dispose() {
    _rateCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final rate = double.tryParse(_rateCtrl.text);
    if (rate == null || rate < 0 || rate > 100) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter a valid rate (0-100)')));
      return;
    }

    setState(() => _loading = true);
    try {
      // 1. Get all variants for this series
      final variantsRes = await supabase.from('variants').select('id').eq('series_id', widget.series.id);
      final variantIds = (variantsRes as List).map((v) => v['id'] as String).toList();

      if (variantIds.isEmpty) {
        throw Exception("No variants found in this series.");
      }

      // 2. Batch insert into discount_rate_history
      final now = DateTime.now().toIso8601String();
      final inserts = variantIds.map((vid) => {
        'variant_id': vid,
        'rate_pct': rate,
        'effective_from': now,
      }).toList();

      await supabase.from('discount_rate_history').insert(inserts);

      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Discount applied to ${variantIds.length} variants!')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      title: const Text('Set Series Discount'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('This will apply the discount rate to ALL variants in the "${widget.series.name}" series.', style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 16),
            TextField(
              controller: _rateCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              style: const TextStyle(color: AppTheme.textPrimary),
              decoration: const InputDecoration(labelText: 'Discount %', suffixText: '%'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ElevatedButton(
          onPressed: _loading ? null : _save,
          child: _loading ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Apply to All'),
        ),
      ],
    );
  }
}

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/catalog/catalog_commands.dart';
import '../../../../core/supabase/catalog_category_commands.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/responsive.dart';
import '../../../../core/router/app_router.dart';
import '../../../../shared/models/models.dart';
import '../../../../shared/widgets/app_card.dart';
import '../../../../shared/widgets/catalog_helpers.dart';
import '../../../../shared/widgets/series_category_bar.dart';
import '../../../admin/screens/series_list_screen.dart' show seriesForBrandProvider;

final accountantCategorySeriesProvider = FutureProvider.autoDispose
    .family<List<Series>, (String, String)>((ref, args) async {
  return CatalogCategoryCommands.getCategorySeries(
    brandId: args.$1,
    categoryId: args.$2,
  );
});

class AccountantSeriesListScreen extends ConsumerStatefulWidget {
  final String brandId;
  final String? categoryId;
  const AccountantSeriesListScreen({
    super.key,
    required this.brandId,
    this.categoryId,
  });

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
    final seriesAsync = widget.categoryId != null
        ? ref.watch(accountantCategorySeriesProvider((widget.brandId, widget.categoryId!)))
        : ref.watch(seriesForBrandProvider(widget.brandId));
    final brandName = ref.watch(brandTitleProvider(widget.brandId)).valueOrNull;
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
              IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => context.pop(),
              ),
              const SizedBox(width: 8),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  categoryName != null
                      ? '$brandName · $categoryName'
                      : brandName != null
                          ? '$brandName — Series'
                          : 'Series',
                  style: Theme.of(context).textTheme.displayMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  categoryName != null
                      ? 'Catalog → $brandName → $categoryName'
                      : brandName != null
                          ? 'Select a $brandName series to view products'
                          : 'Select a series to view products',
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
              error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]')),
              data: (seriesList) {
                if (seriesList.isEmpty) {
                  return Center(child: Text('No series available', style: Theme.of(context).textTheme.bodyMedium));
                }
                final categoryFiltered = widget.categoryId != null
                    ? seriesList
                    : filterSeriesByCategory(seriesList, _selectedCategory);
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
                    if (widget.categoryId == null)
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
                                    widget.categoryId != null
                                        ? AppRoutes.accountantCategoryVariants
                                            .replaceFirst(':brandId', widget.brandId)
                                            .replaceFirst(':categoryId', widget.categoryId!)
                                            .replaceFirst(':seriesId', filtered[i].id)
                                        : AppRoutes.accountantVariants
                                            .replaceFirst(':seriesId', filtered[i].id),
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
                  const PopupMenuItem(value: 'variants', child: Text('View Products')),
                ],
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Row(
              children: [
                SeriesCategoryBadge(category: series.category),
                if (series.productCount != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    '${series.productCount} items',
                    style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                  ),
                ],
              ],
            ),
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
      final count=await confirmPricing(context,{'kind':'discount','scope':{'series_id':widget.series.id},'rate':rate},
        unchanged:()=>double.tryParse(_rateCtrl.text)==rate);
      if(count==null)return;
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Discount applied to $count variants!')));
      }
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

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/responsive.dart';
import '../../../../core/router/app_router.dart';
import '../../../../shared/models/models.dart';
import '../../../../shared/widgets/catalog_helpers.dart';
import '../../../../shared/widgets/product_thumbnail.dart';
import '../../../admin/screens/variant_list_screen.dart' show variantsForSeriesProvider;

class AccountantVariantListScreen extends ConsumerStatefulWidget {
  final String seriesId;
  const AccountantVariantListScreen({super.key, required this.seriesId});

  @override
  ConsumerState<AccountantVariantListScreen> createState() => _AccountantVariantListScreenState();
}

class _AccountantVariantListScreenState extends ConsumerState<AccountantVariantListScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final variantsAsync = ref.watch(variantsForSeriesProvider(widget.seriesId));
    final header = ref.watch(seriesHeaderProvider(widget.seriesId)).valueOrNull;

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
                  header?.brandName != null ? '${header!.brandName} · Products within this series' : 'Products within this series',
                  style: Theme.of(context).textTheme.bodyMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ])),
            ]),
          ),
          Expanded(
            child: variantsAsync.when(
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
                            (v.hsnCode?.toLowerCase().contains(q) ?? false))
                        .toList();
                return Column(
                  children: [
                    CatalogSearchField(
                      controller: _searchCtrl,
                      query: _query,
                      hintText: 'Search variants or HSN...',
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
                                onDiscount: () => context.push(
                                  AppRoutes.accountantVariantDiscount.replaceFirst(':variantId', filtered[i].id),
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
}

class _VariantCard extends StatelessWidget {
  final Variant variant;
  final VoidCallback onDiscount;

  const _VariantCard({required this.variant, required this.onDiscount});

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
              onPressed: onDiscount,
              icon: const Icon(Icons.discount_outlined, size: 16),
              label: const Text('Set Discount Rate'),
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

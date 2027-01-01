// ─────────────────────────────────────────────────────────────
// variant_search_screen.dart — Shared: global variant search
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/supabase/supabase_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/router/app_router.dart';
import '../models/models.dart';
import '../widgets/app_card.dart';
import '../widgets/app_buttons.dart';
import '../widgets/product_thumbnail.dart';
import '../../core/auth/auth_provider.dart';
import '../../features/rep/providers/cart_provider.dart';

// ── Providers ────────────────────────────────────────────────────────

final variantSearchQueryProvider = StateProvider.autoDispose<String>(
  (ref) => '',
);

final variantSearchProvider = FutureProvider.autoDispose
    .family<List<Variant>, (String, int)>((ref, args) async {
      if (args.$1.trim().isEmpty) return [];
      final data = await supabase.rpc(
        'search_catalog',
        params: {'p_query': args.$1.trim(), 'p_page': args.$2},
      );
      return (data as List).map((j) => Variant.fromJson(j)).toList();
    });

// ── Screen ───────────────────────────────────────────────────────────

class VariantSearchScreen extends ConsumerStatefulWidget {
  /// If provided, allows adding items directly to this customer's cart.
  /// If null, operates in "Accountant/Admin" read-only mode for rates.
  final String? customerId;
  const VariantSearchScreen({super.key, this.customerId});

  @override
  ConsumerState<VariantSearchScreen> createState() =>
      _VariantSearchScreenState();
}

class _VariantSearchScreenState extends ConsumerState<VariantSearchScreen> {
  int page = 0;
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final role = ref.watch(authProvider).role;
    final query = ref.watch(variantSearchQueryProvider);
    final resultsAsync = ref.watch(variantSearchProvider((query, page)));

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(
                    Icons.arrow_back,
                    color: AppTheme.textPrimary,
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                ),
                if (role == AppRole.admin || role == AppRole.accountant)
                  IconButton(
                    tooltip: 'New Bill',
                    icon: const Icon(Icons.point_of_sale_outlined),
                    onPressed: () => context.push(BillingPaths.of(context).newBill),
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: 'Search brand, series, SKU, product or spec...',
                      prefixIcon: const Icon(
                        Icons.search,
                        color: AppTheme.textMuted,
                      ),
                      suffixIcon: query.isNotEmpty
                          ? IconButton(
                              icon: const Icon(
                                Icons.clear,
                                size: 20,
                                color: AppTheme.textSecondary,
                              ),
                              onPressed: () {
                                _searchCtrl.clear();
                                page = 0;
                                ref
                                        .read(
                                          variantSearchQueryProvider.notifier,
                                        )
                                        .state =
                                    '';
                              },
                            )
                          : null,
                    ),
                    onChanged: (val) {
                      page = 0;
                      ref.read(variantSearchQueryProvider.notifier).state = val;
                    },
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: query.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.search,
                          size: 64,
                          color: AppTheme.textMuted,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Type to search catalog items',
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                      ],
                    ),
                  )
                : resultsAsync.when(
                    loading: () => const Center(
                      child: CircularProgressIndicator(
                        color: AppTheme.accentPrimary,
                      ),
                    ),
                    error: (e, _) => Center(
                      child: Text(
                        'Unable to confirm the result. Refresh before trying again. [OPS-01]',
                        style: const TextStyle(color: AppTheme.errorRed),
                      ),
                    ),
                    data: (variants) => variants.isEmpty && page == 0
                        ? Center(
                            child: Text(
                              'No results found for "$query"',
                              style: const TextStyle(
                                color: AppTheme.textSecondary,
                              ),
                            ),
                          )
                        : Column(
                            children: [
                              Expanded(
                                child: ListView.builder(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 24,
                                    vertical: 8,
                                  ),
                                  itemCount: variants.length.clamp(0, 50),
                                  itemBuilder: (_, i) => Padding(
                                    padding: const EdgeInsets.only(bottom: 10),
                                    child: _SearchResultCard(
                                      variant: variants[i],
                                      customerId: widget.customerId,
                                    ),
                                  ),
                                ),
                              ),
                              if (page > 0 || variants.length > 50)
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    IconButton(
                                      tooltip: 'Previous page',
                                      onPressed: page == 0
                                          ? null
                                          : () => setState(() => page--),
                                      icon: const Icon(Icons.chevron_left),
                                    ),
                                    Text('Page ${page + 1}'),
                                    IconButton(
                                      tooltip: 'Next page',
                                      onPressed: variants.length <= 50
                                          ? null
                                          : () => setState(() => page++),
                                      icon: const Icon(Icons.chevron_right),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _SearchResultCard extends ConsumerWidget {
  final Variant variant;
  final String? customerId;

  const _SearchResultCard({required this.variant, this.customerId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final role = ref.watch(authProvider).role;
    final discountedPrice =
        variant.mrp * (1 - variant.currentDiscountRate / 100);
    final isCartMode =
        role == AppRole.customer ||
        (role == AppRole.employee && customerId != null);

    return AppCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          ProductThumbnail(
            imageUrl: variant.imageUrl,
            productName: variant.name,
            size: 64,
            borderRadius: 10,
            innerPadding: 5,
            enableLightbox: true,
            memCacheSize: 240,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "${variant.catalogBrand} / ${variant.catalogSeries} · SKU ${variant.sku ?? variant.id}",
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                Text(
                  variant.name,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    RichText(
                      text: TextSpan(
                        style: const TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 13,
                        ),
                        children: [
                          const TextSpan(text: 'MRP: '),
                          TextSpan(
                            text: '₹${variant.mrp.toStringAsFixed(2)}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              color: AppTheme.textPrimary,
                            ),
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
                        style: const TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 13,
                        ),
                        children: [
                          const TextSpan(text: 'Std Pkg: '),
                          TextSpan(
                            text: '${variant.stdPkgQty}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (variant.hsnCode != null)
                      _InfoChip('HSN: ${variant.hsnCode}', AppTheme.textMuted),
                  ],
                ),
                if (variant.specs.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: variant.specs
                        .map(
                          (s) => _InfoChip(
                            '${s.key}: ${s.value}',
                            AppTheme.textSecondary,
                          ),
                        )
                        .toList(),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 16),
          if (isCartMode)
            _RepControls(variant: variant)
          else if (role == AppRole.admin || role == AppRole.accountant)
            _AdminAccountantControls(variant: variant),
        ],
      ),
    );
  }
}

// ── Rep Add to Cart Controls ─────────────────────────────────────────
class _RepControls extends ConsumerWidget {
  final Variant variant;
  const _RepControls({required this.variant});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qty = ref.watch(cartProvider.notifier).qtyFor(variant.id);
    ref.watch(cartProvider);

    if (qty > 0) {
      return AppQtyStepper(
        value: qty,
        onChanged: (val) {
          if (val <= 0) {
            ref.read(cartProvider.notifier).removeItem(variant.id);
          } else {
            ref.read(cartProvider.notifier).setVariantQty(variant, val);
          }
        },
      );
    }

    return AppPrimaryButton(
      label: 'Add',
      icon: Icons.add_shopping_cart,
      onPressed: () => ref.read(cartProvider.notifier).addItem(variant),
    );
  }
}

// ── Admin/Accountant Discount Controls ──────────────────────────────
class _AdminAccountantControls extends ConsumerWidget {
  final Variant variant;
  const _AdminAccountantControls({required this.variant});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final role = ref.watch(authProvider).role;

    return AppSecondaryButton(
      label: 'Set Discount',
      icon: Icons.discount_outlined,
      onPressed: () {
        if (role == AppRole.admin) {
          context.push(
            AppRoutes.adminDiscount.replaceFirst(':variantId', variant.id),
          );
        } else if (role == AppRole.accountant) {
          context.push(
            AppRoutes.accountantVariantDiscount.replaceFirst(
              ':variantId',
              variant.id,
            ),
          );
        }
      },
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
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.2), width: 0.5),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

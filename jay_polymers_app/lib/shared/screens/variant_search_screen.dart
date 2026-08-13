import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/router/app_router.dart';
import '../../../shared/models/models.dart';
import '../../core/auth/auth_provider.dart';
import '../../features/rep/providers/cart_provider.dart';

// ── Providers ────────────────────────────────────────────────────────

final variantSearchQueryProvider = StateProvider.autoDispose<String>((ref) => '');

final variantSearchProvider = FutureProvider.autoDispose.family<List<Variant>, String>((ref, query) async {
  if (query.trim().isEmpty) return [];
  
  final data = await supabase
      .from('variants')
      .select('*, variant_spec_attributes(*), discount_rate_history(rate_pct, effective_from)')
      .ilike('name', '%${query.trim()}%')
      .eq('is_active', true)
      .limit(50);
      
  return (data as List).map((j) {
    final rates = (j['discount_rate_history'] as List? ?? []);
    rates.sort((a, b) => b['effective_from'].compareTo(a['effective_from']));
    final currentRate = rates.isNotEmpty ? (rates.first['rate_pct'] as num).toDouble() : 0.0;
    j['current_discount_rate'] = currentRate;
    return Variant.fromJson(j);
  }).toList();
});

// ── Screen ───────────────────────────────────────────────────────────

class VariantSearchScreen extends ConsumerStatefulWidget {
  /// If provided, allows adding items directly to this customer's cart.
  /// If null, operates in "Accountant/Admin" read-only mode for rates.
  final String? customerId;
  const VariantSearchScreen({super.key, this.customerId});

  @override
  ConsumerState<VariantSearchScreen> createState() => _VariantSearchScreenState();
}

class _VariantSearchScreenState extends ConsumerState<VariantSearchScreen> {
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = ref.watch(variantSearchQueryProvider);
    final resultsAsync = ref.watch(variantSearchProvider(query));

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
            child: Row(
              children: [
                IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.of(context).pop()),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: 'Search for any item...',
                      prefixIcon: const Icon(Icons.search, color: AppTheme.textMuted),
                      suffixIcon: query.isNotEmpty 
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 20),
                              onPressed: () {
                                _searchCtrl.clear();
                                ref.read(variantSearchQueryProvider.notifier).state = '';
                              },
                            )
                          : null,
                      filled: true,
                      fillColor: AppTheme.surfacePrimary,
                      contentPadding: const EdgeInsets.symmetric(vertical: 0),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: AppTheme.divider),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: AppTheme.divider),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: AppTheme.accentPrimary),
                      ),
                    ),
                    onChanged: (val) => ref.read(variantSearchQueryProvider.notifier).state = val,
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
                        const Icon(Icons.search, size: 64, color: AppTheme.divider),
                        const SizedBox(height: 16),
                        Text('Type to search for variants', style: Theme.of(context).textTheme.bodyLarge),
                      ],
                    ),
                  )
                : resultsAsync.when(
                    loading: () => const Center(child: CircularProgressIndicator()),
                    error: (e, _) => Center(child: Text('Error: $e')),
                    data: (variants) => variants.isEmpty
                        ? Center(child: Text('No results found for "$query"'))
                        : ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: variants.length,
                            itemBuilder: (_, i) => _SearchResultCard(
                              variant: variants[i],
                              customerId: widget.customerId,
                            ),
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
    final discountedPrice = variant.mrp * (1 - variant.currentDiscountRate / 100);
    final isCartMode = role == AppRole.customer || (role == AppRole.employee && customerId != null);

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(variant.name, style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 6),
                  Wrap(spacing: 12, children: [
                    _InfoChip('MRP ₹${variant.mrp.toStringAsFixed(2)}', AppTheme.textSecondary),
                    if (variant.currentDiscountRate > 0)
                      _InfoChip('Std ${variant.currentDiscountRate.toStringAsFixed(1)}% → ₹${discountedPrice.toStringAsFixed(2)}', AppTheme.accentPrimary),
                    _InfoChip('Std Pkg: ${variant.stdPkgQty}', AppTheme.textMuted),
                    if (variant.hsnCode != null) _InfoChip('HSN: ${variant.hsnCode}', AppTheme.textMuted),
                  ]),
                  if (variant.specs.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(spacing: 8, children: variant.specs.map((s) => _InfoChip('${s.key}: ${s.value}', AppTheme.surfaceHover)).toList()),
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
    // Observe cart state so it rebuilds when qty changes
    ref.watch(cartProvider);

    if (qty > 0) {
      return Container(
        decoration: BoxDecoration(
          color: AppTheme.surfaceHover,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppTheme.divider),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.remove, size: 16),
              onPressed: () => ref.read(cartProvider.notifier).setQty(variant.id, qty - 1),
            ),
            Text('$qty', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
            IconButton(
              icon: const Icon(Icons.add, size: 16),
              onPressed: () => ref.read(cartProvider.notifier).setQty(variant.id, qty + 1),
            ),
          ],
        ),
      );
    }

    return ElevatedButton.icon(
      onPressed: () => ref.read(cartProvider.notifier).addItem(variant),
      icon: const Icon(Icons.shopping_cart_checkout, size: 16),
      label: const Text('Add'),
      style: ElevatedButton.styleFrom(
        backgroundColor: AppTheme.accentPrimary,
        foregroundColor: AppTheme.accentText,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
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

    return ElevatedButton.icon(
      onPressed: () {
        if (role == AppRole.admin) {
          context.push(AppRoutes.adminDiscount.replaceFirst(':variantId', variant.id));
        } else if (role == AppRole.accountant) {
          context.push(AppRoutes.accountantVariantDiscount.replaceFirst(':variantId', variant.id));
        }
      },
      icon: const Icon(Icons.discount_outlined, size: 16),
      label: const Text('Set Discount'),
      style: ElevatedButton.styleFrom(
        backgroundColor: AppTheme.surfaceHover,
        foregroundColor: AppTheme.accentPrimary,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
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
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withOpacity(0.25)),
      ),
      child: Text(label, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w500)),
    );
  }
}

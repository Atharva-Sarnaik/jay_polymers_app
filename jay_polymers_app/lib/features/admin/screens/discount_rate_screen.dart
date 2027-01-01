import '../../../core/supabase/pages.dart';
import '../../../core/supabase/catalog_category_commands.dart';
// ─────────────────────────────────────────────────────────────
// discount_rate_screen.dart — Admin: individual product discount
// with full category context and LATEST UPDATE WINS visibility.
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/catalog/catalog_refresh.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';

final variantDiscountContextProvider = FutureProvider.autoDispose
    .family<Map<String, dynamic>, String>((ref, variantId) async {
  return CatalogCategoryCommands.getVariantDiscountContext(variantId);
});

final discountHistoryProvider = FutureProvider.autoDispose.family<List<DiscountRateEntry>, String>((ref, variantId) async {
  final data = await allRows(supabase
      .from('discount_schedule')
      .select()
      .eq('variant_id', variantId)
      );
  data.sort((a,b)=>((b['pricing_revision'] as num?)?.toInt() ?? 0).compareTo((a['pricing_revision'] as num?)?.toInt() ?? 0));
  return (data as List).map((j) => DiscountRateEntry.fromJson(j)).toList();
});

final variantByIdProvider = FutureProvider.autoDispose.family<Variant?, String>((ref, variantId) async {
  final data = await supabase.from('variants').select().eq('id', variantId).maybeSingle();
  if (data == null) return null;
  data['current_discount_rate'] = 0.0;
  data['variant_spec_attributes'] = [];
  return Variant.fromJson(data);
});

class DiscountRateScreen extends ConsumerStatefulWidget {
  final String variantId;
  const DiscountRateScreen({super.key, required this.variantId});

  @override
  ConsumerState<DiscountRateScreen> createState() => _DiscountRateScreenState();
}

class _DiscountRateScreenState extends ConsumerState<DiscountRateScreen> {
  final _rateCtrl = TextEditingController();
  bool _loading = false;
  final _fmt = DateFormat('dd MMM yyyy, hh:mm a');

  @override
  void dispose() {
    _rateCtrl.dispose();
    super.dispose();
  }

  Future<void> _setRate() async {
    final rate = double.tryParse(_rateCtrl.text);
    if (rate == null || rate < 0 || rate > 100) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid rate between 0 and 100'), backgroundColor: AppTheme.errorRed),
      );
      return;
    }
    setState(() => _loading = true);
    try {
      await CatalogCategoryCommands.setVariantIndividualDiscount(
        variantId: widget.variantId,
        ratePct: rate,
      );
      if (!mounted) return;
      _rateCtrl.clear();
      invalidateCatalogAfterDiscountChange(ref, variantId: widget.variantId);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Individual discount saved (latest update wins).'), backgroundColor: AppTheme.successGreen),
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(describeCategoryError(e)), backgroundColor: AppTheme.errorRed));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _removeIndividualRate() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove Individual Discount?'),
        content: const Text(
          'This removes only the individual PRODUCT discount rule (different from setting 0%). '
          'Existing BULK pricing and category discounts remain active, and the next most recent applicable rule becomes effective.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _loading = true);
    try {
      final res = await CatalogCategoryCommands.removeVariantIndividualDiscount(widget.variantId);
      invalidateCatalogAfterDiscountChange(ref, variantId: widget.variantId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Individual discount removed. Effective discount is now ${res['effective_discount_pct']}% (${res['effective_source']}).',
            ),
            backgroundColor: AppTheme.successGreen,
          ),
        );
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(describeCategoryError(e)), backgroundColor: AppTheme.errorRed));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final variantAsync = ref.watch(variantByIdProvider(widget.variantId));
    final historyAsync = ref.watch(discountHistoryProvider(widget.variantId));
    final ctxAsync = ref.watch(variantDiscountContextProvider(widget.variantId));
    final ctxData = ctxAsync.valueOrNull;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
            child: Row(children: [
              IconButton(icon: const Icon(Icons.arrow_back, color: AppTheme.textPrimary), onPressed: () => Navigator.pop(context)),
              const SizedBox(width: 8),
              Expanded(
                child: variantAsync.when(
                  loading: () => const Text('Loading...', style: TextStyle(color: AppTheme.textMuted)),
                  error: (_, _) => const Text('Discount Rate'),
                  data: (v) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Discount Rate', style: Theme.of(context).textTheme.displayMedium),
                    const SizedBox(height: 2),
                    Text(v?.name ?? '', style: Theme.of(context).textTheme.bodyMedium),
                  ]),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 16),

          if (ctxData != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: AppCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Effective Standard Discount: ${ctxData['effective_discount_pct']}% (${ctxData['effective_source_name']})'
                      ' · Selling Price: ₹${(ctxData['effective_selling_price'] as num).toStringAsFixed(2)}',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5, color: AppTheme.accentPrimary),
                    ),
                    if (ctxData['individual_superseded'] == true)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          'Individual rate ${ctxData['individual_rate_pct']}% is currently superseded by newer update "${ctxData['effective_source_name']}".',
                          style: const TextStyle(fontSize: 12, color: AppTheme.warningOrange, fontWeight: FontWeight.w500),
                        ),
                      ),
                    if (ctxData['bulk_rate_pct'] != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Active BULK rate: ${ctxData['bulk_rate_pct']}%'
                          '${ctxData['bulk_superseded'] == true ? ' (superseded by newer update)' : ' (preserved if individual rate is removed)'}',
                          style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary, fontWeight: FontWeight.w500),
                        ),
                      ),
                    if (((ctxData['ambiguous_legacy_count'] as num?)?.toInt() ?? 0) > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Protected legacy rate (${ctxData['ambiguous_legacy_rate_pct'] ?? '—'}%): provenance ambiguous, preserved on individual removal until admin classifies it.',
                          style: const TextStyle(fontSize: 12, color: AppTheme.warningOrange, fontWeight: FontWeight.w500),
                        ),
                      ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (ctxData['individual_rate_pct'] != null)
                          OutlinedButton.icon(
                            onPressed: _loading ? null : _removeIndividualRate,
                            icon: const Icon(Icons.link_off_rounded, size: 15),
                            label: Text('Remove Individual (${ctxData['individual_rate_pct']}%)'),
                          ),
                        for (final c in (ctxData['categories'] as List<dynamic>? ?? const []))
                          if (c['is_member'] == true)
                            Chip(
                              label: Text(
                                '${c['name']}: ${c['current_discount_pct'] != null ? "${c['current_discount_pct']}%" : "No rate"}'
                                '${c['is_winning_source'] == true ? " ★" : ""}',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              backgroundColor: c['is_winning_source'] == true ? AppTheme.accentTint : null,
                            ),
                      ],
                    ),
                  ],
                ),
              ),
            ),

          const SizedBox(height: 16),

          // Set new rate card
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: AppCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Set New Standard Discount', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 4),
                Text('Takes effect immediately on new orders.', style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 16),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _rateCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        style: const TextStyle(color: AppTheme.textPrimary, fontSize: 24, fontWeight: FontWeight.w600),
                        decoration: const InputDecoration(
                          labelText: 'Discount %',
                          suffixText: '%',
                          suffixStyle: TextStyle(color: AppTheme.textSecondary, fontSize: 18),
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 16),
                    SizedBox(
                      height: 48,
                      child: AppPrimaryButton(
                        label: 'Save Rate',
                        icon: Icons.check,
                        isLoading: _loading,
                        onPressed: _loading ? null : _setRate,
                      ),
                    ),
                  ],
                ),

                // Preview
                variantAsync.when(
                  loading: () => const SizedBox.shrink(),
                  error: (_, _) => const SizedBox.shrink(),
                  data: (v) {
                    if (v == null) return const SizedBox.shrink();
                    final rate = double.tryParse(_rateCtrl.text) ?? 0;
                    final discounted = v.mrp * (1 - rate / 100);
                    return Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppTheme.accentPrimary.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppTheme.accentPrimary.withValues(alpha: 0.18)),
                        ),
                        child: Row(children: [
                          RichText(
                            text: TextSpan(
                              style: Theme.of(context).textTheme.bodyMedium,
                              children: [
                                const TextSpan(text: 'MRP: '),
                                TextSpan(text: '₹${v.mrp.toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.w700, color: AppTheme.textPrimary)),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          const Icon(Icons.arrow_forward, size: 16, color: AppTheme.textMuted),
                          const SizedBox(width: 12),
                          Text('After discount: ₹${discounted.toStringAsFixed(2)}',
                              style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w600, fontSize: 13)),
                        ]),
                      ),
                    );
                  },
                ),
              ]),
            ),
          ),

          const SizedBox(height: 24),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text('Rate History', style: Theme.of(context).textTheme.titleMedium),
          ),
          const SizedBox(height: 12),

          // History
          Expanded(
            child: historyAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]', style: const TextStyle(color: AppTheme.errorRed))),
              data: (history) => history.isEmpty
                  ? Center(child: Text('No rates set yet — MRP will be shown at face value.', style: Theme.of(context).textTheme.bodyMedium))
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      itemCount: history.length,
                      itemBuilder: (_, i) {
                        final h = history[i];
                        final isCurrent = h.rateState=='Current';
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: AppCard(
                            child: ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Container(
                                width: 44, height: 44,
                                decoration: BoxDecoration(
                                  color: isCurrent
                                      ? AppTheme.accentPrimary.withValues(alpha: 0.12)
                                      : AppTheme.surfaceHover,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: isCurrent ? AppTheme.accentPrimary.withValues(alpha: 0.3) : AppTheme.cardBorder,
                                    width: 0.5,
                                  ),
                                ),
                                child: Center(child: Text(
                                  '${h.ratePct.toStringAsFixed(1)}%',
                                  style: TextStyle(
                                    color: isCurrent ? AppTheme.accentPrimary : AppTheme.textMuted,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13,
                                  ),
                                )),
                              ),
                              title: Text('${h.rateState} Rate',
                                  style: TextStyle(
                                    color: isCurrent ? AppTheme.textPrimary : AppTheme.textSecondary,
                                    fontSize: 14,
                                    fontWeight: isCurrent ? FontWeight.w600 : FontWeight.normal,
                                  )),
                              subtitle: Text(_fmt.format(h.effectiveFrom.toLocal()),
                                  style: Theme.of(context).textTheme.bodySmall),
                              trailing: isCurrent
                                  ? Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: AppTheme.successTint,
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(color: AppTheme.successGreen.withValues(alpha: 0.3), width: 0.5),
                                      ),
                                      child: const Text('ACTIVE',
                                          style: TextStyle(color: AppTheme.successGreen, fontSize: 11, fontWeight: FontWeight.w700)),
                                    )
                                  : null,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

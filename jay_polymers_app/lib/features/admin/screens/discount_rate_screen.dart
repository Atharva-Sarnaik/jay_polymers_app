// ─────────────────────────────────────────────────────────────
// discount_rate_screen.dart — Admin: set standard discount per variant
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import 'package:intl/intl.dart';

final discountHistoryProvider = FutureProvider.autoDispose.family<List<DiscountRateEntry>, String>((ref, variantId) async {
  final data = await supabase
      .from('discount_rate_history')
      .select()
      .eq('variant_id', variantId)
      .order('effective_from', ascending: false);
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
        const SnackBar(content: Text('Enter a valid rate between 0 and 100')),
      );
      return;
    }
    setState(() => _loading = true);
    try {
      await supabase.from('discount_rate_history').insert({
        'variant_id': widget.variantId,
        'rate_pct': rate,
        'effective_from': DateTime.now().toIso8601String(),
      });
      _rateCtrl.clear();
      ref.invalidate(discountHistoryProvider(widget.variantId));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('New rate saved. All future orders will use this rate.')),
        );
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final variantAsync = ref.watch(variantByIdProvider(widget.variantId));
    final historyAsync = ref.watch(discountHistoryProvider(widget.variantId));

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
            child: Row(children: [
              IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context)),
              const SizedBox(width: 8),
              Expanded(
                child: variantAsync.when(
                  loading: () => const Text('Loading...'),
                  error: (_, __) => const Text('Discount Rate'),
                  data: (v) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Discount Rate', style: Theme.of(context).textTheme.displayMedium),
                    Text(v?.name ?? '', style: Theme.of(context).textTheme.bodyMedium),
                  ]),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 24),

          // Set new rate card
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Set New Standard Discount', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text('Takes effect immediately on new orders.', style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 16),
                  Row(children: [
                    Expanded(
                      child: TextField(
                        controller: _rateCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        style: const TextStyle(color: AppTheme.textPrimary, fontSize: 28, fontWeight: FontWeight.w600),
                        decoration: const InputDecoration(
                          labelText: 'Discount %',
                          suffixText: '%',
                          suffixStyle: TextStyle(color: AppTheme.textSecondary, fontSize: 20),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    ElevatedButton(
                      onPressed: _loading ? null : _setRate,
                      child: _loading
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Text('Save Rate'),
                    ),
                  ]),

                  // Preview
                  variantAsync.when(
                    loading: () => const SizedBox.shrink(),
                    error: (_, __) => const SizedBox.shrink(),
                    data: (v) {
                      if (v == null) return const SizedBox.shrink();
                      final rate = double.tryParse(_rateCtrl.text) ?? 0;
                      final discounted = v.mrp * (1 - rate / 100);
                      return Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppTheme.accentPrimary.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(children: [
                            Text('MRP: ₹${v.mrp.toStringAsFixed(2)}', style: Theme.of(context).textTheme.bodyMedium),
                            const SizedBox(width: 12),
                            const Icon(Icons.arrow_forward, size: 16, color: AppTheme.textMuted),
                            const SizedBox(width: 12),
                            Text('After discount: ₹${discounted.toStringAsFixed(2)}',
                                style: const TextStyle(color: AppTheme.accentPrimary, fontWeight: FontWeight.w600)),
                          ]),
                        ),
                      );
                    },
                  ),
                ]),
              ),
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
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (history) => history.isEmpty
                  ? Center(child: Text('No rates set yet — MRP will be shown at face value.', style: Theme.of(context).textTheme.bodyMedium))
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      itemCount: history.length,
                      itemBuilder: (_, i) {
                        final h = history[i];
                        final isCurrent = i == 0;
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            leading: Container(
                              width: 44, height: 44,
                              decoration: BoxDecoration(
                                color: isCurrent
                                    ? AppTheme.accentPrimary.withOpacity(0.15)
                                    : AppTheme.textMuted.withOpacity(0.08),
                                borderRadius: BorderRadius.circular(10),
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
                            title: Text(isCurrent ? 'Current Rate' : 'Previous Rate',
                                style: TextStyle(
                                  color: isCurrent ? AppTheme.textPrimary : AppTheme.textSecondary,
                                  fontSize: 14,
                                )),
                            subtitle: Text(_fmt.format(h.effectiveFrom.toLocal()),
                                style: Theme.of(context).textTheme.bodySmall),
                            trailing: isCurrent
                                ? Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: AppTheme.accentPrimary.withOpacity(0.15),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Text('ACTIVE',
                                        style: TextStyle(color: AppTheme.accentPrimary, fontSize: 11, fontWeight: FontWeight.w700)),
                                  )
                                : null,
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

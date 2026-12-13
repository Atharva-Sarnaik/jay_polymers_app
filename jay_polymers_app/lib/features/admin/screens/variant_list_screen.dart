// ─────────────────────────────────────────────────────────────
// variant_list_screen.dart — Admin: manage variants within a series
// ─────────────────────────────────────────────────────────────
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/config/app_config.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/product_thumbnail.dart';

final variantsForSeriesProvider = FutureProvider.autoDispose.family<List<Variant>, String>((ref, seriesId) async {
  final data = await supabase
      .from('variants')
      .select('*, series(hero_image_url), variant_spec_attributes(*), discount_rate_history(rate_pct, effective_from)')
      .eq('series_id', seriesId)
      .order('name');

  return (data as List).map((j) {
    final rates = (j['discount_rate_history'] as List? ?? []);
    rates.sort((a, b) => b['effective_from'].compareTo(a['effective_from']));
    final currentRate = rates.isNotEmpty ? (rates.first['rate_pct'] as num).toDouble() : 0.0;
    j['current_discount_rate'] = currentRate;
    return Variant.fromJson(j);
  }).toList();
});

class VariantListScreen extends ConsumerWidget {
  final String seriesId;
  const VariantListScreen({super.key, required this.seriesId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final variantsAsync = ref.watch(variantsForSeriesProvider(seriesId));

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 24, 12),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
            ),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                  onPressed: () => Navigator.of(context).pop(),
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Variants & Products',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                          letterSpacing: -0.3,
                        ),
                      ),
                      Text(
                        'Manage individual sizes, MRP, and packaging units',
                        style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: variantsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
              data: (variants) => variants.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.tune_outlined, size: 56, color: AppTheme.textMuted),
                          const SizedBox(height: 14),
                          const Text('No variants yet', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.textPrimary)),
                          const SizedBox(height: 16),
                          AppPrimaryButton(
                            label: 'Add Variant',
                            icon: Icons.add_rounded,
                            onPressed: () => _showDialog(context, ref),
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      padding: Responsive.pagePadding(context),
                      itemCount: variants.length,
                      itemBuilder: (_, i) => _VariantCard(
                        variant: variants[i],
                        onEdit: () => _showDialog(context, ref, variant: variants[i]),
                        onDelete: () => _delete(context, ref, variants[i].id),
                      ),
                    ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showDialog(context, ref),
        backgroundColor: AppTheme.accentPrimary,
        foregroundColor: AppTheme.accentText,
        icon: const Icon(Icons.add_rounded, size: 20),
        label: const Text('Add Variant', style: TextStyle(fontWeight: FontWeight.w600)),
      ),
    );
  }

  void _showDialog(BuildContext context, WidgetRef ref, {Variant? variant}) {
    showDialog(
      context: context,
      builder: (_) => _VariantDialog(
        seriesId: seriesId,
        variant: variant,
        onSaved: () => ref.invalidate(variantsForSeriesProvider(seriesId)),
      ),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, String id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfacePrimary,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: const Text('Delete Variant', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
        content: const Text('This cannot be undone.', style: TextStyle(color: AppTheme.textSecondary, fontSize: 13)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel', style: TextStyle(color: AppTheme.textSecondary))),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.errorRed, foregroundColor: Colors.white, elevation: 0),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await supabase.from('variants').delete().eq('id', id);
      ref.invalidate(variantsForSeriesProvider(seriesId));
    }
  }
}

class _VariantCard extends StatelessWidget {
  final Variant variant;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _VariantCard({required this.variant, required this.onEdit, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final discountedPrice = variant.mrp * (1 - variant.currentDiscountRate / 100);
    return AppCard(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          ProductThumbnail(
            imageUrl: variant.imageUrl,
            productName: variant.name,
            size: 64,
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
                Text(
                  variant.name,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: AppTheme.textPrimary),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppTheme.pageBackground,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppTheme.cardBorder, width: 0.5),
                      ),
                      child: Text(
                        'MRP ₹${variant.mrp.toStringAsFixed(2)}',
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12, color: AppTheme.textPrimary),
                      ),
                    ),
                    if (variant.currentDiscountRate > 0)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppTheme.accentTint,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '${variant.currentDiscountRate.toStringAsFixed(1)}% Off → ₹${discountedPrice.toStringAsFixed(2)}',
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 11, color: AppTheme.accentPrimary),
                        ),
                      ),
                    Text(
                      'Pkg: ${variant.stdPkgQty} / Box: ${variant.boxPkgQty}',
                      style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                    ),
                    if (variant.hsnCode != null)
                      Text(
                        'HSN: ${variant.hsnCode}',
                        style: AppTheme.monoCodeSmall,
                      ),
                  ],
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert, size: 18, color: AppTheme.textSecondary),
            color: AppTheme.surfacePrimary,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            onSelected: (v) {
              if (v == 'edit') onEdit();
              if (v == 'delete') onDelete();
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'edit', child: Text('Edit Variant', style: TextStyle(fontSize: 13))),
              const PopupMenuItem(value: 'delete', child: Text('Delete', style: TextStyle(color: AppTheme.errorRed, fontSize: 13))),
            ],
          ),
        ],
      ),
    );
  }
}

class _VariantDialog extends StatefulWidget {
  final String seriesId;
  final Variant? variant;
  final VoidCallback onSaved;
  const _VariantDialog({required this.seriesId, this.variant, required this.onSaved});

  @override
  State<_VariantDialog> createState() => _VariantDialogState();
}

class _VariantDialogState extends State<_VariantDialog> {
  final _nameCtrl = TextEditingController();
  final _mrpCtrl = TextEditingController();
  final _stdPkgCtrl = TextEditingController(text: '1');
  final _boxPkgCtrl = TextEditingController(text: '1');
  final _hsnCtrl = TextEditingController();
  bool _loading = false;
  String? _imageUrl;
  File? _pickedImage;
  List<Map<String, TextEditingController>> _specs = [];

  @override
  void initState() {
    super.initState();
    final v = widget.variant;
    if (v != null) {
      _nameCtrl.text = v.name;
      _mrpCtrl.text = v.mrp.toString();
      _stdPkgCtrl.text = v.stdPkgQty.toString();
      _boxPkgCtrl.text = v.boxPkgQty.toString();
      _hsnCtrl.text = v.hsnCode ?? '';
      _imageUrl = v.imageUrl;
      _specs = v.specs.map((s) => {
        'key': TextEditingController(text: s.key),
        'value': TextEditingController(text: s.value),
      }).toList();
    }
  }

  Future<void> _pickImage() async {
    final picker = ImagePicker();
    final xfile = await picker.pickImage(source: ImageSource.gallery, maxWidth: 1000, imageQuality: 88);
    if (xfile != null) setState(() => _pickedImage = File(xfile.path));
  }

  @override
  void dispose() {
    for (final c in [_nameCtrl, _mrpCtrl, _stdPkgCtrl, _boxPkgCtrl, _hsnCtrl]) {
      c.dispose();
    }
    for (final s in _specs) { s['key']!.dispose(); s['value']!.dispose(); }
    super.dispose();
  }

  Future<void> _save() async {
    if (_nameCtrl.text.trim().isEmpty || _mrpCtrl.text.trim().isEmpty) return;
    setState(() => _loading = true);
    try {
      String? imageUrl = _imageUrl;
      if (_pickedImage != null) {
        final ext = _pickedImage!.path.split('.').last.toLowerCase();
        final fileName = 'manual/${DateTime.now().millisecondsSinceEpoch}.$ext';
        await supabase.storage.from(AppConfig.bucketProductImages).upload(fileName, _pickedImage!);
        imageUrl = supabase.storage.from(AppConfig.bucketProductImages).getPublicUrl(fileName);
      }

      final payload = {
        'series_id': widget.seriesId,
        'name': _nameCtrl.text.trim(),
        'mrp': double.tryParse(_mrpCtrl.text) ?? 0,
        'std_pkg_qty': int.tryParse(_stdPkgCtrl.text) ?? 1,
        'box_pkg_qty': int.tryParse(_boxPkgCtrl.text) ?? 1,
        'hsn_code': _hsnCtrl.text.trim().isEmpty ? null : _hsnCtrl.text.trim(),
        'image_url': imageUrl,
      };

      String variantId;
      if (widget.variant == null) {
        final res = await supabase.from('variants').insert(payload).select().single();
        variantId = res['id'] as String;
      } else {
        variantId = widget.variant!.id;
        await supabase.from('variants').update(payload).eq('id', variantId);
        await supabase.from('variant_spec_attributes').delete().eq('variant_id', variantId);
      }

      for (final s in _specs) {
        final k = s['key']!.text.trim();
        final v = s['value']!.text.trim();
        if (k.isNotEmpty && v.isNotEmpty) {
          await supabase.from('variant_spec_attributes').insert({'variant_id': variantId, 'key': k, 'value': v});
        }
      }

      widget.onSaved();
      if (mounted) Navigator.pop(context);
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
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      title: Text(widget.variant == null ? 'Add Variant' : 'Edit Variant', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
      content: SizedBox(
        width: Responsive.dialogWidth(context, maxWidth: 400),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            GestureDetector(
              onTap: _pickImage,
              child: Container(
                width: double.infinity,
                height: 112,
                decoration: BoxDecoration(
                  color: (_pickedImage != null || _imageUrl != null) ? Colors.white : AppTheme.pageBackground,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.cardBorder),
                ),
                clipBehavior: Clip.antiAlias,
                child: _pickedImage != null
                    ? Padding(
                        padding: const EdgeInsets.all(8),
                        child: Image.file(_pickedImage!, fit: BoxFit.contain),
                      )
                    : _imageUrl != null
                        ? Stack(
                            fit: StackFit.expand,
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: Image.network(_imageUrl!, fit: BoxFit.contain),
                              ),
                              Positioned(
                                top: 6,
                                right: 6,
                                child: IconButton(
                                  tooltip: 'Clear image',
                                  onPressed: () => setState(() => _imageUrl = null),
                                  icon: const Icon(Icons.close_rounded, size: 16, color: AppTheme.textSecondary),
                                  style: IconButton.styleFrom(
                                    backgroundColor: Colors.white.withValues(alpha: 0.9),
                                    padding: const EdgeInsets.all(4),
                                    minimumSize: const Size(26, 26),
                                  ),
                                ),
                              ),
                            ],
                          )
                        : const Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                            Icon(Icons.add_photo_alternate_outlined, color: AppTheme.textMuted, size: 28),
                            SizedBox(height: 4),
                            Text('Tap to upload product image', style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                          ]),
              ),
            ),
            const SizedBox(height: 12),
            TextField(controller: _nameCtrl, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'Variant Name *')),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: TextField(controller: _mrpCtrl, keyboardType: TextInputType.number, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'MRP (₹) *', prefixText: '₹ '))),
              const SizedBox(width: 12),
              Expanded(child: TextField(controller: _hsnCtrl, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'HSN Code'))),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: TextField(controller: _stdPkgCtrl, keyboardType: TextInputType.number, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'Std Pkg Qty'))),
              const SizedBox(width: 12),
              Expanded(child: TextField(controller: _boxPkgCtrl, keyboardType: TextInputType.number, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14), decoration: const InputDecoration(labelText: 'Box Pkg Qty'))),
            ]),
            const SizedBox(height: 16),
            Row(children: [
              const Text('Spec Attributes', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary)),
              const Spacer(),
              TextButton.icon(
                onPressed: () => setState(() => _specs.add({'key': TextEditingController(), 'value': TextEditingController()})),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('Add Spec', style: TextStyle(fontSize: 12)),
              ),
            ]),
            ..._specs.asMap().entries.map((e) => Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(children: [
                Expanded(child: TextField(controller: e.value['key'], style: const TextStyle(color: AppTheme.textPrimary, fontSize: 13), decoration: const InputDecoration(labelText: 'Key', isDense: true))),
                const SizedBox(width: 8),
                Expanded(child: TextField(controller: e.value['value'], style: const TextStyle(color: AppTheme.textPrimary, fontSize: 13), decoration: const InputDecoration(labelText: 'Value', isDense: true))),
                IconButton(icon: const Icon(Icons.close_rounded, size: 16, color: AppTheme.errorRed), onPressed: () => setState(() => _specs.removeAt(e.key))),
              ]),
            )),
          ]),
        ),
      ),
      actions: [
        AppSecondaryButton(label: 'Cancel', height: 38, onPressed: () => Navigator.pop(context)),
        const SizedBox(width: 8),
        AppPrimaryButton(label: 'Save', height: 38, isLoading: _loading, onPressed: _save),
      ],
    );
  }
}

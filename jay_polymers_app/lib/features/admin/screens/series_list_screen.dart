// ─────────────────────────────────────────────────────────────
// series_list_screen.dart — Admin: manage series within a brand
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'dart:io';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/config/app_config.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/router/app_router.dart';
import '../../../shared/models/models.dart';

final seriesForBrandProvider = FutureProvider.autoDispose.family<List<Series>, String>((ref, brandId) async {
  final data = await supabase.from('series').select().eq('brand_id', brandId).order('name');
  return (data as List).map((j) => Series.fromJson(j)).toList();
});

class SeriesListScreen extends ConsumerWidget {
  final String brandId;
  const SeriesListScreen({super.key, required this.brandId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seriesAsync = ref.watch(seriesForBrandProvider(brandId));

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
            child: Row(children: [
              IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => context.pop(),
              ),
              const SizedBox(width: 8),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Series', style: Theme.of(context).textTheme.displayMedium),
                Text('Product series within this brand', style: Theme.of(context).textTheme.bodyMedium),
              ])),
            ]),
          ),
          Expanded(
            child: seriesAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (seriesList) => seriesList.isEmpty
                  ? Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      const Icon(Icons.layers_outlined, size: 64, color: AppTheme.textMuted),
                      const SizedBox(height: 16),
                      Text('No series yet', style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 16),
                      ElevatedButton.icon(
                        onPressed: () => _showDialog(context, ref),
                        icon: const Icon(Icons.add),
                        label: const Text('Add Series'),
                      ),
                    ]))
                  : GridView.builder(
                      padding: const EdgeInsets.all(16),
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 220,
                        childAspectRatio: 0.8,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                      ),
                      itemCount: seriesList.length,
                      itemBuilder: (_, i) => _SeriesCard(
                        series: seriesList[i],
                        onEdit: () => _showDialog(context, ref, series: seriesList[i]),
                        onDelete: () => _delete(context, ref, seriesList[i].id),
                        onTapVariants: () => context.push(
                          AppRoutes.adminVariants.replaceFirst(':seriesId', seriesList[i].id),
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showDialog(context, ref),
        icon: const Icon(Icons.add),
        label: const Text('Add Series'),
      ),
    );
  }

  void _showDialog(BuildContext context, WidgetRef ref, {Series? series}) {
    showDialog(
      context: context,
      builder: (_) => _SeriesDialog(
        brandId: brandId,
        series: series,
        onSaved: () => ref.invalidate(seriesForBrandProvider(brandId)),
      ),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, String id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfacePrimary,
        title: const Text('Delete Series'),
        content: const Text('Also deletes all variants within this series.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.errorRed, foregroundColor: Colors.white),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await supabase.from('series').delete().eq('id', id);
      ref.invalidate(seriesForBrandProvider(brandId));
    }
  }
}

class _SeriesCard extends StatelessWidget {
  final Series series;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onTapVariants;

  const _SeriesCard({required this.series, required this.onEdit, required this.onDelete, required this.onTapVariants});

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTapVariants,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Hero image
            Expanded(
              child: series.heroImageUrl != null
                  ? Image.network(series.heroImageUrl!, fit: BoxFit.cover)
                  : Container(
                      color: AppTheme.surfaceHover,
                      child: const Icon(Icons.image_outlined, color: AppTheme.textMuted, size: 40),
                    ),
            ),
            // Name + actions
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 4, 8),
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
                    if (v == 'edit') onEdit();
                    if (v == 'delete') onDelete();
                    if (v == 'variants') onTapVariants();
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'variants', child: Text('Manage Variants')),
                    const PopupMenuItem(value: 'edit', child: Text('Edit')),
                    const PopupMenuItem(value: 'delete', child: Text('Delete', style: TextStyle(color: AppTheme.errorRed))),
                  ],
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Text('Tap for variants', style: Theme.of(context).textTheme.bodySmall),
            ),
          ],
        ),
      ),
    );
  }
}

class _SeriesDialog extends StatefulWidget {
  final String brandId;
  final Series? series;
  final VoidCallback onSaved;
  const _SeriesDialog({required this.brandId, this.series, required this.onSaved});

  @override
  State<_SeriesDialog> createState() => _SeriesDialogState();
}

class _SeriesDialogState extends State<_SeriesDialog> {
  final _nameCtrl = TextEditingController();
  bool _loading = false;
  String? _imageUrl;
  File? _pickedImage;

  @override
  void initState() {
    super.initState();
    if (widget.series != null) {
      _nameCtrl.text = widget.series!.name;
      _imageUrl = widget.series!.heroImageUrl;
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    final picker = ImagePicker();
    final xfile = await picker.pickImage(source: ImageSource.gallery, maxWidth: 800, imageQuality: 80);
    if (xfile != null) setState(() => _pickedImage = File(xfile.path));
  }

  Future<void> _save() async {
    if (_nameCtrl.text.trim().isEmpty) return;
    setState(() => _loading = true);
    try {
      String? imageUrl = _imageUrl;
      if (_pickedImage != null) {
        final fileName = '${DateTime.now().millisecondsSinceEpoch}.jpg';
        await supabase.storage.from(AppConfig.bucketSeriesImages).upload(fileName, _pickedImage!);
        imageUrl = supabase.storage.from(AppConfig.bucketSeriesImages).getPublicUrl(fileName);
      }

      if (widget.series == null) {
        await supabase.from('series').insert({
          'brand_id': widget.brandId,
          'name': _nameCtrl.text.trim(),
          'hero_image_url': imageUrl,
        });
      } else {
        await supabase.from('series').update({
          'name': _nameCtrl.text.trim(),
          'hero_image_url': imageUrl,
        }).eq('id', widget.series!.id);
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
      title: Text(widget.series == null ? 'Add Series' : 'Edit Series'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onTap: _pickImage,
              child: Container(
                width: double.infinity,
                height: 140,
                decoration: BoxDecoration(
                  color: AppTheme.surfaceHover,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.divider),
                ),
                child: _pickedImage != null
                    ? ClipRRect(borderRadius: BorderRadius.circular(12), child: Image.file(_pickedImage!, fit: BoxFit.cover))
                    : _imageUrl != null
                        ? ClipRRect(borderRadius: BorderRadius.circular(12), child: Image.network(_imageUrl!, fit: BoxFit.cover))
                        : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                            const Icon(Icons.add_photo_alternate_outlined, color: AppTheme.textMuted, size: 36),
                            const SizedBox(height: 8),
                            Text('Upload hero image', style: Theme.of(context).textTheme.bodySmall),
                          ]),
              ),
            ),
            const SizedBox(height: 20),
            TextField(
              controller: _nameCtrl,
              style: const TextStyle(color: AppTheme.textPrimary),
              decoration: const InputDecoration(labelText: 'Series Name'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ElevatedButton(
          onPressed: _loading ? null : _save,
          child: _loading ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Save'),
        ),
      ],
    );
  }
}

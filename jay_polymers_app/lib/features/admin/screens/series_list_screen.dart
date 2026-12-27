// ─────────────────────────────────────────────────────────────
// series_list_screen.dart — Admin: manage series within a brand
// ─────────────────────────────────────────────────────────────
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'dart:io';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/config/app_config.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../core/router/app_router.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/catalog_helpers.dart';
import '../../customer/screens/customer_variant_catalog_screen.dart';
import '../../rep/screens/variant_catalog_screen.dart';
import 'variant_list_screen.dart';
import '../../../shared/widgets/series_category_bar.dart';

final seriesForBrandProvider = FutureProvider.autoDispose.family<List<Series>, String>((ref, brandId) async {
  final data = await supabase.from('series').select().eq('brand_id', brandId).order('name');
  return (data as List).map((j) => Series.fromJson(j)).toList();
});

class SeriesListScreen extends ConsumerStatefulWidget {
  final String brandId;
  const SeriesListScreen({super.key, required this.brandId});

  @override
  ConsumerState<SeriesListScreen> createState() => _SeriesListScreenState();
}

class _SeriesListScreenState extends ConsumerState<SeriesListScreen> {
  String _selectedCategory = 'All';
  bool _selectionMode = false;
  bool _deletingBulk = false;
  final Set<String> _selectedIds = {};
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
        if (_selectedIds.isEmpty) _selectionMode = false;
      } else {
        _selectionMode = true;
        _selectedIds.add(id);
      }
    });
  }

  void _exitSelection() => setState(() {
        _selectionMode = false;
        _selectedIds.clear();
      });

  Future<void> _bulkDeleteSelected() async {
    setState(() => _deletingBulk = true);
    try {
      final didDelete = await bulkDeleteCatalogRows(
        context: context,
        table: 'series',
        singularLabel: 'Series',
        pluralLabel: 'Series',
        ids: _selectedIds.toList(),
        extraWarning: 'Deleting selected series removes their unreferenced variants. Items used in existing orders are preserved safely.',
      );
      if (didDelete) {
        ref.invalidate(seriesForBrandProvider(widget.brandId));
      }
      _exitSelection();
    } finally {
      if (mounted) setState(() => _deletingBulk = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final seriesAsync = ref.watch(seriesForBrandProvider(widget.brandId));
    final brandName = ref.watch(brandTitleProvider(widget.brandId)).valueOrNull;
    final allSeries = seriesAsync.valueOrNull ?? const <Series>[];
    final filteredVisible = filterSeriesByCategory(allSeries, _selectedCategory);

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
                  onPressed: () => context.pop(),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        brandName != null ? '$brandName — Product Series' : 'Product Series',
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                          letterSpacing: -0.3,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        brandName != null
                            ? 'Manage product lines in $brandName'
                            : 'Manage product lines within this brand',
                        style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                if (allSeries.isNotEmpty)
                  IconButton(
                    icon: Icon(
                      Icons.checklist_rounded,
                      size: 20,
                      color: _selectionMode ? AppTheme.accentPrimary : AppTheme.textSecondary,
                    ),
                    tooltip: _selectionMode ? 'Cancel selection' : 'Bulk select & delete',
                    onPressed: () => setState(() {
                      _selectionMode = !_selectionMode;
                      if (!_selectionMode) _selectedIds.clear();
                    }),
                  ),
              ],
            ),
          ),
          if (_selectionMode)
            CatalogBulkActionBar(
              selectedCount: _selectedIds.length,
              totalCount: filteredVisible.length,
              busy: _deletingBulk,
              onSelectAll: () => setState(() => _selectedIds.addAll(filteredVisible.map((s) => s.id))),
              onClearSelection: () => setState(() => _selectedIds.clear()),
              onCancel: _exitSelection,
              onDeleteSelected: _bulkDeleteSelected,
            ),
          Expanded(
            child: seriesAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed))),
              data: (seriesList) => seriesList.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.layers_outlined, size: 56, color: AppTheme.textMuted),
                          const SizedBox(height: 14),
                          const Text('No series in this brand yet', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.textPrimary)),
                          const SizedBox(height: 16),
                          AppPrimaryButton(
                            label: 'Add Series',
                            icon: Icons.add_rounded,
                            onPressed: () => _showDialog(context, ref),
                          ),
                        ],
                      ),
                    )
                  : Builder(
                      builder: (context) {
                        final categoryFiltered = filterSeriesByCategory(seriesList, _selectedCategory);
                        final q = _query.trim().toLowerCase();
                        final filtered = q.isEmpty
                            ? categoryFiltered
                            : categoryFiltered
                                .where((s) => s.name.toLowerCase().contains(q))
                                .toList();
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            CatalogSearchField(
                              controller: _searchCtrl,
                              query: _query,
                              hintText: 'Search series...',
                              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                              onChanged: (v) => setState(() => _query = v),
                            ),
                            SeriesCategoryBar(
                              seriesList: seriesList,
                              selectedCategory: _selectedCategory,
                              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                              onSelected: (cat) => setState(() => _selectedCategory = cat),
                            ),
                            Expanded(
                              child: filtered.isEmpty
                                  ? Center(
                                      child: Text(
                                        q.isNotEmpty
                                            ? 'No series matching "$_query"'
                                            : 'No $_selectedCategory series in this brand',
                                        style: const TextStyle(fontSize: 14, color: AppTheme.textSecondary),
                                      ),
                                    )
                                  : LayoutBuilder(
                                      builder: (context, constraints) => GridView.builder(
                                        padding: Responsive.pagePadding(context),
                                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                          crossAxisCount: Responsive.gridColumns(constraints.maxWidth),
                                          childAspectRatio: 0.85,
                                          crossAxisSpacing: 14,
                                          mainAxisSpacing: 14,
                                        ),
                                        itemCount: filtered.length,
                                        itemBuilder: (_, i) {
                                          final s = filtered[i];
                                          return _SeriesCard(
                                            series: s,
                                            selectionMode: _selectionMode,
                                            selected: _selectedIds.contains(s.id),
                                            onLongPress: () => _toggleSelection(s.id),
                                            onEdit: () => _showDialog(context, ref, series: s),
                                            onDelete: () => _delete(context, ref, s.id),
                                            onTapVariants: _selectionMode
                                                ? () => _toggleSelection(s.id)
                                                : () => context.push(
                                                      AppRoutes.adminVariants.replaceFirst(':seriesId', s.id),
                                                    ),
                                          );
                                        },
                                      ),
                                    ),
                            ),
                          ],
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
      floatingActionButton: _selectionMode
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _showDialog(context, ref),
              backgroundColor: AppTheme.accentPrimary,
              foregroundColor: AppTheme.accentText,
              icon: const Icon(Icons.add_rounded, size: 20),
              label: const Text('Add Series', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
    );
  }

  void _showDialog(BuildContext context, WidgetRef ref, {Series? series}) {
    showDialog(
      context: context,
      builder: (_) => _SeriesDialog(
        brandId: widget.brandId,
        series: series,
        onSaved: () {
          ref.invalidate(seriesForBrandProvider(widget.brandId));
          if (series != null) {
            ref.invalidate(variantsForSeriesProvider(series.id));
            ref.invalidate(variantsForSeriesRepProvider(series.id));
            ref.invalidate(variantsForSeriesCustomerProvider(series.id));
          }
        },
      ),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, String id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfacePrimary,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: const Text('Delete Series', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
        content: const Text(
          'Also deletes all variants within this series. Continue?',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
        ),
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
      await supabase.from('series').delete().eq('id', id);
      ref.invalidate(seriesForBrandProvider(widget.brandId));
    }
  }
}

class _SeriesCard extends StatelessWidget {
  final Series series;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onLongPress;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onTapVariants;

  const _SeriesCard({
    required this.series,
    required this.selectionMode,
    required this.selected,
    required this.onLongPress,
    required this.onEdit,
    required this.onDelete,
    required this.onTapVariants,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onLongPress: onLongPress,
      child: AppCard(
        padding: EdgeInsets.zero,
        backgroundColor: selected ? AppTheme.accentTint.withValues(alpha: 0.35) : AppTheme.surfacePrimary,
        onTap: onTapVariants,
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              series.name,
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppTheme.textPrimary),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                SeriesCategoryBadge(category: series.category),
                                const SizedBox(width: 6),
                                const Expanded(
                                  child: Text(
                                    'Products →',
                                    style: TextStyle(fontSize: 11, color: AppTheme.accentPrimary, fontWeight: FontWeight.w500),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (!selectionMode)
                        PopupMenuButton<String>(
                          icon: const Icon(Icons.more_vert, size: 18, color: AppTheme.textSecondary),
                          color: AppTheme.surfacePrimary,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          onSelected: (v) {
                            if (v == 'edit') onEdit();
                            if (v == 'delete') onDelete();
                            if (v == 'variants') onTapVariants();
                          },
                          itemBuilder: (_) => [
                            const PopupMenuItem(value: 'variants', child: Text('Manage Variants', style: TextStyle(fontSize: 13))),
                            const PopupMenuItem(value: 'edit', child: Text('Edit', style: TextStyle(fontSize: 13))),
                            const PopupMenuItem(value: 'delete', child: Text('Delete', style: TextStyle(color: AppTheme.errorRed, fontSize: 13))),
                          ],
                        ),
                    ],
                  ),
                ),
              ],
            ),
            if (selectionMode)
              Positioned(
                top: 8,
                right: 8,
                child: Icon(
                  selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                  size: 22,
                  color: selected ? AppTheme.accentPrimary : AppTheme.textMuted,
                ),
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
  String _category = 'Fittings';

  @override
  void initState() {
    super.initState();
    if (widget.series != null) {
      _nameCtrl.text = widget.series!.name;
      _imageUrl = widget.series!.heroImageUrl;
      _category = widget.series!.category;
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
          'category': _category,
        });
      } else {
        await supabase.from('series').update({
          'name': _nameCtrl.text.trim(),
          'hero_image_url': imageUrl,
          'category': _category,
        }).eq('id', widget.series!.id);
        if (imageUrl != widget.series!.heroImageUrl) {
          await supabase
              .from('variants')
              .update({'image_url': imageUrl})
              .eq('series_id', widget.series!.id);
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
      title: Text(widget.series == null ? 'Add Series' : 'Edit Series', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
      content: SizedBox(
        width: Responsive.dialogWidth(context, maxWidth: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onTap: _pickImage,
              child: Container(
                width: double.infinity,
                height: 120,
                decoration: BoxDecoration(
                  color: (_pickedImage != null || _imageUrl != null) ? Colors.white : AppTheme.pageBackground,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.cardBorder, width: 0.5),
                ),
                clipBehavior: Clip.antiAlias,
                child: _pickedImage != null
                    ? Padding(padding: const EdgeInsets.all(8), child: Image.file(_pickedImage!, fit: BoxFit.contain))
                    : _imageUrl != null
                        ? Padding(padding: const EdgeInsets.all(8), child: Image.network(_imageUrl!, fit: BoxFit.contain))
                        : const Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                            Icon(Icons.add_photo_alternate_outlined, color: AppTheme.textMuted, size: 32),
                            SizedBox(height: 6),
                            Text('Upload image', style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                          ]),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _nameCtrl,
              style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14),
              decoration: const InputDecoration(labelText: 'Series Name *'),
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              initialValue: _category,
              decoration: const InputDecoration(labelText: 'Section *'),
              items: Series.categories
                  .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                  .toList(),
              onChanged: (v) {
                if (v != null) setState(() => _category = v);
              },
            ),
          ],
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

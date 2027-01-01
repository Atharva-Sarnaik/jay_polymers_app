// ─────────────────────────────────────────────────────────────
// category_management_dialogs.dart — Admin dialogs for custom
// categories, multi-series product assignment, category discount
// previews (LATEST UPDATE WINS), discount history, archive
// preview, and reordering.
// ─────────────────────────────────────────────────────────────
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../core/catalog/paged_category_products.dart';
import '../../core/config/app_config.dart';
import '../../core/supabase/catalog_category_commands.dart';
import '../../core/supabase/supabase_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/responsive.dart';
import '../models/models.dart';
import 'app_buttons.dart';

/// Maps persisted `icon_key` strings to clean Material icons.
IconData categoryIconForKey(String? key, {String? systemKey}) {
  switch (key ?? systemKey?.toLowerCase()) {
    case 'apps':
    case 'all':
      return Icons.apps_rounded;
    case 'pipes':
      return Icons.linear_scale_rounded;
    case 'fittings':
      return Icons.settings_input_component_outlined;
    case 'agriculture':
      return Icons.agriculture_outlined;
    case 'plumbing':
      return Icons.plumbing_rounded;
    case 'irrigation':
      return Icons.water_drop_outlined;
    case 'star':
      return Icons.star_outline_rounded;
    case 'bolt':
      return Icons.bolt_outlined;
    case 'valve':
      return Icons.tune_rounded;
    case 'build':
      return Icons.handyman_outlined;
    default:
      return Icons.category_outlined;
  }
}

const List<(String key, String label, IconData icon)> kCategoryIconChoices = [
  ('category', 'Default', Icons.category_outlined),
  ('pipes', 'Pipes', Icons.linear_scale_rounded),
  ('fittings', 'Fittings', Icons.settings_input_component_outlined),
  ('agriculture', 'Agriculture', Icons.agriculture_outlined),
  ('plumbing', 'Plumbing', Icons.plumbing_rounded),
  ('irrigation', 'Irrigation', Icons.water_drop_outlined),
  ('star', 'Premium', Icons.star_outline_rounded),
  ('bolt', 'Fast Moving', Icons.bolt_outlined),
  ('valve', 'Valves', Icons.tune_rounded),
  ('build', 'Hardware', Icons.handyman_outlined),
];

/// Create or edit a brand-specific category.
/// On creation, supports optional discount % and multi-series product picker.
class CategoryEditorDialog extends StatefulWidget {
  final String brandId;
  final String brandName;
  final CatalogCategory? existing;
  final List<Series> brandSeries;
  final List<CatalogCategory> existingCategories;
  final VoidCallback onSaved;

  const CategoryEditorDialog({
    super.key,
    required this.brandId,
    required this.brandName,
    this.existing,
    required this.brandSeries,
    required this.existingCategories,
    required this.onSaved,
  });

  @override
  State<CategoryEditorDialog> createState() => _CategoryEditorDialogState();
}

class _CategoryEditorDialogState extends State<CategoryEditorDialog> {
  final _nameCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _sortCtrl = TextEditingController(text: '100');
  final _discCtrl = TextEditingController();
  String _iconKey = 'category';
  String? _imageUrl;
  File? _pickedImage;
  bool _isPublished = true;
  bool _saving = false;
  String? _error;
  final Set<String> _selectedVariantIds = {};

  bool get _isEditing => widget.existing != null;
  bool get _isAll => widget.existing?.isAllProducts ?? false;

  @override
  void initState() {
    super.initState();
    final ex = widget.existing;
    if (ex != null) {
      _nameCtrl.text = ex.name;
      _descCtrl.text = ex.description ?? '';
      _sortCtrl.text = ex.sortOrder.toString();
      _iconKey = ex.iconKey ?? (ex.systemKey?.toLowerCase() ?? 'category');
      _imageUrl = ex.imageUrl;
      _isPublished = ex.isPublished;
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _descCtrl.dispose();
    _sortCtrl.dispose();
    _discCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    final picker = ImagePicker();
    final x = await picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 640,
      imageQuality: 85,
    );
    if (x != null && mounted) {
      setState(() => _pickedImage = File(x.path));
    }
  }

  Future<void> _openProductPicker() async {
    final picked = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _BrandProductPickerDialog(
        brandId: widget.brandId,
        brandName: widget.brandName,
        brandSeries: widget.brandSeries,
        categories: widget.existingCategories,
        initialSelected: _selectedVariantIds,
        title: 'Select Products for ${_nameCtrl.text.trim().isEmpty ? "Category" : _nameCtrl.text.trim()}',
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedVariantIds
          ..clear()
          ..addAll(picked);
      });
    }
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Category name is required.');
      return;
    }
    double? initialDisc;
    if (!_isEditing && _discCtrl.text.trim().isNotEmpty) {
      initialDisc = double.tryParse(_discCtrl.text.trim());
      if (initialDisc == null || initialDisc < 0 || initialDisc > 100) {
        setState(() => _error = 'Discount must be between 0 and 100.');
        return;
      }
    }
    final sortOrder = int.tryParse(_sortCtrl.text.trim()) ?? 100;

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      String? img = _imageUrl;
      if (_pickedImage != null) {
        final ext = _pickedImage!.path.split('.').last.toLowerCase();
        final fileName = 'categories/${DateTime.now().millisecondsSinceEpoch}.$ext';
        await supabase.storage
            .from(AppConfig.bucketSeriesImages)
            .upload(fileName, _pickedImage!);
        img = supabase.storage
            .from(AppConfig.bucketSeriesImages)
            .getPublicUrl(fileName);
      }

      await CatalogCategoryCommands.saveCategory(
        id: widget.existing?.id,
        expectedVersion: widget.existing?.catalogVersion,
        brandId: widget.brandId,
        name: name,
        description: _descCtrl.text.trim(),
        imageUrl: img,
        iconKey: _iconKey,
        sortOrder: _isAll ? 0 : sortOrder,
        isPublished: _isAll ? true : _isPublished,
        variantIds: !_isEditing && _selectedVariantIds.isNotEmpty
            ? _selectedVariantIds.toList()
            : null,
        initialDiscountPct: initialDisc,
        operationId: !_isEditing ? const Uuid().v4() : null,
      );
      widget.onSaved();
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeCategoryError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      title: Text(
        _isEditing ? 'Edit Category — ${widget.existing!.name}' : 'Add Custom Category',
        style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: Responsive.dialogWidth(context, maxWidth: 460),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Brand: ${widget.brandName}',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.accentPrimary,
                ),
              ),
              const SizedBox(height: 12),
              GestureDetector(
                onTap: _pickImage,
                child: Container(
                  height: 100,
                  decoration: BoxDecoration(
                    color: AppTheme.pageBackground,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.cardBorder),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: _pickedImage != null
                      ? Image.file(_pickedImage!, fit: BoxFit.contain)
                      : _imageUrl != null && _imageUrl!.isNotEmpty
                          ? Stack(
                              fit: StackFit.expand,
                              children: [
                                Image.network(_imageUrl!, fit: BoxFit.contain),
                                Positioned(
                                  top: 4,
                                  right: 4,
                                  child: IconButton(
                                    onPressed: () => setState(() => _imageUrl = null),
                                    icon: const Icon(Icons.close, size: 16),
                                    style: IconButton.styleFrom(
                                      backgroundColor: Colors.white,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : const Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.add_photo_alternate_outlined,
                                    color: AppTheme.textMuted, size: 28),
                                SizedBox(height: 4),
                                Text('Optional category image',
                                    style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted)),
                              ],
                            ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(labelText: 'Category Name *'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _descCtrl,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Description (optional)'),
              ),
              const SizedBox(height: 10),
              const Text(
                'Icon',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: kCategoryIconChoices.map((c) {
                  final selected = _iconKey == c.$1;
                  return ChoiceChip(
                    avatar: Icon(c.$3, size: 16),
                    label: Text(c.$2, style: const TextStyle(fontSize: 11.5)),
                    selected: selected,
                    selectedColor: AppTheme.accentTint,
                    onSelected: (_) => setState(() => _iconKey = c.$1),
                  );
                }).toList(),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  if (!_isAll)
                    Expanded(
                      child: TextField(
                        controller: _sortCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Display Order'),
                      ),
                    ),
                  if (!_isEditing) ...[
                    if (!_isAll) const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _discCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'Discount % (optional)',
                          suffixText: '%',
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (!_isAll) ...[
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _isPublished,
                  onChanged: (v) => setState(() => _isPublished = v),
                  title: const Text('Visible to customers', style: TextStyle(fontSize: 13.5)),
                  subtitle: const Text(
                    'Hiding a category does not deactivate its discount.',
                    style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                  ),
                ),
              ],
              if (!_isEditing) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _saving ? null : _openProductPicker,
                  icon: const Icon(Icons.playlist_add_check_rounded, size: 18),
                  label: Text(
                    _selectedVariantIds.isEmpty
                        ? 'Select Products (optional)'
                        : 'Selected Products (${_selectedVariantIds.length})',
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: const TextStyle(fontSize: 12, color: AppTheme.errorRed),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        AppSecondaryButton(
          label: 'Cancel',
          height: 38,
          onPressed: _saving ? null : () => Navigator.pop(context),
        ),
        AppPrimaryButton(
          label: _isEditing ? 'Save Changes' : 'Create Category',
          height: 38,
          isLoading: _saving,
          onPressed: _saving ? null : _save,
        ),
      ],
    );
  }
}

/// Multi-series product picker scoped to one brand.
class _BrandProductPickerDialog extends StatefulWidget {
  final String brandId;
  final String brandName;
  final List<Series> brandSeries;
  final List<CatalogCategory> categories;
  final Set<String> initialSelected;
  final String title;

  const _BrandProductPickerDialog({
    required this.brandId,
    required this.brandName,
    required this.brandSeries,
    required this.categories,
    required this.initialSelected,
    required this.title,
  });

  @override
  State<_BrandProductPickerDialog> createState() =>
      _BrandProductPickerDialogState();
}

class _BrandProductPickerDialogState extends State<_BrandProductPickerDialog> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  String? _filterSeriesId;
  String? _filterCategoryId;
  late final Set<String> _selected = {...widget.initialSelected};
  late final PagedCatalogController<Map<String, dynamic>> _paged;
  bool _selectingAll = false;
  String? _actionError;

  @override
  void initState() {
    super.initState();
    _paged = PagedCatalogController<Map<String, dynamic>>(
      pageSize: 50,
      idOf: (r) => r['id'] as String,
      fetcher: ({required query, required page, required pageSize}) =>
          CatalogCategoryCommands.getBrandProductsForPickerPage(
        brandId: widget.brandId,
        seriesId: _filterSeriesId,
        categoryId: _filterCategoryId,
        query: query,
        page: page,
        pageSize: pageSize,
      ),
    );
    _paged.addListener(_onChanged);
    _scrollCtrl.addListener(_onScroll);
    _paged.loadInitial();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _onScroll() {
    if (_scrollCtrl.hasClients &&
        _scrollCtrl.position.pixels >=
            _scrollCtrl.position.maxScrollExtent - 200) {
      _paged.loadMore();
    }
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _paged.removeListener(_onChanged);
    _paged.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _applyFilters() {
    setState(() => _actionError = null);
    _paged.setQuery(_searchCtrl.text.trim(), debounce: Duration.zero);
  }

  Future<void> _selectAllFiltered() async {
    setState(() {
      _selectingAll = true;
      _actionError = null;
    });
    try {
      final ids = await CatalogCategoryCommands.getBrandProductIdsForPicker(
        brandId: widget.brandId,
        seriesId: _filterSeriesId,
        categoryId: _filterCategoryId,
        query: _searchCtrl.text.trim(),
      );
      if (!mounted) return;
      setState(() => _selected.addAll(ids));
    } catch (e) {
      if (!mounted) return;
      setState(() => _actionError = describeCategoryError(e));
    } finally {
      if (mounted) setState(() => _selectingAll = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _paged.items;
    final err = _actionError ??
        (_paged.error != null ? describeCategoryError(_paged.error!) : null);
    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      title: Text(widget.title, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: Responsive.dialogWidth(context, maxWidth: 620),
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                SizedBox(
                  width: 210,
                  child: TextField(
                    controller: _searchCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Search name or SKU',
                      isDense: true,
                      prefixIcon: Icon(Icons.search, size: 18),
                    ),
                    onChanged: (v) => _paged.setQuery(v),
                    onSubmitted: (_) => _applyFilters(),
                  ),
                ),
                SizedBox(
                  width: 170,
                  child: DropdownButtonFormField<String?>(
                    initialValue: _filterSeriesId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Series', isDense: true),
                    items: [
                      const DropdownMenuItem(value: null, child: Text('All Series')),
                      ...widget.brandSeries.map(
                        (s) => DropdownMenuItem(value: s.id, child: Text(s.name)),
                      ),
                    ],
                    onChanged: (v) {
                      setState(() => _filterSeriesId = v);
                      _paged.loadInitial();
                    },
                  ),
                ),
                SizedBox(
                  width: 170,
                  child: DropdownButtonFormField<String?>(
                    initialValue: _filterCategoryId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'In Category', isDense: true),
                    items: [
                      const DropdownMenuItem(value: null, child: Text('Any')),
                      ...widget.categories.where((c) => !c.isAllProducts).map(
                            (c) => DropdownMenuItem(value: c.id, child: Text(c.name)),
                          ),
                    ],
                    onChanged: (v) {
                      setState(() => _filterCategoryId = v);
                      _paged.loadInitial();
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Selected: ${_selected.length}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 12.5,
                    color: AppTheme.accentPrimary,
                  ),
                ),
                TextButton(
                  onPressed: (_paged.totalCount == 0 || _selectingAll)
                      ? null
                      : _selectAllFiltered,
                  child: Text(
                    _selectingAll
                        ? 'Selecting...'
                        : 'Select All Filtered (${_paged.totalCount})',
                  ),
                ),
                TextButton(
                  onPressed: _selected.isEmpty
                      ? null
                      : () => setState(() => _selected.clear()),
                  child: const Text('Clear'),
                ),
                TextButton.icon(
                  onPressed: _applyFilters,
                  icon: const Icon(Icons.refresh, size: 15),
                  label: const Text('Apply Filter'),
                ),
              ],
            ),
            const Divider(height: 8),
            if (err != null)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(err, style: const TextStyle(color: AppTheme.errorRed, fontSize: 12)),
              ),
            Expanded(
              child: _paged.isInitialLoading
                  ? const Center(child: CircularProgressIndicator())
                  : items.isEmpty
                      ? const Center(
                          child: Text(
                            'No matching products in this brand.',
                            style: TextStyle(color: AppTheme.textSecondary),
                          ),
                        )
                      : ListView.builder(
                          controller: _scrollCtrl,
                          itemCount: items.length + 1,
                          itemBuilder: (_, i) {
                            if (i == items.length) {
                              return CatalogPaginationFooter(
                                loadedCount: items.length,
                                totalCount: _paged.totalCount,
                                hasMore: _paged.hasMore,
                                isLoadingMore: _paged.isLoadingMore,
                                loadMoreError: _paged.loadMoreError,
                                onLoadMore: _paged.loadMore,
                                onRetry: _paged.retry,
                              );
                            }
                            final it = items[i];
                            final id = it['id'] as String;
                            final checked = _selected.contains(id);
                            return CheckboxListTile(
                              dense: true,
                              value: checked,
                              onChanged: (v) => setState(() {
                                if (v == true) {
                                  _selected.add(id);
                                } else {
                                  _selected.remove(id);
                                }
                              }),
                              title: Text(
                                '${it['name']} · ${it['sku'] ?? 'No SKU'}',
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                              ),
                              subtitle: Text(
                                '${it['series_name']} · MRP ₹${(it['mrp'] as num).toStringAsFixed(2)} · Eff ${(it['current_discount_rate'] as num? ?? 0).toStringAsFixed(1)}%',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
      actions: [
        AppSecondaryButton(
          label: 'Cancel',
          height: 38,
          onPressed: () => Navigator.pop(context),
        ),
        AppPrimaryButton(
          label: 'Confirm (${_selected.length})',
          height: 38,
          onPressed: () => Navigator.pop(context, _selected),
        ),
      ],
    );
  }
}

/// Add/Remove/Manage products assigned to an existing non-ALL category.
class CategoryProductsDialog extends StatefulWidget {
  final CatalogCategory category;
  final String brandName;
  final List<Series> brandSeries;
  final List<CatalogCategory> categories;
  final VoidCallback onSaved;

  const CategoryProductsDialog({
    super.key,
    required this.category,
    required this.brandName,
    required this.brandSeries,
    required this.categories,
    required this.onSaved,
  });

  @override
  State<CategoryProductsDialog> createState() => _CategoryProductsDialogState();
}

class _CategoryProductsDialogState extends State<CategoryProductsDialog> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  String? _seriesId;
  bool _saving = false;
  late final PagedCatalogController<Map<String, dynamic>> _paged;
  // Track original server memberships separately from pending user toggles so
  // loading additional pages or switching filters NEVER overwrites an
  // intentional uncheck/check!
  final Set<String> _originalMembers = {};
  final Set<String> _pendingAdds = {};
  final Set<String> _pendingRemovals = {};
  String? _saveError;

  @override
  void initState() {
    super.initState();
    _paged = PagedCatalogController<Map<String, dynamic>>(
      pageSize: 50,
      idOf: (r) => r['id'] as String,
      fetcher: ({required query, required page, required pageSize}) async {
        final res = await CatalogCategoryCommands.getBrandProductsForPickerPage(
          brandId: widget.category.brandId,
          seriesId: _seriesId,
          query: query,
          page: page,
          pageSize: pageSize,
        );
        // Record server baseline membership ONLY into _originalMembers; never
        // mutate _pendingAdds or _pendingRemovals!
        for (final r in res.items) {
          final id = r['id'] as String;
          final cats = (r['category_ids'] as List<dynamic>? ?? const [])
              .map((e) => e.toString())
              .toSet();
          if (cats.contains(widget.category.id)) {
            _originalMembers.add(id);
          } else {
            _originalMembers.remove(id);
          }
        }
        return res;
      },
    );
    _paged.addListener(_onChanged);
    _scrollCtrl.addListener(_onScroll);
    _paged.loadInitial();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _onScroll() {
    if (_scrollCtrl.hasClients &&
        _scrollCtrl.position.pixels >=
            _scrollCtrl.position.maxScrollExtent - 200) {
      _paged.loadMore();
    }
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _paged.removeListener(_onChanged);
    _paged.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  bool _isEffectiveMember(String id) {
    if (_pendingAdds.contains(id)) return true;
    if (_pendingRemovals.contains(id)) return false;
    return _originalMembers.contains(id);
  }

  void _toggleMember(String id, bool checked) {
    setState(() {
      if (checked) {
        _pendingRemovals.remove(id);
        if (!_originalMembers.contains(id)) {
          _pendingAdds.add(id);
        }
      } else {
        _pendingAdds.remove(id);
        if (_originalMembers.contains(id)) {
          _pendingRemovals.add(id);
        }
      }
    });
  }

  Future<void> _save() async {
    final toAdd = _pendingAdds.toList();
    final toRemove = _pendingRemovals.toList();
    if (toAdd.isEmpty && toRemove.isEmpty) {
      Navigator.pop(context, false);
      return;
    }
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await CatalogCategoryCommands.manageCategoryProducts(
        categoryId: widget.category.id,
        addVariantIds: toAdd,
        removeVariantIds: toRemove,
      );
      widget.onSaved();
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveError = describeCategoryError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final added = _pendingAdds.length;
    final removed = _pendingRemovals.length;
    final items = _paged.items;
    final err = _saveError ??
        (_paged.error != null ? describeCategoryError(_paged.error!) : null);
    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      title: Text(
        'Manage Products — ${widget.category.name}',
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: Responsive.dialogWidth(context, maxWidth: 620),
        height: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Removing a product from this category never deletes the product, stock, or Tally mapping.',
              style: TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                SizedBox(
                  width: 240,
                  child: TextField(
                    controller: _searchCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Search product or SKU',
                      isDense: true,
                      prefixIcon: Icon(Icons.search, size: 18),
                    ),
                    onChanged: (v) => _paged.setQuery(v),
                    onSubmitted: (_) => _paged.setQuery(
                      _searchCtrl.text.trim(),
                      debounce: Duration.zero,
                    ),
                  ),
                ),
                SizedBox(
                  width: 190,
                  child: DropdownButtonFormField<String?>(
                    initialValue: _seriesId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Series', isDense: true),
                    items: [
                      const DropdownMenuItem(value: null, child: Text('All Series')),
                      ...widget.brandSeries.map(
                        (s) => DropdownMenuItem(value: s.id, child: Text(s.name)),
                      ),
                    ],
                    onChanged: (v) {
                      setState(() => _seriesId = v);
                      _paged.loadInitial();
                    },
                  ),
                ),
                TextButton.icon(
                  onPressed: () => _paged.setQuery(
                    _searchCtrl.text.trim(),
                    debounce: Duration.zero,
                  ),
                  icon: const Icon(Icons.search, size: 16),
                  label: const Text('Filter'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Changes: +$added added · -$removed removed',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppTheme.accentPrimary,
              ),
            ),
            if (err != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(err, style: const TextStyle(color: AppTheme.errorRed, fontSize: 12)),
              ),
            const Divider(height: 10),
            Expanded(
              child: _paged.isInitialLoading
                  ? const Center(child: CircularProgressIndicator())
                  : items.isEmpty
                      ? const Center(child: Text('No products found.'))
                      : ListView.builder(
                          controller: _scrollCtrl,
                          itemCount: items.length + 1,
                          itemBuilder: (_, i) {
                            if (i == items.length) {
                              return CatalogPaginationFooter(
                                loadedCount: items.length,
                                totalCount: _paged.totalCount,
                                hasMore: _paged.hasMore,
                                isLoadingMore: _paged.isLoadingMore,
                                loadMoreError: _paged.loadMoreError,
                                onLoadMore: _paged.loadMore,
                                onRetry: _paged.retry,
                              );
                            }
                            final it = items[i];
                            final id = it['id'] as String;
                            final checked = _isEffectiveMember(id);
                            return CheckboxListTile(
                              dense: true,
                              value: checked,
                              onChanged: _saving
                                  ? null
                                  : (v) => _toggleMember(id, v == true),
                              title: Text(
                                '${it['name']} · ${it['sku'] ?? 'No SKU'}',
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                              ),
                              subtitle: Text(
                                '${it['series_name']} · MRP ₹${(it['mrp'] as num).toStringAsFixed(2)}',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
      actions: [
        AppSecondaryButton(
          label: 'Cancel',
          height: 38,
          onPressed: _saving ? null : () => Navigator.pop(context),
        ),
        AppPrimaryButton(
          label: 'Save Membership',
          height: 38,
          isLoading: _saving,
          onPressed: _saving ? null : _save,
        ),
      ],
    );
  }
}

/// Server-authoritative Category Discount preview + commit dialog (LATEST UPDATE WINS).
class CategoryDiscountDialog extends StatefulWidget {
  final CatalogCategory category;
  final String brandName;
  final VoidCallback onApplied;

  const CategoryDiscountDialog({
    super.key,
    required this.category,
    required this.brandName,
    required this.onApplied,
  });

  @override
  State<CategoryDiscountDialog> createState() => _CategoryDiscountDialogState();
}

class _CategoryDiscountDialogState extends State<CategoryDiscountDialog> {
  final _rateCtrl = TextEditingController();
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _preview;
  String? _operationId;

  @override
  void initState() {
    super.initState();
    if (widget.category.configuredDiscountPct != null) {
      _rateCtrl.text = widget.category.configuredDiscountPct!.toStringAsFixed(
        widget.category.configuredDiscountPct! % 1 == 0 ? 0 : 2,
      );
    }
  }

  @override
  void dispose() {
    _rateCtrl.dispose();
    super.dispose();
  }

  Future<void> _previewDiscount() async {
    final rate = double.tryParse(_rateCtrl.text.trim());
    if (rate == null || !rate.isFinite || rate < 0 || rate > 100) {
      setState(() => _error = 'Enter a valid discount percentage (0–100).');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _preview = null;
    });
    try {
      final res = await CatalogCategoryCommands.previewCategoryDiscount(
        categoryId: widget.category.id,
        ratePct: rate,
      );
      if (!mounted) return;
      setState(() {
        _preview = res;
        _operationId = const Uuid().v4();
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = describeCategoryError(e);
      });
    }
  }

  Future<void> _commit() async {
    final prev = _preview;
    if (prev == null || _operationId == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await CatalogCategoryCommands.commitCategoryDiscount(
        operationId: _operationId!,
        previewToken: prev['preview_token'] as String,
      );
      widget.onApplied();
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = describeCategoryError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final prev = _preview;
    final rows = (prev?['rows'] as List<dynamic>? ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();

    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      title: Text(
        'Set Category Discount — ${widget.category.name}',
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: Responsive.dialogWidth(context, maxWidth: 620),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${widget.brandName} · ${widget.category.productCount} products · '
                'Current configured: ${widget.category.configuredDiscountPct != null ? "${widget.category.configuredDiscountPct}%" : "None"}',
                style: const TextStyle(fontSize: 12.5, color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 6),
              const Text(
                'Policy: LATEST UPDATE WINS. Applying a new rate here overrides older product and category rates (even if lower).',
                style: TextStyle(fontSize: 11.5, color: AppTheme.warningOrange, fontWeight: FontWeight.w500),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _rateCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'New Category Discount (%)',
                        suffixText: '%',
                      ),
                      onChanged: (_) => setState(() => _preview = null),
                    ),
                  ),
                  const SizedBox(width: 10),
                  AppSecondaryButton(
                    label: 'Preview',
                    height: 44,
                    onPressed: _busy ? null : _previewDiscount,
                  ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: const TextStyle(color: AppTheme.errorRed, fontSize: 12)),
              ],
              if (prev != null) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.accentTint,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      Text('Affected: ${prev['affected_count']}',
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                      Text('Price ↑: ${prev['price_increase_count']}',
                          style: const TextStyle(fontSize: 12)),
                      Text('Price ↓: ${prev['price_decrease_count']}',
                          style: const TextStyle(fontSize: 12)),
                      Text('Unchanged: ${prev['unchanged_count']}',
                          style: const TextStyle(fontSize: 12)),
                      Text('Overrides affected: ${prev['override_affected_count']}',
                          style: const TextStyle(fontSize: 12, color: AppTheme.warningOrange)),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: rows.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final r = rows[i];
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${r['name']} (MRP ₹${(r['mrp'] as num).toStringAsFixed(2)})',
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          'Current: ${r['current_discount_pct']}% (${r['current_source']}) → ₹${(r['current_selling_price'] as num).toStringAsFixed(2)}',
                          style: const TextStyle(fontSize: 11),
                        ),
                        trailing: Text(
                          'New: ${r['proposed_discount_pct']}%\n₹${(r['proposed_selling_price'] as num).toStringAsFixed(2)}',
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.accentPrimary,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        AppSecondaryButton(
          label: 'Cancel',
          height: 38,
          onPressed: _busy ? null : () => Navigator.pop(context),
        ),
        AppPrimaryButton(
          label: 'Confirm & Apply',
          height: 38,
          isLoading: _busy,
          onPressed: (_busy || prev == null) ? null : _commit,
        ),
      ],
    );
  }
}

/// Chronological history dialog for a category's discount changes.
class CategoryDiscountHistoryDialog extends StatelessWidget {
  final CatalogCategory category;
  const CategoryDiscountHistoryDialog({super.key, required this.category});

  @override
  Widget build(BuildContext context) {
    final fmt = DateFormat('dd MMM yyyy, hh:mm a');
    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      title: Text('Discount History — ${category.name}',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: Responsive.dialogWidth(context, maxWidth: 460),
        height: 320,
        child: FutureBuilder<List<CategoryDiscountEntry>>(
          future: CatalogCategoryCommands.getCategoryDiscountHistory(category.id),
          builder: (_, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              return Center(child: Text(describeCategoryError(snap.error!)));
            }
            final rows = snap.data ?? const [];
            if (rows.isEmpty) {
              return const Center(child: Text('No category discount history yet.'));
            }
            return ListView.separated(
              itemCount: rows.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final h = rows[i];
                final isCurr = h.rateState == 'Current';
                return ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '${h.ratePct.toStringAsFixed(2)}% · Rev #${h.pricingRevision}',
                    style: TextStyle(
                      fontWeight: isCurr ? FontWeight.w700 : FontWeight.w500,
                      color: isCurr ? AppTheme.accentPrimary : AppTheme.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    '${fmt.format(h.effectiveFrom.toLocal())}'
                    '${h.removedAt != null ? " · Removed ${fmt.format(h.removedAt!.toLocal())}" : ""}',
                    style: const TextStyle(fontSize: 11),
                  ),
                  trailing: Text(
                    h.rateState.toUpperCase(),
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: isCurr ? AppTheme.statusSuccess : AppTheme.textMuted,
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
      actions: [
        AppSecondaryButton(
          label: 'Close',
          height: 36,
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );
  }
}

/// Preview pricing impact before archiving a custom or Pipes/Fittings category.
class CategoryArchivePreviewDialog extends StatefulWidget {
  final CatalogCategory category;
  final VoidCallback onArchived;

  const CategoryArchivePreviewDialog({
    super.key,
    required this.category,
    required this.onArchived,
  });

  @override
  State<CategoryArchivePreviewDialog> createState() =>
      _CategoryArchivePreviewDialogState();
}

class _CategoryArchivePreviewDialogState
    extends State<CategoryArchivePreviewDialog> {
  bool _loading = true;
  bool _archiving = false;
  Map<String, dynamic>? _preview;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final res =
          await CatalogCategoryCommands.previewArchiveCategory(widget.category.id);
      if (!mounted) return;
      setState(() {
        _preview = res;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = describeCategoryError(e);
      });
    }
  }

  Future<void> _confirm() async {
    setState(() {
      _archiving = true;
      _error = null;
    });
    try {
      await CatalogCategoryCommands.archiveCategory(
        categoryId: widget.category.id,
        expectedVersion: widget.category.catalogVersion,
      );
      widget.onArchived();
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _archiving = false;
        _error = describeCategoryError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      title: Text('Archive "${widget.category.name}"?'),
      content: SizedBox(
        width: Responsive.dialogWidth(context, maxWidth: 440),
        child: _loading
            ? const Center(heightFactor: 2, child: CircularProgressIndicator())
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Archiving hides this category and deactivates its discount rule. Actual products, stock, other category memberships, and historical invoices are preserved.',
                    style: TextStyle(fontSize: 12.5, color: AppTheme.textSecondary),
                  ),
                  if (_preview != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      'Members: ${_preview!['member_count']} · Effective price changes: ${_preview!['price_change_count']}',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Text(_error!, style: const TextStyle(color: AppTheme.errorRed, fontSize: 12)),
                  ],
                ],
              ),
      ),
      actions: [
        AppSecondaryButton(
          label: 'Cancel',
          height: 38,
          onPressed: _archiving ? null : () => Navigator.pop(context),
        ),
        ElevatedButton(
          onPressed: (_loading || _archiving) ? null : _confirm,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.errorRed,
            foregroundColor: Colors.white,
          ),
          child: const Text('Archive Category'),
        ),
      ],
    );
  }
}

/// Reorder non-ALL categories inside a brand.
class CategoryReorderDialog extends StatefulWidget {
  final String brandId;
  final List<CatalogCategory> categories;
  final VoidCallback onSaved;

  const CategoryReorderDialog({
    super.key,
    required this.brandId,
    required this.categories,
    required this.onSaved,
  });

  @override
  State<CategoryReorderDialog> createState() => _CategoryReorderDialogState();
}

class _CategoryReorderDialogState extends State<CategoryReorderDialog> {
  late final List<CatalogCategory> _ordered = widget.categories
      .where((c) => !c.isAllProducts)
      .toList();
  bool _saving = false;
  String? _error;

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await CatalogCategoryCommands.reorderCategories(
        brandId: widget.brandId,
        orderedIds: _ordered.map((c) => c.id).toList(),
      );
      widget.onSaved();
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = describeCategoryError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      title: const Text('Reorder Categories'),
      content: SizedBox(
        width: Responsive.dialogWidth(context, maxWidth: 400),
        height: 320,
        child: Column(
          children: [
            const Text(
              'All Products always stays first. Use arrows to reorder remaining categories.',
              style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 8),
            if (_error != null)
              Text(_error!, style: const TextStyle(color: AppTheme.errorRed, fontSize: 12)),
            Expanded(
              child: ListView.builder(
                itemCount: _ordered.length,
                itemBuilder: (_, i) {
                  final c = _ordered[i];
                  return ListTile(
                    dense: true,
                    title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_upward, size: 18),
                          onPressed: i == 0
                              ? null
                              : () => setState(() {
                                    final item = _ordered.removeAt(i);
                                    _ordered.insert(i - 1, item);
                                  }),
                        ),
                        IconButton(
                          icon: const Icon(Icons.arrow_downward, size: 18),
                          onPressed: i == _ordered.length - 1
                              ? null
                              : () => setState(() {
                                    final item = _ordered.removeAt(i);
                                    _ordered.insert(i + 1, item);
                                  }),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        AppSecondaryButton(
          label: 'Cancel',
          height: 36,
          onPressed: _saving ? null : () => Navigator.pop(context),
        ),
        AppPrimaryButton(
          label: 'Save Order',
          height: 36,
          isLoading: _saving,
          onPressed: _saving ? null : _save,
        ),
      ],
    );
  }
}

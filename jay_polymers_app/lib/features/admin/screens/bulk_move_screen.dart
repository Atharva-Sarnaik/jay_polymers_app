// ─────────────────────────────────────────────────────────────
// bulk_move_screen.dart — Admin: Safe Move Products Workflow
// Replaces Bulk Copy Products. Moves existing product records
// WITHOUT creating duplicates, preserving UUID, SKU, MRP, stock,
// Tally GUID/name, images, GST/HSN, discount history, orders,
// and active carts.
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/catalog/catalog_refresh.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/admin_commands.dart';
import '../../../core/supabase/catalog_category_commands.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/screens/brand_categories_screen.dart'
    show brandCategoriesProvider;
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/app_card.dart';
import 'brand_list_screen.dart' show brandsProvider;
import 'series_list_screen.dart' show seriesForBrandProvider;
import 'variant_list_screen.dart' show variantsForSeriesProvider;

class BulkMoveScreen extends ConsumerStatefulWidget {
  final String sourceSeriesId;
  final List<String> initialVariantIds;

  const BulkMoveScreen({
    super.key,
    required this.sourceSeriesId,
    required this.initialVariantIds,
  });

  @override
  ConsumerState<BulkMoveScreen> createState() => _BulkMoveScreenState();
}

class _BulkMoveScreenState extends ConsumerState<BulkMoveScreen> {
  String? _targetBrandId;
  String? _targetBrandName;
  String? _targetSeriesId;
  final Set<String> _targetCategoryIds = {};
  bool _replaceCategories = false;
  bool _ackConflicts = false;
  bool _busy = false;
  String? _error;

  String _operationId = const Uuid().v4();
  Map<String, dynamic>? _preview;
  String? _previewToken;
  Map<String, dynamic>? _commitResult;
  CatalogMoveResult? _moveResult;
  int _previewGen = 0;

  void _invalidatePreview() {
    ++_previewGen;
    _preview = null;
    _previewToken = null;
    _ackConflicts = false;
    _commitResult = null;
    _operationId = const Uuid().v4();
  }

  Future<void> _createSeriesInline() async {
    if (_targetBrandId == null) return;
    final ctrl = TextEditingController();
    String category = 'Fittings';
    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text('New Series in ${_targetBrandName ?? "Brand"}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                decoration: const InputDecoration(labelText: 'Series Name *'),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: category,
                decoration: const InputDecoration(labelText: 'Default Section'),
                items: Series.categories
                    .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setDlg(() => category = v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                if (ctrl.text.trim().isEmpty) return;
                await AdminCommands.saveSeries(
                  null,
                  _targetBrandId!,
                  ctrl.text.trim(),
                  null,
                  category,
                );
                if (ctx.mounted) Navigator.pop(ctx, true);
              },
              child: const Text('Create Series'),
            ),
          ],
        ),
      ),
    );
    if (created == true) {
      ref.invalidate(seriesForBrandProvider(_targetBrandId!));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Destination series created.'),
            backgroundColor: AppTheme.statusSuccess,
          ),
        );
      }
    }
  }

  Future<void> _runPreview(List<Variant> selectedVariants) async {
    if (_targetBrandId == null || _targetSeriesId == null) {
      setState(() => _error = 'Choose a destination brand and series first.');
      return;
    }
    if (selectedVariants.isEmpty) {
      setState(() => _error = 'No products selected to move.');
      return;
    }
    final gen = ++_previewGen;
    setState(() {
      _busy = true;
      _error = null;
      _preview = null;
      _previewToken = null;
      _ackConflicts = false;
      _commitResult = null;
    });
    try {
      final res = await CatalogMoveCommands.previewMove({
        'target_brand_id': _targetBrandId,
        'target_series_id': _targetSeriesId,
        'target_category_ids': _targetCategoryIds.toList(),
        'replace_categories': _replaceCategories,
        'variant_ids': selectedVariants.map((v) => v.id).toList(),
        'expected_versions': {
          for (final v in selectedVariants) v.id: v.catalogVersion,
        },
      });
      if (!mounted || gen != _previewGen) return;
      setState(() {
        _preview = res;
        _previewToken = res['preview_token'] as String?;
        _busy = false;
      });
    } catch (e) {
      if (!mounted || gen != _previewGen) return;
      setState(() {
        _busy = false;
        _error = describeMoveError(e);
      });
    }
  }

  Future<void> _commitMove() async {
    final prev = _preview;
    final token = _previewToken;
    if (prev == null || token == null || _busy) return;
    if (((prev['error_count'] as num?)?.toInt() ?? 0) > 0) {
      setState(() => _error = 'Resolve all errors before moving.');
      return;
    }
    final conflictCount =
        (prev['conflict_warning_count'] as num?)?.toInt() ?? 0;
    if (conflictCount > 0 && !_ackConflicts) {
      setState(
        () => _error =
            'Confirm the $conflictCount same-name conflict warning(s) before moving.',
      );
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await CatalogMoveCommands.commitMoveFromPreview(
        operationId: _operationId,
        previewToken: token,
        ackConflicts: _ackConflicts,
      );
      final movedRows = (res['moved'] as List<dynamic>? ?? const []);
      final movedIds = movedRows.isNotEmpty
          ? movedRows
              .map((e) => (e as Map)['variant_id']?.toString() ?? '')
              .where((id) => id.isNotEmpty)
              .toList()
          : List<String>.from(widget.initialVariantIds);
      final prevRows = (_preview?['rows'] as List<dynamic>? ?? const []);
      final sourceBrandId = prevRows.isNotEmpty
          ? (prevRows.first as Map)['source_brand_id'] as String?
          : null;
      final structured = CatalogMoveResult(
        movedVariantIds: movedIds,
        sourceBrandId: sourceBrandId,
        sourceSeriesId: widget.sourceSeriesId,
        targetBrandId:
            (res['target_brand_id'] as String?) ?? _targetBrandId ?? '',
        targetSeriesId:
            (res['target_series_id'] as String?) ?? _targetSeriesId ?? '',
        movedCount: (res['moved_count'] as num?)?.toInt() ?? movedIds.length,
        catalogRevision: (_preview?['revision'] as num?)?.toInt(),
      );
      invalidateCatalogAfterMove(
        ref,
        sourceBrandId: structured.sourceBrandId,
        sourceSeriesId: structured.sourceSeriesId,
        targetBrandId: structured.targetBrandId,
        targetSeriesId: structured.targetSeriesId,
      );
      if (mounted) {
        setState(() {
          _commitResult = res;
          _moveResult = structured;
          _busy = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Moved ${structured.movedCount} product(s) to $_targetBrandName. UUIDs, SKUs, stock, and Tally links preserved.',
            ),
            backgroundColor: AppTheme.statusSuccess,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = describeMoveError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final sourceAsync =
        ref.watch(variantsForSeriesProvider(widget.sourceSeriesId));
    final brandsAsync = ref.watch(brandsProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: Responsive.headerPadding(context),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(
                bottom: BorderSide(color: AppTheme.cardBorder, width: 1),
              ),
            ),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: () => context.pop(_moveResult),
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Move Products',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        'No duplicates are created. UUID, SKU, MRP, stock, image, and Tally identity are preserved.',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: sourceAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (_, _) => const Center(
                child: Text(
                  'Could not load selected products.',
                  style: TextStyle(color: AppTheme.errorRed),
                ),
              ),
              data: (allVariants) {
                final wanted = widget.initialVariantIds.toSet();
                final selected = wanted.isEmpty
                    ? allVariants
                    : allVariants.where((v) => wanted.contains(v.id)).toList();

                final previewRows =
                    (_preview?['rows'] as List<dynamic>? ?? const [])
                        .map((e) => Map<String, dynamic>.from(e as Map))
                        .toList();

                return SingleChildScrollView(
                  padding: Responsive.pagePadding(context),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 1. Destination selector
                      AppCard(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '1. Destination (${selected.length} product(s) selected)',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 12,
                              runSpacing: 12,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                SizedBox(
                                  width: 260,
                                  child: brandsAsync.when(
                                    loading: () =>
                                        const LinearProgressIndicator(),
                                    error: (_, _) =>
                                        const Text('Brands unavailable'),
                                    data: (brands) =>
                                        DropdownButtonFormField<String>(
                                      initialValue: _targetBrandId,
                                      isExpanded: true,
                                      decoration: const InputDecoration(
                                        labelText: 'Destination Brand *',
                                      ),
                                      items: brands
                                          .map(
                                            (b) => DropdownMenuItem(
                                              value: b.id,
                                              child: Text(b.name),
                                            ),
                                          )
                                          .toList(),
                                      onChanged: _busy
                                          ? null
                                          : (id) {
                                              final name = brands
                                                  .where((b) => b.id == id)
                                                  .firstOrNull
                                                  ?.name;
                                              setState(() {
                                                _targetBrandId = id;
                                                _targetBrandName = name;
                                                _targetSeriesId = null;
                                                _targetCategoryIds.clear();
                                                _invalidatePreview();
                                              });
                                            },
                                    ),
                                  ),
                                ),
                                if (_targetBrandId != null) ...[
                                  SizedBox(
                                    width: 280,
                                    child: ref
                                        .watch(
                                          seriesForBrandProvider(_targetBrandId!),
                                        )
                                        .when(
                                          loading: () =>
                                              const LinearProgressIndicator(),
                                          error: (_, _) =>
                                              const Text('Series unavailable'),
                                          data: (seriesList) =>
                                              DropdownButtonFormField<String>(
                                            initialValue: seriesList.any((s) =>
                                                    s.id == _targetSeriesId)
                                                ? _targetSeriesId
                                                : null,
                                            isExpanded: true,
                                            decoration: const InputDecoration(
                                              labelText: 'Destination Series *',
                                            ),
                                            items: seriesList
                                                .map(
                                                  (s) => DropdownMenuItem(
                                                    value: s.id,
                                                    child: Text(
                                                      s.id == widget.sourceSeriesId
                                                          ? '${s.name} (same series)'
                                                          : s.name,
                                                    ),
                                                  ),
                                                )
                                                .toList(),
                                            onChanged: _busy
                                                ? null
                                                : (id) => setState(() {
                                                      _targetSeriesId = id;
                                                      _invalidatePreview();
                                                    }),
                                          ),
                                        ),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _createSeriesInline,
                                    icon: const Icon(Icons.add, size: 16),
                                    label: const Text('New Series'),
                                  ),
                                ],
                              ],
                            ),
                            if (_targetBrandId != null) ...[
                              const SizedBox(height: 16),
                              const Text(
                                '2. Destination Categories',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(height: 6),
                              ref
                                  .watch(
                                    brandCategoriesProvider(_targetBrandId!),
                                  )
                                  .when(
                                    loading: () =>
                                        const LinearProgressIndicator(),
                                    error: (_, _) => const Text(
                                      'Could not load destination categories.',
                                    ),
                                    data: (cats) => Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 8,
                                          children: cats.map((c) {
                                            if (c.isAllProducts) {
                                              return const FilterChip(
                                                label: Text(
                                                  'All Products (Automatic)',
                                                ),
                                                selected: true,
                                                onSelected: null,
                                              );
                                            }
                                            final sel = _targetCategoryIds
                                                .contains(c.id);
                                            final rateTxt =
                                                c.configuredDiscountPct != null
                                                    ? ' (${c.configuredDiscountPct}%)'
                                                    : '';
                                            return FilterChip(
                                              label: Text('${c.name}$rateTxt'),
                                              selected: sel,
                                              selectedColor:
                                                  AppTheme.accentTint,
                                              onSelected: _busy
                                                  ? null
                                                  : (v) => setState(() {
                                                        if (v) {
                                                          _targetCategoryIds
                                                              .add(c.id);
                                                        } else {
                                                          _targetCategoryIds
                                                              .remove(c.id);
                                                        }
                                                        _invalidatePreview();
                                                      }),
                                            );
                                          }).toList(),
                                        ),
                                        CheckboxListTile(
                                          contentPadding: EdgeInsets.zero,
                                          dense: true,
                                          value: _replaceCategories,
                                          onChanged: _busy
                                              ? null
                                              : (v) => setState(() {
                                                    _replaceCategories =
                                                        v ?? false;
                                                    _invalidatePreview();
                                                  }),
                                          title: const Text(
                                            'Replace existing categories (for same-brand moves; cross-brand moves always remove old brand categories)',
                                            style: TextStyle(fontSize: 12),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      if (_error != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text(
                            _error!,
                            style: const TextStyle(
                              color: AppTheme.errorRed,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),

                      // Preview table
                      if (_preview != null && _commitResult == null) ...[
                        AppCard(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '3. Move Preview (${_preview!['product_count']} product(s) · rev ${_preview!['revision']})',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 15,
                                ),
                              ),
                              const SizedBox(height: 10),
                              for (final r in previewRows) ...[
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 8),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${r['name']} · SKU ${r['sku'] ?? '—'} · MRP ₹${(r['mrp'] as num).toStringAsFixed(2)}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      Text(
                                        'Preserved: ID ${(r['variant_id'] as String).substring(0, 8)}… · '
                                        'Stock ${r['stock_qty']} · '
                                        'Tally ${r['tally_stock_item_name'] ?? 'Unmapped'}'
                                        '${r['tally_guid'] != null ? ' (GUID kept)' : ''}',
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          color: AppTheme.textSecondary,
                                        ),
                                      ),
                                      Text(
                                        'Categories: ${(r['current_category_names'] as List).join(', ')} → ${(r['proposed_category_names'] as List).join(', ')}',
                                        style: const TextStyle(fontSize: 11.5),
                                      ),
                                      Text(
                                        'Effective Discount: ${r['current_discount_pct']}% (${r['current_discount_source']}, ₹${(r['current_selling_price'] as num).toStringAsFixed(2)}) '
                                        '→ ${r['proposed_discount_pct']}% (${r['proposed_discount_source']}, ₹${(r['proposed_selling_price'] as num).toStringAsFixed(2)})',
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          color: AppTheme.accentPrimary,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      if (r['conflict_warning'] != null)
                                        Text(
                                          '⚠ ${r['conflict_warning']}',
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            color: AppTheme.warningOrange,
                                          ),
                                        ),
                                      for (final err
                                          in (r['errors'] as List<dynamic>? ??
                                              const []))
                                        Text(
                                          '• $err',
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            color: AppTheme.errorRed,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                const Divider(height: 1),
                              ],
                              if (((_preview!['conflict_warning_count'] as num?)
                                          ?.toInt() ??
                                      0) >
                                  0)
                                CheckboxListTile(
                                  contentPadding: EdgeInsets.zero,
                                  value: _ackConflicts,
                                  onChanged: _busy
                                      ? null
                                      : (v) => setState(
                                            () => _ackConflicts = v ?? false,
                                          ),
                                  title: Text(
                                    'I reviewed the ${_preview!['conflict_warning_count']} same-name conflict warning(s) and confirm moving without merging or deleting.',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],

                      if (_commitResult != null)
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: AppTheme.statusSuccessBg,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                'Successfully moved ${_commitResult!['moved_count']} product(s) with identity, stock, and Tally links preserved.',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.statusSuccess,
                                ),
                              ),
                              OutlinedButton(
                                onPressed: () => context.go(
                                  AppRoutes.adminVariants.replaceFirst(
                                    ':seriesId',
                                    _commitResult!['target_series_id'] as String,
                                  ),
                                ),
                                child: const Text('Open Destination Series'),
                              ),
                            ],
                          ),
                        ),

                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          AppSecondaryButton(
                            label: _moveResult != null ? 'Done' : 'Cancel',
                            height: 42,
                            onPressed: _busy ? null : () => context.pop(_moveResult),
                          ),
                          if (_commitResult == null)
                            AppSecondaryButton(
                              label: 'Preview Move',
                              height: 42,
                              isLoading: _busy && _preview == null,
                              onPressed: _busy ? null : () => _runPreview(selected),
                            ),
                          if (_preview != null && _commitResult == null)
                            AppPrimaryButton(
                              label: 'Confirm Move (${_preview!['product_count']})',
                              height: 42,
                              isLoading: _busy,
                              onPressed: _busy ? null : _commitMove,
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

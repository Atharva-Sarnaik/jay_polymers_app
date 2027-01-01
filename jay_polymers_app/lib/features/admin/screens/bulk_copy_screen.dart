// ─────────────────────────────────────────────────────────────
// bulk_copy_screen.dart — Admin: Bulk Cross-Brand Product Copy
// Copies selected products from one source series to an active
// destination brand/series with editable SKU/MRP, preview,
// duplicate warnings, and atomic idempotent commit (`050`).
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/router/app_router.dart';
import '../../../core/supabase/admin_commands.dart';
import '../../../core/supabase/catalog_copy_commands.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/screens/variant_search_screen.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/app_card.dart';
import 'brand_list_screen.dart' show brandsProvider;
import 'series_list_screen.dart' show seriesForBrandProvider;
import 'variant_list_screen.dart' show variantsForSeriesProvider;

class BulkCopyScreen extends ConsumerStatefulWidget {
  final String sourceSeriesId;
  final List<String> initialVariantIds;

  const BulkCopyScreen({
    super.key,
    required this.sourceSeriesId,
    required this.initialVariantIds,
  });

  @override
  ConsumerState<BulkCopyScreen> createState() => _BulkCopyScreenState();
}

class _CopyLineState {
  final Variant source;
  final TextEditingController skuCtrl;
  final TextEditingController mrpCtrl;
  bool skip;
  bool copyImage;
  bool manualPriceOverride;

  _CopyLineState({
    required this.source,
    required String suggestedSku,
  })  : skuCtrl = TextEditingController(text: suggestedSku),
        mrpCtrl = TextEditingController(text: source.mrp.toStringAsFixed(2)),
        skip = false,
        copyImage = false,
        manualPriceOverride = false;

  void dispose() {
    skuCtrl.dispose();
    mrpCtrl.dispose();
  }
}

class _BulkCopyScreenState extends ConsumerState<BulkCopyScreen> {
  final _pctCtrl = TextEditingController(text: '0');
  String? _targetBrandId;
  String? _targetBrandName;
  String? _targetSeriesId;
  final List<_CopyLineState> _lines = [];
  bool _initialized = false;
  bool _busy = false;
  String? _error;

  String _operationId = const Uuid().v4();
  Map<String, dynamic>? _preview;
  String? _previewToken;
  int _previewGen = 0;
  bool _ackDuplicates = false;
  Map<String, dynamic>? _commitResult;
  String? _lastPreviewRequestKey;

  @override
  void dispose() {
    _pctCtrl.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  void _initLines(List<Variant> variants) {
    if (_initialized) return;
    final wanted = widget.initialVariantIds.toSet();
    final chosen = wanted.isEmpty
        ? variants
        : variants.where((v) => wanted.contains(v.id)).toList();
    for (final v in chosen) {
      _lines.add(
        _CopyLineState(
          source: v,
          suggestedSku: suggestCopySku(
            sourceSku: v.sku,
            targetBrandName: _targetBrandName ?? 'CPY',
            sourceVariantId: v.id,
          ),
        ),
      );
    }
    _initialized = true;
  }

  void _refreshSuggestedSkusForBrand(String brandName) {
    for (final l in _lines) {
      l.skuCtrl.text = suggestCopySku(
        sourceSku: l.source.sku,
        targetBrandName: brandName,
        sourceVariantId: l.source.id,
      );
    }
  }

  void _applyPercentage() {
    final pct = double.tryParse(_pctCtrl.text.trim());
    if (pct == null || !pct.isFinite || pct < -99 || pct > 1000) {
      setState(() {
        _error = 'Enter a valid percentage between -99 and 1000.';
      });
      return;
    }
    setState(() {
      _error = null;
      _invalidatePreview();
      for (final l in _lines) {
        if (!l.manualPriceOverride) {
          l.mrpCtrl.text = formatAdjustedMrp(l.source.mrp, pct);
        }
      }
    });
  }

  void _resetAllPrices() {
    setState(() {
      _pctCtrl.text = '0';
      _invalidatePreview();
      for (final l in _lines) {
        l.manualPriceOverride = false;
        l.mrpCtrl.text = l.source.mrp.toStringAsFixed(2);
      }
    });
  }

  Map<String, dynamic> _buildRequest() => {
        'source_series_id': widget.sourceSeriesId,
        'target_brand_id': _targetBrandId,
        'target_series_id': _targetSeriesId,
        'rows': [
          for (final l in _lines)
            {
              'source_variant_id': l.source.id,
              'source_version': l.source.catalogVersion,
              'skip': l.skip,
              'target_sku': l.skuCtrl.text.trim(),
              'target_mrp': l.mrpCtrl.text.trim(),
              'copy_image': l.copyImage,
            },
        ],
      };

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
                decoration: const InputDecoration(labelText: 'Category'),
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

  void _invalidatePreview() {
    ++_previewGen;
    _preview = null;
    _previewToken = null;
    _ackDuplicates = false;
  }

  Future<void> _runPreview() async {
    if (_targetBrandId == null || _targetSeriesId == null) {
      setState(() => _error = 'Choose a destination brand and series first.');
      return;
    }
    if (_targetSeriesId == widget.sourceSeriesId) {
      setState(
        () => _error = 'Destination series must be different from source series.',
      );
      return;
    }
    final gen = ++_previewGen;
    final req = _buildRequest();
    final key = req.toString();
    setState(() {
      _busy = true;
      _error = null;
      _preview = null;
      _previewToken = null;
      _ackDuplicates = false;
      _commitResult = null;
    });
    try {
      final res = await CatalogCopyCommands.previewCopy(req);
      // Ignore stale / out-of-order preview responses (Fix 9).
      if (!mounted || gen != _previewGen) return;
      if (key != _lastPreviewRequestKey) {
        _operationId = const Uuid().v4();
        _lastPreviewRequestKey = key;
      }
      setState(() {
        _preview = res;
        _previewToken = res['preview_token'] as String?;
        _busy = false;
      });
    } catch (e) {
      if (!mounted || gen != _previewGen) return;
      setState(() {
        _busy = false;
        _error = describeCopyError(e);
      });
    }
  }

  Future<void> _commit() async {
    final prev = _preview;
    final token = _previewToken;
    if (prev == null || token == null || _busy) return;
    if (((prev['conflict_count'] as num?)?.toInt() ?? 0) > 0) {
      setState(
        () => _error = 'Resolve or skip all conflicts before copying.',
      );
      return;
    }
    if (((prev['create_count'] as num?)?.toInt() ?? 0) <= 0) {
      setState(() => _error = 'No products left to copy (all skipped).');
      return;
    }
    final dupWarnCount = (prev['duplicate_warning_count'] as num?)?.toInt() ?? 0;
    if (dupWarnCount > 0 && !_ackDuplicates) {
      setState(
        () => _error = 'Confirm the $dupWarnCount destination duplicate warning(s) before copying.',
      );
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // Commits ONLY the server-stored immutable preview token (Fix 9).
      final res = await CatalogCopyCommands.commitCopyFromPreview(
        operationId: _operationId,
        previewToken: token,
        ackDuplicates: _ackDuplicates,
      );
      // Invalidate affected catalog & search caches without touching local carts.
      ref.invalidate(brandsProvider);
      if (_targetBrandId != null) {
        ref.invalidate(seriesForBrandProvider(_targetBrandId!));
      }
      if (_targetSeriesId != null) {
        ref.invalidate(variantsForSeriesProvider(_targetSeriesId!));
      }
      ref.invalidate(variantsForSeriesProvider(widget.sourceSeriesId));
      ref.invalidate(variantSearchQueryProvider);
      if (mounted) {
        setState(() {
          _commitResult = res;
          _busy = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Copied ${res['created_count']} product(s) to $_targetBrandName '
              '(skipped ${res['skipped_count']}). Tally links were not copied.',
            ),
            backgroundColor: AppTheme.statusSuccess,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = describeCopyError(e);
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
                  onPressed: () => context.pop(),
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Copy Products to Another Brand',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        'Originals are preserved. Tally stock links, stock quantities, and discounts are NOT copied.',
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
                  'Could not load source products.',
                  style: TextStyle(color: AppTheme.errorRed),
                ),
              ),
              data: (variants) {
                _initLines(variants);
                final previewRows = {
                  for (final r in (_preview?['rows'] as List<dynamic>? ?? const []))
                    (r as Map)['source_variant_id'] as String:
                        Map<String, dynamic>.from(r),
                };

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
                            const Text(
                              '1. Destination Brand & Series',
                              style: TextStyle(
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
                                                _invalidatePreview();
                                                _commitResult = null;
                                                if (name != null) {
                                                  _refreshSuggestedSkusForBrand(name);
                                                }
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
                                            initialValue: seriesList.any(
                                                    (s) => s.id == _targetSeriesId)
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
                                                    enabled: s.id !=
                                                        widget.sourceSeriesId,
                                                    child: Text(
                                                      s.id == widget.sourceSeriesId
                                                          ? '${s.name} (source)'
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
                                                      _commitResult = null;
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
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      // 2. Price adjustment bar
                      AppCard(
                        padding: const EdgeInsets.all(16),
                        child: Wrap(
                          spacing: 12,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            const Text(
                              '2. Price Adjustment:',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            SizedBox(
                              width: 110,
                              child: TextField(
                                controller: _pctCtrl,
                                enabled: !_busy,
                                keyboardType: const TextInputType.numberWithOptions(
                                  decimal: true,
                                  signed: true,
                                ),
                                decoration: const InputDecoration(
                                  labelText: '% Change',
                                  suffixText: '%',
                                  isDense: true,
                                ),
                              ),
                            ),
                            AppSecondaryButton(
                              label: 'Apply % from Source MRP',
                              height: 36,
                              onPressed: _busy ? null : _applyPercentage,
                            ),
                            TextButton(
                              onPressed: _busy ? null : _resetAllPrices,
                              child: const Text('Reset to Source'),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      // 3. Editable line items
                      AppCard(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              '3. Selected Products (${_lines.length})',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                              ),
                            ),
                            const SizedBox(height: 10),
                            for (final l in _lines) ...[
                              Builder(builder: (_) {
                                final pr = previewRows[l.source.id];
                                final errs = (pr?['errors'] as List<dynamic>? ??
                                        const [])
                                    .cast<String>();
                                final dupWarn =
                                    pr?['duplicate_warning'] as String?;
                                return Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 8),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Wrap(
                                        spacing: 10,
                                        runSpacing: 8,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          SizedBox(
                                            width: 240,
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  l.source.name,
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                                Text(
                                                  'Src MRP ₹${l.source.mrp.toStringAsFixed(2)} · '
                                                  '${l.source.tallyUnit} · '
                                                  'Pkg ${l.source.stdPkgQty}/${l.source.boxPkgQty} · '
                                                  'GST ${l.source.gstRatePct}% · '
                                                  'HSN ${l.source.hsnCode ?? "—"}',
                                                  style: const TextStyle(
                                                    fontSize: 11,
                                                    color: AppTheme.textSecondary,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          SizedBox(
                                            width: 190,
                                            child: TextField(
                                              controller: l.skuCtrl,
                                              enabled: !_busy && !l.skip,
                                              decoration: const InputDecoration(
                                                labelText: 'Destination SKU *',
                                                isDense: true,
                                              ),
                                              onChanged: (_) => setState(
                                                () => _invalidatePreview(),
                                              ),
                                            ),
                                          ),
                                          SizedBox(
                                            width: 120,
                                            child: TextField(
                                              controller: l.mrpCtrl,
                                              enabled: !_busy && !l.skip,
                                              keyboardType: const TextInputType
                                                  .numberWithOptions(
                                                decimal: true,
                                              ),
                                              decoration: const InputDecoration(
                                                labelText: 'Target MRP *',
                                                prefixText: '₹',
                                                isDense: true,
                                              ),
                                              onChanged: (_) => setState(() {
                                                l.manualPriceOverride = true;
                                                _invalidatePreview();
                                              }),
                                            ),
                                          ),
                                          FilterChip(
                                            label: const Text('Copy img'),
                                            selected: l.copyImage,
                                            onSelected: _busy
                                                ? null
                                                : (v) => setState(() {
                                                      l.copyImage = v;
                                                      _invalidatePreview();
                                                    }),
                                          ),
                                          FilterChip(
                                            label: const Text('Skip'),
                                            selected: l.skip,
                                            onSelected: _busy
                                                ? null
                                                : (v) => setState(() {
                                                      l.skip = v;
                                                      _invalidatePreview();
                                                    }),
                                          ),
                                        ],
                                      ),
                                      if (dupWarn != null)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(top: 4),
                                          child: Text(
                                            '⚠ $dupWarn',
                                            style: const TextStyle(
                                              fontSize: 11.5,
                                              color: AppTheme.warningOrange,
                                            ),
                                          ),
                                        ),
                                      for (final err in errs)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(top: 2),
                                          child: Text(
                                            '• $err',
                                            style: const TextStyle(
                                              fontSize: 11.5,
                                              color: AppTheme.errorRed,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                );
                              }),
                              const Divider(height: 1),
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

                      if (_preview != null && _commitResult == null)
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppTheme.accentTint,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Preview ready: Create ${_preview!['create_count']} · '
                                'Skip ${_preview!['skip_count']} · '
                                'Conflicts ${_preview!['conflict_count']} '
                                '(catalog rev ${_preview!['revision']})',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.accentPrimary,
                                ),
                              ),
                              if (((_preview!['duplicate_warning_count'] as num?)?.toInt() ?? 0) > 0)
                                CheckboxListTile(
                                  contentPadding: EdgeInsets.zero,
                                  value: _ackDuplicates,
                                  onChanged: _busy
                                      ? null
                                      : (v) => setState(() => _ackDuplicates = v ?? false),
                                  title: Text(
                                    'I reviewed the ${_preview!['duplicate_warning_count']} destination duplicate warning(s) and confirm creating separate SKUs.',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                            ],
                          ),
                        ),

                      if (_commitResult != null)
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: AppTheme.statusSuccessBg,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                'Copied ${_commitResult!['created_count']} product(s) '
                                '(skipped ${_commitResult!['skipped_count']}). '
                                'Stock is unknown and Tally links are blank until mapped.',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.statusSuccess,
                                ),
                              ),
                              if (_targetSeriesId != null)
                                OutlinedButton(
                                  onPressed: () => context.push(
                                    AppRoutes.adminVariants.replaceFirst(
                                      ':seriesId',
                                      _targetSeriesId!,
                                    ),
                                  ),
                                  child: const Text('Open Destination Series'),
                                ),
                              OutlinedButton(
                                onPressed: () =>
                                    context.push(AppRoutes.adminTallySync),
                                child: const Text('Map in Tally Sync'),
                              ),
                            ],
                          ),
                        ),

                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          AppSecondaryButton(
                            label: 'Preview Copy',
                            icon: Icons.preview_outlined,
                            isLoading: _busy,
                            onPressed: _busy ? null : _runPreview,
                          ),
                          AppPrimaryButton(
                            label: 'Confirm & Copy Products',
                            icon: Icons.copy_all_outlined,
                            isLoading: _busy,
                            onPressed: (_busy ||
                                    _preview == null ||
                                    _previewToken == null ||
                                    _commitResult != null ||
                                    ((_preview!['conflict_count'] as num?)
                                                ?.toInt() ??
                                            0) >
                                        0 ||
                                    ((_preview!['create_count'] as num?)
                                                ?.toInt() ??
                                            0) <=
                                        0 ||
                                    (((_preview!['duplicate_warning_count'] as num?)
                                                ?.toInt() ??
                                            0) >
                                        0 &&
                                        !_ackDuplicates))
                                ? null
                                : _commit,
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

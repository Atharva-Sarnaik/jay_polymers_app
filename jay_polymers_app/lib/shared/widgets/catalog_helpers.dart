import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/supabase/supabase_client.dart';
import '../../core/theme/app_theme.dart';
import 'app_buttons.dart';

final brandTitleProvider = FutureProvider.autoDispose.family<String?, String>((ref, brandId) async {
  final row = await supabase.from('brands').select('name').eq('id', brandId).maybeSingle();
  return row?['name'] as String?;
});

final seriesHeaderProvider = FutureProvider.autoDispose
    .family<({String? seriesName, String? brandName, String? brandId}), String>((ref, seriesId) async {
  final row = await supabase.from('series').select('name, brand_id, brands(name)').eq('id', seriesId).maybeSingle();
  if (row == null) return (seriesName: null, brandName: null, brandId: null);
  final brandMap = row['brands'];
  return (
    seriesName: row['name'] as String?,
    brandName: brandMap is Map ? brandMap['name'] as String? : null,
    brandId: row['brand_id'] as String?,
  );
});

final categoryTitleProvider = FutureProvider.autoDispose.family<String?, String>((ref, categoryId) async {
  final row = await supabase
      .from('catalog_categories')
      .select('name')
      .eq('id', categoryId)
      .maybeSingle();
  return row?['name'] as String?;
});

/// Selection action toolbar shared by Admin Brands, Series, and Variants.
class CatalogBulkActionBar extends StatelessWidget {
  final int selectedCount;
  final int totalCount;
  final int hiddenSelectedCount;
  final bool busy;
  final VoidCallback onSelectAll;
  final VoidCallback onClearSelection;
  final VoidCallback onCancel;
  final VoidCallback onDeleteSelected;
  final VoidCallback? onMoveSelected;

  const CatalogBulkActionBar({
    super.key,
    required this.selectedCount,
    required this.totalCount,
    this.hiddenSelectedCount = 0,
    required this.busy,
    required this.onSelectAll,
    required this.onClearSelection,
    required this.onCancel,
    required this.onDeleteSelected,
    this.onMoveSelected,
  });

  @override
  Widget build(BuildContext context) {
    final allSelected = totalCount > 0 && selectedCount >= totalCount;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: const BoxDecoration(
        color: AppTheme.accentTint,
        border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 1)),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 20, color: AppTheme.textPrimary),
                tooltip: 'Exit selection mode',
                onPressed: busy ? null : onCancel,
              ),
              const SizedBox(width: 4),
              Text(
                hiddenSelectedCount > 0
                    ? '$selectedCount selected ($hiddenSelectedCount hidden)'
                    : '$selectedCount selected',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                ),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: busy ? null : (allSelected ? onClearSelection : onSelectAll),
                child: Text(allSelected ? 'Clear All' : 'Select All ($totalCount)'),
              ),
              if (onMoveSelected != null) ...[
                const SizedBox(width: 6),
                ElevatedButton.icon(
                  onPressed: (selectedCount == 0 || busy) ? null : onMoveSelected,
                  icon: const Icon(Icons.drive_file_move_outlined, size: 17),
                  label: Text('Move Products ($selectedCount)'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.accentPrimary,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                  ),
                ),
              ],
              const SizedBox(width: 6),
              ElevatedButton.icon(
                onPressed: (selectedCount == 0 || busy) ? null : onDeleteSelected,
                icon: busy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.archive_outlined, size: 17),
                label: Text('Archive ($selectedCount)'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.errorRed,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: AppTheme.errorRed.withValues(alpha: 0.4),
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Compact scoped search bar for filtering items within the current screen
/// (brands list, series inside a brand, or variants inside a series).
class CatalogSearchField extends StatelessWidget {
  final TextEditingController controller;
  final String query;
  final String hintText;
  final ValueChanged<String> onChanged;
  final EdgeInsetsGeometry padding;

  const CatalogSearchField({
    super.key,
    required this.controller,
    required this.query,
    required this.hintText,
    required this.onChanged,
    this.padding = const EdgeInsets.fromLTRB(16, 12, 16, 4),
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        style: const TextStyle(fontSize: 13.5, color: AppTheme.textPrimary),
        decoration: InputDecoration(
          hintText: hintText,
          prefixIcon: const Icon(Icons.search_rounded, size: 18, color: AppTheme.textMuted),
          suffixIcon: query.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.close_rounded, size: 17, color: AppTheme.textMuted),
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                )
              : null,
          filled: true,
          fillColor: AppTheme.surfacePrimary,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
      ),
    );
  }
}

/// Archive the complete selection or leave it untouched.
Future<bool> bulkDeleteCatalogRows({
  required BuildContext context,
  required String table,
  required String singularLabel,
  required String pluralLabel,
  required List<String> ids,
  String? extraWarning,
}) async {
  if (ids.isEmpty) return false;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      title: Text(
        'Archive ${ids.length} ${ids.length == 1 ? singularLabel : pluralLabel}?',
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
      ),
      content: Text(
        extraWarning ??
            'Archived products cannot be added to new orders. Existing order history and mappings are preserved.',
        style: const TextStyle(color: AppTheme.textSecondary, fontSize: 13, height: 1.4),
      ),
      actions: [
        AppSecondaryButton(
          label: 'Cancel',
          height: 38,
          onPressed: () => Navigator.pop(ctx, false),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.errorRed,
            foregroundColor: Colors.white,
            elevation: 0,
          ),
          child: Text('Archive ${ids.length}'),
        ),
      ],
    ),
  );

  if (confirmed != true) return false;

  try {
    final count=await supabase.rpc('archive_catalog',params:{'p_table':table,'p_ids':ids});
    if(context.mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Archived $count products or groups.')));
    return true;
  }catch(e){
    if(context.mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Archive failed. $e')));
    return false;
  }
}

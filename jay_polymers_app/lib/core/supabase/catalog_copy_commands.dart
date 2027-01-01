import 'supabase_client.dart';

/// Recalculates adjusted MRP strictly from original [sourceMrp] using integer
/// paise rounding so changing percentage twice never compounds a prior preview.
String formatAdjustedMrp(double sourceMrp, double adjustmentPct) {
  final sourcePaise = (sourceMrp * 100).round();
  final adjustedPaise =
      (sourcePaise * (10000 + (adjustmentPct * 100).round()) / 10000).round();
  final clamped = adjustedPaise < 0 ? 0 : adjustedPaise;
  return (clamped / 100).toStringAsFixed(2);
}

/// Generates an editable suggested SKU unique to the destination brand.
String suggestCopySku({
  required String? sourceSku,
  required String targetBrandName,
  required String sourceVariantId,
}) {
  final brandPrefix = targetBrandName
      .toUpperCase()
      .replaceAll(RegExp(r'[^A-Z0-9]+'), '')
      .padRight(3, 'X');
  final shortPrefix = brandPrefix.substring(0, 3);
  final base = (sourceSku ?? '').trim().isNotEmpty
      ? sourceSku!.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '-')
      : sourceVariantId.substring(0, 8).toUpperCase();
  return '$shortPrefix-$base';
}

/// Typed command wrapper for Admin Bulk Cross-Brand Product Copy (`050` + `051`).
/// Commits bind strictly to a server-issued immutable `preview_token` (`Fix 9`).
abstract final class CatalogCopyCommands {
  static Future<Map<String, dynamic>> previewCopy(
    Map<String, dynamic> request,
  ) async {
    final res = await supabase.rpc(
      'preview_copy_variants',
      params: {'p_request': request},
    );
    return Map<String, dynamic>.from(res as Map);
  }

  static Future<Map<String, dynamic>> commitCopyFromPreview({
    required String operationId,
    required String previewToken,
    bool ackDuplicates = false,
  }) async {
    final res = await supabase.rpc(
      'commit_copy_variants_from_preview',
      params: {
        'p_operation_id': operationId,
        'p_preview_token': previewToken,
        'p_ack_duplicates': ackDuplicates,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }
}

/// Safe user-facing error mapper for bulk copy operations.
String describeCopyError(Object error) {
  final lower = error.toString().toLowerCase();
  if (lower.contains('forbidden') || lower.contains('42501')) {
    return 'Only active Admin accounts can copy products across brands.';
  }
  if (lower.contains('preview_expired')) {
    return 'This preview expired. Run Preview Copy again before committing.';
  }
  if (lower.contains('preview_not_found') || lower.contains('preview_already_used')) {
    return 'Preview token is missing or already used. Run a fresh Preview Copy.';
  }
  if (lower.contains('duplicate_ack_required')) {
    return 'Confirm the destination duplicate warning(s) before copying.';
  }
  if (lower.contains('preview_has_conflicts')) {
    return 'Resolve or skip all conflicts and run Preview Copy again.';
  }
  if (lower.contains('stale_preview') || lower.contains('stale_source')) {
    return 'Catalog changed since the preview. Click Preview again to review the latest values.';
  }
  if (lower.contains('copy_conflict')) {
    return 'This copy operation ID was already used with different details. Refresh and start a new copy.';
  }
  if (lower.contains('already exists') || lower.contains('duplicate sku')) {
    return 'One or more destination SKUs collide with an existing or duplicate SKU. Edit the SKU and preview again.';
  }
  if (lower.contains('different from source')) {
    return 'Destination series must be different from the source series.';
  }
  if (lower.contains('archived')) {
    return 'Destination brand or series is archived. Choose an active target.';
  }
  if (lower.contains('different brand')) {
    return 'Destination series does not belong to the selected brand.';
  }
  if (lower.contains('pgrst202') || lower.contains('could not find the function')) {
    return 'Bulk copy database functions are unavailable. Apply migrations 050 and 051 first.';
  }
  if (lower.contains('greater than zero') || lower.contains('invalid target mrp')) {
    return 'All copied products must have a positive target MRP with up to 2 decimal places.';
  }
  return 'Could not copy products. No changes were saved. Check your preview and retry.';
}

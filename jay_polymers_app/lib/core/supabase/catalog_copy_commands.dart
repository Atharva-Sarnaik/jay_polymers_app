// ─────────────────────────────────────────────────────────────
// catalog_copy_commands.dart — RETIRED (replaced by Move Products)
// All mutating copy RPCs were retired forward-only in migration
// `055_catalog_product_move.sql`. Use `CatalogMoveCommands` from
// `catalog_category_commands.dart` instead.
// ─────────────────────────────────────────────────────────────

/// Throws unconditionally because Bulk Copy Products has been retired.
abstract final class CatalogCopyCommands {
  static Future<Map<String, dynamic>> previewCopy(
    Map<String, dynamic> request,
  ) =>
      Future.error(
        StateError(
          'COPY_RETIRED: Bulk Copy Products has been retired and replaced by Move Products.',
        ),
      );

  static Future<Map<String, dynamic>> commitCopyFromPreview({
    required String operationId,
    required String previewToken,
    bool ackDuplicates = false,
  }) =>
      Future.error(
        StateError(
          'COPY_RETIRED: Bulk Copy Products has been retired and replaced by Move Products.',
        ),
      );
}

/// Safe user-facing error mapper informing callers that copy is retired.
String describeCopyError(Object error) {
  final lower = error.toString().toLowerCase();
  if (lower.contains('copy_retired')) {
    return 'Bulk Copy Products has been retired and replaced by Move Products.';
  }
  return 'Bulk Copy Products is no longer available. Use Move Products instead.';
}

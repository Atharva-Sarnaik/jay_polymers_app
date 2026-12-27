import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'supabase_client.dart';

class StorageService {
  StorageService._();

  static const int _shortLivedSeconds = 300; // 5 minutes

  /// Normalizes a stored path or legacy Supabase signed URL into an object path
  /// relative to [bucket] so it can be re-signed through RLS.
  static String normalizeObjectPath(String bucket, String pathOrUrl) {
    final trimmed = pathOrUrl.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      return trimmed;
    }
    final withoutQuery = trimmed.split('?').first;
    for (final marker in [
      '/object/sign/$bucket/',
      '/object/authenticated/$bucket/',
      '/object/public/$bucket/',
    ]) {
      final idx = withoutQuery.indexOf(marker);
      if (idx >= 0) {
        return withoutQuery.substring(idx + marker.length);
      }
    }
    return trimmed;
  }

  /// Returns a short-lived signed URL for [pathOrUrl] in [bucket].
  static Future<String> getSignedUrl(String bucket, String pathOrUrl) async {
    final normalized = normalizeObjectPath(bucket, pathOrUrl);
    if (normalized.startsWith('http://') || normalized.startsWith('https://')) {
      return normalized;
    }
    return supabase.storage.from(bucket).createSignedUrl(normalized, _shortLivedSeconds);
  }

  /// Resolves an order-owned invoice path via `get_authorized_invoice_path`
  /// to prevent arbitrary storage path substitution, then downloads PDF bytes.
  static Future<Uint8List> downloadOrderInvoiceBytes(
    String orderId, {
    String? fallbackPathOrUrl,
  }) async {
    final resolved = await supabase.rpc(
      'get_authorized_invoice_path',
      params: {'p_order_id': orderId},
    );
    final path = resolved as String? ?? fallbackPathOrUrl;
    if (path == null || path.isEmpty) {
      throw Exception('Invoice path not available for this order.');
    }
    return downloadPdfBytes('invoices', path);
  }

  /// Downloads PDF bytes from [pathOrUrl] in [bucket], throwing on HTTP errors.
  static Future<Uint8List> downloadPdfBytes(String bucket, String pathOrUrl) async {
    final url = await getSignedUrl(bucket, pathOrUrl);
    final resp = await http.get(Uri.parse(url));
    if (resp.statusCode != 200) {
      throw Exception('Failed to download PDF (HTTP ${resp.statusCode})');
    }
    return resp.bodyBytes;
  }
}

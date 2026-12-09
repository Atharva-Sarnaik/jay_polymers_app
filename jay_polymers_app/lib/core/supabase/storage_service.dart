import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'supabase_client.dart';

class StorageService {
  StorageService._();

  /// Returns a fresh signed URL for [pathOrUrl] in [bucket].
  /// Supports both non-expiring storage paths (e.g. `invoices/123.pdf`)
  /// and legacy full `http(s)://` URLs.
  static Future<String> getSignedUrl(String bucket, String pathOrUrl) async {
    if (pathOrUrl.startsWith('http://') || pathOrUrl.startsWith('https://')) {
      return pathOrUrl;
    }
    return supabase.storage.from(bucket).createSignedUrl(pathOrUrl, 3600);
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

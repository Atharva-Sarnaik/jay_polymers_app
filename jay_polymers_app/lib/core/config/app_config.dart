import 'build_target.dart';

class AppConfig {
  AppConfig._();

  static const target = BuildTarget(
    environment: String.fromEnvironment('APP_ENV'),
    url: String.fromEnvironment('SUPABASE_URL'),
    clientKey: String.fromEnvironment('SUPABASE_ANON_KEY'),
    testTallyUrl: String.fromEnvironment('TALLY_TEST_URL'),
  );

  // ── APP METADATA ─────────────────────────────────────────
  static const String appName = 'Jay Polymers OMS';
  static const String companyName = 'Jay Polymers';

  // ── GST DETAILS (for invoice generation) ─────────────────
  static const String sellerGstin = String.fromEnvironment(
    'SELLER_GSTIN',
    defaultValue: '',
  );
  static const String sellerAddress = String.fromEnvironment(
    'SELLER_ADDRESS',
    defaultValue: '',
  );

  // ── STORAGE BUCKET NAMES ─────────────────────────────────
  static const String bucketSeriesImages = 'series-images';
  static const String bucketProductImages = 'product-images';
  static const String bucketBrandLogos = 'brand-logos';
  static const String bucketChits = 'chits';
  static const String bucketInvoices = 'invoices';
  static const String bucketAppReleases = 'app-releases';

  static String get latestReleaseManifestUrl =>
      '${target.url}/storage/v1/object/public/$bucketAppReleases/latest.json';
}

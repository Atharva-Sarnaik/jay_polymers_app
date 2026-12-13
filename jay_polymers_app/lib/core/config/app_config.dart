// ─────────────────────────────────────────────────────────────
// app_config.dart — Supabase credentials & environment config
// Replace SUPABASE_URL and SUPABASE_ANON_KEY with your project values.
// ─────────────────────────────────────────────────────────────
class AppConfig {
  AppConfig._();

  // ── SUPABASE ─────────────────────────────────────────────
  // Override at build time via:
  //   --dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=...
  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://rhyayyhodpsrzmqnlhvi.supabase.co',
  );
  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJoeWF5eWhvZHBzcnptcW5saHZpIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODYwNzU4MjQsImV4cCI6MjEwMTY1MTgyNH0.dSTGFCon2IHkvX-0kjumI3z5Dp_DT9GAlNwKFYrXb8c',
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
      '$supabaseUrl/storage/v1/object/public/$bucketAppReleases/latest.json';
}
